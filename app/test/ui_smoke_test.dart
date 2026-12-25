import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/home_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('主壳渲染、三个 Tab 与加分页都能打开（无溢出）', (tester) async {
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
        home: HomeShell(controller: controller),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('当前积分'), findsOneWidget);
    expect(find.text('128'), findsWidgets);
    expect(find.text('去加分'), findsOneWidget);
    expect(find.text('本周'), findsOneWidget);
    expect(find.text('累计'), findsOneWidget);

    // 加分页
    await tester.tap(find.text('去加分'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('给宝贝加分'), findsOneWidget);
    expect(find.text('按时睡觉'), findsOneWidget);
    expect(find.text('收拾玩具'), findsOneWidget);
    expect(find.text('阅读30分'), findsOneWidget);
    expect(find.text('完成作业'), findsOneWidget);
    expect(find.text('帮忙家务'), findsOneWidget);
    expect(find.text('户外运动'), findsOneWidget);
    expect(find.text('兑换奖励'), findsOneWidget);
    expect(find.text('请选择加分行为'), findsOneWidget);

    // 选一个行为后按钮变为确认
    await tester.tap(find.text('完成作业'));
    await tester.pump();
    expect(find.text('确认加 3 分'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 明细页
    await tester.tap(find.text('明细'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('积分明细'), findsOneWidget);
    expect(find.text('共 ${controller.history.length} 条'), findsOneWidget);

    // 宠物页
    await tester.tap(find.text('宠物'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('宠物与仓库'), findsOneWidget);
    expect(find.text('宠物仓库'), findsOneWidget);
    expect(find.text('喂养 -5分'), findsOneWidget);
    expect(find.text('20 / 100'), findsOneWidget);
    expect(find.text('成长 20/100'), findsOneWidget);
    expect(find.text('温暖 20/50'), findsOneWidget);

    // 设置面板：备份与恢复已暂停（App 不申请网络权限），入口应隐藏
    await tester.tap(find.text('首页'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('备份与恢复'), findsNothing);

    // 释放页面与定时器
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
