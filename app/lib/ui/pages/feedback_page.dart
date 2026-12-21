import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_contact.dart';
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

/// 意见反馈页：展示反馈邮箱，可一键复制或调起系统邮件 App。
class FeedbackPage extends StatelessWidget {
  const FeedbackPage({super.key, this.launcher = launchFeedbackMail});

  /// 打开 mailto 链接的方式，测试可替换为返回失败或抛异常的替身。
  final FeedbackMailLauncher launcher;

  /// 写入剪贴板；系统剪贴板不可用时返回 false，不向上抛异常。
  Future<bool> _tryCopyEmail() async {
    try {
      await Clipboard.setData(
        const ClipboardData(text: AppContact.feedbackEmail),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _copyEmail(BuildContext context) async {
    final copied = await _tryCopyEmail();
    if (!context.mounted) return;
    if (copied) {
      showToast(context, '邮箱已复制', success: true);
    } else {
      showToast(context, '复制失败，请手动记录邮箱：${AppContact.feedbackEmail}');
    }
  }

  Future<void> _composeEmail(BuildContext context) async {
    var opened = false;
    try {
      opened = await launcher(buildFeedbackMailUri());
    } catch (_) {
      // 没有安装邮件 App 时原生层会抛 PlatformException，统一走复制兜底。
      opened = false;
    }
    if (!context.mounted || opened) return;
    // 打不开邮件 App 时兜底：复制邮箱，用户可到微信 / 网页邮箱手动发送。
    final copied = await _tryCopyEmail();
    if (!context.mounted) return;
    if (copied) {
      showToast(context, '没有找到邮件 App，已复制邮箱地址');
    } else {
      showToast(context, '没有找到邮件 App，请手动记录邮箱：${AppContact.feedbackEmail}');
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
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '反馈邮箱',
                                  style: AppTheme.hint.copyWith(fontSize: 12),
                                ),
                                const SizedBox(height: 4),
                                SelectableText(
                                  AppContact.feedbackEmail,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.ink,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () => _copyEmail(context),
                            icon: const Icon(Icons.copy_rounded, size: 16),
                            label: const Text('复制'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    PrimaryButton(
                      label: '发邮件反馈',
                      onPressed: () => _composeEmail(context),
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
