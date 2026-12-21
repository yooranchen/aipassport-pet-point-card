import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 行为图标（Material Icons，避免额外图标资源）。
IconData reasonIcon(String key) {
  switch (key) {
    case 'moon':
      return Icons.nightlight_round;
    case 'teddy':
      return Icons.toys_outlined;
    case 'book':
      return Icons.menu_book_outlined;
    case 'pencil':
      return Icons.edit_note;
    case 'broom':
      return Icons.cleaning_services_outlined;
    case 'run':
      return Icons.directions_run;
    case 'gift':
      return Icons.redeem_outlined;
    case 'star':
      return Icons.star_outline;
    case 'heart':
      return Icons.favorite_border;
    case 'pet':
      return Icons.pets_outlined;
    case 'minus':
      return Icons.remove_circle_outline;
    default:
      return Icons.auto_awesome_outlined;
  }
}

Color reasonIconColor(String key) {
  switch (key) {
    case 'moon':
      return const Color(0xFFEFA92F);
    case 'teddy':
      return const Color(0xFFB07A50);
    case 'book':
      return const Color(0xFF3C8FD1);
    case 'pencil':
      return const Color(0xFFE0674F);
    case 'broom':
      return const Color(0xFF8C6BC8);
    case 'run':
      return const Color(0xFFE58545);
    case 'gift':
      return AppColors.danger;
    case 'heart':
      return AppColors.mint;
    default:
      return AppColors.orangeDark;
  }
}
