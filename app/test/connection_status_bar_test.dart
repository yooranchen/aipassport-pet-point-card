import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/widgets/connection_status_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<CardController> demoController(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final controller = CardController(prefs: prefs);
    // MockCard 连接带延时，必须在 runAsync 里跑，否则假时钟不会推进。
    await tester.runAsync(() => controller.enterDemoMode());
    return controller;
  }

  testWidgets('状态条同时显示状态与设备名', (tester) async {
    final controller = await demoController(tester);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ConnectionStatusBar(
            controller: controller,
            onSettings: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    // 明细/宠物页曾经只显示「已连接」，设备名被吞掉。
    expect(find.textContaining('演示模式'), findsOneWidget);
    expect(find.textContaining('小宝的积分卡'), findsOneWidget);
  });

  testWidgets('设备名很长时设置按钮仍贴右且不溢出', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final controller = CardController(prefs: prefs);
    addTearDown(controller.dispose);
    await tester.runAsync(
      () => controller.enterDemoMode(
        name: '一个特别特别特别长的卡片名称用于测试截断行为',
      ),
    );

    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ConnectionStatusBar(
            controller: controller,
            onSettings: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    // 无溢出即通过：文本用省略号截断，按钮固定在右侧。
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
  });
}
