import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../core/bytes.dart';
import '../core/crc32.dart';
import '../core/protocol.dart';
import '../models/card_state.dart';
import '../models/pet_package.dart';
import '../models/pet_slot.dart';
import '../models/tx_record.dart';
import 'card_transport.dart';

/// 扫描器抽象：只暴露 `scan`，便于测试替换掉真实 BLE 插件。
abstract class CardScanner {
  /// 周期性吐出当前已发现的卡片列表；[timeout] 为 `null` 时持续扫描。
  Stream<List<DiscoveredCard>> scan({Duration? timeout});
}

/// BLE 扫描器：过滤广播名 `AIPASS-XXXX` 或广播 a195 服务的设备。
class BleCardScanner implements CardScanner {
  BleCardScanner({FlutterReactiveBle? ble})
      : _ble = ble ?? FlutterReactiveBle();

  final FlutterReactiveBle _ble;

  /// 周期性吐出当前已发现的卡片列表。
  ///
  /// 默认 [timeout] 为 `null`：持续扫描直到订阅被取消。首页必须用这个模式——
  /// 卡片可能比页面晚开机，扫描不能自己停掉。需要限时扫描时显式传
  /// `Duration`，到点后流会正常结束。
  @override
  Stream<List<DiscoveredCard>> scan({Duration? timeout}) async* {
    final found = <String, DiscoveredCard>{};
    Object? scanError;
    final subscription = _ble.scanForDevices(
        withServices: const <Uuid>[], scanMode: ScanMode.lowLatency).listen(
      (device) {
        if (!_isCard(device)) return;
        final previous = found[device.id];
        // 部分 Android 机型的首包只有服务 UUID、没有名字，后续包才补上；
        // 名字缺失时保留上一次拿到的名字，避免列表里显示空名。
        final name =
            device.name.isNotEmpty ? device.name : (previous?.name ?? '');
        found[device.id] = DiscoveredCard(
          id: device.id,
          name: name,
          rssi: device.rssi,
        );
      },
      // 权限被拒、蓝牙关闭等错误只会走这里，必须冒泡给 UI，否则页面只会空转。
      onError: (Object error) => scanError = error,
      cancelOnError: false,
    );

    try {
      final deadline = timeout == null ? null : DateTime.now().add(timeout);
      while (deadline == null || DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        final error = scanError;
        if (error != null) throw error;
        yield _sorted(found.values);
      }
    } finally {
      await subscription.cancel();
    }
  }

  List<DiscoveredCard> _sorted(Iterable<DiscoveredCard> cards) {
    final list = cards.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
    return list;
  }

  bool _isCard(DiscoveredDevice device) {
    if (looksLikeCardName(device.name)) return true;
    return device.serviceUuids.any(_isCardService);
  }

  bool _isCardService(Uuid uuid) {
    final data = uuid.data;
    if (data.length >= 2 && data[0] == 0xA1 && data[1] == 0x95) return true;
    if (data.length >= 4 && data[2] == 0xA1 && data[3] == 0x95) return true;
    return uuid.toString().toLowerCase().contains('a195');
  }
}

/// 真机 BLE GATT 客户端（契约 §3）。
class BleCardTransport implements CardTransport {
  BleCardTransport({
    required this.deviceId,
    required String deviceName,
    FlutterReactiveBle? ble,
  })  : _deviceName = deviceName,
        _ble = ble ?? FlutterReactiveBle();

  static final Uuid _serviceId = Uuid.parse(CardUuids.service);
  static const Duration _responseTimeout = Duration(seconds: 10);

  final String deviceId;
  final FlutterReactiveBle _ble;
  final String _deviceName;

  final StreamController<CardState> _stateController =
      StreamController<CardState>.broadcast();
  final StreamController<void> _disconnectController =
      StreamController<void>.broadcast();

  final Map<int, Completer<CardResponse>> _pending =
      <int, Completer<CardResponse>>{};
  final List<StreamSubscription<List<int>>> _notifications =
      <StreamSubscription<List<int>>>[];

  StreamSubscription<ConnectionStateUpdate>? _connectionSubscription;

  final List<TxRecord> _historySink = <TxRecord>[];
  bool _collectingHistory = false;

  List<PetSlotInfo>? _petSink;
  Completer<List<PetSlotInfo>>? _petDone;
  Completer<int>? _chunkAck;

  /// 当前分片期望回执的 offset，用于校验固件回执是否属于当前在途分片。
  int _chunkOffset = 0;

  /// 分片发送代数：每次发送新分片/结束等待时递增，用于防止超时后的旧清理
  /// 或迟到回执误伤下一片分片的 Completer。
  int _chunkGeneration = 0;
  int _chunkAckGeneration = 0;

  CardState? _state;
  bool _connected = false;
  bool _notificationsOn = false;
  int _mtu = 247;

  @override
  String get deviceName => _deviceName;

  @override
  bool get isMock => false;

  @override
  bool get isConnected => _connected;

  @override
  CardState? get state => _state;

  @override
  Stream<CardState> get stateStream => _stateController.stream;

  @override
  Stream<void> get disconnectStream => _disconnectController.stream;

  @override
  Future<void> connect() async {
    await _ble.initialize();
    final completer = Completer<void>();
    _connectionSubscription = _ble
        .connectToDevice(
      id: deviceId,
      connectionTimeout: const Duration(seconds: 15),
    )
        .listen(
      (update) {
        if (update.connectionState == DeviceConnectionState.connected) {
          _connected = true;
          if (!completer.isCompleted) completer.complete();
        } else if (update.connectionState ==
            DeviceConnectionState.disconnected) {
          _connected = false;
          if (!completer.isCompleted) {
            completer.completeError(
              const CardException(-1, '卡片连接已断开'),
            );
          }
          if (!_disconnectController.isClosed) _disconnectController.add(null);
        }
      },
      onError: (Object error) {
        _connected = false;
        if (!completer.isCompleted) {
          completer.completeError(CardException(-1, '连接失败：$error'));
        }
      },
      cancelOnError: false,
    );

    await completer.future.timeout(
      const Duration(seconds: 18),
      onTimeout: () => throw const CardException(-1, '连接超时，请靠近卡片再试'),
    );

    // 协商 MTU：247 → 单包可承载 244 B。
    try {
      _mtu = await _ble.requestMtu(deviceId: deviceId, mtu: 247);
    } on Object {
      _mtu = 23;
    }

    // 请求高速 BLE 连接间隔（Android 有效；iOS 或不支持的机型静默忽略）。
    try {
      await _ble.requestConnectionPriority(
        deviceId: deviceId,
        priority: ConnectionPriority.highPerformance,
      );
    } on Object {
      // 不支持连接优先级协商时保持系统默认间隔
    }
  }

  @override
  Future<CardState> readState() async {
    final bytes =
        await _ble.readCharacteristic(_characteristic(CardUuids.state));
    return _publishState(bytes);
  }

  @override
  Future<void> startNotifications() async {
    if (_notificationsOn) return;
    await _ble.discoverAllServices(deviceId);
    _listen(CardUuids.state, _onStateValue);
    _listen(CardUuids.control, _onControlValue);
    _listen(CardUuids.history, _onHistoryValue);
    _listen(CardUuids.petXfer, _onPetChunkValue);
    _notificationsOn = true;
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }

  void _listen(String characteristicId, void Function(List<int>) handler) {
    final subscription = _ble
        .subscribeToCharacteristic(_characteristic(characteristicId))
        .listen(handler, onError: (Object _) {});
    _notifications.add(subscription);
  }

  @override
  Future<CardResponse> control(int op, List<int> payload) async {
    final completer = Completer<CardResponse>();
    _pending[op] = completer;
    try {
      await _writeControl(op, payload);
      return await completer.future.timeout(
        _responseTimeout,
        onTimeout: () => throw CardException(
          -1,
          '等待卡片响应超时（${ControlOp.describe(op)}）',
        ),
      );
    } finally {
      _pending.remove(op);
    }
  }

  Future<void> _writeControl(int op, List<int> payload) async {
    if (!_connected) {
      throw const CardException(-1, '卡片未连接');
    }
    await _ble.writeCharacteristicWithResponse(
      _characteristic(CardUuids.control),
      value: <int>[op, ...payload],
    );
  }

  @override
  Future<List<TxRecord>> syncHistory(int sinceCount) async {
    _historySink.clear();
    _collectingHistory = true;
    try {
      final response = await control(
        ControlOp.syncReq,
        (ByteWriter()..u32(sinceCount)).toBytes(),
      );
      if (!response.isOk) throw CardException.fromResponse(response);
      // 固件先推流水、再发 [0x04,0,latest]；仅在跨特征值回调尚有在途包时短等收尾。
      final latest = response.data.length >= 4
          ? ByteReader(response.data).u32()
          : sinceCount;
      final expected = latest > sinceCount ? (latest - sinceCount) : 0;
      if (expected > 0 && _historySink.length < expected) {
        final deadline = DateTime.now().add(const Duration(milliseconds: 80));
        while (_historySink.length < expected &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }
      final list = List<TxRecord>.from(_historySink);
      _sortByIndex(list);
      return list;
    } finally {
      _collectingHistory = false;
    }
  }

  @override
  Future<List<PetSlotInfo>> listPets() async {
    final done = Completer<List<PetSlotInfo>>();
    _petSink = <PetSlotInfo>[];
    _petDone = done;
    try {
      await _writeControl(ControlOp.petList, const <int>[]);
      return await done.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => throw const CardException(-1, '读取宠物仓库超时'),
      );
    } finally {
      _petSink = null;
      _petDone = null;
    }
  }

  @override
  Future<PetUploadResult> uploadPet(
    Uint8List package, {
    void Function(double progress)? onProgress,
  }) async {
    final parsed = PetPackage.parse(package);
    final crc = PetPackage.payloadCrc32(package);
    final beginPayload = (ByteWriter()
          ..u16(parsed.petId)
          ..u32(package.length)
          ..u32(crc))
        .toBytes();
    final begin = await control(ControlOp.petBegin, beginPayload);
    if (!begin.isOk) throw CardException.fromResponse(begin);
    final slot = begin.data.isEmpty ? 0 : begin.data[0];

    // PET_XFER 每帧 = [0x12][offset(u32)][data]，写无响应单包上限为 MTU-3，
    // 故数据负载 = MTU-3-5；clamp 到 >=1 而不是无条件抬到 16（MTU=23 时 15 B）。
    final chunkSize = math.max(1, math.min(240, _mtu - 3 - 5));
    var offset = 0;
    while (offset < package.length) {
      final end = math.min(offset + chunkSize, package.length);
      final ack = Completer<int>();
      final generation = ++_chunkGeneration;
      _chunkAck = ack;
      _chunkOffset = offset;
      _chunkAckGeneration = generation;
      final frame = (ByteWriter()
            ..u8(0x12)
            ..u32(offset)
            ..bytes(package.sublist(offset, end)))
          .toBytes();
      try {
        await _ble.writeCharacteristicWithoutResponse(
          _characteristic(CardUuids.petXfer),
          value: frame,
        );
        try {
          await ack.future.timeout(const Duration(milliseconds: 600));
        } on TimeoutException {
          // 卡片未回执时按本地进度继续，最终由 PET_COMMIT 的 payload CRC 兜底。
        }
      } finally {
        // 写异常/超时/正常完成都清理在途状态；只清理属于当前分片的 ack，
        // 避免旧流程的清理误伤下一片。
        if (_chunkAckGeneration == generation) {
          _chunkAck = null;
          _chunkOffset = 0;
          _chunkAckGeneration = 0;
          _chunkGeneration++;
        }
      }
      offset = end;
      onProgress?.call(offset / package.length);
    }

    final commit = await control(
      ControlOp.petCommit,
      (ByteWriter()..u16(parsed.petId)).toBytes(),
    );
    if (!commit.isOk) throw CardException.fromResponse(commit);
    return PetUploadResult(
      petId: parsed.petId,
      slot: slot,
      bytesWritten: package.length,
    );
  }

  @override
  Future<void> deletePet(int petId) async {
    final response = await control(
      ControlOp.petDelete,
      (ByteWriter()..u16(petId)).toBytes(),
    );
    if (!response.isOk) throw CardException.fromResponse(response);
  }

  @override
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
  }) async {
    final sorted = List<TxRecord>.from(records)
      ..sort((a, b) => a.index.compareTo(b.index));
    final raw = ByteWriter();
    for (final record in sorted) {
      raw
        ..u32(record.timestamp)
        ..i16(record.delta)
        ..u8(record.reasonId)
        ..u8(record.meta);
    }
    final payloadBytes = raw.toBytes();
    final begin = await control(
      0x08,
      (ByteWriter()
            ..i32(totalPoints)
            ..u32(totalEarned)
            ..u32(writeCount)
            ..u16(activePetId)
            ..u8(petElement)
            ..u8(petStage)
            ..u16(warmth)
            ..u16(growthXp)
            ..u16(feedCount)
            ..u16(sorted.length)
            ..u32(Crc32.compute(payloadBytes))
            ..u32(DateTime.now().millisecondsSinceEpoch ~/ 1000))
          .toBytes(),
    );
    if (!begin.isOk) throw CardException.fromResponse(begin);

    const chunkSize = 240;
    for (var offset = 0; offset < payloadBytes.length; offset += chunkSize) {
      final end = math.min(offset + chunkSize, payloadBytes.length);
      final response = await control(
        0x09,
        (ByteWriter()
              ..u32(offset)
              ..bytes(payloadBytes.sublist(offset, end)))
            .toBytes(),
      );
      if (!response.isOk) throw CardException.fromResponse(response);
    }

    final commit = await control(0x0A, const <int>[]);
    if (!commit.isOk) throw CardException.fromResponse(commit);
  }

  @override
  Future<void> dispose() async {
    _connected = false;
    // 优先取消连接订阅，立即触发底层 BluetoothGatt.disconnect()/close()，
    // 不让串行的通知取消等待拖慢断连（尤其在退出 App 场景）。
    await _connectionSubscription?.cancel();
    _connectionSubscription = null;
    final subscriptions =
        List<StreamSubscription<List<int>>>.from(_notifications);
    _notifications.clear();
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel().catchError((Object _) {}));
    }
    await _stateController.close();
    await _disconnectController.close();
  }

  QualifiedCharacteristic _characteristic(String uuid) =>
      QualifiedCharacteristic(
        characteristicId: Uuid.parse(uuid),
        serviceId: _serviceId,
        deviceId: deviceId,
      );

  CardState _publishState(List<int> value) {
    final state = CardState.fromBytes(value);
    _state = state;
    if (!_stateController.isClosed) _stateController.add(state);
    return state;
  }

  void _onStateValue(List<int> value) {
    if (value.length < CardState.byteLength) return;
    _publishState(value);
  }

  void _onControlValue(List<int> value) {
    if (value.length < 2) return;
    final op = value[0];
    final status = value[1];
    final data = Uint8List.fromList(value.sublist(2));

    if (op == ControlOp.petList && _petSink != null) {
      if (data.isNotEmpty && data[0] == PetSlotInfo.terminator) {
        final done = _petDone;
        final list = List<PetSlotInfo>.from(_petSink!);
        _petSink = null;
        if (done != null && !done.isCompleted) done.complete(list);
        return;
      }
      final info = PetSlotInfo.fromRecord(data, slot: _petSink!.length);
      if (info != null) _petSink!.add(info);
      return;
    }

    final pending = _pending[op];
    if (pending != null && !pending.isCompleted) {
      pending.complete(CardResponse(op: op, status: status, data: data));
    }
  }

  void _onHistoryValue(List<int> value) {
    // 单包可能合并多条 12 B 记录。
    var offset = 0;
    while (value.length - offset >= TxRecord.byteLength) {
      final record = TxRecord.fromBytes(value, offset: offset);
      offset += TxRecord.byteLength;
      if (_collectingHistory) _historySink.add(record);
    }
  }

  void _onPetChunkValue(List<int> value) {
    if (value.length < 8) return;
    final ack = _chunkAck;
    if (ack == null ||
        ack.isCompleted ||
        _chunkAckGeneration == 0 ||
        _chunkAckGeneration != _chunkGeneration) {
      return;
    }
    final reader = ByteReader(value);
    final offset = reader.u32();
    final received = reader.u32();
    if (offset != _chunkOffset) {
      // 归属校验：超时后才到的旧分片回执不能完成或误判当前分片的 Completer。
      return;
    }
    if (received == 0) {
      // 固件出错时回 received=0：按失败处理，不静默推进。
      ack.completeError(const CardException(-1, '宠物包分片写入失败'));
      return;
    }
    ack.complete(received);
  }
}

void _sortByIndex(List<TxRecord> records) {
  records.sort((a, b) => a.index.compareTo(b.index));
}
