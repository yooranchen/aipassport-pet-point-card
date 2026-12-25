import 'dart:typed_data';

import '../core/bytes.dart';
import '../core/protocol.dart';

/// PET_LIST 单条记录（24 B）：`[used(u8), total(u8), pet_id(u16), name(char[16]), crc32(u32)]`。
///
/// 设备按槽位顺序逐条推送（含空槽 used=0），最后一条 `used=0xFF` 表示结束。
class PetSlotInfo {
  const PetSlotInfo({
    required this.slot,
    required this.used,
    required this.petId,
    required this.name,
    required this.crc32,
  });

  static const int recordLength = 24;
  static const int terminator = 0xFF;

  final int slot;
  final bool used;
  final int petId;
  final String name;
  final int crc32;

  static PetSlotInfo? fromRecord(List<int> data, {required int slot}) {
    if (data.length < recordLength) return null;
    final reader = ByteReader(data);
    final used = reader.u8();
    if (used == terminator) return null;
    reader.u8(); // total=32
    final petId = reader.u16();
    final name = reader.fixedString(16);
    final crc = reader.u32();
    return PetSlotInfo(
      slot: slot,
      used: used == 1,
      petId: petId,
      name: name,
      crc32: crc,
    );
  }

  Uint8List toRecord() {
    final writer = ByteWriter()
      ..u8(used ? 1 : 0)
      ..u8(kPetSlotCount)
      ..u16(petId)
      ..fixedString(name, 16)
      ..u32(crc32);
    return writer.toBytes();
  }

  /// 宠物仓库占位（空槽）。
  static PetSlotInfo empty(int slot) =>
      PetSlotInfo(slot: slot, used: false, petId: 0, name: '', crc32: 0);

  @override
  String toString() =>
      'PetSlotInfo(#$slot, used=$used, pet=$petId, name=$name)';
}

/// PET_BEGIN + PET_COMMIT 的结果。
class PetUploadResult {
  const PetUploadResult({
    required this.petId,
    required this.slot,
    required this.bytesWritten,
  });

  final int petId;
  final int slot;
  final int bytesWritten;
}

/// PET_BOOK_GET(0x15) 返回的卡上槽位（10 B）：
/// `used(u8), active(u8), slot(u8), pet_id(u16), stage(u8),
///  warmth(u16), growth_xp(u16)`。
///
/// 卡上固定 [kCardPetSlotCount] 个槽位，各自独立成长；[active] 表示当前出战。
class PetBookSlot {
  const PetBookSlot({
    required this.slot,
    required this.used,
    required this.active,
    required this.petId,
    required this.stage,
    required this.warmth,
    required this.growthXp,
  });

  static const int responseLength = 10;

  final int slot;
  final bool used;
  final bool active;
  final int petId;
  final int stage;

  /// 蛋阶段孵化温暖值（0..50）；破壳后固定为 50。
  final int warmth;

  /// 幼体／成长体的成长值（0..100／0..150）。
  final int growthXp;

  /// 展示「阶段进度/当前阶段目标」；进阶体已满级。
  String get progressLabel {
    if (!used) return '空槽位';
    if (stage == PetStage.egg) {
      return '温暖 $warmth/${PetStage.stageGoal(PetStage.egg)}';
    }
    if (stage >= PetStage.advanced) return '已满级';
    return '成长 $growthXp/${PetStage.stageGoal(stage)}';
  }

  /// 0..1 的进度条比例。
  double get progress {
    if (!used) return 0;
    if (stage >= PetStage.advanced) return 1;
    final value = stage == PetStage.egg ? warmth : growthXp;
    final goal = PetStage.stageGoal(stage);
    return goal <= 0 ? 0 : (value / goal).clamp(0.0, 1.0);
  }

  factory PetBookSlot.fromBytes(List<int> data) {
    if (data.length < responseLength) {
      throw FormatException(
        'PET_BOOK_GET 响应长度不足: ${data.length} < $responseLength',
      );
    }
    final reader = ByteReader(data);
    final used = reader.u8();
    final active = reader.u8();
    final slot = reader.u8();
    final petId = reader.u16();
    final stage = reader.u8();
    final warmth = reader.u16();
    final growthXp = reader.u16();
    return PetBookSlot(
      slot: slot,
      used: used == 1,
      active: active == 1,
      petId: petId,
      stage: stage,
      warmth: warmth,
      growthXp: growthXp,
    );
  }

  /// 序列化为协议字节（Mock 与测试用）。
  Uint8List toBytes() => (ByteWriter()
        ..u8(used ? 1 : 0)
        ..u8(active ? 1 : 0)
        ..u8(slot)
        ..u16(petId)
        ..u8(stage)
        ..u16(warmth)
        ..u16(growthXp))
      .toBytes();

  static PetBookSlot empty(int slot) => PetBookSlot(
        slot: slot,
        used: false,
        active: false,
        petId: 0,
        stage: PetStage.egg,
        warmth: 0,
        growthXp: 0,
      );

  PetBookSlot copyWith({
    bool? used,
    bool? active,
    int? petId,
    int? stage,
    int? warmth,
    int? growthXp,
  }) {
    return PetBookSlot(
      slot: slot,
      used: used ?? this.used,
      active: active ?? this.active,
      petId: petId ?? this.petId,
      stage: stage ?? this.stage,
      warmth: warmth ?? this.warmth,
      growthXp: growthXp ?? this.growthXp,
    );
  }

  @override
  String toString() =>
      'PetBookSlot(#$slot, used=$used, active=$active, pet=$petId, '
      'stage=$stage, warmth=$warmth, xp=$growthXp)';
}

/// 覆盖卡上槽位前是否需要二次确认。
///
/// 只要槽位已有宠物就必须确认，包括 `warmth == 0`、还没喂过的蛋：
/// 固件 0x17 写入会直接重置该槽，不确认就等于静默替换。
bool shouldConfirmBookOverwrite(PetBookSlot? current, int petId) {
  return current != null && current.used && current.petId != petId;
}
