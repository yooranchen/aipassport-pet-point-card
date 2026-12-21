import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/services/reason_deltas.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/reason_deltas_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<CardController> _controllerWith([
  Map<String, Object> values = const <String, Object>{},
]) async {
  SharedPreferences.setMockInitialValues(values);
  final prefs = await AppPrefs.load();
  return CardController(prefs: prefs);
}

Future<void> _pumpPage(WidgetTester tester, CardController controller) async {
  tester.view.physicalSize = const Size(1170, 2532); // 390×844
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: ReasonDeltasPage(controller: controller),
    ),
  );
  await tester.pump();
}

Finder _inRow(String rowKey, String text) => find.descendant(
      of: find.byKey(ValueKey<String>(rowKey)),
      matching: find.text(text),
    );

void main() {
  testWidgets('渲染 8 项、默认值与标题', (tester) async {
    final controller = await _controllerWith();
    addTearDown(controller.dispose);
    await _pumpPage(tester, controller);

    expect(find.text('加分项分值'), findsOneWidget);
    for (final label in <String>[
      '按时睡觉',
      '收拾玩具',
      '阅读30分',
      '完成作业',
      '帮忙家务',
      '户外运动',
      '兑换奖励',
      '自定义分值',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(_inRow('reason-row-1', '+2'), findsOneWidget);
    expect(_inRow('reason-row-16', '-10'), findsOneWidget);
    expect(find.text('+1 / -1'), findsOneWidget);
    expect(find.text('已修改'), findsNothing);
    expect(find.text('恢复全部默认'), findsOneWidget);
  });

  testWidgets('改值后即时保存并标记已修改，单项可恢复默认', (tester) async {
    final controller = await _controllerWith();
    addTearDown(controller.dispose);
    final prefs = controller.prefs;
    await _pumpPage(tester, controller);

    await tester.tap(find.byKey(const ValueKey<String>('reason-plus-1')));
    await tester.pump();
    expect(prefs.loadReasonDeltas(controller.cardId).deltaFor(Reason.sleep), 3);
    expect(prefs.loadReasonDeltas(controller.cardId).isOverridden(Reason.sleep),
        isTrue);
    expect(_inRow('reason-row-1', '+3'), findsOneWidget);
    expect(find.text('已修改'), findsOneWidget);

    // 兑换奖励：-10 加 1 变 -9；再减回 -10 属于默认，不算已修改。
    await tester.tap(find.byKey(const ValueKey<String>('reason-plus-16')));
    await tester.pump();
    expect(
        prefs.loadReasonDeltas(controller.cardId).deltaFor(Reason.reward), -9);
    expect(_inRow('reason-row-16', '-9'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('reason-minus-16')));
    await tester.pump();
    expect(
        prefs.loadReasonDeltas(controller.cardId).deltaFor(Reason.reward), -10);
    expect(_inRow('reason-row-16', '-10'), findsOneWidget);
    expect(find.text('已修改'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('reason-reset-1')));
    await tester.pump();
    final restored = prefs.loadReasonDeltas(controller.cardId);
    expect(restored.isOverridden(Reason.sleep), isFalse);
    expect(restored.deltaFor(Reason.sleep), 2);
    expect(_inRow('reason-row-1', '+2'), findsOneWidget);
    expect(find.text('已修改'), findsNothing);
  });

  testWidgets('自定义分值正负方向可分别调整并即时保存', (tester) async {
    final controller = await _controllerWith();
    addTearDown(controller.dispose);
    final prefs = controller.prefs;
    await _pumpPage(tester, controller);

    final posPlus = find.byKey(const ValueKey<String>('custom-pos-plus'));
    await tester.ensureVisible(posPlus);
    await tester.pumpAndSettle();
    await tester.tap(posPlus);
    await tester.pump();
    await tester.tap(posPlus);
    await tester.pump();
    expect(prefs.loadReasonDeltas(controller.cardId).customPos, 3);
    expect(prefs.loadReasonDeltas(controller.cardId).customLast, 3);
    expect(find.text('+3 / -1'), findsOneWidget);

    final negMinus = find.byKey(const ValueKey<String>('custom-neg-minus'));
    await tester.ensureVisible(negMinus);
    await tester.pumpAndSettle();
    await tester.tap(negMinus);
    await tester.pump();
    expect(prefs.loadReasonDeltas(controller.cardId).customNeg, -2);
    // last 仍是正向，改负向不动它。
    expect(prefs.loadReasonDeltas(controller.cardId).customLast, 3);
    expect(find.text('+3 / -2'), findsOneWidget);
    expect(find.text('已修改'), findsOneWidget);

    final customReset = find.byKey(const ValueKey<String>('custom-reset'));
    await tester.ensureVisible(customReset);
    await tester.pumpAndSettle();
    await tester.tap(customReset);
    await tester.pump();
    final restored = prefs.loadReasonDeltas(controller.cardId);
    expect(restored.customPos, 1);
    expect(restored.customNeg, -1);
    expect(restored.customLast, 1);
    expect(find.text('+1 / -1'), findsOneWidget);
    expect(find.text('已修改'), findsNothing);
  });

  testWidgets('恢复全部默认先弹确认框，取消不生效、确认后全部恢复', (tester) async {
    final controller = await _controllerWith();
    addTearDown(controller.dispose);
    final prefs = controller.prefs;
    await _pumpPage(tester, controller);

    await tester.tap(find.byKey(const ValueKey<String>('reason-plus-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('reason-minus-16')));
    await tester.pump();
    expect(find.text('已修改'), findsNWidgets(2));

    await tester.tap(find.text('恢复全部默认'));
    await tester.pumpAndSettle();
    expect(find.text('恢复全部默认？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(prefs.loadReasonDeltas(controller.cardId).isOverridden(Reason.sleep),
        isTrue);

    await tester.tap(find.text('恢复全部默认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认恢复'));
    await tester.pumpAndSettle();
    final restored = prefs.loadReasonDeltas(controller.cardId);
    expect(restored.isDefault, isTrue);
    expect(find.text('已修改'), findsNothing);
    expect(_inRow('reason-row-1', '+2'), findsOneWidget);
    expect(_inRow('reason-row-16', '-10'), findsOneWidget);
  });

  testWidgets('打开页面时读取已保存的卡片配置', (tester) async {
    final saved = ReasonDeltas.defaults()
        .withPreset(Reason.sleep, 5)
        .withCustom(pos: 4, neg: -3, last: 4);
    final controller = await _controllerWith(<String, Object>{
      'reason_deltas_AIPASS-0000': jsonEncode(saved.toJson()),
    });
    addTearDown(controller.dispose);
    await _pumpPage(tester, controller);

    expect(_inRow('reason-row-1', '+5'), findsOneWidget);
    // 按时睡觉与自定义分值都已修改
    expect(find.text('已修改'), findsNWidgets(2));
    expect(find.text('+4 / -3'), findsOneWidget);
  });

  testWidgets('只记住上次扣分方向、+1 / -1 仍为默认时不标已修改', (tester) async {
    final saved = ReasonDeltas.defaults().withCustom(neg: -1, last: -1);
    final controller = await _controllerWith(<String, Object>{
      'reason_deltas_AIPASS-0000': jsonEncode(saved.toJson()),
    });
    addTearDown(controller.dispose);
    await _pumpPage(tester, controller);

    expect(find.text('+1 / -1'), findsOneWidget);
    expect(find.text('已修改'), findsNothing);
  });
}
