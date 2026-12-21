import 'dart:typed_data';

import '../../core/protocol.dart';
import '../card_controller.dart';
import '../preferences.dart';
import 'backup_crypto.dart';
import 'backup_snapshot.dart';

/// 备份 / 恢复的流程错误，`message` 可直接展示。
class BackupServiceException implements Exception {
  const BackupServiceException(this.message);

  final String message;

  @override
  String toString() => 'BackupServiceException: $message';
}

/// 恢复前的预览信息（弹窗里逐条展示）。
class RestorePreview {
  const RestorePreview({
    required this.snapshot,
    required this.currentWriteCount,
    required this.currentPoints,
    required this.currentRecordCount,
    required this.currentStage,
  });

  final BackupSnapshot snapshot;

  final int currentWriteCount;

  final int currentPoints;

  final int currentRecordCount;

  final int currentStage;

  /// 本机比备份新 → 恢复会让数据回退。
  bool get isRollback => currentWriteCount > snapshot.state.writeCount;

  /// 备份比本机新 → 属于「找回」。
  bool get isForward => snapshot.state.writeCount > currentWriteCount;

  String get backupTimeLabel => snapshot.exportedAtLabel;

  int get backupPoints => snapshot.state.totalPoints;

  int get backupRecordCount => snapshot.recordCount;

  String get backupStageLabel => snapshot.state.stageLabel;

  String get currentStageLabel => PetStage.labelOf(currentStage);

  /// 警示文案，空字符串表示无风险。
  String get warning {
    if (isRollback) {
      return '本机数据更新（本机写入 $currentWriteCount 次，备份只有 '
          '${snapshot.state.writeCount} 次），恢复将回退到备份时刻。';
    }
    if (isForward) {
      return '备份比本机新，恢复会把卡片升级到备份时刻的状态。';
    }
    return '';
  }

  /// 预览弹窗正文。
  String get summary => '备份时间：$backupTimeLabel\n'
      '总分：$backupPoints 分\n'
      '流水：$backupRecordCount 条\n'
      '宠物阶段：$backupStageLabel\n'
      '\n'
      '本机当前：$currentPoints 分 · $currentRecordCount 条流水 · '
      '$currentStageLabel';
}

/// 加密备份与恢复的编排层：快照 → 加密 → 本地文件，以及反向恢复。
class BackupService {
  BackupService({
    required AppPrefs prefs,
    required CardController controller,
  })  : _prefs = prefs,
        _controller = controller;

  final AppPrefs _prefs;
  final CardController _controller;

  BackupSnapshot? _safetySnapshot;

  AppPrefs get prefs => _prefs;

  CardController get controller => _controller;

  String get backupCode => _prefs.backupCode;

  bool get hasBackupCode => _prefs.hasBackupCode;

  /// 最近一次恢复前留下的安全快照（内存优先，读不到再读本地）。
  BackupSnapshot? get safetySnapshot {
    final cached = _safetySnapshot;
    if (cached != null) return cached;
    final json = _prefs.safetySnapshotJson;
    if (json == null || json.isEmpty) return null;
    try {
      final parsed = BackupSnapshot.fromJsonString(json);
      _safetySnapshot = parsed;
      return parsed;
    } on BackupFormatException {
      return null;
    }
  }

  DateTime? get safetySnapshotAt => _prefs.safetySnapshotAt;

  // ------------------------------------------------------------- 快照

  /// 用当前卡片内存态生成快照。
  BackupSnapshot captureSnapshot() {
    final state = _controller.cardState;
    if (state == null) {
      throw const BackupServiceException('请先连接卡片再备份');
    }
    return BackupSnapshot.fromCard(
      cardId: _controller.cardId,
      state: state,
      history: _controller.history,
      reasonDeltas: _prefs.loadReasonDeltas(_controller.cardId),
    );
  }

  /// 导出加密备份（`.apbk` 字节）；备份码为空时抛错。
  Future<Uint8List> encryptSnapshot({
    required BackupSnapshot snapshot,
    String? code,
  }) async {
    final effective = (code ?? backupCode).trim();
    if (effective.isEmpty) {
      throw const BackupServiceException('请先设置家庭备份码（默认与家长密码一致）');
    }
    return BackupCrypto.encrypt(
      code: effective,
      plaintext: snapshot.toBytes(),
    );
  }

  /// 解密 `.apbk` 并解析成快照。
  Future<BackupSnapshot> decryptSnapshot({
    required List<int> bytes,
    required String code,
  }) async {
    if (!BackupCrypto.looksLikeContainer(bytes)) {
      throw const BackupServiceException('这不是积分卡备份文件（应为 .apbk）');
    }
    final plain = await BackupCrypto.decrypt(code: code, container: bytes);
    try {
      return BackupSnapshot.fromBytes(plain);
    } on BackupFormatException catch (error) {
      throw BackupServiceException('备份内容不完整：${error.message}');
    }
  }

  // ------------------------------------------------------------- 恢复

  RestorePreview previewOf(BackupSnapshot snapshot) {
    final state = _controller.cardState;
    return RestorePreview(
      snapshot: snapshot,
      currentWriteCount: state?.writeCount ?? 0,
      currentPoints: state?.totalPoints ?? 0,
      currentRecordCount: _controller.history.length,
      currentStage: state?.petStage ?? 0,
    );
  }

  /// 恢复前先把「现在」存下来：内存一份 + 本地一份，便于一键回退。
  Future<BackupSnapshot> captureSafetySnapshot() async {
    final snapshot = captureSnapshot();
    _safetySnapshot = snapshot;
    await _prefs.saveSafetySnapshot(snapshot.toJsonString(), DateTime.now());
    return snapshot;
  }

  /// 把备份合并进 App 的内存态（不写卡片）。
  Future<void> applySnapshot(BackupSnapshot snapshot) async {
    final bindState =
        _controller.cardState?.bindState ?? BindState.unauthenticated;
    _controller.adoptRestoredState(
      state: snapshot.state.toCardState(bindState: bindState),
      history: snapshot.history,
    );
    final deltas = snapshot.reasonDeltas;
    if (deltas != null) {
      await _prefs.saveReasonDeltas(_controller.cardId, deltas);
    }
  }

  /// 把当前（刚恢复的）内存态写回卡片。
  Future<bool> writeBackToCard() {
    final state = _controller.cardState;
    if (state == null) {
      throw const BackupServiceException('请先连接卡片再写回');
    }
    return _controller.writeBackToCard(
      state: state,
      history: _controller.history,
    );
  }

  Future<void> clearSafetySnapshot() async {
    _safetySnapshot = null;
    await _prefs.clearSafetySnapshot();
  }

  // ------------------------------------------------------------- 本地文件名

  /// 本地文件名的展示形态：`AIPASS-3F2A-20261219-215000.apbk`。
  String fileNameFor(BackupSnapshot snapshot) =>
      '${snapshot.cardId}-${snapshot.stamp}.apbk';
}
