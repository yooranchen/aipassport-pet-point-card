import 'package:flutter/material.dart';

import 'core/nfc_launch.dart';
import 'services/card_controller.dart';
import 'services/nfc_service.dart';
import 'services/preferences.dart';
import 'theme/app_theme.dart';
import 'ui/pages/connect_page.dart';
import 'ui/pages/home_shell.dart';
import 'ui/pages/pin_page.dart';
import 'ui/widgets/toast.dart';

/// 应用根组件：持有 [CardController]，并接住 NFC 碰一碰唤起。
class PointsApp extends StatefulWidget {
  const PointsApp({super.key, required this.prefs});

  final AppPrefs prefs;

  @override
  State<PointsApp> createState() => _PointsAppState();
}

class _PointsAppState extends State<PointsApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  late final CardController _controller = CardController(prefs: widget.prefs);

  @override
  void initState() {
    super.initState();
    NfcUriService.listen(_handleLaunch);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final uri = await NfcUriService.takeLaunchUri();
      if (uri != null) _handleLaunch(uri);
    });
  }

  /// 碰一碰唤起：按标签里的卡片标识连接，再尝试自动鉴权。
  ///
  /// 优先用 MAC 直连（Android 免扫描），失败或没有 MAC 时按广播名扫描。
  Future<void> _handleLaunch(String uri) async {
    final launch = NfcLaunch.parse(uri);
    if (launch == null) return;

    if (!launch.hasCardIdentity) {
      // 旧标签只写了 scheme：退化为仅唤起并刷新。
      _controller.refresh();
      _toast('已通过碰一碰打开积分卡', success: true);
      return;
    }
    if (_controller.isDemo) {
      _toast('演示模式下无法连接实体卡片');
      return;
    }

    final sameCard = _controller.stage == CardStage.ready &&
        (_controller.cardName == launch.cardName ||
            (launch.mac.isNotEmpty && _controller.bleMac == launch.mac));
    if (sameCard) {
      if (_controller.isAuthenticated) {
        // 已经连着同一张卡：只刷新数据，不重建页面。
        await _controller.refresh();
        if (!mounted) return;
        _toast('已通过碰一碰打开积分卡', success: true);
        return;
      }
    } else {
      var connected = false;
      if (launch.mac.isNotEmpty) {
        connected = await _controller.connectByMac(launch.mac);
      }
      if (!connected && launch.cardName.isNotEmpty) {
        connected = await _controller.connectByCardName(launch.cardName);
      }
      if (!mounted) return;
      if (!connected) {
        _toast(_controller.lastError ?? '碰一碰连接失败，请重新扫描');
        // 连不上（卡片关机/换卡）时回到扫描列表，用户仍可手动选卡。
        _controller.startScan();
        return;
      }
    }

    if (_controller.isAuthenticated || await _controller.authenticateSaved()) {
      if (!mounted) return;
      _navigatorKey.currentState?.pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => HomeShell(controller: _controller),
        ),
        (route) => false,
      );
      _toast('碰一碰已连接积分卡', success: true);
      return;
    }

    // 没有本地密码或卡片未绑定：落到密码页，用户输一次即可。
    _navigatorKey.currentState?.pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => PinPage(controller: _controller),
      ),
      (route) => false,
    );
  }

  void _toast(String message, {bool success = false}) {
    final context = _navigatorKey.currentContext;
    if (context == null) return;
    showToast(context, message, success: success);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AI积分卡',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      theme: AppTheme.light(),
      home: ConnectPage(controller: _controller),
    );
  }
}
