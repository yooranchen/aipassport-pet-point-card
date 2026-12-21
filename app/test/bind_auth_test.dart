import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/bytes.dart';
import 'package:points_pet_card/core/crc32.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/card_state.dart';
import 'package:points_pet_card/models/pet_slot.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 模拟固件鉴权语义的假传输层：
/// - BIND(0x01) 只建家长槽并把卡片置为「已绑定但未鉴权」；
/// - AUTH(0x02) 校验 PIN/known_slot 后才把 STATE 置为已鉴权；
/// - 未鉴权时所有需鉴权写指令（ADD 等）回状态 1。
class _FirmwareLikeTransport implements CardTransport {
  _FirmwareLikeTransport({
    this.failFirstAuth = false,
    this.throwFirstAuth = false,
  });

  final bool failFirstAuth;
  final bool throwFirstAuth;
  /// 非空时，下一次 readState() 挂起等待该 Completer 完成后才返回；
  /// 用于模拟过期 readState 在 disconnect/切换设备之后才返回。
  Completer<CardState>? readStateGate;
  final List<int> ops = <int>[];
  final List<List<int>> authPayloads = <List<int>>[];
  final StreamController<CardState> _stateController =
      StreamController<CardState>.broadcast();
  final StreamController<void> _disconnectController =
      StreamController<void>.broadcast();

  bool bound = false;
  bool authenticated = false;
  bool _authFailedOnce = false;
  bool _authThrewOnce = false;
  int parentSlot = 0;
  int totalPoints = 0;
  int writeCount = 0;
  int readStateCalls = 0;
  bool addAcceptedWhileUnauthenticated = false;

  final int _pinHash = Crc32.pinHash('1234');

  CardState get _state => CardState(
        bindState: authenticated
            ? BindState.authenticated
            : (bound ? BindState.unauthenticated : BindState.unbound),
        totalPoints: totalPoints,
        activePetId: 101,
      );

  @override
  String get deviceName => 'AIPASS-0001 的积分卡';

  @override
  bool get isMock => false;

  @override
  bool get isConnected => true;

  @override
  CardState? get state => _state;

  @override
  Stream<CardState> get stateStream => _stateController.stream;

  @override
  Stream<void> get disconnectStream => _disconnectController.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<void> startNotifications() async {}

  @override
  Future<CardState> readState() async {
    readStateCalls++;
    final gate = readStateGate;
    if (gate != null) {
      readStateGate = null;
      return gate.future;
    }
    return _state;
  }

  @override
  Future<CardResponse> control(int op, List<int> payload) async {
    ops.add(op);
    switch (op) {
      case ControlOp.bind:
        if (bound) return _status(op, CardStatus.notAllowed);
        bound = true;
        parentSlot = 1;
        return _ok(op, <int>[1, ParentRole.admin]);
      case ControlOp.auth:
        authPayloads.add(List<int>.from(payload));
        if (throwFirstAuth && !_authThrewOnce) {
          _authThrewOnce = true;
          // BIND 已成功把卡片置为 bound，再模拟 AUTH 传输层异常。
          throw StateError('模拟 AUTH 传输异常');
        }
        if (failFirstAuth && !_authFailedOnce) {
          _authFailedOnce = true;
          return _status(op, CardStatus.notAllowed);
        }
        final reader = ByteReader(payload);
        final hash = reader.u32();
        reader.fixedString(6);
        // 与固件 points_ble.c 一致：remaining>=1 即读 flags；
        // 11 字节形态只有 1 字节 flags，remaining>=2 才继续读 known_slot。
        final flags = reader.remaining >= 1 ? reader.u8() : 0;
        final knownSlot = reader.remaining >= 1 ? reader.u8() : 0;
        if (!bound || hash != _pinHash) {
          return _status(op, CardStatus.wrongPin);
        }
        if ((flags & 0x01) == 0 &&
            knownSlot >= 1 &&
            knownSlot <= kParentSlotCount) {
          parentSlot = knownSlot;
        }
        authenticated = true;
        return _ok(op, <int>[parentSlot, ParentRole.admin]);
      case ControlOp.add:
        if (!authenticated) {
          addAcceptedWhileUnauthenticated = true;
          return _status(op, CardStatus.unauthenticated);
        }
        final reader = ByteReader(payload);
        reader.u16();
        final delta = reader.i16();
        totalPoints += delta;
        writeCount++;
        return _ok(
          op,
          (ByteWriter()
                ..i32(totalPoints)
                ..u32(writeCount))
              .toBytes(),
        );
      default:
        return _status(op, CardStatus.notAllowed);
    }
  }

  @override
  Future<List<TxRecord>> syncHistory(int sinceCount) async => <TxRecord>[];

  @override
  Future<List<PetSlotInfo>> listPets() async => <PetSlotInfo>[];

  @override
  Future<PetUploadResult> uploadPet(
    Uint8List package, {
    void Function(double progress)? onProgress,
  }) async =>
      throw UnimplementedError();

  @override
  Future<void> deletePet(int petId) async {}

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
  }) async {}

  @override
  Future<void> dispose() async {
    await _stateController.close();
    await _disconnectController.close();
  }

  CardResponse _ok(int op, List<int> data) => CardResponse(
        op: op,
        status: CardStatus.ok,
        data: Uint8List.fromList(data),
      );

  CardResponse _status(int op, int status) =>
      CardResponse(op: op, status: status, data: Uint8List(0));
}

const DiscoveredCard _card = DiscoveredCard(
  id: 'AA:BB:CC:DD:EE:01',
  name: 'AIPASS-0001',
  rssi: -50,
);

Future<CardController> _connect(_FirmwareLikeTransport transport) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await AppPrefs.load();
  final controller = CardController(
    prefs: prefs,
    transportFactory: (_) => transport,
  );
  expect(await controller.connectTo(_card), isTrue);
  return controller;
}

void main() {
  test('新卡首次登录：BIND 后 STATE 仍 UNAUTH，补发 AUTH 后写指令放行', () async {
    final transport = _FirmwareLikeTransport();
    final controller = await _connect(transport);
    addTearDown(controller.dispose);

    expect(controller.isBound, isFalse);
    expect(controller.isAuthenticated, isFalse);

    final ok = await controller.authenticate('1234', name: '妈妈');
    expect(ok, isTrue, reason: controller.lastError ?? '');

    // 第一次登录必须依次发 BIND、AUTH；不能只发 BIND 就认为已鉴权。
    expect(
      transport.ops,
      <int>[ControlOp.bind, ControlOp.auth],
    );
    expect(transport.authPayloads.single.length, 12);
    final authReader = ByteReader(transport.authPayloads.single);
    expect(authReader.u32(), Crc32.pinHash('1234'));
    expect(authReader.fixedString(6), '妈妈');
    expect(authReader.u8(), 0, reason: 'register_new 必须为 0');
    expect(authReader.u8(), 1, reason: 'known_slot 必须为 BIND 返回槽位');

    expect(controller.isAuthenticated, isTrue);
    expect(controller.parent?.slot, 1);
    expect(controller.prefs.isCardRegistered(_card.id), isTrue);

    // 鉴权会话建立后，加分写指令能通过前门与卡片鉴权。
    expect(await controller.addPoints(
      Reason.quickGrid.firstWhere((reason) => reason.id == Reason.sleep),
      2,
    ), isTrue);
    expect(transport.addAcceptedWhileUnauthenticated, isFalse);
    expect(controller.totalPoints, 2);
  });

  test('BIND 成功但 AUTH 失败：不保存注册标记，同一会话重试走 AUTH 成功', () async {
    final transport = _FirmwareLikeTransport(failFirstAuth: true);
    final controller = await _connect(transport);
    addTearDown(controller.dispose);

    final first = await controller.authenticate('1234', name: '妈妈');
    expect(first, isFalse);
    expect(controller.isAuthenticated, isFalse);
    expect(controller.lastError, contains('状态不允许'));
    // AUTH 失败后已重新读取 STATE，注册标记不能提前落盘。
    expect(controller.prefs.isCardRegistered(_card.id), isFalse);
    expect(controller.prefs.pin, isNull);
    expect(transport.readStateCalls, 2);

    // 重试时卡片已绑定：应直接 AUTH(known_slot=1, register_new=0)，
    // 不重复发 BIND，也不带 register_new=1 重复占用家长槽。
    final retried = await controller.authenticate('1234', name: '妈妈');
    expect(retried, isTrue, reason: controller.lastError ?? '');
    expect(
      transport.ops,
      <int>[ControlOp.bind, ControlOp.auth, ControlOp.auth],
    );
    final retryReader = ByteReader(transport.authPayloads[1]);
    retryReader.u32();
    retryReader.fixedString(6);
    expect(retryReader.u8(), 0);
    expect(retryReader.u8(), 1);
    expect(controller.isAuthenticated, isTrue);
    expect(controller.prefs.isCardRegistered(_card.id), isTrue);

    expect(await controller.addPoints(
      Reason.quickGrid.firstWhere((reason) => reason.id == Reason.homework),
      3,
    ), isTrue);
    expect(transport.addAcceptedWhileUnauthenticated, isFalse);
  });

  test('BIND 成功但 AUTH 抛传输异常：刷新 STATE 后重试直接走 AUTH', () async {
    final transport = _FirmwareLikeTransport(throwFirstAuth: true);
    final controller = await _connect(transport);
    addTearDown(controller.dispose);

    final first = await controller.authenticate('1234', name: '妈妈');
    expect(first, isFalse);
    expect(controller.isAuthenticated, isFalse);
    expect(controller.lastError, contains('鉴权失败'));
    // BIND 已在卡端成功：catch 分支必须尽力 readState 刷新本地为
    // 「已绑定未鉴权」，不能长期停留在旧 unbound。
    expect(controller.isBound, isTrue);
    expect(transport.readStateCalls, 2);
    expect(controller.prefs.isCardRegistered(_card.id), isFalse);
    expect(controller.prefs.pin, isNull);

    // 同会话再次登录：因本地已刷新为已绑定且 _pendingBindSlots 保留，
    // 必须直接走 AUTH(known_slot=1, register_new=0)，不能再发 BIND。
    final retried = await controller.authenticate('1234', name: '妈妈');
    expect(retried, isTrue, reason: controller.lastError ?? '');
    expect(
      transport.ops,
      <int>[ControlOp.bind, ControlOp.auth, ControlOp.auth],
    );
    final retryReader = ByteReader(transport.authPayloads[1]);
    retryReader.u32();
    retryReader.fixedString(6);
    expect(retryReader.u8(), 0);
    expect(retryReader.u8(), 1);
    expect(controller.isAuthenticated, isTrue);
    expect(controller.isBound, isTrue);
    expect(controller.prefs.isCardRegistered(_card.id), isTrue);
  });

  test('鉴权失败后的静默 STATE 刷新在 disconnect 后返回，不复活旧状态', () async {
    final transport = _FirmwareLikeTransport(failFirstAuth: true);
    final controller = await _connect(transport);
    addTearDown(controller.dispose);

    final gate = Completer<CardState>();
    transport.readStateGate = gate;
    final authFuture = controller.authenticate('1234', name: '妈妈');

    // 等 AUTH 失败分支进入 _refreshStateQuietly 并挂起在 readState。
    for (var i = 0; i < 50 && transport.readStateCalls < 2; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(transport.readStateCalls, 2);

    // 期间用户断开连接（_transport 置空、_state 清空）。
    await controller.disconnect();
    expect(controller.cardState, isNull);

    // 放行过期的 readState：它仍返回「已绑定未鉴权」的旧快照。
    gate.complete(
      const CardState(
        bindState: BindState.unauthenticated,
        totalPoints: 99,
        activePetId: 101,
      ),
    );
    expect(await authFuture, isFalse);
    expect(
      controller.cardState,
      isNull,
      reason: 'disconnect 后旧 readState 不得把 _state 复活',
    );
  });
}