import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/card_state.dart';
import 'package:points_pet_card/models/pet_slot.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/widgets/root_back_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingTransport implements CardTransport {
  bool disposed = false;
  final List<String> events;
  final StreamController<CardState> _stateController =
      StreamController<CardState>.broadcast();
  final StreamController<void> _disconnectController =
      StreamController<void>.broadcast();

  _TrackingTransport(this.events);

  @override
  String get deviceName => 'AIPASS-0001';

  @override
  bool get isMock => false;

  @override
  bool get isConnected => !disposed;

  @override
  CardState? get state => const CardState(bindState: BindState.authenticated);

  @override
  Stream<CardState> get stateStream => _stateController.stream;

  @override
  Stream<void> get disconnectStream => _disconnectController.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<void> startNotifications() async {}

  @override
  Future<CardState> readState() async => state!;

  @override
  Future<CardResponse> control(int op, List<int> payload) async =>
      CardResponse(op: op, status: CardStatus.ok, data: Uint8List(0));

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
    disposed = true;
    events.add('transport.dispose');
    await _stateController.close();
    await _disconnectController.close();
  }
}

void main() {
  testWidgets('根路由按返回键时先断开 BLE 再退出程序', (tester) async {
    final events = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') {
        events.add('SystemNavigator.pop');
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final transport = _TrackingTransport(events);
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
    expect(controller.isConnected, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: RootBackScope(
          controller: controller,
          child: const Scaffold(body: Text('root')),
        ),
      ),
    );
    await tester.pump();

    await tester.binding.handlePopRoute();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(transport.disposed, isTrue);
    expect(controller.isConnected, isFalse);
    expect(events, <String>['transport.dispose', 'SystemNavigator.pop']);
  });

  testWidgets('非根路由按返回键时正常回退，不断开连接也不退出程序', (tester) async {
    final events = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') {
        events.add('SystemNavigator.pop');
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final transport = _TrackingTransport(events);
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

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => RootBackScope(
                      controller: controller,
                      child: const Scaffold(body: Text('second')),
                    ),
                  ),
                );
              },
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('go'), findsOneWidget);
    expect(transport.disposed, isFalse);
    expect(controller.isConnected, isTrue);
    expect(events, isEmpty);

    await tester.runAsync(() => controller.disconnect());
  });
}
