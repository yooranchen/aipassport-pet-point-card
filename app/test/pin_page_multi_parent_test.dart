import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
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
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/pin_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _BoundCardTransport implements CardTransport {
  _BoundCardTransport({this.bound = true});

  bool bound;
  bool authenticated = false;
  int? lastAuthRegisterFlag;
  int? lastAuthKnownSlot;
  String? lastAuthName;

  final StreamController<CardState> _stateController =
      StreamController<CardState>.broadcast();
  final StreamController<void> _disconnectController =
      StreamController<void>.broadcast();

  CardState get _snapshot => CardState(
        bindState: authenticated
            ? BindState.authenticated
            : (bound ? BindState.unauthenticated : BindState.unbound),
        totalPoints: 100,
        activePetId: 101,
      );

  @override
  String get deviceName => 'AIPASS-1234';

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
  Future<CardState> readState() async => _snapshot;

  @override
  Future<CardResponse> control(int op, List<int> payload) async {
    if (op == ControlOp.auth) {
      final reader = ByteReader(payload);
      final hash = reader.u32();
      lastAuthName = reader.fixedString(6);
      lastAuthRegisterFlag = reader.remaining >= 1 ? reader.u8() : 0;
      lastAuthKnownSlot = reader.remaining >= 1 ? reader.u8() : 0;
      if (hash != Crc32.pinHash('1234')) {
        return CardResponse(
          op: op,
          status: CardStatus.wrongPin,
          data: Uint8List(0),
        );
      }
      authenticated = true;
      final slot = lastAuthRegisterFlag == 1 ? 2 : (lastAuthKnownSlot ?? 2);
      return CardResponse(
        op: op,
        status: CardStatus.ok,
        data: Uint8List.fromList(<int>[slot, ParentRole.member]),
      );
    }
    return CardResponse(op: op, status: CardStatus.ok, data: Uint8List(0));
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
      const PetUploadResult(petId: 101, slot: 0, bytesWritten: 0);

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
}

Future<void> _tapPin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.text(digit));
    await tester.pump();
  }
  // _submit() 在 postFrameCallback 中异步调用 authenticate() 并写 SharedPreferences。
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump();
}

void main() {
  testWidgets('新手机首次连已绑定卡时显示身份选择并带称呼注册新槽位（360×640 不溢出）',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 1920); // 360×640
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{
      'nfc_written': true,
    });
    final prefs = await AppPrefs.load();
    final transport = _BoundCardTransport(bound: true);
    final controller = CardController(
      prefs: prefs,
      transportFactory: (_) => transport,
    );
    await tester.runAsync(() async {
      await controller.connectTo(
        const DiscoveredCard(
          id: 'AA:BB:CC:DD:EE:FF',
          name: 'AIPASS-EEFF',
          rssi: -50,
        ),
      );
    });
    expect(controller.needsCardRegistration, isTrue);

    var authed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: PinPage(
          controller: controller,
          onAuthenticated: () => authed = true,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('你是宝宝的'), findsOneWidget);
    expect(find.text('爸爸'), findsOneWidget);
    expect(find.text('忘记密码？'), findsOneWidget);

    await tester.tap(find.text('爸爸'));
    await tester.pump();
    await _tapPin(tester, '1234');

    expect(authed, isTrue);
    expect(transport.lastAuthRegisterFlag, 1);
    expect(transport.lastAuthName, '爸爸');
    expect(controller.parent?.slot, 2);
    expect(controller.parent?.name, '爸爸');
    expect(controller.needsCardRegistration, isFalse);

    await tester.runAsync(() => controller.disconnect());
  });

  testWidgets('已在本机登记过的卡片重连解锁时不再显示身份选择', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532); // 390×844
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{
      'nfc_written': true,
      'parent_name': '爸爸',
      'registered_cards': <String>['AA:BB:CC:DD:EE:FF'],
      'card_slot_AA:BB:CC:DD:EE:FF': 2,
    });
    final prefs = await AppPrefs.load();
    final transport = _BoundCardTransport(bound: true);
    final controller = CardController(
      prefs: prefs,
      transportFactory: (_) => transport,
    );
    await tester.runAsync(() async {
      await controller.connectTo(
        const DiscoveredCard(
          id: 'AA:BB:CC:DD:EE:FF',
          name: 'AIPASS-EEFF',
          rssi: -50,
        ),
      );
    });
    expect(controller.needsCardRegistration, isFalse);

    var authed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: PinPage(
          controller: controller,
          onAuthenticated: () => authed = true,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('你是宝宝的'), findsNothing);
    await _tapPin(tester, '1234');

    expect(authed, isTrue);
    expect(transport.lastAuthRegisterFlag, 0);
    expect(transport.lastAuthKnownSlot, 2);
    expect(transport.lastAuthName, '爸爸');

    await tester.runAsync(() => controller.disconnect());
  });
}
