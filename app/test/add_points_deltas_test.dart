import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/services/reason_deltas.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/add_points_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeController extends CardController {
  _FakeController({required super.prefs, this.result = true, this.gate});

  final bool result;
  final Completer<void>? gate;
  final List<(Reason, int)> calls = <(Reason, int)>[];

  @override
  String get cardId => 'AIPASS-TEST';

  @override
  Future<bool> addPoints(Reason reason, int delta) async {
    calls.add((reason, delta));
    if (gate != null) await gate!.future;
    return result;
  }
}

Future<(_FakeController, AppPrefs)> _setup({
  ReasonDeltas? deltas,
  bool result = true,
  Completer<void>? gate,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await AppPrefs.load();
  if (deltas != null) {
    await prefs.saveReasonDeltas('AIPASS-TEST', deltas);
  }
  return (_FakeController(prefs: prefs, result: result, gate: gate), prefs);
}

Future<void> _openPage(WidgetTester tester, CardController controller) async {
  tester.view.physicalSize = const Size(1170, 2532); // 390×844
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AddPointsPage(controller: controller),
                ),
              ),
              child: const Text('打开加分页'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开加分页'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('格子、兑换与自定义行读取已保存的配置值', (tester) async {
    final (controller, _) = await _setup(
      deltas: ReasonDeltas.defaults()
          .withPreset(Reason.sleep, 5)
          .withPreset(Reason.reward, -15)
          .withCustom(pos: 4, neg: -3, last: -3),
    );
    addTearDown(controller.dispose);
    await _openPage(tester, controller);

    expect(find.text('给宝贝加分'), findsOneWidget);
    expect(find.text('+5'), findsOneWidget); // 按时睡觉格子
    expect(find.text('-15'), findsOneWidget); // 兑换奖励行
    expect(find.text('-3'), findsOneWidget); // 自定义行预填 customLast
    expect(find.text('请选择加分行为'), findsOneWidget);
    expect(find.text('恢复默认'), findsNothing);
  });

  testWidgets('选中行为后展开步进器，确认成功后写入记忆', (tester) async {
    final (controller, prefs) = await _setup();
    addTearDown(controller.dispose);
    await _openPage(tester, controller);

    await tester.tap(find.text('完成作业'));
    await tester.pump();
    expect(find.text('确认加 3 分'), findsOneWidget);
    expect(find.text('恢复默认'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    expect(find.text('确认加 4 分'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('preset-reset')));
    await tester.pump();
    expect(find.text('确认加 3 分'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    expect(find.text('确认加 5 分'), findsOneWidget);

    // 确认前不会写入记忆
    expect(prefs.loadReasonDeltas('AIPASS-TEST').isDefault, isTrue);

    await tester.tap(find.text('确认加 5 分'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(controller.calls.single.$1.id, Reason.homework);
    expect(controller.calls.single.$2, 5);
    final saved = prefs.loadReasonDeltas('AIPASS-TEST');
    expect(saved.deltaFor(Reason.homework), 5);
    expect(saved.isOverridden(Reason.homework), isTrue);
  });

  testWidgets('兑换奖励步进器为 -1..-99，确认文案用当前值', (tester) async {
    final (controller, prefs) = await _setup();
    addTearDown(controller.dispose);
    await _openPage(tester, controller);

    await tester.tap(find.text('兑换奖励'));
    await tester.pump();
    expect(find.text('确认兑换 10 分'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('preset-minus')));
    await tester.pump();
    expect(find.text('确认兑换 11 分'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    expect(find.text('确认兑换 9 分'), findsOneWidget);

    await tester.tap(find.text('确认兑换 9 分'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(controller.calls.single.$1.id, Reason.reward);
    expect(controller.calls.single.$2, -9);
    expect(prefs.loadReasonDeltas('AIPASS-TEST').deltaFor(Reason.reward), -9);
  });

  testWidgets('自定义分值跨零跳回记住的正负值，确认后保留另一方向', (tester) async {
    final (controller, prefs) = await _setup(
      deltas: ReasonDeltas.defaults().withCustom(pos: 5, neg: -3, last: 1),
    );
    addTearDown(controller.dispose);
    await _openPage(tester, controller);

    // +1 按减号直接跳到记住的 neg=-3
    await tester.tap(find.byIcon(Icons.remove));
    await tester.pump();
    expect(find.text('-3'), findsOneWidget);
    expect(find.text('确认扣 3 分'), findsOneWidget);

    // -3 → -2 → -1，再到 -1 按加号跳到记住的 pos=+5
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('-1'), findsOneWidget);
    expect(find.text('确认扣 1 分'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('+5'), findsOneWidget);
    expect(find.text('确认加 5 分'), findsOneWidget);

    await tester.tap(find.text('确认加 5 分'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.calls.single.$2, 5);
    var saved = prefs.loadReasonDeltas('AIPASS-TEST');
    expect(saved.customPos, 5);
    expect(saved.customNeg, -3);
    expect(saved.customLast, 5);

    // 等轻提示消失，避免挡住底部确认按钮
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    // 再次打开预填 last=5，连续减到 +1 后再减跳到 -3，确认后更新 neg 与 last
    await tester.tap(find.text('打开加分页'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('+5'), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      await tester.tap(find.byIcon(Icons.remove));
      await tester.pump();
    }
    expect(find.text('-3'), findsOneWidget);
    await tester.tap(find.text('确认扣 3 分'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    saved = prefs.loadReasonDeltas('AIPASS-TEST');
    expect(saved.customPos, 5);
    expect(saved.customNeg, -3);
    expect(saved.customLast, -3);
  });

  testWidgets('addPoints 失败时不写记忆', (tester) async {
    final (controller, prefs) = await _setup(result: false);
    addTearDown(controller.dispose);
    await _openPage(tester, controller);

    await tester.tap(find.text('按时睡觉'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    expect(find.text('确认加 3 分'), findsOneWidget);

    await tester.tap(find.text('确认加 3 分'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(controller.calls.length, 1);
    expect(prefs.loadReasonDeltas('AIPASS-TEST').isDefault, isTrue);
    // 失败不退出页面
    expect(find.text('给宝贝加分'), findsOneWidget);
  });

  testWidgets('等待卡片响应期间改选自定义，不会把本次分值写进自定义记忆', (tester) async {
    final gate = Completer<void>();
    final (controller, prefs) = await _setup(gate: gate);
    addTearDown(controller.dispose);
    await _openPage(tester, controller);

    await tester.tap(find.text('完成作业'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('preset-plus')));
    await tester.pump();
    expect(find.text('确认加 5 分'), findsOneWidget);

    await tester.tap(find.text('确认加 5 分'));
    await tester.pump();
    expect(controller.calls.single.$2, 5);

    // 等待期间切到自定义并点 +，确认回来时不能按当前选择态判断。
    await tester.tap(find.byKey(const ValueKey<String>('custom-plus')));
    await tester.pump();

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final saved = prefs.loadReasonDeltas('AIPASS-TEST');
    expect(saved.deltaFor(Reason.homework), 5);
    expect(saved.isOverridden(Reason.homework), isTrue);
    expect(saved.customPos, 1);
    expect(saved.customLast, 1);
  });
}
