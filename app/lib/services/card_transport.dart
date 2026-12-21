import 'dart:typed_data';

import '../core/bytes.dart';
import '../models/card_state.dart';
import '../models/pet_slot.dart';
import '../models/tx_record.dart';

/// CONTROL 响应：`[op(u8), status(u8), data...]`。
class CardResponse {
  const CardResponse(
      {required this.op, required this.status, required this.data});

  final int op;
  final int status;
  final Uint8List data;

  bool get isOk => status == 0;

  String get statusLabel => _statusLabel(status);

  static String _statusLabel(int status) {
    switch (status) {
      case 0:
        return '成功';
      case 1:
        return '未鉴权';
      case 2:
        return '密码错误';
      case 3:
        return '已锁定';
      case 4:
        return '空间不足';
      case 5:
        return 'CRC 错误';
      case 6:
        return '积分不足';
      case 7:
        return '状态不允许';
      default:
        return '未知错误($status)';
    }
  }

  /// 解析响应 body（去掉 op/status 后的部分）。
  ByteReader get reader => ByteReader(data);

  @override
  String toString() =>
      'CardResponse(op=$op, status=$status, data=${hexDump(data)})';
}

/// 协议层错误：携带契约状态码，UI 直接展示 [message]。
class CardException implements Exception {
  const CardException(this.status, this.message, {this.op});

  final int status;
  final String message;
  final int? op;

  /// 由响应构造（仅在响应失败时调用）。
  factory CardException.fromResponse(CardResponse response) =>
      CardException(response.status, response.statusLabel, op: response.op);

  @override
  String toString() => 'CardException($status): $message';
}

/// 扫描到的积分卡。
class DiscoveredCard {
  const DiscoveredCard({
    required this.id,
    required this.name,
    required this.rssi,
  });

  final String id;
  final String name;
  final int rssi;

  /// 卡片广播名：`AIPASS-XXXX`。
  String get displayName {
    final suffix = name.toUpperCase().replaceFirst('AIPASS-', '');
    final short = suffix.length >= 4 ? suffix.substring(0, 4) : suffix;
    return 'AIPASS-$short 的积分卡';
  }

  String get suffix => name.toUpperCase().replaceFirst('AIPASS-', '');

  /// 信号强度描述（设计稿：信号良好）。
  String get signalLabel {
    if (rssi >= -65) return '信号良好';
    if (rssi >= -80) return '信号一般';
    return '信号较弱';
  }

  DiscoveredCard copyWith({String? name, int? rssi}) => DiscoveredCard(
        id: id,
        name: name ?? this.name,
        rssi: rssi ?? this.rssi,
      );
}

/// 卡片传输层抽象：BLE 真机与 [MockCard] 模拟器共用同一套接口。
abstract class CardTransport {
  /// 展示名（如「小宝的积分卡」）。
  String get deviceName;

  /// 是否为演示模拟器。
  bool get isMock;

  bool get isConnected;

  /// 最近一次 STATE。
  CardState? get state;

  Stream<CardState> get stateStream;

  /// 连接断开事件。
  Stream<void> get disconnectStream;

  Future<void> connect();

  /// 读取一帧 STATE（20 B）。
  Future<CardState> readState();

  /// 打开 STATE/HISTORY/CONTROL/PET_XFER 的通知。
  Future<void> startNotifications();

  /// 发送 CONTROL 指令并等待匹配 op 的响应。
  Future<CardResponse> control(int op, List<int> payload);

  /// 增量同步流水：`SYNC_REQ(since_count)` + HISTORY 推送。
  Future<List<TxRecord>> syncHistory(int sinceCount);

  /// 读取 32 槽宠物仓库。
  Future<List<PetSlotInfo>> listPets();

  /// 上传 `.pet` 资源包（PET_BEGIN → PET_XFER 分块 → PET_COMMIT）。
  Future<PetUploadResult> uploadPet(
    Uint8List package, {
    void Function(double progress)? onProgress,
  });

  /// 删除宠物仓库中的宠物（正在饲养的会被卡片拒绝）。
  Future<void> deletePet(int petId);

  /// 整卡恢复（0x08 RESTORE_BEGIN → 0x09 RESTORE_CHUNK → 0x0A RESTORE_COMMIT）。
  /// 仅未绑定或 30 秒重置窗口内允许；保留卡片现有家长绑定。
  Future<void> restoreToCard({
    required int totalPoints,
    required int totalEarned,
    required int writeCount,
    required int activePetId,
    required int petElement,
    required int petStage,
    required int warmth,
    required int growthXp,
    required int feedCount,
    required List<TxRecord> records,
  });

  Future<void> dispose();
}
