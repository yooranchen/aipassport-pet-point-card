import 'package:flutter/material.dart';

import '../../core/nfc_launch.dart';
import '../../services/card_controller.dart';
import '../../services/nfc_service.dart';
import '../../theme/app_theme.dart';
import '../widgets/primary_button.dart';
import '../widgets/soft_card.dart';
import '../widgets/toast.dart';

/// NFC 碰一碰设置页：把 `aipassport://points?mac=...` 写入卡片。
class NfcPage extends StatefulWidget {
  const NfcPage({
    super.key,
    required this.controller,
    this.onboarding = false,
  });

  final CardController controller;
  final bool onboarding;

  @override
  State<NfcPage> createState() => _NfcPageState();
}

class _NfcPageState extends State<NfcPage> {
  bool _available = true;
  bool _writing = false;
  bool _done = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    NfcUriService.enterWritePage(onIgnoredLaunch: _handleIgnoredLaunch);
    NfcUriService.isAvailable().then((value) {
      if (!mounted) return;
      setState(() => _available = value);
    });
  }

  @override
  void dispose() {
    NfcUriService.exitWritePage(onIgnoredLaunch: _handleIgnoredLaunch);
    NfcUriService.cancelWrite();
    super.dispose();
  }

  void _handleIgnoredLaunch() {
    if (!mounted || _writing || _done || !_available || _cardName.isEmpty) {
      return;
    }
    showToast(context, '请先点下方「写入我的卡片」开启写入模式');
  }

  String get _cardName => widget.controller.cardName;

  String get _mac => widget.controller.bleMac;

  String get _uri =>
      NfcLaunch.uriFor(cardName: _cardName, mac: _mac).toString();

  Future<void> _write() async {
    final cardName = widget.controller.cardName;
    if (cardName.isEmpty) {
      setState(() => _error = '请先连接卡片，再写入 NFC 标签');
      return;
    }
    setState(() {
      _writing = true;
      _error = null;
    });
    try {
      await NfcUriService.writeTag(
        cardName: cardName,
        mac: widget.controller.bleMac,
      );
      await widget.controller.markNfcWritten();
      if (!mounted) return;
      setState(() {
        _writing = false;
        _done = true;
      });
    } on NfcWriteCancelledException {
      return;
    } on NfcWriteException catch (error) {
      if (!mounted) return;
      setState(() {
        _writing = false;
        _error = error.message;
      });
      showToast(context, error.message);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _writing = false;
        _error = '写入失败，请重试';
      });
      showToast(context, '写入失败：$error');
    }
  }

  void _finish() {
    if (widget.onboarding) {
      Navigator.of(context).pop();
    } else {
      showToast(context, '碰一碰设置完成', success: true);
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            PageHeader(
              title: '开启碰一碰唤起',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
                child: Column(
                  children: <Widget>[
                    const SizedBox(height: 6),
                    const _NfcIllustration(),
                    const SizedBox(height: 26),
                    if (!_available)
                      _Banner(
                        icon: Icons.info_outline,
                        color: AppColors.inkSoft,
                        background: const Color(0xFFF2E9DD),
                        text: '这台手机不支持 NFC，可跳过此步，直接用蓝牙加分',
                      )
                    else if (_done)
                      const _Banner(
                        icon: Icons.check_circle,
                        color: AppColors.mint,
                        background: AppColors.mintSoft,
                        text: '写入成功！碰一碰卡片即可打开 App',
                      )
                    else if (_error != null)
                      _Banner(
                        icon: Icons.error_outline,
                        color: AppColors.danger,
                        background: AppColors.dangerSoft,
                        text: _error!,
                      )
                    else if (_cardName.isEmpty)
                      const _Banner(
                        icon: Icons.bluetooth_disabled,
                        color: AppColors.inkSoft,
                        background: Color(0xFFF2E9DD),
                        text: '需要先连接实体卡片，才能把卡片标识写进标签',
                      )
                    else if (_writing)
                      const _Banner(
                        icon: Icons.nfc,
                        color: AppColors.orange,
                        background: AppColors.orangeSoft,
                        text: '已进入写入模式，请把卡片贴在手机背面…',
                      )
                    else
                      const _Banner(
                        icon: Icons.touch_app_outlined,
                        color: AppColors.orangeDark,
                        background: AppColors.orangeSoft,
                        text: '先点下方「写入我的卡片」，再把卡片贴在手机背面',
                      ),
                    const SizedBox(height: 20),
                    SoftCard(
                      color: const Color(0xFFFFFBF4),
                      shadow: false,
                      border: Border.all(color: AppColors.divider),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              const Padding(
                                padding: EdgeInsets.only(top: 2),
                                child: Icon(Icons.link,
                                    size: 16, color: AppColors.orange),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  _uri,
                                  softWrap: true,
                                  style: AppTheme.body.copyWith(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '写好之后，手机碰一下卡片就会自动打开「AI积分卡」，'
                            '并按标签里的卡片标识自动连接。',
                            style: AppTheme.hint.copyWith(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
              child: Column(
                children: <Widget>[
                  PrimaryButton(
                    label: _done ? '完成，开始加分' : (_writing ? '写入中…' : '写入我的卡片'),
                    loading: _writing,
                    enabled: (_available && _cardName.isNotEmpty) || _done,
                    onPressed: _done ? _finish : _write,
                  ),
                  if (widget.onboarding && !_done)
                    TextButton(
                      onPressed: _finish,
                      child: const Text(
                        '稍后设置',
                        style:
                            TextStyle(color: AppColors.inkSoft, fontSize: 13),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.color,
    required this.background,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final Color background;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                height: 1.35,
                color:
                    color == AppColors.mint ? const Color(0xFF1E7A44) : color,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 手机 + 卡片 + 电波的轻量插画。
class _NfcIllustration extends StatelessWidget {
  const _NfcIllustration();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 220,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Positioned(
            left: 24,
            top: 18,
            child: _blob(96, const Color(0xFFDFF5E3)),
          ),
          Positioned(
            right: 16,
            bottom: 12,
            child: _blob(120, const Color(0xFFFFE7C9)),
          ),
          Transform.rotate(
            angle: -0.06,
            child: Container(
              width: 96,
              height: 168,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFFEADFD2)),
                boxShadow: AppTheme.cardShadow,
              ),
              child: Column(
                children: <Widget>[
                  const SizedBox(height: 10),
                  Container(
                    width: 30,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE7DCCF),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF1E0),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.nfc, color: AppColors.orange),
                  ),
                  const SizedBox(height: 12),
                  Container(
                      width: 52, height: 6, color: const Color(0xFFF3E7D8)),
                  const SizedBox(height: 6),
                  Container(
                      width: 36, height: 6, color: const Color(0xFFF3E7D8)),
                ],
              ),
            ),
          ),
          const Positioned(
            top: 84,
            child:
                Icon(Icons.wifi_tethering, size: 34, color: AppColors.orange),
          ),
          Transform.rotate(
            angle: 0.16,
            child: Container(
              width: 92,
              height: 128,
              decoration: BoxDecoration(
                color: const Color(0xFFFFFDF8),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFF0E2D2), width: 2),
                boxShadow: AppTheme.cardShadow,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Container(
                    width: 44,
                    height: 6,
                    decoration: BoxDecoration(
                      color: AppColors.orange,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'AI积分卡',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'AIPASS',
                    style: TextStyle(
                      fontSize: 8,
                      letterSpacing: 2,
                      color: AppColors.inkFaint,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _blob(double size, Color color) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
}
