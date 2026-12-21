import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_contact.dart';
import '../../services/preferences.dart';
import '../../theme/app_theme.dart';
import '../widgets/primary_button.dart';
import '../widgets/soft_card.dart';
import '../widgets/toast.dart';

/// 拼装意见反馈的 mailto 链接。
///
/// 单独抽出来便于测试：主题带版本号，正文留好填写位置。
Uri buildFeedbackMailUri({String email = AppContact.feedbackEmail}) {
  const subject = 'AI积分卡 意见反馈';
  const body = '请描述你遇到的问题或建议：\n\n\n\n'
      '——\n'
      'App 版本：${AppContact.versionLabel}';
  return Uri(
    scheme: 'mailto',
    path: email,
    query: 'subject=${Uri.encodeComponent(subject)}'
        '&body=${Uri.encodeComponent(body)}',
  );
}

/// 调起系统邮件 App 的默认实现；页面允许注入替身，便于测试真实异常路径。
typedef FeedbackMailLauncher = Future<bool> Function(Uri uri);

Future<bool> launchFeedbackMail(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

/// 意见反馈页：展示反馈邮箱，可修改、复制或调起系统邮件 App。
class FeedbackPage extends StatefulWidget {
  const FeedbackPage({
    super.key,
    required this.prefs,
    this.launcher = launchFeedbackMail,
  });

  /// 本机偏好：读写用户修改过的反馈邮箱。
  final AppPrefs prefs;

  /// 打开 mailto 链接的方式，测试可替换为返回失败或抛异常的替身。
  final FeedbackMailLauncher launcher;

  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  late String _email;
  bool _savingEmail = false;

  @override
  void initState() {
    super.initState();
    _email = widget.prefs.feedbackEmail;
  }

  /// 写入剪贴板；系统剪贴板不可用时返回 false，不向上抛异常。
  Future<bool> _tryCopyEmail() async {
    try {
      await Clipboard.setData(ClipboardData(text: _email));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _copyEmail() async {
    final copied = await _tryCopyEmail();
    if (!mounted) return;
    if (copied) {
      showToast(context, '邮箱已复制', success: true);
    } else {
      showToast(context, '复制失败，请手动记录邮箱：$_email');
    }
  }

  Future<void> _editEmail() async {
    if (_savingEmail) return;
    final next = await showDialog<String>(
      context: context,
      builder: (_) => _EditEmailDialog(initial: _email),
    );
    if (next == null || !mounted) return;
    setState(() => _savingEmail = true);
    final saved = await widget.prefs.saveFeedbackEmail(next);
    if (!mounted) return;
    if (!saved) {
      setState(() => _savingEmail = false);
      showToast(context, '保存失败，请重试');
      return;
    }
    setState(() {
      _savingEmail = false;
      _email = widget.prefs.feedbackEmail;
    });
    showToast(context, '反馈邮箱已修改', success: true);
  }

  Future<void> _composeEmail() async {
    var opened = false;
    try {
      opened = await widget.launcher(buildFeedbackMailUri(email: _email));
    } catch (_) {
      // 没有安装邮件 App 时原生层会抛 PlatformException，统一走复制兜底。
      opened = false;
    }
    if (!mounted || opened) return;
    // 打不开邮件 App 时兜底：复制邮箱，用户可到微信 / 网页邮箱手动发送。
    final copied = await _tryCopyEmail();
    if (!mounted) return;
    if (copied) {
      showToast(context, '没有找到邮件 App，已复制邮箱地址');
    } else {
      showToast(context, '没有找到邮件 App，请手动记录邮箱：$_email');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            PageHeader(
              title: '意见反馈',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SoftCard(
                      child: Column(
                        children: <Widget>[
                          Container(
                            width: 64,
                            height: 64,
                            decoration: const BoxDecoration(
                              color: AppColors.orangeSoft,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.mark_email_unread_outlined,
                              color: AppColors.orangeDark,
                              size: 30,
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text('遇到问题或有建议？', style: AppTheme.headline),
                          const SizedBox(height: 6),
                          Text(
                            '欢迎写信告诉我们，使用中遇到的问题、想要的新功能都可以反馈。',
                            style: AppTheme.hint,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    SoftCard(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '反馈邮箱',
                                  style: AppTheme.hint.copyWith(fontSize: 12),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: _savingEmail ? null : _editEmail,
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                label: const Text('修改'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                            ],
                          ),
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: SelectableText(
                                  _email,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.ink,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: _savingEmail ? null : _copyEmail,
                                icon: const Icon(Icons.copy_rounded, size: 16),
                                label: const Text('复制'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    PrimaryButton(
                      label: '发邮件反馈',
                      onPressed: _composeEmail,
                      enabled: !_savingEmail,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '会打开系统邮件 App，并填好收件人和主题；如果打不开，点上面的「复制」后手动发送即可。',
                      style: AppTheme.hint,
                      textAlign: TextAlign.center,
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

/// 修改反馈邮箱的弹窗：校验格式后把新邮箱回传给页面。
class _EditEmailDialog extends StatefulWidget {
  const _EditEmailDialog({required this.initial});

  final String initial;

  @override
  State<_EditEmailDialog> createState() => _EditEmailDialogState();
}

class _EditEmailDialogState extends State<_EditEmailDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (!isValidEmailAddress(value)) {
      setState(() => _error = '请输入正确的邮箱地址');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('修改反馈邮箱', style: AppTheme.headline),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: const InputDecoration(
              hintText: 'name@example.com',
              isDense: true,
            ),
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
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消', style: TextStyle(color: AppColors.inkSoft)),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
