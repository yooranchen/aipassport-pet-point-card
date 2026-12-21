import 'package:flutter/material.dart';

import '../../core/app_contact.dart';
import '../../theme/app_theme.dart';
import '../pages/privacy_policy_page.dart';
import 'app_contact_block.dart';

/// 关于弹窗：展示版本、个人开发者、公开邮箱、蒲公英下载和 GitHub。
Future<void> showAppAboutDialog(
  BuildContext context, {
  ExternalUriLauncher? launcher,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        backgroundColor: AppColors.card,
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Row(
          children: <Widget>[
            Container(
              width: 36,
              height: 36,
              decoration: const BoxDecoration(
                color: AppColors.orangeSoft,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.auto_awesome,
                size: 19,
                color: AppColors.orangeDark,
              ),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text('关于 AI积分卡', style: AppTheme.headline),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              AppContact.versionLabel,
              style: AppTheme.hint.copyWith(fontSize: 12),
            ),
            const SizedBox(height: 12),
            Text(
              '一款面向家长的儿童积分卡配套工具。本应用由个人独立开发，不是 FoloToy 官方应用。',
              style: AppTheme.body.copyWith(height: 1.5),
            ),
            const SizedBox(height: 12),
            Text(
              AppContact.developerLabel,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 12),
            AppContactBlock(launcher: launcher, showPgyerDownload: true),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).push(
                MaterialPageRoute<void>(
                  builder: (_) => const PrivacyPolicyPage(),
                ),
              );
            },
            child: const Text('隐私政策'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}
