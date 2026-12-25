import 'package:flutter/material.dart';

import '../../core/protocol.dart';
import '../../services/ble_permission.dart';
import '../../services/card_controller.dart';
import '../../services/card_transport.dart';
import '../../theme/app_theme.dart';
import '../widgets/root_back_scope.dart';
import '../widgets/soft_card.dart';
import '../widgets/toast.dart';
import 'home_shell.dart';
import 'pin_page.dart';

/// 连接页：扫描并列出 `AIPASS-XXXX`，或进入演示模式。
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.controller});

  final CardController controller;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> with WidgetsBindingObserver {
  bool _scanRequested = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scanRequested) {
        _scanRequested = true;
        widget.controller.ensureScanReady();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从系统设置打开蓝牙/授予权限回来后，自动回查并开始扫描；
    // 这里不再弹系统权限框，避免「设置 → 返回」时反复打断。
    if (state == AppLifecycleState.resumed && _scanRequested) {
      widget.controller.recheckBluetooth(allowPermissionRequest: false);
    }
  }

  Future<void> _connect(DiscoveredCard card) async {
    final ok = await widget.controller.connectTo(card);
    if (!mounted) return;
    if (!ok) {
      showToast(context, widget.controller.lastError ?? '连接失败，请重试');
      widget.controller.startScan();
      return;
    }
    _openPin();
  }

  void _openPin() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PinPage(
          controller: widget.controller,
          onAuthenticated: () => _goHome(),
        ),
      ),
    );
  }

  void _goHome() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => HomeShell(controller: widget.controller),
      ),
      (route) => false,
    );
  }

  Future<void> _enterDemo() async {
    await widget.controller.enterDemoMode();
    if (!mounted) return;
    _openPin();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return RootBackScope(
      controller: controller,
      child: Scaffold(
        body: SafeArea(
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
                    child: Column(
                      children: <Widget>[
                        const _BrandTile(),
                        const SizedBox(height: 20),
                        Text('连接孩子的积分卡', style: AppTheme.title),
                        const SizedBox(height: 8),
                        Text(
                          '请确保卡片已开机并靠近手机',
                          style: AppTheme.hint,
                        ),
                        const SizedBox(height: 28),
                        _buildBody(controller),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                  child: Column(
                    children: <Widget>[
                      TextButton(
                        onPressed: _enterDemo,
                        child: const Text(
                          '进入演示模式 · 无需硬件',
                          style: TextStyle(
                            color: AppColors.orange,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '· 支持多台设备，可在设置中切换 ·',
                        style: AppTheme.hint.copyWith(fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
      ),
    );
  }

  Widget _buildBody(CardController controller) {
    final blocker = controller.scanBlocker;
    if (blocker != null) {
      return _BlockerHint(
        blocker: blocker,
        onRetry: controller.recheckBluetooth,
        onRequestPermission: controller.requestPermissionAgain,
      );
    }

    final error = controller.lastError;
    if (controller.stage == CardStage.connecting) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: <Widget>[
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
            SizedBox(height: 16),
            Text('正在连接卡片…', style: AppTheme.hint),
          ],
        ),
      );
    }

    final devices = controller.devices;
    return Column(
      children: <Widget>[
        if (error != null && devices.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              error,
              style: const TextStyle(color: AppColors.danger, fontSize: 13),
            ),
          ),
        for (final device in devices) ...<Widget>[
          _DeviceCard(
            device: device,
            onConnect: () => _connect(device),
          ),
          const SizedBox(height: 12),
        ],
        if (devices.isEmpty && controller.isScanning) const _ScanningHint(),
        if (devices.isEmpty && !controller.isScanning)
          _EmptyHint(onRetry: controller.recheckBluetooth),
      ],
    );
  }
}

class _BrandTile extends StatelessWidget {
  const _BrandTile();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 76,
      height: 76,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: <Color>[Color(0xFFFFB063), AppColors.orange],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: AppColors.orange.withValues(alpha: 0.35),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Stack(
        children: <Widget>[
          const Center(
            child: Text(
              '128',
              style: TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Positioned(
            right: 10,
            top: 8,
            child: Icon(
              Icons.auto_awesome,
              size: 14,
              color: Colors.white.withValues(alpha: 0.9),
            ),
          ),
        ],
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.device, required this.onConnect});

  final DiscoveredCard device;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: <Widget>[
          Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(
              color: AppColors.mint,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.bluetooth, color: Colors.white, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '孩子的积分卡',
                  style: AppTheme.body.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '${device.name} · ${device.signalLabel}',
                  style: AppTheme.hint.copyWith(fontSize: 12),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: onConnect,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
              decoration: BoxDecoration(
                color: AppColors.orange,
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Text(
                '连接',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScanningHint extends StatelessWidget {
  const _ScanningHint();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: <Widget>[
          const SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
          const SizedBox(height: 16),
          Text('正在搜索附近的积分卡…', style: AppTheme.hint),
          const SizedBox(height: 6),
          Text(
            '广播名形如 ${CardUuids.advertisedNamePrefix}XXXX',
            style:
                AppTheme.hint.copyWith(fontSize: 12, color: AppColors.inkFaint),
          ),
        ],
      ),
    );
  }
}

/// 扫描被权限或蓝牙开关挡住时的引导卡片。
class _BlockerHint extends StatelessWidget {
  const _BlockerHint({
    required this.blocker,
    required this.onRetry,
    required this.onRequestPermission,
  });

  final ScanBlocker blocker;
  final Future<void> Function() onRetry;
  final Future<bool> Function() onRequestPermission;

  @override
  Widget build(BuildContext context) {
    final (icon, title, detail, actionLabel, action) = _content(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: SoftCard(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
        child: Column(
          children: <Widget>[
            Container(
              width: 56,
              height: 56,
              decoration: const BoxDecoration(
                color: AppColors.orangeSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: AppColors.orangeDark, size: 26),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTheme.body.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: AppTheme.hint.copyWith(fontSize: 12.5, height: 1.5),
            ),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: action,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.orange,
                padding:
                    const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              child: Text(
                actionLabel,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: onRetry,
              child: const Text(
                '我已打开，重新扫描',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }

  (IconData, String, String, String, Future<void> Function()) _content(
    BuildContext context,
  ) {
    switch (blocker) {
      case ScanBlocker.permission:
        return (
          Icons.lock_outline,
          '需要蓝牙权限才能找到卡片',
          '允许「附近的设备」权限后，才能搜索到积分卡。',
          '允许使用蓝牙',
          () async {
            final granted = await onRequestPermission();
            if (!context.mounted) return;
            if (granted) return;
            // 系统不再弹框（被「拒绝且不再询问」）时，引导去应用设置。
            await BlePermissionService.openAppSettings();
            if (context.mounted) showToast(context, '请在设置里开启「附近的设备」');
          },
        );
      case ScanBlocker.bluetoothOff:
        return (
          Icons.bluetooth_disabled,
          '手机蓝牙没有打开',
          '打开蓝牙后，卡片才能被搜索到。也可以从控制中心快速打开。',
          '去打开蓝牙',
          () async {
            await BlePermissionService.openBluetoothSettings();
            if (context.mounted) showToast(context, '打开蓝牙后请返回本页');
          },
        );
      case ScanBlocker.unsupported:
        return (
          Icons.phonelink_erase,
          '这台手机不支持蓝牙低功耗',
          '无法连接实体积分卡，可以先用演示模式体验完整流程。',
          '去设置查看',
          () async {
            await BlePermissionService.openAppSettings();
          },
        );
    }
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: <Widget>[
          const Icon(Icons.bluetooth_searching,
              size: 40, color: AppColors.inkFaint),
          const SizedBox(height: 14),
          const Text('还没有发现卡片', style: AppTheme.body),
          const SizedBox(height: 6),
          Text(
            '请确认卡片已开机，且手机蓝牙已打开',
            style: AppTheme.hint.copyWith(fontSize: 12),
          ),
          const SizedBox(height: 14),
          OutlinedButton(
            onPressed: onRetry,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.orange,
              side: const BorderSide(color: AppColors.orange),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
            ),
            child: const Text('重新扫描'),
          ),
        ],
      ),
    );
  }
}
