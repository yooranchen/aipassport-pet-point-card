import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_contact.dart';
import '../../theme/app_theme.dart';
import 'toast.dart';

typedef ExternalUriLauncher = Future<bool> Function(Uri uri);

Future<bool> launchExternalUri(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

/// 对外公开的联系信息块，默认展示邮箱与 GitHub，可选展示蒲公英下载入口。
class AppContactBlock extends StatelessWidget {
  const AppContactBlock({
    super.key,
    this.launcher,
    this.showPgyerDownload = false,
  });

  final ExternalUriLauncher? launcher;
  final bool showPgyerDownload;

  Future<void> _open(
    BuildContext context, {
    required Uri uri,
    required String fallback,
  }) async {
    var opened = false;
    try {
      opened = await (launcher ?? launchExternalUri)(uri);
    } catch (_) {
      opened = false;
    }
    if (!context.mounted || opened) return;
    try {
      await Clipboard.setData(ClipboardData(text: fallback));
      if (context.mounted) {
        showToast(context, '无法打开链接，已复制：$fallback', success: true);
      }
    } catch (_) {
      if (context.mounted) showToast(context, '无法打开：$fallback');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7EF),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        children: <Widget>[
          _ContactRow(
            key: const ValueKey<String>('contact-email-row'),
            icon: Icons.mail_outline_rounded,
            label: '联系邮箱',
            value: AppContact.feedbackEmail,
            onTap: () => _open(
              context,
              uri: Uri(scheme: 'mailto', path: AppContact.feedbackEmail),
              fallback: AppContact.feedbackEmail,
            ),
          ),
          if (showPgyerDownload) ...<Widget>[
            const Divider(height: 1, indent: 16, endIndent: 16),
            _ContactRow(
              key: const ValueKey<String>('contact-pgyer-row'),
              icon: Icons.download_rounded,
              label: '蒲公英下载',
              value: AppContact.pgyerLabel,
              isLink: true,
              onTap: () => _open(
                context,
                uri: Uri.parse(AppContact.pgyerUrl),
                fallback: AppContact.pgyerUrl,
              ),
            ),
          ],
          const Divider(height: 1, indent: 16, endIndent: 16),
          _ContactRow(
            key: const ValueKey<String>('contact-github-row'),
            icon: Icons.code_rounded,
            label: 'GitHub',
            value: AppContact.githubLabel,
            isLink: true,
            onTap: () => _open(
              context,
              uri: Uri.parse(AppContact.githubUrl),
              fallback: AppContact.githubUrl,
            ),
          ),
        ],
      ),
    );
  }
}

class _ContactRow extends StatelessWidget {
  const _ContactRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
    this.isLink = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback onTap;
  final bool isLink;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 20, color: AppColors.orangeDark),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    label,
                    style: AppTheme.hint.copyWith(fontSize: 11),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isLink ? AppColors.orangeDark : AppColors.ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                      decoration: isLink ? TextDecoration.underline : null,
                      decorationColor: isLink ? AppColors.orangeDark : null,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Icon(
                Icons.open_in_new_rounded,
                size: 16,
                color: isLink ? AppColors.orangeDark : AppColors.inkFaint,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
