import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/backup_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<CardController> pumpBackupPage(WidgetTester tester) async {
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
      home: BackupPage(controller: controller),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return controller;
}

void main() {
  testWidgets('备份页渲染：本地备份入口、备份码与恢复安全说明', (tester) async {
    final controller = await pumpBackupPage(tester);

    expect(find.text('备份与恢复'), findsOneWidget);
    expect(find.text('家庭备份码'), findsOneWidget);
    // 备份码默认与家长密码一致
    expect(find.text('当前跟家长密码一致'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -520));
    await tester.pump();
    expect(find.text('导出本地加密备份'), findsOneWidget);
    expect(find.text('从本地备份文件恢复'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -320));
    await tester.pump();
    expect(find.text('恢复安全'), findsOneWidget);
    // 还没恢复过，没有回退按钮，只有说明
    expect(find.text('回退到恢复前的数据'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('单独设置备份码后显示「已单独设置」并可恢复默认', (tester) async {
    final controller = await pumpBackupPage(tester);

    final codeField = find.byType(TextField).first;
    await tester.enterText(codeField, 'family-2026');
    await tester.tap(find.text('保存备份码'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(controller.prefs.backupCode, 'family-2026');
    expect(find.text('已单独设置（不影响家长密码）'), findsOneWidget);
    expect(find.text('恢复默认'), findsOneWidget);

    await tester.tap(find.text('恢复默认'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.prefs.backupCode, '1234');
    expect(find.text('当前跟家长密码一致'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
