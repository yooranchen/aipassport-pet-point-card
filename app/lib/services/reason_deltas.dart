import '../core/protocol.dart';

/// 加分项自定义分值（按卡片隔离保存在本机偏好里）。
///
/// 只记录与 [Reason] 默认值不同的预设项；自定义分值记住正／负两个方向
/// 和上一次确认的取值（`last`），便于下次打开加分页预填。
class ReasonDeltas {
  const ReasonDeltas._(
    this._presets,
    this._customPos,
    this._customNeg,
    this._customLast,
  );

  /// 默认配置：所有项沿用 [Reason] 默认值，自定义分值为 +1。
  const ReasonDeltas.empty()
      : _presets = const <int, int>{},
        _customPos = 1,
        _customNeg = -1,
        _customLast = 1;

  static const ReasonDeltas _defaults = ReasonDeltas.empty();

  /// 分值绝对值上限。
  static const int _maxAbs = 99;

  /// 默认配置（不可变单例）。
  static ReasonDeltas defaults() => _defaults;

  /// 与默认值不同的预设项，key 为 reasonId。
  final Map<int, int> _presets;

  final int _customPos;
  final int _customNeg;
  final int _customLast;

  /// 只包含与默认值不同的项（不可修改）。
  Map<int, int> get presets => _presets;

  int get customPos => _customPos;

  int get customNeg => _customNeg;

  int get customLast => _customLast;

  /// 是否与默认配置完全一致。
  bool get isDefault => this == _defaults;

  /// 某一项当前生效的分值：有覆盖值用覆盖值，否则回落到 [Reason] 默认值。
  int deltaFor(int reasonId) {
    final override = _presets[reasonId];
    if (override != null) return override;
    return Reason.byId(reasonId)?.delta ?? 0;
  }

  /// 该预设项是否被家长改过（与默认值不同）。
  bool isOverridden(int reasonId) => _presets.containsKey(reasonId);

  /// 修改某个预设项的分值。
  ///
  /// 非法写入（未知 id、符号不符、0）直接丢弃，返回当前对象；
  /// 绝对值超过 99 时截断到 ±99；改回默认值时移除覆盖项。
  ReasonDeltas withPreset(int reasonId, int delta) {
    final cleaned = _cleanPreset(reasonId, delta);
    if (cleaned == null) return this;
    final fallback = Reason.byId(reasonId)?.delta ?? 0;
    final next = Map<int, int>.from(_presets);
    if (cleaned == fallback) {
      next.remove(reasonId);
    } else {
      next[reasonId] = cleaned;
    }
    return ReasonDeltas._(
      Map<int, int>.unmodifiable(next),
      _customPos,
      _customNeg,
      _customLast,
    );
  }

  /// 修改自定义分值；未传入的项保持不变。
  ///
  /// 非法值回退到该项默认（pos=1、neg=-1、last=1）；
  /// `last` 的符号必须与 `pos`／`neg` 之一一致，否则回退 1。未显式传 `last`
  /// 时，如果当前 `last` 正落在被修改的方向，跟随更新，避免设置页改完分值后
  /// 加分页仍预填旧值（确认时还会把新值覆盖回去）。
  ReasonDeltas withCustom({int? pos, int? neg, int? last}) {
    final nextPos = pos == null ? _customPos : _cleanCustomPos(pos);
    final nextNeg = neg == null ? _customNeg : _cleanCustomNeg(neg);
    var nextLast = last ?? _customLast;
    if (last == null) {
      if (pos != null && _customLast > 0) nextLast = nextPos;
      if (neg != null && _customLast < 0) nextLast = nextNeg;
    }
    return ReasonDeltas._(
      _presets,
      nextPos,
      nextNeg,
      _cleanCustomLast(nextLast, pos: nextPos, neg: nextNeg),
    );
  }

  /// 把某个预设项恢复默认。
  ReasonDeltas resetPreset(int reasonId) {
    if (!_presets.containsKey(reasonId)) return this;
    final next = Map<int, int>.from(_presets)..remove(reasonId);
    return ReasonDeltas._(
      Map<int, int>.unmodifiable(next),
      _customPos,
      _customNeg,
      _customLast,
    );
  }

  /// 全部恢复默认（包括自定义分值的方向记忆）。
  ReasonDeltas resetAll() => defaults();

  Map<String, dynamic> toJson() {
    final keys = _presets.keys.toList()..sort();
    return <String, dynamic>{
      'presets': <String, dynamic>{
        for (final key in keys) '$key': _presets[key]!,
      },
      'custom': <String, dynamic>{
        'pos': _customPos,
        'neg': _customNeg,
        'last': _customLast,
      },
    };
  }

  /// 宽容解析：缺失、类型不对或非法的项一律清洗／丢弃，不抛异常。
  static ReasonDeltas fromJson(Map<String, dynamic>? json) {
    if (json == null) return defaults();

    final presets = <int, int>{};
    final rawPresets = json['presets'];
    if (rawPresets is Map) {
      rawPresets.forEach((rawKey, rawValue) {
        final reasonId = _parseInt(rawKey);
        final delta = _parseInt(rawValue);
        if (reasonId == null || delta == null) return;
        final cleaned = _cleanPreset(reasonId, delta);
        if (cleaned == null) return;
        final fallback = Reason.byId(reasonId)?.delta ?? 0;
        if (cleaned != fallback) presets[reasonId] = cleaned;
      });
    }

    var customPos = 1;
    var customNeg = -1;
    var customLast = 1;
    final rawCustom = json['custom'];
    if (rawCustom is Map) {
      final pos = _parseInt(rawCustom['pos']);
      if (pos != null) customPos = _cleanCustomPos(pos);
      final neg = _parseInt(rawCustom['neg']);
      if (neg != null) customNeg = _cleanCustomNeg(neg);
      final last = _parseInt(rawCustom['last']);
      if (last != null) {
        customLast = _cleanCustomLast(last, pos: customPos, neg: customNeg);
      }
    }

    return ReasonDeltas._(
      Map<int, int>.unmodifiable(presets),
      customPos,
      customNeg,
      customLast,
    );
  }

  /// 校验并清洗预设项；返回 null 表示丢弃该写入／脏数据。
  static int? _cleanPreset(int reasonId, int delta) {
    final clamped = _clampAbs(delta);
    if (_isPositiveReason(reasonId)) {
      // 正向行为只允许 1..99，0 或负数丢弃。
      if (clamped < 1) return null;
      return clamped;
    }
    if (reasonId == Reason.reward) {
      // 兑换奖励只允许 -1..-99，0 或正数丢弃。
      if (clamped > -1) return null;
      return clamped;
    }
    // 未知（或不可自定义）的 reasonId 直接丢弃。
    return null;
  }

  static bool _isPositiveReason(int reasonId) {
    for (final reason in Reason.quickGrid) {
      if (reason.id == reasonId) return true;
    }
    return false;
  }

  static int _cleanCustomPos(int value) {
    final clamped = _clampAbs(value);
    if (clamped < 1) return 1;
    return clamped;
  }

  static int _cleanCustomNeg(int value) {
    final clamped = _clampAbs(value);
    if (clamped > -1) return -1;
    return clamped;
  }

  static int _cleanCustomLast(
    int value, {
    required int pos,
    required int neg,
  }) {
    final clamped = _clampAbs(value);
    if (clamped == 0) return 1;
    if (clamped > 0 && pos > 0) return clamped;
    if (clamped < 0 && neg < 0) return clamped;
    return 1;
  }

  static int _clampAbs(int value) {
    if (value > _maxAbs) return _maxAbs;
    if (value < -_maxAbs) return -_maxAbs;
    return value;
  }

  static int? _parseInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ReasonDeltas) return false;
    if (other._customPos != _customPos ||
        other._customNeg != _customNeg ||
        other._customLast != _customLast ||
        other._presets.length != _presets.length) {
      return false;
    }
    for (final entry in _presets.entries) {
      if (other._presets[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        _customPos,
        _customNeg,
        _customLast,
        Object.hashAllUnordered(
          _presets.entries.map((entry) => Object.hash(entry.key, entry.value)),
        ),
      );

  @override
  String toString() =>
      'ReasonDeltas(presets=$_presets, custom=$_customPos/$_customNeg, '
      'last=$_customLast)';
}
