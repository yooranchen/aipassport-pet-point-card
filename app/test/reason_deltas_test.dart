import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/services/backup/backup_service.dart';
import 'package:points_pet_card/services/backup/backup_snapshot.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/services/reason_deltas.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('默认值', () {
    test('默认配置沿用 Reason 的默认分值，自定义为 +1', () {
      final deltas = ReasonDeltas.defaults();
      expect(deltas.isDefault, isTrue);
      expect(deltas.presets, isEmpty);
      expect(deltas.customPos, 1);
      expect(deltas.customNeg, -1);
      expect(deltas.customLast, 1);
      for (final reason in Reason.quickGrid) {
        expect(deltas.deltaFor(reason.id), reason.delta);
        expect(deltas.isOverridden(reason.id), isFalse);
      }
      expect(deltas.deltaFor(Reason.reward), -10);
      expect(deltas.deltaFor(Reason.custom), 0);
      expect(deltas.deltaFor(0x7F), 0);
      expect(const ReasonDeltas.empty(), ReasonDeltas.defaults());
    });
  });

  group('预设项覆盖', () {
    test('withPreset 只记录与默认值不同的项', () {
      final deltas = ReasonDeltas.defaults()
          .withPreset(Reason.sleep, 5)
          .withPreset(Reason.reward, -15);
      expect(deltas.deltaFor(Reason.sleep), 5);
      expect(deltas.isOverridden(Reason.sleep), isTrue);
      expect(deltas.deltaFor(Reason.reward), -15);
      expect(deltas.isOverridden(Reason.reward), isTrue);
      expect(deltas.deltaFor(Reason.tidy), 1);
      expect(deltas.presets, <int, int>{Reason.sleep: 5, Reason.reward: -15});

      // 改回默认值时移除覆盖项
      final back =
          deltas.withPreset(Reason.sleep, 2).withPreset(Reason.reward, -10);
      expect(back.isOverridden(Reason.sleep), isFalse);
      expect(back.isOverridden(Reason.reward), isFalse);
      expect(back.isDefault, isTrue);
    });

    test('非法写入被丢弃，超 99 截断到 ±99', () {
      var deltas = ReasonDeltas.defaults();
      // 正向行为不允许 0 或负数
      deltas = deltas.withPreset(Reason.sleep, 0);
      deltas = deltas.withPreset(Reason.sleep, -3);
      expect(deltas.isOverridden(Reason.sleep), isFalse);
      // 兑换奖励不允许 0 或正数
      deltas = deltas.withPreset(Reason.reward, 0);
      deltas = deltas.withPreset(Reason.reward, 5);
      expect(deltas.isOverridden(Reason.reward), isFalse);
      // 未知 / 不可自定义的 id 丢弃
      deltas = deltas
          .withPreset(Reason.custom, 5)
          .withPreset(Reason.progress, 5)
          .withPreset(Reason.deduct, -3)
          .withPreset(0x7F, 5);
      expect(deltas.presets, isEmpty);
      // 超界截断
      deltas =
          deltas.withPreset(Reason.sleep, 150).withPreset(Reason.reward, -150);
      expect(deltas.deltaFor(Reason.sleep), 99);
      expect(deltas.deltaFor(Reason.reward), -99);
    });

    test('resetPreset 只恢复指定项，resetAll 全部恢复默认', () {
      final deltas = ReasonDeltas.defaults()
          .withPreset(Reason.sleep, 5)
          .withPreset(Reason.reward, -20)
          .withCustom(pos: 6, neg: -4, last: -4);
      final one = deltas.resetPreset(Reason.sleep);
      expect(one.isOverridden(Reason.sleep), isFalse);
      expect(one.deltaFor(Reason.sleep), 2);
      expect(one.isOverridden(Reason.reward), isTrue);
      expect(one.customPos, 6);

      final all = deltas.resetAll();
      expect(all, ReasonDeltas.defaults());
      expect(all.isDefault, isTrue);
      expect(all.customLast, 1);
    });
  });

  group('自定义分值记忆', () {
    test('更新正负方向时保留另一个方向，最后取值随确认更新', () {
      final pos = ReasonDeltas.defaults().withCustom(pos: 5, last: 5);
      expect(pos.customPos, 5);
      expect(pos.customNeg, -1);
      expect(pos.customLast, 5);

      final neg = pos.withCustom(neg: -3, last: -3);
      expect(neg.customPos, 5);
      expect(neg.customNeg, -3);
      expect(neg.customLast, -3);

      final switched = neg.withCustom(pos: 8, last: 8);
      expect(switched.customPos, 8);
      expect(switched.customNeg, -3);
      expect(switched.customLast, 8);
    });

    test('未显式传 last 时，只同步当前方向的值', () {
      final pos = ReasonDeltas.defaults().withCustom(pos: 6);
      expect(pos.customPos, 6);
      expect(pos.customNeg, -1);
      expect(pos.customLast, 6);

      // last 还是正向，改负向不影响它。
      final neg = pos.withCustom(neg: -4);
      expect(neg.customNeg, -4);
      expect(neg.customLast, 6);

      final negDefault = ReasonDeltas.defaults().withCustom(neg: -4);
      expect(negDefault.customLast, 1);

      final negUsed = negDefault.withCustom(neg: -5, last: -5);
      final posAfterNeg = negUsed.withCustom(pos: 7);
      expect(posAfterNeg.customPos, 7);
      expect(posAfterNeg.customLast, -5);
    });

    test('非法自定义值回退默认', () {
      final deltas =
          ReasonDeltas.defaults().withCustom(pos: 0, neg: 0, last: 0);
      expect(deltas.customPos, 1);
      expect(deltas.customNeg, -1);
      expect(deltas.customLast, 1);

      final clamped =
          ReasonDeltas.defaults().withCustom(pos: 150, neg: -150, last: -150);
      expect(clamped.customPos, 99);
      expect(clamped.customNeg, -99);
      expect(clamped.customLast, -99);
    });
  });

  group('JSON 序列化与脏数据清洗', () {
    test('toJson / fromJson 往返一致，presets 只包含覆盖项', () {
      final deltas = ReasonDeltas.defaults()
          .withPreset(Reason.sleep, 6)
          .withPreset(Reason.reward, -20)
          .withCustom(pos: 7, neg: -4, last: -4);
      final json = deltas.toJson();
      expect((json['presets'] as Map).length, 2);
      expect(json['presets'], <String, dynamic>{'1': 6, '16': -20});

      final decoded = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
      final restored = ReasonDeltas.fromJson(decoded);
      expect(restored, deltas);
      expect(restored.deltaFor(Reason.sleep), 6);
      expect(restored.deltaFor(Reason.reward), -20);
      expect(restored.customPos, 7);
      expect(restored.customNeg, -4);
      expect(restored.customLast, -4);
    });

    test('fromJson 宽容处理 null、错误类型和脏数据', () {
      expect(ReasonDeltas.fromJson(null), ReasonDeltas.defaults());
      expect(
        ReasonDeltas.fromJson(<String, dynamic>{
          'presets': 'not-a-map',
          'custom': 123,
        }),
        ReasonDeltas.defaults(),
      );
      expect(
        ReasonDeltas.fromJson(<String, dynamic>{
          'presets': <String, dynamic>{
            '1': 5, // 按时睡觉：有效
            '2': 0, // 0 丢弃
            '3': -4, // 正向行为负数丢弃
            '4': 120, // 超界截断为 99
            '16': -15, // 兑换奖励：有效
            '17': 3, // 兑换奖励正数丢弃
            '7': 5, // 未知 reasonId 丢弃
            '0': 5, // 自定义不是预设项，丢弃
            '6': '8', // 宽容接受数字字符串
            '8': 'abc', // 非数字丢弃
          },
          'custom': <String, dynamic>{
            'pos': -5, // 非法回退 1
            'neg': 5, // 非法回退 -1
            'last': 0, // 0 非法回退 1
          },
        }),
        ReasonDeltas.defaults()
            .withPreset(Reason.sleep, 5)
            .withPreset(Reason.reading, 99)
            .withPreset(Reason.outdoor, 8)
            .withPreset(Reason.reward, -15),
      );
    });

    test('fromJson 清洗自定义分值的符号与超界', () {
      final dirty = ReasonDeltas.fromJson(<String, dynamic>{
        'custom': <String, dynamic>{'pos': 150, 'neg': -150, 'last': 150},
      });
      expect(dirty.customPos, 99);
      expect(dirty.customNeg, -99);
      expect(dirty.customLast, 99);

      final negativeLast = ReasonDeltas.fromJson(<String, dynamic>{
        'custom': <String, dynamic>{'pos': 5, 'neg': -3, 'last': -3},
      });
      expect(negativeLast.customPos, 5);
      expect(negativeLast.customNeg, -3);
      expect(negativeLast.customLast, -3);
    });
  });

  group('本地偏好按卡片隔离', () {
    test('保存、读取、清除互不影响', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await AppPrefs.load();
      final deltas = ReasonDeltas.defaults()
          .withPreset(Reason.sleep, 5)
          .withCustom(pos: 4, neg: -2, last: -2);
      await prefs.saveReasonDeltas('AIPASS-AAAA', deltas);

      expect(prefs.loadReasonDeltas('AIPASS-AAAA'), deltas);
      expect(prefs.loadReasonDeltas('AIPASS-BBBB'), ReasonDeltas.defaults());

      await prefs.clearReasonDeltas('AIPASS-AAAA');
      expect(prefs.loadReasonDeltas('AIPASS-AAAA'), ReasonDeltas.defaults());
    });

    test('内容损坏时返回默认配置，不抛异常', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'reason_deltas_AIPASS-BAD': '{broken',
        'reason_deltas_AIPASS-LIST': '[]',
        'reason_deltas_AIPASS-NUM': 12345,
      });
      final prefs = await AppPrefs.load();
      expect(prefs.loadReasonDeltas('AIPASS-BAD'), ReasonDeltas.defaults());
      expect(prefs.loadReasonDeltas('AIPASS-LIST'), ReasonDeltas.defaults());
      expect(prefs.loadReasonDeltas('AIPASS-NUM'), ReasonDeltas.defaults());
    });
  });

  group('备份联动', () {
    test('captureSnapshot 带上当前配置，applySnapshot 恢复写回', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await AppPrefs.load();
      final controller = CardController(prefs: prefs);
      await controller.enterDemoMode();
      await controller.authenticate('1234', name: '妈妈');
      await controller.refresh();

      final deltas = ReasonDeltas.defaults()
          .withPreset(Reason.sleep, 5)
          .withCustom(pos: 4, neg: -2, last: -2);
      await prefs.saveReasonDeltas(controller.cardId, deltas);

      final service = BackupService(prefs: prefs, controller: controller);
      final snapshot = service.captureSnapshot();
      expect(snapshot.reasonDeltas, deltas);

      await prefs.clearReasonDeltas(controller.cardId);
      await service.applySnapshot(snapshot);
      final restored = prefs.loadReasonDeltas(controller.cardId);
      expect(restored.deltaFor(Reason.sleep), 5);
      expect(restored.customPos, 4);
      expect(restored.customNeg, -2);

      // 旧备份没有该字段时，不覆盖当前记住的配置。
      final legacy = BackupSnapshot.fromCard(
        cardId: controller.cardId,
        state: snapshot.state.toCardState(),
        history: snapshot.history,
      );
      expect(legacy.reasonDeltas, isNull);
      await service.applySnapshot(legacy);
      expect(
          prefs.loadReasonDeltas(controller.cardId).deltaFor(Reason.sleep), 5);
      controller.dispose();
    });
  });
}
