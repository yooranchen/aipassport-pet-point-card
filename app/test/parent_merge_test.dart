import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/history_merge.dart';

TxRecord tx({
  required int index,
  required int ts,
  required int delta,
  int reason = Reason.sleep,
  int slot = 1,
  bool estimated = false,
}) =>
    TxRecord(
      index: index,
      timestamp: ts,
      delta: delta,
      reasonId: reason,
      meta: ((slot & 0x0F) << 4) | (estimated ? 0x01 : 0x00),
    );

void main() {
  group('mergeHistories', () {
    test('合并后按时间倒序，且同一签名只保留一条', () {
      final existing = <TxRecord>[
        tx(index: 1, ts: 100, delta: 2),
        tx(index: 2, ts: 200, delta: 3),
      ];
      // 卡片重连后重复推送了 index 2，并新增了 index 3
      final incoming = <TxRecord>[
        tx(index: 2, ts: 200, delta: 3),
        tx(index: 3, ts: 300, delta: 1),
      ];

      final merged = mergeHistories(existing, incoming);
      expect(merged.length, 3);
      expect(merged.map((r) => r.index).toList(), <int>[3, 2, 1]);
    });

    test('同一笔记录重复推送时保留较大的 index', () {
      final existing = <TxRecord>[tx(index: 4, ts: 500, delta: 2)];
      final incoming = <TxRecord>[tx(index: 9, ts: 500, delta: 2)];

      final merged = mergeHistories(existing, incoming);
      expect(merged.length, 1);
      expect(merged.single.index, 9);
    });

    test('时间相同时按 index 倒序', () {
      final merged = mergeHistories(
        <TxRecord>[
          tx(index: 1, ts: 700, delta: 1),
          tx(index: 2, ts: 700, delta: 2, reason: Reason.tidy),
        ],
        const <TxRecord>[],
      );
      expect(merged.map((r) => r.index).toList(), <int>[2, 1]);
    });

    test('空集合合并安全', () {
      expect(mergeHistories(const <TxRecord>[], const <TxRecord>[]), isEmpty);
      final only = mergeHistories(<TxRecord>[tx(index: 1, ts: 1, delta: 1)], const <TxRecord>[]);
      expect(only.length, 1);
    });
  });

  group('aggregateByParent', () {
    test('多家长各自汇总加分/扣分/次数', () {
      final records = <TxRecord>[
        tx(index: 1, ts: 100, delta: 2, slot: 1),
        tx(index: 2, ts: 200, delta: 3, slot: 1, reason: Reason.homework),
        tx(index: 3, ts: 300, delta: -10, slot: 1, reason: Reason.reward),
        tx(index: 4, ts: 400, delta: 1, slot: 2, reason: Reason.tidy),
        tx(index: 5, ts: 500, delta: -2, slot: kFeedMetaSlot, reason: Reason.feed), // 卡片喂养
      ];

      final stats = aggregateByParent(
        records,
        names: <int, String>{1: '妈妈', 2: '爸爸'},
      );

      expect(stats.keys.toList(), <int>[1, 2]);
      final mom = stats[1]!;
      expect(mom.name, '妈妈');
      expect(mom.added, 5);
      expect(mom.spent, 10);
      expect(mom.count, 3);
      expect(mom.net, -5);

      final dad = stats[2]!;
      expect(dad.name, '爸爸');
      expect(dad.added, 1);
      expect(dad.spent, 0);
      expect(dad.count, 1);
    });

    test('喂养记录不计入任何家长', () {
      final stats = aggregateByParent(<TxRecord>[
        tx(index: 1, ts: 100, delta: -2, slot: kFeedMetaSlot, reason: Reason.feed),
      ]);
      expect(stats, isEmpty);
    });

    test('未提供名字时回退为「家长N」', () {
      final stats = aggregateByParent(<TxRecord>[
        tx(index: 1, ts: 100, delta: 2, slot: 3),
      ]);
      expect(stats[3]!.name, '家长3');
    });
  });

  group('TxRecord 编解码', () {
    test('12 字节往返一致', () {
      final record = tx(index: 42, ts: 1735689600, delta: -3, slot: 2, reason: Reason.reward);
      final decoded = TxRecord.fromBytes(record.toBytes());
      expect(decoded.index, record.index);
      expect(decoded.timestamp, record.timestamp);
      expect(decoded.delta, record.delta);
      expect(decoded.reasonId, record.reasonId);
      expect(decoded.meta, record.meta);
      expect(decoded.toBytes().length, TxRecord.byteLength);
    });

    test('parentSlot / isFeed / isEstimated 解析正确', () {
      expect(tx(index: 1, ts: 1, delta: 1, slot: 8).parentSlot, 8);
      expect(
        tx(index: 1, ts: 1, delta: 1, slot: kFeedMetaSlot).isFeed,
        isTrue,
      );
      expect(tx(index: 1, ts: 1, delta: 1, estimated: true).isEstimated, isTrue);
    });
  });
}
