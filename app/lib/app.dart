import 'dart:async';

import 'package:flutter/material.dart';

import 'core/nfc_launch.dart';
import 'services/card_controller.dart';
import 'services/nfc_service.dart';
import 'services/preferences.dart';
import 'theme/app_theme.dart';
import 'ui/pages/connect_page.dart';
import 'ui/pages/home_shell.dart';
import 'ui/pages/pin_page.dart';
import 'ui/widgets/privacy_consent_dialog.dart';
import 'ui/widgets/toast.dart';

/// 应用根组件：持有 [CardController]，并接住 NFC 碰一碰唤起。
class PointsApp extends StatefulWidget {
  const PointsApp({super.key, required this.prefs});

  final AppPrefs prefs;

  @override
  State<PointsApp> createState() => _PointsAppState();
}

class _PointsAppState extends State<PointsApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  late final CardController _controller = CardController(prefs: widget.prefs);
  late bool _consentGranted;
  bool _showingConsent = false;
  String? _pendingNfcUri;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _consentGranted = widget.prefs.hasPrivacyConsent;
    NfcUriService.listen(_handleLaunch);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final uri = await NfcUriService.takeLaunchUri();
      if (uri != null) _pendingNfcUri = uri;
      if (!_consentGranted) {
        await _requestConsent();
      } else if (_pendingNfcUri != null) {
        final pending = _pendingNfcUri!;
        _pendingNfcUri = null;
        await _handleLaunch(pending);
      }
    });
  }

  Future<void> _requestConsent() async {
    if (_showingConsent) return;
    _showingConsent = true;
    final overlayContext = _navigatorKey.currentState?.overlay?.context;
    if (overlayContext == null) {
      _showingConsent = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _requestConsent();
      });
      return;
    }
    final accepted = await showPrivacyConsentDialog(
      overlayContext,
      prefs: widget.prefs,
    );
    _showingConsent = false;
    if (!mounted || !accepted) return;
    setState(() => _consentGranted = true);
    final pending = _pendingNfcUri;
    _pendingNfcUri = null;
    if (pending != null) await _handleLaunch(pending);
  }

  /// 碰一碰唤起：按标签里的卡片标识连接，再尝试自动鉴权。
  ///
  /// 优先用 MAC 直连（Android 免扫描），失败或没有 MAC 时按广播名扫描。
  Future<void> _handleLaunch(String uri) async {
    if (!_consentGranted) {
      _pendingNfcUri = uri;
      return;
    }
    final launch = NfcLaunch.parse(uri);
    if (launch == null) return;
    if (NfcUriService.shouldIgnoreLaunchIntent) {
      NfcUriService.notifyIgnoredLaunch();
      return;
    }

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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(_controller.disconnect());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
      home: _consentGranted
          ? ConnectPage(controller: _controller)
          : const _ConsentBackdrop(),
    );
  }
}

class _ConsentBackdrop extends StatelessWidget {
  const _ConsentBackdrop();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: <Color>[Color(0xFFFFB063), AppColors.orange],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: const Icon(
                  Icons.auto_awesome,
                  size: 34,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 18),
              const Text('AI积分卡', style: AppTheme.title),
              const SizedBox(height: 6),
              Text(
                '首次使用前请阅读并同意隐私政策',
                style: AppTheme.hint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
