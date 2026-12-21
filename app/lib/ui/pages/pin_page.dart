import 'package:flutter/material.dart';

import '../../services/card_controller.dart';
import '../../theme/app_theme.dart';
import '../widgets/pin_keypad.dart';
import '../widgets/primary_button.dart';
import 'home_shell.dart';
import 'nfc_page.dart';

/// 4 位家长密码：首次设置（BIND）或输入（AUTH）。
class PinPage extends StatefulWidget {
  const PinPage({
    super.key,
    required this.controller,
    this.onAuthenticated,
  });

  final CardController controller;
  final VoidCallback? onAuthenticated;

  @override
  State<PinPage> createState() => _PinPageState();
}

class _PinPageState extends State<PinPage> {
  static const List<String> _names = <String>['妈妈', '爸爸', '奶奶', '爷爷'];

  String _pin = '';
  String _firstPin = '';
  String _name = '妈妈';
  bool _confirming = false;
  bool _submitting = false;
  bool _error = false;
  String? _message;

  bool get _isSetup => !(widget.controller.cardState?.isBound ?? false);

  @override
  void initState() {
    super.initState();
    final saved = widget.controller.savedParentName;
    if (saved != null && _names.contains(saved)) _name = saved;
  }

  void _onDigit(String digit) {
    if (_submitting || _pin.length >= 4) return;
    setState(() {
      _pin += digit;
      _error = false;
      _message = null;
    });
    if (_pin.length == 4) {
      // 让第 4 个圆点先渲染出来
      WidgetsBinding.instance.addPostFrameCallback((_) => _submit());
    }
  }

  void _onBackspace() {
    if (_submitting || _pin.isEmpty) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = false;
    });
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_isSetup && !_confirming) {
      setState(() {
        _firstPin = _pin;
        _pin = '';
        _confirming = true;
        _message = null;
      });
      return;
    }
    if (_isSetup && _pin != _firstPin) {
      setState(() {
        _pin = '';
        _confirming = false;
        _firstPin = '';
        _error = true;
        _message = '两次输入不一致，请重新设置';
      });
      return;
    }

    setState(() => _submitting = true);
    final ok = await widget.controller.authenticate(
      _pin,
      name: _isSetup ? _name : null,
    );
    if (!mounted) return;
    setState(() => _submitting = false);

    if (!ok) {
      setState(() {
        _pin = '';
        _error = true;
        _message = widget.controller.lastError ?? '密码不正确';
      });
      return;
    }
    await _afterAuth();
  }

  Future<void> _afterAuth() async {
    final controller = widget.controller;
    if (!controller.nfcWritten) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => NfcPage(controller: controller, onboarding: true),
        ),
      );
      if (!mounted) return;
    }
    _finish();
  }

  void _finish() {
    final callback = widget.onAuthenticated;
    if (callback != null) {
      callback();
      return;
    }
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => HomeShell(controller: widget.controller),
      ),
      (route) => false,
    );
  }

  void _showForgot() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('忘记家长密码？', style: AppTheme.headline),
        content: const Text(
          '请先在卡片上长按「上」键 5 秒，打开 30 秒重置窗口，然后二选一：\n\n'
          '1. 直接在卡片上按「确定」键完成重置；\n'
          '2. 保持手机连接，点下方「发送重置指令」。\n\n'
          '重置只会清空家长密码和绑定，积分、流水和宠物成长都会保留。',
          style: AppTheme.body,
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.orange),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              final ok = await widget.controller.resetBind();
              if (!dialogContext.mounted) return;
              Navigator.of(dialogContext).pop();
              final message = ok
                  ? '重置成功，请重新设置家长密码'
                  : '重置未成功：${widget.controller.lastError ?? '请先长按卡片「上」键 5 秒'}';
              messenger.showSnackBar(SnackBar(content: Text(message)));
            },
            child: const Text('发送重置指令'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final setup = _isSetup;
    final title = setup ? (_confirming ? '确认家长密码' : '设置家长密码') : '输入家长密码';
    final subtitle = setup ? '4 位数字密码，防止孩子或他人随意加分' : '解锁后即可为宝宝加分、兑换与喂养';

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            PageHeader(
              title: title,
              onBack: () => Navigator.of(context).maybePop(),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Text(
                subtitle,
                textAlign: TextAlign.center,
                style: AppTheme.hint,
              ),
            ),
            const SizedBox(height: 26),
            if (setup && !_confirming) ...<Widget>[
              _NameChips(
                names: _names,
                selected: _name,
                onSelected: (name) => setState(() => _name = name),
              ),
              const SizedBox(height: 20),
            ],
            PinDots(length: _pin.length, error: _error),
            const SizedBox(height: 14),
            SizedBox(
              height: 20,
              child: _message == null
                  ? null
                  : Text(
                      _message!,
                      style: const TextStyle(
                        color: AppColors.danger,
                        fontSize: 13,
                      ),
                    ),
            ),
            const SizedBox(height: 18),
            Expanded(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 20),
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 6),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
                  boxShadow: AppTheme.softShadow,
                ),
                child: Column(
                  children: <Widget>[
                    NumericKeypad(
                      onDigit: _onDigit,
                      onBackspace: _onBackspace,
                      enabled: !_submitting,
                    ),
                    const Spacer(),
                    if (!setup)
                      TextButton(
                        onPressed: _showForgot,
                        child: const Text(
                          '忘记密码？',
                          style: TextStyle(
                            color: AppColors.inkSoft,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    if (widget.controller.isDemo && !setup)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          '演示模式密码：1234',
                          style: AppTheme.hint.copyWith(
                            fontSize: 12,
                            color: AppColors.orange,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NameChips extends StatelessWidget {
  const _NameChips({
    required this.names,
    required this.selected,
    required this.onSelected,
  });

  final List<String> names;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Text('你是宝宝的', style: AppTheme.hint.copyWith(fontSize: 12)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          children: names.map((name) {
            final active = name == selected;
            return GestureDetector(
              onTap: () => onSelected(name),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                decoration: BoxDecoration(
                  color: active ? AppColors.orange : Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: active ? AppColors.orange : AppColors.divider,
                  ),
                ),
                child: Text(
                  name,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: active ? Colors.white : AppColors.inkSoft,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}
