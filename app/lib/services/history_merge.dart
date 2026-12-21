import '../models/tx_record.dart';

/// 合并两批流水：按签名去重（同一笔记录可能因重连被重复推送），保留较大 index，
/// 结果按时间倒序（最新在前）。
List<TxRecord> mergeHistories(
  List<TxRecord> existing,
  List<TxRecord> incoming,
) {
  final byKey = <String, TxRecord>{};
  for (final record in <TxRecord>[...existing, ...incoming]) {
    final current = byKey[record.signature];
    if (current == null || record.index > current.index) {
      byKey[record.signature] = record;
    }
  }
  final merged = byKey.values.toList()
    ..sort((a, b) {
      final byTime = b.timestamp.compareTo(a.timestamp);
      return byTime != 0 ? byTime : b.index.compareTo(a.index);
    });
  return merged;
}

/// 单个家长槽位的统计。
class ParentStat {
  const ParentStat({
    required this.slot,
    required this.name,
    required this.added,
    required this.spent,
    required this.count,
  });

  final int slot;
  final String name;
  final int added;
  final int spent;
  final int count;

  int get net => added - spent;

  @override
  String toString() => 'ParentStat(#$slot $name +$added/-$spent ×$count)';
}

/// 按家长槽位汇总（多家长共用一张卡片时，用于「谁加的分」）。
///
/// 卡片喂养记录（meta 高 4 位 = 15）不计入任何家长。
Map<int, ParentStat> aggregateByParent(
  List<TxRecord> records, {
  Map<int, String> names = const <int, String>{},
}) {
  final added = <int, int>{};
  final spent = <int, int>{};
  final count = <int, int>{};

  for (final record in records) {
    if (record.isFeed) continue;
    final slot = record.parentSlot;
    count[slot] = (count[slot] ?? 0) + 1;
    if (record.delta >= 0) {
      added[slot] = (added[slot] ?? 0) + record.delta;
    } else {
      spent[slot] = (spent[slot] ?? 0) + -record.delta;
    }
  }

  final slots = <int>{...added.keys, ...spent.keys}.toList()..sort();
  return <int, ParentStat>{
    for (final slot in slots)
      slot: ParentStat(
        slot: slot,
        name: names[slot] ?? '家长$slot',
        added: added[slot] ?? 0,
        spent: spent[slot] ?? 0,
        count: count[slot] ?? 0,
      ),
  };
}
