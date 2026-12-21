import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 统一的轻提示。
void showToast(BuildContext context, String message, {bool success = false}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: success ? AppColors.mint : AppColors.ink,
        margin: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        duration: const Duration(seconds: 2),
        content: Text(
          message,
          style: const TextStyle(fontSize: 14, color: Colors.white),
        ),
      ),
    );
}
