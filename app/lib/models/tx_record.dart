import 'dart:typed_data';

import '../core/bytes.dart';
import '../core/protocol.dart';

/// HISTORY 单条流水（12 B，契约 §3）。
class TxRecord {
  const TxRecord({
    required this.index,
    required this.timestamp,
    required this.delta,
    required this.reasonId,
    required this.meta,
  });

  static const int byteLength = 12;

  /// 全局自增序号（0 起，最大值为 writeCount - 1）。
  final int index;

  /// Unix 时间戳（秒）。
  final int timestamp;

  /// 分值变化，加分正、扣分负。
  final int delta;

  /// 行为枚举，见 [Reason]。
  final int reasonId;

  /// bit7..4 = 家长槽位 1..8，15 = 卡片喂养；bit0 = 时间估算。
  final int meta;

  factory TxRecord.fromBytes(List<int> data, {int offset = 0}) {
    if (data.length - offset < byteLength) {
      throw FormatException(
          'HISTORY 长度不足: ${data.length - offset} < $byteLength');
    }
    // 顺序：global_index(u32), unix_ts(u32), delta(i16), reason_id(u8), meta(u8)
    final r = ByteReader(data.sublist(offset, offset + byteLength));
    final index = r.u32();
    final ts = r.u32();
    final delta = r.i16();
    final reason = r.u8();
    final metaValue = r.u8();
    return TxRecord(
      index: index,
      timestamp: ts,
      delta: delta,
      reasonId: reason,
      meta: metaValue,
    );
  }

  Uint8List toBytes() {
    final writer = ByteWriter()
      ..u32(index)
      ..u32(timestamp)
      ..i16(delta)
      ..u8(reasonId)
      ..u8(meta);
    return writer.toBytes();
  }

  /// 家长槽位（1..8）；卡片喂养记录为 [kFeedMetaSlot]。
  int get parentSlot => (meta >> 4) & 0x0F;

  bool get isFeed => parentSlot == kFeedMetaSlot;

  bool get isEstimated => (meta & 0x01) != 0;

  bool get isPositive => delta >= 0;

  String get reasonLabel => Reason.labelOf(reasonId);

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(timestamp * 1000);

  /// 跨端合并用的去重签名（序号可能因同步批次不同而不同）。
  String get signature => '$timestamp|$delta|$reasonId|$meta';

  @override
  bool operator ==(Object other) =>
      other is TxRecord && other.index == index && other.signature == signature;

  @override
  int get hashCode => Object.hash(index, signature);

  @override
  String toString() =>
      'TxRecord(#$index, ts=$timestamp, delta=$delta, reason=$reasonId, meta=$meta)';
}

/// 家长槽位（AUTH/BIND 返回）。
class ParentSlot {
  const ParentSlot(
      {required this.slot, required this.role, required this.name});

  final int slot;
  final int role;
  final String name;

  bool get isAdmin => role == ParentRole.admin;

  String get displayName => name.isEmpty ? '家长$slot' : name;

  ParentSlot copyWith({int? slot, int? role, String? name}) => ParentSlot(
        slot: slot ?? this.slot,
        role: role ?? this.role,
        name: name ?? this.name,
      );

  @override
  String toString() => 'ParentSlot($slot, role=$role, name=$name)';
}
