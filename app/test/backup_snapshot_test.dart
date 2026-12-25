import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/card_state.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/backup/backup_snapshot.dart';
import 'package:points_pet_card/services/reason_deltas.dart';

TxRecord record({
  required int index,
  int delta = 2,
  int reason = Reason.reading,
  int slot = 1,
  int timestamp = 1767192000,
}) =>
    TxRecord(
      index: index,
      timestamp: timestamp,
      delta: delta,
      reasonId: reason,
      meta: (slot & 0x0F) << 4,
    );

CardState stateOf({
  int totalPoints = 128,
  int totalEarned = 168,
  int writeCount = 20,
  int activePetId = 101,
  int petElement = PetElement.fire,
  int petStage = PetStage.baby,
  int growthXp = 20,
}) =>
    CardState(
      bindState: BindState.authenticated,
      totalPoints: totalPoints,
      totalEarned: totalEarned,
      writeCount: writeCount,
      activePetId: activePetId,
      petElement: petElement,
      petStage: petStage,
      growthXp: growthXp,
    );

void main() {
  group('快照生成', () {
    test('字段来自卡片状态与流水，喂养次数与温暖值按契约推算', () {
      final history = <TxRecord>[
        record(index: 0),
        record(index: 1, delta: -2, reason: Reason.feed, slot: 15),
        record(index: 2, delta: -2, reason: Reason.feed, slot: 15),
        record(index: 3, delta: -2, reason: Reason.feed, slot: 15),
      ];
      final snapshot = BackupSnapshot.fromCard(
        cardId: 'AIPASS-3F2A',
        state: stateOf(petStage: PetStage.egg, writeCount: 4),
        history: history,
        exportedAt: DateTime(2026, 12, 19, 21, 50, 33),
      );

      expect(snapshot.version, 1);
      expect(snapshot.cardId, 'AIPASS-3F2A');
      expect(snapshot.state.totalPoints, 128);
      expect(snapshot.state.totalEarned, 168);
      expect(snapshot.state.writeCount, 4);
      expect(snapshot.state.activePetId, 101);
      expect(snapshot.state.petElement, PetElement.fire);
      expect(snapshot.state.petStage, PetStage.egg);
      expect(snapshot.state.feedCount, 3);
      // 蛋阶段每次喂养 +5 温暖（10 次到 50 养满）
      expect(snapshot.state.warmth, 15);
      expect(snapshot.recordCount, 4);
      expect(snapshot.stamp, '20261219-215033');
    });

    test('破壳后温暖值记满 50', () {
      final snapshot = BackupSnapshot.fromCard(
        cardId: 'AIPASS-3F2A',
        state: stateOf(petStage: PetStage.growing),
        history: <TxRecord>[record(index: 0)],
      );
      expect(snapshot.state.warmth, 50);
    });

    test('流水会按索引排序', () {
      final snapshot = BackupSnapshot.fromCard(
        cardId: 'AIPASS-3F2A',
        state: stateOf(),
        history: <TxRecord>[
          record(index: 2, timestamp: 3),
          record(index: 0, timestamp: 1),
          record(index: 1, timestamp: 2),
        ],
      );
      expect(snapshot.history.map((r) => r.index).toList(), <int>[0, 1, 2]);
    });
  });

  group('JSON 序列化', () {
    test('导出 - 解析 往返字段一致', () {
      final snapshot = BackupSnapshot.fromCard(
        cardId: 'AIPASS-3F2A',
        state: stateOf(),
        history: <TxRecord>[
          record(index: 0, delta: 2, reason: Reason.reading),
          record(index: 1, delta: -10, reason: Reason.reward),
          record(index: 2, delta: -2, reason: Reason.feed, slot: 15),
        ],
        exportedAt: DateTime.utc(2026, 12, 19, 13, 50, 33),
      );

      final json = snapshot.toJson();
      expect(json['version'], 1);
      expect(json['card_id'], 'AIPASS-3F2A');
      expect(json['exported_at'], '2026-12-19T13:50:33.000Z');
      expect((json['history'] as List<dynamic>).length, 3);
      expect(json.containsKey('behaviors'), isFalse);

      final restored = BackupSnapshot.fromJsonString(jsonEncode(json));
      expect(restored.cardId, snapshot.cardId);
      expect(restored.exportedAt, snapshot.exportedAt);
      expect(restored.state.totalPoints, snapshot.state.totalPoints);
      expect(restored.state.totalEarned, snapshot.state.totalEarned);
      expect(restored.state.writeCount, snapshot.state.writeCount);
      expect(restored.state.activePetId, snapshot.state.activePetId);
      expect(restored.state.petElement, snapshot.state.petElement);
      expect(restored.state.petStage, snapshot.state.petStage);
      expect(restored.state.warmth, snapshot.state.warmth);
      expect(restored.state.growthXp, snapshot.state.growthXp);
      expect(restored.state.feedCount, snapshot.state.feedCount);
      expect(restored.history.length, 3);
      for (var i = 0; i < 3; i++) {
        expect(restored.history[i].index, snapshot.history[i].index);
        expect(restored.history[i].timestamp, snapshot.history[i].timestamp);
        expect(restored.history[i].delta, snapshot.history[i].delta);
        expect(restored.history[i].reasonId, snapshot.history[i].reasonId);
        expect(restored.history[i].meta, snapshot.history[i].meta);
      }
    });

    test('自定义行为配置可空、可往返', () {
      final snapshot = BackupSnapshot.fromCard(
        cardId: 'AIPASS-DEMO',
        state: stateOf(),
        history: <TxRecord>[record(index: 0)],
        behaviors: const <BackupBehavior>[
          BackupBehavior(id: 0x01, label: '练琴20分', delta: 3),
        ],
      );
      final json = snapshot.toJson();
      expect((json['behaviors'] as List<dynamic>).length, 1);

      final restored = BackupSnapshot.fromJsonString(jsonEncode(json));
      expect(restored.behaviors, isNotNull);
      expect(restored.behaviors!.single.label, '练琴20分');
      expect(restored.behaviors!.single.delta, 3);
      expect(restored.behaviors!.single.id, 0x01);
    });

    test('带加分项分值的快照可往返，默认配置也写入并可还原', () {
      final deltas = ReasonDeltas.defaults()
          .withPreset(Reason.sleep, 5)
          .withPreset(Reason.reward, -20)
          .withCustom(pos: 6, neg: -4, last: -4);
      final snapshot = BackupSnapshot.fromCard(
        cardId: 'AIPASS-3F2A',
        state: stateOf(),
        history: <TxRecord>[record(index: 0)],
        reasonDeltas: deltas,
        exportedAt: DateTime.utc(2026, 12, 19, 13, 50, 33),
      );
      final json = snapshot.toJson();
      expect(json['version'], 1);
      expect(json['reason_deltas'], isA<Map>());

      final restored = BackupSnapshot.fromJsonString(jsonEncode(json));
      expect(restored.reasonDeltas, isNotNull);
      expect(restored.reasonDeltas!.deltaFor(Reason.sleep), 5);
      expect(restored.reasonDeltas!.deltaFor(Reason.reward), -20);
      expect(restored.reasonDeltas!.customPos, 6);
      expect(restored.reasonDeltas!.customNeg, -4);
      expect(restored.reasonDeltas!.customLast, -4);

      // 默认配置也写进快照：恢复时才能把本机分值还原成快照那一刻的默认值。
      final defaults = BackupSnapshot.fromCard(
        cardId: 'AIPASS-3F2A',
        state: stateOf(),
        history: <TxRecord>[record(index: 0)],
        reasonDeltas: ReasonDeltas.defaults(),
      );
      final defaultsJson = defaults.toJson();
      expect(defaultsJson['reason_deltas'], isA<Map>());
      final restoredDefaults =
          BackupSnapshot.fromJsonString(jsonEncode(defaultsJson));
      expect(restoredDefaults.reasonDeltas, isNotNull);
      expect(restoredDefaults.reasonDeltas!.isDefault, isTrue);
    });

    test('旧备份没有 reason_deltas 字段时正常解析为 null', () {
      final json = <String, dynamic>{
        'version': 1,
        'card_id': 'AIPASS-3F2A',
        'exported_at': '2026-12-19T13:50:33.000Z',
        'state': <String, dynamic>{
          'total_points': 10,
          'total_earned': 10,
          'write_count': 1,
          'pet_stage': 0,
        },
        'history': <dynamic>[
          <String, dynamic>{
            'index': 0,
            'timestamp': 1767192000,
            'delta': 2,
            'reason': 1,
            'meta': 16,
          },
        ],
      };
      final restored = BackupSnapshot.fromJson(json);
      expect(restored.reasonDeltas, isNull);
      expect(restored.state.totalPoints, 10);
      expect(restored.history.length, 1);

      // 脏数据也不应抛出 BackupFormatException。
      json['reason_deltas'] = 'garbage';
      expect(BackupSnapshot.fromJson(json).reasonDeltas, isNull);
      json['reason_deltas'] = <String, dynamic>{
        'presets': <String, dynamic>{'99': 5},
      };
      // 字段存在但内容清洗后是默认值，按「明确恢复默认」处理。
      final cleaned = BackupSnapshot.fromJson(json).reasonDeltas;
      expect(cleaned, isNotNull);
      expect(cleaned!.isDefault, isTrue);
    });

    test('bytes 往返（UTF-8）', () {
      final snapshot = BackupSnapshot.fromCard(
        cardId: 'AIPASS-3F2A',
        state: stateOf(),
        history: <TxRecord>[record(index: 0, timestamp: 1767192000)],
      );
      final restored = BackupSnapshot.fromBytes(snapshot.toBytes());
      expect(restored.history.single.timestamp, 1767192000);
      expect(restored.cardId, 'AIPASS-3F2A');
    });
  });

  group('非法备份被拒绝', () {
    test('版本号高于本机支持', () {
      final json = <String, dynamic>{
        'version': 99,
        'card_id': 'AIPASS-3F2A',
        'exported_at': '2026-12-19T13:50:33.000Z',
        'state': <String, dynamic>{
          'total_points': 1,
          'total_earned': 1,
          'write_count': 1,
          'pet_stage': 0,
        },
        'history': <dynamic>[],
      };
      expect(
        () => BackupSnapshot.fromJson(json),
        throwsA(isA<BackupFormatException>().having(
          (error) => error.message,
          'message',
          contains('不支持的备份版本'),
        )),
      );
    });

    test('缺字段 / 类型不对', () {
      expect(
        () => BackupSnapshot.fromJson(<String, dynamic>{'version': 1}),
        throwsA(isA<BackupFormatException>()),
      );
      expect(
        () => BackupSnapshot.fromJsonString('not json'),
        throwsA(isA<BackupFormatException>()),
      );
      expect(
        () => BackupSnapshot.fromJsonString('[]'),
        throwsA(isA<BackupFormatException>()),
      );
    });

    test('宠物阶段越界', () {
      expect(
        () => BackupSnapshot.fromJson(<String, dynamic>{
          'version': 1,
          'card_id': 'AIPASS-3F2A',
          'exported_at': '2026-12-19T13:50:33.000Z',
          'state': <String, dynamic>{'pet_stage': 9, 'write_count': 1},
          'history': <dynamic>[],
        }),
        throwsA(isA<BackupFormatException>()),
      );
    });

    test('流水超出卡片容量 480 条', () {
      final json = <String, dynamic>{
        'version': 1,
        'card_id': 'AIPASS-3F2A',
        'exported_at': '2026-12-19T13:50:33.000Z',
        'state': <String, dynamic>{
          'total_points': 1,
          'total_earned': 1,
          'write_count': 481,
          'pet_stage': 0,
        },
        'history': List<Map<String, dynamic>>.generate(
          kHistoryCapacity + 1,
          (i) => <String, dynamic>{
            'index': i,
            'timestamp': 1767192000,
            'delta': 1,
            'reason': 1,
            'meta': 16,
          },
        ),
      };
      expect(
        () => BackupSnapshot.fromJson(json),
        throwsA(isA<BackupFormatException>().having(
          (error) => error.message,
          'message',
          contains('超出卡片容量'),
        )),
      );
    });

    test('流水字段缺失', () {
      expect(
        () => BackupSnapshot.fromJson(<String, dynamic>{
          'version': 1,
          'card_id': 'AIPASS-3F2A',
          'exported_at': '2026-12-19T13:50:33.000Z',
          'state': <String, dynamic>{'write_count': 1, 'pet_stage': 0},
          'history': <dynamic>[
            <String, dynamic>{'index': 0, 'timestamp': 1},
          ],
        }),
        throwsA(isA<BackupFormatException>()),
      );
    });
  });

  test('exportedAtLabel 用本地时间展示', () {
    final snapshot = BackupSnapshot.fromCard(
      cardId: 'AIPASS-3F2A',
      state: stateOf(),
      history: const <TxRecord>[],
      exportedAt: DateTime(2026, 12, 19, 21, 5),
    );
    expect(snapshot.exportedAtLabel, '2026年12月19日 21:05');
    expect(snapshot.recordCount, 0);
  });
}
