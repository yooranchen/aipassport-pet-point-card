import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_contact.dart';
import '../../services/preferences.dart';
import '../../theme/app_theme.dart';
import '../pages/privacy_policy_page.dart';
import 'about_app_dialog.dart';
import 'app_contact_block.dart';

/// 首次启动的隐私同意弹窗；未同意前不进入连接页，也不会启动蓝牙扫描。
Future<bool> showPrivacyConsentDialog(
  BuildContext context, {
  required AppPrefs prefs,
  ExternalUriLauncher? launcher,
  Future<void> Function()? onDecline,
}) async {
  final accepted = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: PrivacyConsentDialog(
        prefs: prefs,
        launcher: launcher,
        onDecline: onDecline,
      ),
    ),
  );
  return accepted ?? false;
}

class PrivacyConsentDialog extends StatefulWidget {
  const PrivacyConsentDialog({
    super.key,
    required this.prefs,
    this.launcher,
    this.onDecline,
  });

  final AppPrefs prefs;
  final ExternalUriLauncher? launcher;
  final Future<void> Function()? onDecline;

  @override
  State<PrivacyConsentDialog> createState() => _PrivacyConsentDialogState();
}

class _PrivacyConsentDialogState extends State<PrivacyConsentDialog> {
  bool _saving = false;
  String? _error;

  Future<void> _accept() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await widget.prefs.acceptPrivacyConsent();
    if (!mounted) return;
    if (!saved) {
      setState(() {
        _saving = false;
        _error = '保存同意状态失败，请重试';
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  Future<void> _decline() async {
    if (_saving) return;
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('暂不同意？', style: AppTheme.headline),
        content: Text(
          '本应用需要您同意隐私政策后才能使用本地卡片功能。退出后可以随时重新打开并查看。',
          style: AppTheme.body,
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('返回查看'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('退出应用'),
          ),
        ],
      ),
    );
    if (leave != true || !mounted) return;
    if (widget.onDecline != null) {
      await widget.onDecline!();
    } else {
      await SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.card,
      scrollable: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: const Text('欢迎使用 AI积分卡', style: AppTheme.headline),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '使用前请阅读并同意隐私政策。当前版本无账号、无自有服务器，通过蓝牙 / NFC 与卡片本地通信；积分、明细和宠物数据主要保存在卡片与本机。',
            style: AppTheme.body.copyWith(height: 1.5),
          ),
          const SizedBox(height: 12),
          Text(
            '开发者与联系',
            style: AppTheme.hint.copyWith(fontSize: 12),
          ),
          const SizedBox(height: 2),
          const Text(
            AppContact.developerLabel,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 6),
          AppContactBlock(launcher: widget.launcher),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PrivacyPolicyPage(),
                    ),
                  );
                },
                child: const Text('查看隐私政策'),
              ),
              TextButton(
                onPressed: () => showAppAboutDialog(
                  context,
                  launcher: widget.launcher,
                ),
                child: const Text('关于我们'),
              ),
            ],
          ),
          Text(
            '同意前不会启动蓝牙扫描，也不会连接卡片。',
            style: AppTheme.hint.copyWith(fontSize: 12),
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: const TextStyle(fontSize: 12, color: AppColors.danger),
            ),
          ],
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : _decline,
          child: const Text('暂不同意'),
        ),
        FilledButton(
          onPressed: _saving ? null : _accept,
          child: Text(_saving ? '处理中…' : '同意并继续'),
        ),
      ],
    );
  }
}
