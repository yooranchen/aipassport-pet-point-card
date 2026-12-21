package cn.aipassport.points.app

import android.Manifest
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.nfc.NdefMessage
import android.nfc.NfcAdapter
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * AI Passport 积分卡家长端。
 *
 * 除承载 Flutter 运行时外，负责两件事，均通过同一个 MethodChannel 交给 Flutter：
 *  1. 蓝牙可用性：检查/申请运行时蓝牙权限、读取开关状态、跳转系统设置；
 *  2. 「NFC 碰一碰 / aipassport://points 链接」的唤起事件：
 *  - 冷启动：Intent 里的 URI 缓存为 pendingUri，由 Flutter 主动调用 getLaunchUri 取走；
 *  - 热启动：onNewIntent 直接 invokeMethod("nfcIntent", uri) 推送。
 */
class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL_NAME = "aipassport/points"
        private const val SCHEME = "aipassport"
        private const val REQUEST_BLE_PERMISSIONS = 4101

        private const val BLE_READY = "ready"
        private const val BLE_UNAUTHORIZED = "unauthorized"
        private const val BLE_POWERED_OFF = "poweredOff"
        private const val BLE_UNSUPPORTED = "unsupported"
    }

    private var channel: MethodChannel? = null
    private var pendingUri: String? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var nfcGuardEnabled = false
    private var lastGuardNotifyMs = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingUri = extractUri(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    // Flutter 启动时取走冷启动携带的 URI（取走即清空，避免重复处理）
                    "getLaunchUri" -> {
                        result.success(pendingUri)
                        pendingUri = null
                    }
                    "bleStatus" -> result.success(bleStatus())
                    "requestBlePermissions" -> requestBlePermissions(result)
                    "openBluetoothSettings" -> {
                        openBluetoothSettings()
                        result.success(null)
                    }
                    "openAppSettings" -> {
                        openAppSettings()
                        result.success(null)
                    }
                    // NFC 写入页停留期间保持静音 Reader Mode，避免写完后卡片还贴着手机就立刻触发系统重扫。
                    "setNfcGuard" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        nfcGuardEnabled = enabled
                        if (enabled) enableNfcGuard()
                        result.success(null)
                    }
                    "stopNfcGuard" -> {
                        nfcGuardEnabled = false
                        disableNfcReaderMode()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    // ------------------------------------------------------------- 蓝牙

    /** 当前蓝牙可用状态：ready / unauthorized / poweredOff / unsupported。 */
    private fun bleStatus(): String {
        val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
            ?: return BLE_UNSUPPORTED
        // Android 12+ 读取开关状态本身就需要 BLUETOOTH_CONNECT，先判权限再判开关。
        if (!hasBlePermissions()) return BLE_UNAUTHORIZED
        return if (adapter.isEnabled) BLE_READY else BLE_POWERED_OFF
    }

    private fun hasBlePermissions(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val required = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        return required.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    }

    private fun requestBlePermissions(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || hasBlePermissions()) {
            result.success(true)
            return
        }
        // 系统弹窗只允许存在一个，重复调用时让后来者直接失败，避免 Result 泄漏。
        if (pendingPermissionResult != null) {
            result.success(false)
            return
        }
        pendingPermissionResult = result
        val permissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        requestPermissions(permissions, REQUEST_BLE_PERMISSIONS)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_BLE_PERMISSIONS) return
        pendingPermissionResult?.success(hasBlePermissions())
        pendingPermissionResult = null
    }

    private fun openBluetoothSettings() {
        val opened = runCatching {
            startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
        }.isSuccess
        if (!opened) {
            runCatching { startActivity(Intent(Settings.ACTION_SETTINGS)) }
        }
    }

    private fun openAppSettings() {
        runCatching {
            startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", packageName, null),
                ),
            )
        }
    }

    override fun onResume() {
        super.onResume()
        if (nfcGuardEnabled) {
            enableNfcGuard()
        }
    }

    override fun onPause() {
        if (nfcGuardEnabled) {
            disableNfcReaderMode()
        }
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uri = extractUri(intent) ?: return
        val ch = channel
        if (ch == null) {
            pendingUri = uri
        } else {
            ch.invokeMethod("nfcIntent", uri)
        }
    }

    /**
     * 在写入页停留期间保持 Reader Mode（跳过 NDEF 解析且关闭系统提示音），
     * 用原子替换回调替代 disableReaderMode，防止卡片还贴在手机背面时被系统重新唤起。
     */
    private fun enableNfcGuard() {
        val adapter = NfcAdapter.getDefaultAdapter(this) ?: return
        if (!adapter.isEnabled) return
        val flags = NfcAdapter.FLAG_READER_NFC_A or
            NfcAdapter.FLAG_READER_NFC_B or
            NfcAdapter.FLAG_READER_NFC_F or
            NfcAdapter.FLAG_READER_NFC_V or
            NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK or
            NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS
        runCatching {
            adapter.enableReaderMode(
                this,
                {
                    val now = System.currentTimeMillis()
                    if (now - lastGuardNotifyMs >= 1500L) {
                        lastGuardNotifyMs = now
                        runOnUiThread { channel?.invokeMethod("nfcGuardTag", null) }
                    }
                },
                flags,
                null,
            )
        }
    }

    private fun disableNfcReaderMode() {
        runCatching { NfcAdapter.getDefaultAdapter(this)?.disableReaderMode(this) }
    }

    /** 从 NDEF_DISCOVERED / VIEW 的 Intent 中解析 aipassport:// 链接。 */
    private fun extractUri(intent: Intent?): String? {
        if (intent == null) return null

        if (intent.action == Intent.ACTION_VIEW) {
            val data = intent.data
            if (data != null && data.scheme == SCHEME) return data.toString()
        }

        val action = intent.action
        val isNfc = action == NfcAdapter.ACTION_NDEF_DISCOVERED ||
            action == NfcAdapter.ACTION_TECH_DISCOVERED ||
            action == NfcAdapter.ACTION_TAG_DISCOVERED
        if (!isNfc) return null

        val messages = intent.getParcelableArrayExtra(NfcAdapter.EXTRA_NDEF_MESSAGES) ?: return null
        for (item in messages) {
            val message = item as? NdefMessage ?: continue
            for (record in message.records) {
                val uri: Uri? = runCatching { record.toUri() }.getOrNull()
                if (uri != null && uri.scheme == SCHEME) return uri.toString()
            }
        }
        return null
    }
}
