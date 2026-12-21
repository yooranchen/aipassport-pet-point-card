import 'dart:async';

import 'package:flutter/services.dart';
import 'package:nfc_manager/nfc_manager.dart';

import '../core/nfc_launch.dart';

/// NFC 碰一碰：写入 `aipassport://points?card=...&mac=...`，并接收原生层唤起。
class NfcUriService {
  NfcUriService._();

  static const MethodChannel _channel = MethodChannel('aipassport/points');
  static const Duration launchSuppressCooldown = Duration(seconds: 2);

  static bool _writing = false;
  static int _writePageCount = 0;
  static int _activeSessionId = 0;
  static Completer<void>? _activeCompleter;
  static DateTime? _suppressLaunchUntil;
  static void Function()? _onIgnoredLaunch;

  /// 当前是否处于 NFC 写入页 / 写入中 / 写完刚释放的冷却期。
  /// 为 true 时忽略碰一碰唤起 Intent，避免刷卡写入或抬卡瞬间误触发页面跳转。
  static bool get shouldIgnoreLaunchIntent {
    if (_writing || _writePageCount > 0) return true;
    final until = _suppressLaunchUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  /// 进入写入页：压住碰一碰唤起 Intent，并在支持的平台开启静音 Reader Mode 守卫。
  static void enterWritePage({void Function()? onIgnoredLaunch}) {
    _writePageCount++;
    _onIgnoredLaunch = onIgnoredLaunch;
    if (_writePageCount == 1 && !_writing) {
      unawaited(_setNativeGuard(true));
    }
  }

  /// 离开写入页：保留短暂冷却，避免抬卡瞬间触发碰一碰唤起。
  static void exitWritePage({void Function()? onIgnoredLaunch}) {
    if (_writePageCount > 0) _writePageCount--;
    if (_onIgnoredLaunch == onIgnoredLaunch) {
      _onIgnoredLaunch = null;
    }
    _suppressLaunchUntil = DateTime.now().add(launchSuppressCooldown);
    if (_writePageCount == 0 && !_writing) {
      unawaited(_stopNativeGuard());
    }
  }

  /// 通知当前写入页：刚拦住了一次碰一碰唤起 Intent 或守卫态刷卡。
  static void notifyIgnoredLaunch() {
    _onIgnoredLaunch?.call();
  }

  /// 取消正在进行的写入会话（例如用户离开写入页）。
  static Future<void> cancelWrite() async {
    if (!_writing) return;
    _activeSessionId++;
    _writing = false;
    final completer = _activeCompleter;
    _activeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(const NfcWriteCancelledException());
    }
    _suppressLaunchUntil = DateTime.now().add(launchSuppressCooldown);
    if (_writePageCount > 0) {
      final keptByGuard = await _setNativeGuard(true);
      if (keptByGuard) return;
    }
    try {
      await NfcManager.instance.stopSession();
    } on Object {
      // 会话已结束时忽略
    }
    if (_writePageCount == 0) {
      await _stopNativeGuard();
    }
  }

  /// 开启/暂停原生静音 Reader Mode 守卫。
  /// 返回 true 表示原生已接管（支持无间隙保持 Reader Mode）；
  /// 返回 false 时调用方需回退到 stopSession()。
  static Future<bool> _setNativeGuard(bool enabled) async {
    try {
      await _channel.invokeMethod<void>(
        'setNfcGuard',
        <String, Object>{'enabled': enabled},
      );
      return true;
    } on Object {
      return false;
    }
  }

  static Future<void> _stopNativeGuard() async {
    try {
      await _channel.invokeMethod<void>('stopNfcGuard');
    } on Object {
      // 非 Android 或测试环境忽略
    }
  }

  /// 冷启动时取走 Activity 携带的 URI（取走即清空）。
  static Future<String?> takeLaunchUri() async {
    try {
      return await _channel.invokeMethod<String>('getLaunchUri');
    } on Object {
      return null;
    }
  }

  /// 监听热启动（App 已在前台或后台）时的 NFC 唤起，以及写入页守卫态刷卡提示。
  static void listen(void Function(String uri) onLaunch) {
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'nfcIntent') {
        final uri = call.arguments as String?;
        if (uri != null && uri.isNotEmpty) onLaunch(uri);
      } else if (call.method == 'nfcGuardTag') {
        notifyIgnoredLaunch();
      }
      return null;
    });
  }

  static Future<bool> isAvailable() async {
    try {
      return await NfcManager.instance.isAvailable();
    } on Object {
      return false;
    }
  }

  /// 等待用户把卡片贴近手机，写入携带卡片标识的 URI 记录。
  ///
  /// [cardName] 是跨平台稳定的定位标识（iOS 只能靠它扫到卡片）；
  /// [mac] 是 Android 的免扫描加速字段，可为空。
  static Future<void> writeTag({
    required String cardName,
    String mac = '',
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (!await isAvailable()) {
      throw const NfcWriteException('这台手机不支持 NFC，或系统 NFC 未开启');
    }
    final uri = NfcLaunch.uriFor(cardName: cardName, mac: mac);
    if (uri.queryParameters.isEmpty) {
      throw const NfcWriteException('还没拿到卡片标识，请先连接卡片');
    }

    // 先关闭原生守卫标记（但不 disableReaderMode），
    // 紧接着 startSession 会原子替换成写入回调，全程不断开 readerMode。
    if (_writePageCount > 0) {
      await _setNativeGuard(false);
    }

    final sessionId = ++_activeSessionId;
    _writing = true;
    final completer = Completer<void>();
    _activeCompleter = completer;
    try {
      await NfcManager.instance.startSession(
        alertMessage: '把卡片贴在手机背面，写入碰一碰链接',
        onDiscovered: (NfcTag tag) async {
          if (sessionId != _activeSessionId) return;
          try {
            final ndef = Ndef.from(tag);
            if (ndef == null) {
              throw const NfcWriteException('这张卡不支持 NDEF 格式');
            }
            if (!ndef.isWritable) {
              throw const NfcWriteException('卡片已加密，无法写入');
            }
            final message = NdefMessage(<NdefRecord>[
              NdefRecord.createUri(uri),
            ]);
            if (ndef.maxSize > 0 && message.byteLength > ndef.maxSize) {
              throw NfcWriteException(
                '标签容量不足（需要 ${message.byteLength} 字节，可用 ${ndef.maxSize} 字节）',
              );
            }
            await ndef.write(message);
            if (!completer.isCompleted) completer.complete();
          } on Object catch (error) {
            if (!completer.isCompleted) {
              completer.completeError(
                error is NfcWriteException
                    ? error
                    : NfcWriteException('写入失败：$error'),
              );
            }
          }
        },
        onError: (NfcError error) async {
          if (sessionId != _activeSessionId) return;
          if (!completer.isCompleted) {
            completer.completeError(NfcWriteException(error.message));
          }
        },
      );

      await completer.future.timeout(
        timeout,
        onTimeout: () => throw const NfcWriteException('等待超时，请把手机贴紧卡片再试'),
      );
    } finally {
      if (sessionId == _activeSessionId) {
        _writing = false;
        _activeCompleter = null;
        _suppressLaunchUntil = DateTime.now().add(launchSuppressCooldown);
        // 仍停留在写入页时直接切换回静音守卫，避免 disableReaderMode 让贴着的卡被系统重扫。
        final keptByGuard =
            _writePageCount > 0 ? await _setNativeGuard(true) : false;
        if (!keptByGuard) {
          try {
            await NfcManager.instance.stopSession();
          } on Object {
            // 会话已结束时忽略
          }
        }
      }
    }
  }
}

class NfcWriteException implements Exception {
  const NfcWriteException(this.message);

  final String message;

  @override
  String toString() => message;
}

class NfcWriteCancelledException implements Exception {
  const NfcWriteCancelledException();
}
