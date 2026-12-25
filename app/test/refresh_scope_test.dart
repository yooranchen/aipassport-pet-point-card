import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/bytes.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/card_state.dart';
import 'package:points_pet_card/models/pet_slot.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mock_card_test.dart' show buildPackage;

class _RecordingTransport implements CardTransport {
  final List<String> calls = <String>[];
  final StreamController<CardState> _stateController =
      StreamController<CardState>.broadcast();
  final StreamController<void> _disconnectController =
      StreamController<void>.broadcast();

  int _totalPoints = 100;
  int _writeCount = 0;

  CardState get _snapshot => CardState(
        bindState: BindState.authenticated,
        totalPoints: _totalPoints,
        totalEarned: _totalPoints,
        writeCount: _writeCount,
        activePetId: 101,
        petElement: PetElement.fire,
      );

  @override
  String get deviceName => 'AIPASS-0001';

  @override
  bool get isMock => false;

  @override
  bool get isConnected => true;

  @override
  CardState? get state => _snapshot;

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
    calls.add('readState');
    return _snapshot;
  }

  @override
  Future<CardResponse> control(int op, List<int> payload) async {
    calls.add('control:${ControlOp.describe(op)}');
    switch (op) {
      case ControlOp.auth:
        return CardResponse(
          op: op,
          status: CardStatus.ok,
          data: Uint8List.fromList(<int>[1, ParentRole.admin]),
        );
      case ControlOp.add:
        final delta = ByteReader(payload, 2).i16();
        _totalPoints += delta;
        _writeCount++;
        return CardResponse(
          op: op,
          status: CardStatus.ok,
          data: (ByteWriter()
                ..i32(_totalPoints)
                ..u32(_writeCount))
              .toBytes(),
        );
      case ControlOp.feed:
        _totalPoints -= 5;
        _writeCount++;
        return CardResponse(
          op: op,
          status: CardStatus.ok,
          data: (ByteWriter()
                ..i32(_totalPoints)
                ..u8(PetStage.egg)
                ..u16(5))
              .toBytes(),
        );
      case ControlOp.setPet:
        return CardResponse(
          op: op,
          status: CardStatus.ok,
          data: (ByteWriter()..u16(101)).toBytes(),
        );
      case ControlOp.petBookSetActive:
        return CardResponse(
          op: op,
          status: CardStatus.ok,
          data: Uint8List.fromList(<int>[payload.first]),
        );
      case ControlOp.petBookSetSlot:
        return CardResponse(
          op: op,
          status: CardStatus.ok,
          data: Uint8List.fromList(payload),
        );
      default:
        return CardResponse(
          op: op,
          status: CardStatus.ok,
          data: Uint8List(0),
        );
    }
  }

  @override
  Future<List<TxRecord>> syncHistory(int sinceCount) async {
    calls.add('syncHistory:$sinceCount');
    return <TxRecord>[];
  }

  @override
  Future<List<PetSlotInfo>> listPets() async {
    calls.add('listPets');
    return <PetSlotInfo>[];
  }

  @override
  Future<PetUploadResult> uploadPet(
    Uint8List package, {
    void Function(double progress)? onProgress,
  }) async {
    calls.add('uploadPet');
    return const PetUploadResult(petId: 777, slot: 0, bytesWritten: 100);
  }

  @override
  Future<void> deletePet(int petId) async {
    calls.add('deletePet:$petId');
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
    calls.add('restoreToCard');
  }

  @override
  Future<void> dispose() async {
    await _stateController.close();
    await _disconnectController.close();
  }
}

void main() {
  Future<(CardController, _RecordingTransport)> createAuthedController() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final transport = _RecordingTransport();
    final controller = CardController(
      prefs: prefs,
      transportFactory: (_) => transport,
    );
    await controller.connectTo(
      const DiscoveredCard(id: 'AA:BB:CC:DD:EE:FF', name: 'AIPASS-EEFF', rssi: -50),
    );
    await controller.authenticate('1234', name: '妈妈');
    transport.calls.clear();
    return (controller, transport);
  }

  test('加减分与喂养只同步状态和流水，不触发 listPets', () async {
    final (controller, transport) = await createAuthedController();

    expect(await controller.addPoints(Reason.quickGrid.first, 2), isTrue);
    expect(transport.calls, <String>['control:ADD', 'readState', 'syncHistory:0']);

    transport.calls.clear();
    expect(await controller.feed(), isNotNull);
    expect(transport.calls, <String>['control:FEED', 'readState', 'syncHistory:1']);

    await controller.disconnect();
  });

  test('切换出战槽与设置宠物槽只读状态，不触发 syncHistory 与 listPets', () async {
    final (controller, transport) = await createAuthedController();

    expect(await controller.setActivePetSlot(1), isTrue);
    expect(transport.calls, <String>['control:PET_BOOK_SET_ACTIVE', 'readState']);

    transport.calls.clear();
    expect(await controller.setPetBookSlot(2, 102), isTrue);
    expect(transport.calls, <String>['control:PET_BOOK_SET_SLOT', 'readState']);

    await controller.disconnect();
  });

  test('导入与删除宠物只刷新宠物仓库，不触发 syncHistory', () async {
    final (controller, transport) = await createAuthedController();

    final pkg = buildPackage(petId: 777).encode();
    expect(await controller.importPet(pkg), isNotNull);
    expect(transport.calls, <String>['uploadPet', 'readState', 'listPets']);

    transport.calls.clear();
    expect(await controller.deletePet(777), isTrue);
    expect(transport.calls, <String>['deletePet:777', 'readState', 'listPets']);

    await controller.disconnect();
  });

  test('默认 refresh 仍全量同步状态、流水与宠物仓库', () async {
    final (controller, transport) = await createAuthedController();

    await controller.refresh();
    expect(transport.calls, <String>['readState', 'syncHistory:0', 'listPets']);

    await controller.disconnect();
  });
}
