import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/protocol.dart';
import '../../models/card_state.dart';
import '../../models/tx_record.dart';
import '../reason_deltas.dart';

/// 备份格式版本。
const int kBackupFormatVersion = 1;

/// 备份数据不合法（字段缺失、版本不支持、数值越界）。
class BackupFormatException implements Exception {
  const BackupFormatException(this.message);

  final String message;

  @override
  String toString() => 'BackupFormatException: $message';
}

/// 自定义行为配置。
///
/// 目前 App 只内置契约 §5 的固定行为，这一项作为“家长自定义行为”的预留位置：
/// 导出时可以为空（JSON 里不出现），恢复时也能安全忽略。
class BackupBehavior {
  const BackupBehavior({
    required this.id,
    required this.label,
    required this.delta,
  });

  final int id;
  final String label;
  final int delta;

  factory BackupBehavior.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final label = json['label'];
    if (id is! int || label is! String) {
      throw const BackupFormatException('备份里的自定义行为格式不正确');
    }
    final delta = json['delta'];
    return BackupBehavior(
      id: id,
      label: label,
      delta: delta is int ? delta : 0,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'label': label,
        'delta': delta,
      };

  @override
  String toString() => 'BackupBehavior(#$id, $label, $delta)';
}

/// 备份里的卡片状态快照。
class BackupCardState {
  const BackupCardState({
    required this.totalPoints,
    required this.totalEarned,
    required this.writeCount,
    required this.activePetId,
    required this.petElement,
    required this.petStage,
    required this.warmth,
    required this.growthXp,
    required this.feedCount,
  });

  /// 当前余额。
  final int totalPoints;

  /// 累计获得（只增不减）。
  final int totalEarned;

  /// 写入次数，同时是流水全局索引上限。
  final int writeCount;

  final int activePetId;

  final int petElement;

  final int petStage;

  /// 孵化温暖值（0..50）。STATE 不直接上报，按喂养次数推算：
  /// 破壳前每次喂养 +5 温暖（10 次封顶 50），破壳后固定记 50（表示「已破壳」）。
  final int warmth;

  final int growthXp;

  /// 喂养次数（流水里 `reason_id=0x20` 的条数）。
  final int feedCount;

  /// 从卡片状态 + 流水推算快照。
  factory BackupCardState.fromCard(CardState state, List<TxRecord> history) {
    final feedCount =
        history.where((record) => record.reasonId == Reason.feed).length;
    return BackupCardState(
      totalPoints: state.totalPoints,
      totalEarned: state.totalEarned,
      writeCount: state.writeCount,
      activePetId: state.activePetId,
      petElement: state.petElement,
      petStage: state.petStage,
      warmth: warmthOf(stage: state.petStage, feedCount: feedCount),
      growthXp: state.growthXp,
      feedCount: feedCount,
    );
  }

  /// 温暖值推算规则，见 [warmth] 注释。
  static int warmthOf({required int stage, required int feedCount}) {
    final eggGoal = PetStage.stageGoal(PetStage.egg);
    if (stage >= PetStage.baby) return eggGoal;
    return math.min(
        eggGoal, math.max(0, feedCount) * PetStage.feedXp(PetStage.egg));
  }

  /// 还原成 [CardState]；[bindState] 由当前连接状态决定，不写进备份。
  CardState toCardState({int bindState = BindState.unauthenticated}) =>
      CardState(
        bindState: bindState,
        totalPoints: totalPoints,
        totalEarned: totalEarned,
        writeCount: writeCount,
        activePetId: activePetId,
        petElement: petElement,
        petStage: petStage,
        growthXp: growthXp,
      );

  String get stageLabel => PetStage.labelOf(petStage);

  String get elementLabel => PetElement.labelOf(petElement);

  factory BackupCardState.fromJson(Map<String, dynamic> json) {
    int intOf(String key, {int fallback = -1}) {
      final value = json[key];
      if (value is int) return value;
      if (value is num) return value.toInt();
      return fallback;
    }

    final state = BackupCardState(
      totalPoints: intOf('total_points'),
      totalEarned: intOf('total_earned'),
      writeCount: intOf('write_count'),
      activePetId: intOf('active_pet_id', fallback: 0),
      petElement: intOf('pet_element', fallback: PetElement.none),
      petStage: intOf('pet_stage', fallback: PetStage.egg),
      warmth: intOf('warmth', fallback: 0),
      growthXp: intOf('growth_xp', fallback: 0),
      feedCount: intOf('feed_count', fallback: 0),
    );
    state.validate();
    return state;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'total_points': totalPoints,
        'total_earned': totalEarned,
        'write_count': writeCount,
        'active_pet_id': activePetId,
        'pet_element': petElement,
        'pet_stage': petStage,
        'warmth': warmth,
        'growth_xp': growthXp,
        'feed_count': feedCount,
      };

  void validate() {
    if (writeCount < 0) {
      throw const BackupFormatException('备份里的写入次数不合法');
    }
    if (petStage < PetStage.egg || petStage > PetStage.advanced) {
      throw const BackupFormatException('备份里的宠物阶段不合法');
    }
    if (petElement < PetElement.none || petElement > PetElement.star) {
      throw const BackupFormatException('备份里的宠物属性不合法');
    }
    if (growthXp < 0 || growthXp > 0xFFFF) {
      throw const BackupFormatException('备份里的成长值不合法');
    }
  }

  @override
  String toString() =>
      'BackupCardState(points=$totalPoints, writes=$writeCount, stage=$petStage)';
}

/// 一张积分卡的完整加密前快照。
///
/// 明文结构（JSON）：`version` / `card_id` / `exported_at` / `state` / `history`，
/// 可选的 `behaviors`。加密容器见 `BackupCrypto`（`APBK1` 二进制格式）。
class BackupSnapshot {
  BackupSnapshot({
    this.version = kBackupFormatVersion,
    required this.cardId,
    required this.exportedAt,
    required this.state,
    required List<TxRecord> history,
    List<BackupBehavior>? behaviors,
    this.reasonDeltas,
  })  : history = List<TxRecord>.unmodifiable(history),
        behaviors = behaviors == null
            ? null
            : List<BackupBehavior>.unmodifiable(behaviors);

  final int version;

  /// `AIPASS-XXXX`（演示模式为 `AIPASS-DEMO`）。
  final String cardId;

  final DateTime exportedAt;

  final BackupCardState state;

  final List<TxRecord> history;

  /// 自定义行为配置，可空。
  final List<BackupBehavior>? behaviors;

  /// 加分项自定义分值（本机偏好），可空；旧备份里没有这个字段。
  final ReasonDeltas? reasonDeltas;

  /// 从当前卡片内存态生成快照。
  factory BackupSnapshot.fromCard({
    required String cardId,
    required CardState state,
    required List<TxRecord> history,
    List<BackupBehavior>? behaviors,
    ReasonDeltas? reasonDeltas,
    DateTime? exportedAt,
  }) {
    final sorted = List<TxRecord>.from(history)
      ..sort((a, b) => a.index.compareTo(b.index));
    return BackupSnapshot(
      cardId: cardId,
      exportedAt: exportedAt ?? DateTime.now(),
      state: BackupCardState.fromCard(state, sorted),
      history: sorted,
      behaviors: behaviors,
      reasonDeltas: reasonDeltas,
    );
  }

  int get recordCount => history.length;

  bool get isEmptyHistory => history.isEmpty;

  /// `2026年12月19日 21:50`
  String get exportedAtLabel {
    final t = exportedAt.toLocal();
    return '${t.year}年${t.month}月${t.day}日 '
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  /// `20261219-215000`，用于文件名 / 对象键。
  String get stamp {
    String two(int v) => v.toString().padLeft(2, '0');
    final t = exportedAt.toLocal();
    return '${t.year}${two(t.month)}${two(t.day)}-'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{
      'version': version,
      'card_id': cardId,
      'exported_at': exportedAt.toUtc().toIso8601String(),
      'state': state.toJson(),
      'history': history
          .map((record) => <String, dynamic>{
                'index': record.index,
                'timestamp': record.timestamp,
                'delta': record.delta,
                'reason': record.reasonId,
                'meta': record.meta,
              })
          .toList(growable: false),
    };
    final custom = behaviors;
    if (custom != null && custom.isNotEmpty) {
      json['behaviors'] =
          custom.map((behavior) => behavior.toJson()).toList(growable: false);
    }
    final deltas = reasonDeltas;
    // 只要快照带着配置就写进去（哪怕是默认值）：恢复时才能把本机分值还原
    // 成快照那一刻的状态；没有这个字段的旧备份仍保持「不覆盖本机配置」。
    if (deltas != null) {
      json['reason_deltas'] = deltas.toJson();
    }
    return json;
  }

  String toJsonString() => jsonEncode(toJson());

  Uint8List toBytes() => Uint8List.fromList(utf8.encode(toJsonString()));

  factory BackupSnapshot.fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    if (version is! int) {
      throw const BackupFormatException('备份缺少版本号');
    }
    if (version < 1 || version > kBackupFormatVersion) {
      throw BackupFormatException(
          '不支持的备份版本：$version（本机最高支持 v$kBackupFormatVersion）');
    }

    final cardId = json['card_id'];
    if (cardId is! String || cardId.isEmpty) {
      throw const BackupFormatException('备份缺少卡片编号');
    }

    final exportedRaw = json['exported_at'];
    if (exportedRaw is! String) {
      throw const BackupFormatException('备份缺少导出时间');
    }
    final exportedAt = DateTime.tryParse(exportedRaw);
    if (exportedAt == null) {
      throw const BackupFormatException('备份的导出时间格式不正确');
    }

    final stateJson = json['state'];
    if (stateJson is! Map) {
      throw const BackupFormatException('备份缺少卡片状态');
    }
    final state = BackupCardState.fromJson(
      stateJson.map((key, value) => MapEntry(key.toString(), value)),
    );

    final historyRaw = json['history'];
    if (historyRaw is! List) {
      throw const BackupFormatException('备份缺少积分明细');
    }
    if (historyRaw.length > kHistoryCapacity) {
      throw const BackupFormatException('备份里的积分明细超出卡片容量');
    }
    final history = <TxRecord>[];
    for (var i = 0; i < historyRaw.length; i++) {
      final item = historyRaw[i];
      if (item is! Map) {
        throw BackupFormatException('第 ${i + 1} 条明细格式不正确');
      }
      int? intOf(String key) {
        final value = item[key];
        if (value is int) return value;
        if (value is num) return value.toInt();
        return null;
      }

      final timestamp = intOf('timestamp');
      final delta = intOf('delta');
      final reason = intOf('reason');
      final meta = intOf('meta');
      if (timestamp == null ||
          delta == null ||
          reason == null ||
          meta == null) {
        throw BackupFormatException('第 ${i + 1} 条明细字段缺失');
      }
      if (delta < -32768 || delta > 32767) {
        throw BackupFormatException('第 ${i + 1} 条明细分值越界');
      }
      history.add(TxRecord(
        index: intOf('index') ?? i,
        timestamp: timestamp,
        delta: delta,
        reasonId: reason & 0xFF,
        meta: meta & 0xFF,
      ));
    }

    List<BackupBehavior>? behaviors;
    final behaviorsRaw = json['behaviors'];
    if (behaviorsRaw is List && behaviorsRaw.isNotEmpty) {
      behaviors = behaviorsRaw
          .whereType<Map>()
          .map((item) => BackupBehavior.fromJson(
                item.map((key, value) => MapEntry(key.toString(), value)),
              ))
          .toList(growable: false);
    }

    // 加分项分值是可选的扩展字段：缺失或类型不对时按 null 处理（旧备份不覆盖
    // 本机配置）；字段存在时即使清洗成默认值也保留，保证快照还原语义一致。
    ReasonDeltas? reasonDeltas;
    final deltasRaw = json['reason_deltas'];
    if (deltasRaw is Map) {
      try {
        reasonDeltas = ReasonDeltas.fromJson(
          deltasRaw.map((key, value) => MapEntry(key.toString(), value)),
        );
      } on Object {
        reasonDeltas = null;
      }
    }

    return BackupSnapshot(
      version: version,
      cardId: cardId,
      exportedAt: exportedAt,
      state: state,
      history: history,
      behaviors: behaviors,
      reasonDeltas: reasonDeltas,
    );
  }

  factory BackupSnapshot.fromJsonString(String source) {
    Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException catch (error) {
      throw BackupFormatException('备份内容不是合法的 JSON：${error.message}');
    }
    if (decoded is! Map) {
      throw const BackupFormatException('备份内容格式不正确');
    }
    return BackupSnapshot.fromJson(
      decoded.map((key, value) => MapEntry(key.toString(), value)),
    );
  }

  factory BackupSnapshot.fromBytes(List<int> bytes) =>
      BackupSnapshot.fromJsonString(utf8.decode(bytes, allowMalformed: true));

  @override
  String toString() =>
      'BackupSnapshot($cardId, $exportedAtLabel, ${state.totalPoints}分, '
      '${history.length}条)';
}
