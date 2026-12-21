import 'package:flutter/material.dart';

/// 设计稿配色：奶油白底 + 活力橙主色 + 薄荷绿状态色。
class AppColors {
  AppColors._();

  static const Color cream = Color(0xFFFFF8EE);
  static const Color creamDeep = Color(0xFFFBEBD8);
  static const Color card = Color(0xFFFFFFFF);
  static const Color ink = Color(0xFF3D1F0F);
  static const Color inkSoft = Color(0xFF9C7C67);
  static const Color inkFaint = Color(0xFFC3AE9C);
  static const Color orange = Color(0xFFFF9F43);
  static const Color orangeDark = Color(0xFFF08519);
  static const Color orangeSoft = Color(0xFFFFE9CE);
  static const Color mint = Color(0xFF27AE60);
  static const Color mintSoft = Color(0xFFE4F6EA);
  static const Color danger = Color(0xFFE14B3B);
  static const Color dangerSoft = Color(0xFFFDE7E3);
  static const Color divider = Color(0xFFF2E4D5);

  // 行为卡片柔和底色
  static const Color pastelYellow = Color(0xFFFFF6D0);
  static const Color pastelMint = Color(0xFFDFF5E3);
  static const Color pastelBlue = Color(0xFFDCEFFB);
  static const Color pastelPink = Color(0xFFFFE3DE);
  static const Color pastelPurple = Color(0xFFEDE3FB);
  static const Color pastelPeach = Color(0xFFFFE8D2);

  static const List<Color> pastel = <Color>[
    pastelYellow,
    pastelMint,
    pastelBlue,
    pastelPink,
    pastelPurple,
    pastelPeach,
  ];

  static Color tone(String key) {
    switch (key) {
      case 'yellow':
        return pastelYellow;
      case 'mint':
        return pastelMint;
      case 'blue':
        return pastelBlue;
      case 'pink':
        return pastelPink;
      case 'purple':
        return pastelPurple;
      case 'peach':
        return pastelPeach;
      default:
        return pastelYellow;
    }
  }
}

class AppTheme {
  AppTheme._();

  static ThemeData light() {
    final base = ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: AppColors.cream,
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppColors.orange,
        primary: AppColors.orange,
        secondary: AppColors.mint,
        surface: AppColors.card,
        brightness: Brightness.light,
      ),
    );
    return base.copyWith(
      textTheme: base.textTheme.apply(
        bodyColor: AppColors.ink,
        displayColor: AppColors.ink,
      ),
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      dividerColor: AppColors.divider,
    );
  }

  /// 标题字体。
  static const TextStyle title = TextStyle(
    fontSize: 22,
    fontWeight: FontWeight.w700,
    color: AppColors.ink,
    letterSpacing: 0.2,
  );

  static const TextStyle headline = TextStyle(
    fontSize: 18,
    fontWeight: FontWeight.w700,
    color: AppColors.ink,
  );

  static const TextStyle body = TextStyle(
    fontSize: 15,
    color: AppColors.ink,
    height: 1.35,
  );

  static const TextStyle hint = TextStyle(
    fontSize: 13,
    color: AppColors.inkSoft,
    height: 1.4,
  );

  static const List<BoxShadow> softShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x14000000),
      blurRadius: 18,
      offset: Offset(0, 6),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x0F6B3A14),
      blurRadius: 24,
      offset: Offset(0, 10),
    ),
  ];
}
