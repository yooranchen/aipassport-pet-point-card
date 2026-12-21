import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/history_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('明细页右上角有导出入口，360 宽窄屏不溢出', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920); // 360×640
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final controller = CardController(prefs: prefs);
    await tester.runAsync(() async {
      await controller.enterDemoMode();
      await controller.authenticate('1234', name: '妈妈');
      await controller.addPoints(
        Reason.quickGrid.firstWhere((reason) => reason.id == Reason.homework),
        3,
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: HistoryPage(controller: controller)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('导出'), findsOneWidget);
    expect(find.textContaining('共 '), findsOneWidget);
    expect(find.text('完成作业'), findsWidgets);
  });
}
