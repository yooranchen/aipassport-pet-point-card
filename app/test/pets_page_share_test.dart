import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/pets_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('宠物页有导入/分享入口，分享面板列出 7 只内置宠物且不溢出', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532); // 390×844
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final controller = CardController(prefs: prefs);
    await tester.runAsync(() async {
      await controller.enterDemoMode();
      await controller.authenticate('1234', name: '妈妈');
      await controller.refresh();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: PetsPage(controller: controller)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('导入 .pet 文件'), findsOneWidget);
    expect(find.text('分享宠物包'), findsOneWidget);

    await tester.tap(find.text('分享宠物包'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('全部 7 只一起分享'), findsOneWidget);
    expect(find.text('火羽团雀'), findsWidgets);

    // 关掉面板，避免后续定时器影响测试收尾。
    await tester.tapAt(const Offset(200, 40));
    await tester.pump(const Duration(milliseconds: 300));
  });
}
