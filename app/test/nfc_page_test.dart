import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/ble_card_transport.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/mock_card.dart';
import 'package:points_pet_card/services/nfc_service.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/nfc_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeScanner implements CardScanner {
  _FakeScanner(this.devices);

  final List<DiscoveredCard> devices;

  @override
  Stream<List<DiscoveredCard>> scan({Duration? timeout}) async* {
    yield devices;
  }
}

Future<CardController> _connectedController() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await AppPrefs.load();
  final controller = CardController(
    prefs: prefs,
    scannerFactory: () => _FakeScanner(const <DiscoveredCard>[
      DiscoveredCard(
        id: 'AA:BB:CC:DD:3F:2A',
        name: 'AIPASS-3F2A',
        rssi: -50,
      ),
    ]),
    transportFactory: (card) => MockCard(
      deviceName: card.displayName,
      latency: Duration.zero,
    ),
  );
  final ok = await controller.connectByCardName('AIPASS-3F2A');
  expect(ok, isTrue);
  return controller;
}

void main() {
  const nfcChannel = MethodChannel('plugins.flutter.io/nfc_manager');
  const appChannel = MethodChannel('aipassport/points');
  final calls = <String>[];
  final guardEvents = <String>[];
  bool mockNativeGuard = false;
  void Function(MethodCall call)? onNfcCall;

  setUp(() {
    calls.clear();
    guardEvents.clear();
    mockNativeGuard = false;
    onNfcCall = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nfcChannel, (MethodCall call) async {
      calls.add(call.method);
      onNfcCall?.call(call);
      switch (call.method) {
        case 'Nfc#isAvailable':
          return true;
        case 'Nfc#startSession':
        case 'Nfc#stopSession':
        case 'Nfc#disposeTag':
        case 'Ndef#write':
          return null;
        default:
          return null;
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(appChannel, (MethodCall call) async {
      if (call.method == 'setNfcGuard') {
        if (!mockNativeGuard) {
          throw MissingPluginException('setNfcGuard disabled in test');
        }
        final args = call.arguments as Map<Object?, Object?>?;
        guardEvents.add('setNfcGuard:${args?['enabled']}');
        return null;
      }
      if (call.method == 'stopNfcGuard') {
        if (!mockNativeGuard) {
          throw MissingPluginException('stopNfcGuard disabled in test');
        }
        guardEvents.add('stopNfcGuard');
        return null;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nfcChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(appChannel, null);
  });

  testWidgets('窄屏展示完整 card + mac URI 不溢出，且未点写入时提示先开启写入模式',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = await _connectedController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: NfcPage(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.text('aipassport://points?card=AIPASS-3F2A&mac=AABBCCDD3F2A'),
      findsOneWidget,
    );
    expect(find.text('先点下方「写入我的卡片」，再把卡片贴在手机背面'), findsOneWidget);
    expect(NfcUriService.shouldIgnoreLaunchIntent, isTrue);

    // 未点写入按钮就刷卡：拦截唤起并提示用户先开启写入模式
    NfcUriService.notifyIgnoredLaunch();
    await tester.pump();
    expect(find.text('请先点下方「写入我的卡片」开启写入模式'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    // 离开写入页后冷却期内仍应压住唤起，避免抬卡瞬间误触发
    expect(NfcUriService.shouldIgnoreLaunchIntent, isTrue);
  });

  testWidgets('点击写入后切换写入模式文案，离开页面时取消会话并停止监听', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = await _connectedController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: NfcPage(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('写入我的卡片'));
    await tester.pump();

    expect(calls, contains('Nfc#startSession'));
    expect(find.text('已进入写入模式，请把卡片贴在手机背面…'), findsOneWidget);

    // 卸载页面会触发 cancelWrite -> stopSession，避免 readerMode 残留
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(calls, contains('Nfc#stopSession'));
    expect(NfcUriService.shouldIgnoreLaunchIntent, isTrue);
  });

  testWidgets('支持原生守卫时，写完不调 stopSession 而是无缝切回静音守卫，离开页面才释放',
      (tester) async {
    mockNativeGuard = true;
    onNfcCall = (MethodCall call) {
      if (call.method == 'Nfc#startSession') {
        // 模拟卡片贴在手机上立即发现并完成写入
        Future<void>.microtask(() async {
          await TestDefaultBinaryMessengerBinding
              .instance.defaultBinaryMessenger
              .handlePlatformMessage(
            nfcChannel.name,
            nfcChannel.codec.encodeMethodCall(
              const MethodCall('onDiscovered', <String, Object?>{
                'handle': 'tag-1',
                'ndef': <String, Object?>{
                  'isWritable': true,
                  'maxSize': 144,
                  'cachedMessage': null,
                  'type': 'org.nfcforum.ndef.type2',
                },
              }),
            ),
            (_) {},
          );
        });
      }
    };

    final controller = await _connectedController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: NfcPage(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(guardEvents, <String>['setNfcGuard:true']);

    await tester.tap(find.text('写入我的卡片'));
    await tester.pumpAndSettle();

    expect(find.text('写入成功！碰一碰卡片即可打开 App'), findsOneWidget);
    expect(calls, contains('Ndef#write'));
    expect(calls, isNot(contains('Nfc#stopSession')));
    expect(
      guardEvents,
      <String>['setNfcGuard:true', 'setNfcGuard:false', 'setNfcGuard:true'],
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(guardEvents.last, 'stopNfcGuard');
  });
}
