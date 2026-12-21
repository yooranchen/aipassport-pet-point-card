import 'dart:typed_data';

import '../core/bytes.dart';
import '../core/protocol.dart';

/// STATE 特征值（20 B）的内存表示，字段顺序严格按契约 §3。
class CardState {
  const CardState({
    this.protoVersion = 1,
    this.bindState = BindState.unbound,
    this.totalPoints = 0,
    this.totalEarned = 0,
    this.writeCount = 0,
    this.activePetId = 0,
    this.petElement = PetElement.none,
    this.petStage = PetStage.egg,
    this.growthXp = 0,
  });

  static const int byteLength = 20;

  final int protoVersion;
  final int bindState;
  final int totalPoints;
  final int totalEarned;
  final int writeCount;
  final int activePetId;
  final int petElement;
  final int petStage;
  final int growthXp;

  bool get isBound => bindState != BindState.unbound;

  bool get isAuthenticated => bindState == BindState.authenticated;

  String get elementLabel => PetElement.labelOf(petElement);

  String get stageLabel => PetStage.labelOf(petStage);

  /// 当前阶段成长进度 0..1。
  double get growthProgress {
    final goal = PetStage.stageGoal(petStage);
    if (goal <= 0) return 1;
    final value = growthXp / goal;
    return value.clamp(0.0, 1.0);
  }

  factory CardState.fromBytes(List<int> data) {
    if (data.length < byteLength) {
      throw FormatException('STATE 长度不足: ${data.length} < $byteLength');
    }
    final reader = ByteReader(data);
    return CardState(
      protoVersion: reader.u8(),
      bindState: reader.u8(),
      totalPoints: reader.i32(),
      totalEarned: reader.u32(),
      writeCount: reader.u32(),
      activePetId: reader.u16(),
      petElement: reader.u8(),
      petStage: reader.u8(),
      growthXp: reader.u16(),
    );
  }

  Uint8List toBytes() {
    final writer = ByteWriter()
      ..u8(protoVersion)
      ..u8(bindState)
      ..i32(totalPoints)
      ..u32(totalEarned)
      ..u32(writeCount)
      ..u16(activePetId)
      ..u8(petElement)
      ..u8(petStage)
      ..u16(growthXp);
    return writer.toBytes();
  }

  CardState copyWith({
    int? protoVersion,
    int? bindState,
    int? totalPoints,
    int? totalEarned,
    int? writeCount,
    int? activePetId,
    int? petElement,
    int? petStage,
    int? growthXp,
  }) {
    return CardState(
      protoVersion: protoVersion ?? this.protoVersion,
      bindState: bindState ?? this.bindState,
      totalPoints: totalPoints ?? this.totalPoints,
      totalEarned: totalEarned ?? this.totalEarned,
      writeCount: writeCount ?? this.writeCount,
      activePetId: activePetId ?? this.activePetId,
      petElement: petElement ?? this.petElement,
      petStage: petStage ?? this.petStage,
      growthXp: growthXp ?? this.growthXp,
    );
  }

  @override
  String toString() =>
      'CardState(bind=$bindState, points=$totalPoints, earned=$totalEarned, '
      'writes=$writeCount, pet=$activePetId/$petElement/$petStage/$growthXp)';
}
