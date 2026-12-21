import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/ble_card_transport.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/connect_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 不碰真实 BLE 插件的扫描器：返回一条常驻流，模拟「一直在扫」。
///
/// 用常驻流而不是 `Stream.empty()`，否则流会在首帧前就 onDone，
/// 页面状态和断言时序都变得不可控。
class _IdleScanner implements CardScanner {
  final StreamController<List<DiscoveredCard>> _controller =
      StreamController<List<DiscoveredCard>>.broadcast();

  bool started = false;

  @override
  Stream<List<DiscoveredCard>> scan({Duration? timeout}) {
    started = true;
    return _controller.stream;
  }

  Future<void> close() async {
    if (!_controller.isClosed) await _controller.close();
  }
}

/// 连接页的蓝牙引导：权限缺失 / 蓝牙关闭时给出可操作卡片，而不是空转。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('aipassport/points');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];

  void mockChannel({
    required String status,
    bool permissionGranted = false,
  }) {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'bleStatus':
          return status;
        case 'requestBlePermissions':
          return permissionGranted;
        default:
          return null;
      }
    });
  }

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<CardController> pumpConnectPage(
    WidgetTester tester, {
    _IdleScanner? scanner,
  }) async {
    tester.view.physicalSize = const Size(1260, 2800);
    tester.view.devicePixelRatio = 3.28125;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final resolved = scanner ?? _IdleScanner();
    final controller = CardController(
      prefs: prefs,
      scannerFactory: () => resolved,
    );
    // 页面卸载后收尾：先停扫描再关流，最后释放 controller，避免残留定时器。
    addTearDown(() async {
      await controller.stopScan(notify: false);
      await resolved.close();
      controller.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ConnectPage(controller: controller),
      ),
    );
    // 引导态没有动画，可以直接 pumpAndSettle；进入扫描态后有常驻的
    // CircularProgressIndicator，settle 永远不会结束，所以统一用定长 pump。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return controller;
  }

  testWidgets('缺少蓝牙权限时显示授权引导，不进入空转扫描', (tester) async {
    mockChannel(status: 'unauthorized', permissionGranted: false);
    final controller = await pumpConnectPage(tester);

    expect(find.text('需要蓝牙权限才能找到卡片'), findsOneWidget);
    expect(find.text('允许使用蓝牙'), findsOneWidget);
    // 权限没拿到就不该开始扫描。
    expect(controller.isScanning, isFalse);
    expect(controller.scanBlocker, ScanBlocker.permission);
  });

  testWidgets('点「允许使用蓝牙」仍被拒绝时跳到应用设置页', (tester) async {
    mockChannel(status: 'unauthorized', permissionGranted: false);
    await pumpConnectPage(tester);

    await tester.tap(find.text('允许使用蓝牙'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(calls, contains('requestBlePermissions'));
    expect(calls, contains('openAppSettings'));
    // 仍然没有权限，引导卡片保留。
    expect(find.text('需要蓝牙权限才能找到卡片'), findsOneWidget);
  });

  testWidgets('蓝牙关闭时显示「去打开蓝牙」引导', (tester) async {
    mockChannel(status: 'poweredOff');
    final controller = await pumpConnectPage(tester);

    expect(find.text('手机蓝牙没有打开'), findsOneWidget);
    expect(find.text('去打开蓝牙'), findsOneWidget);
    expect(controller.scanBlocker, ScanBlocker.bluetoothOff);

    await tester.tap(find.text('去打开蓝牙'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(calls, contains('openBluetoothSettings'));
  });

  testWidgets('权限齐全后直接进入扫描态', (tester) async {
    mockChannel(status: 'ready');
    final scanner = _IdleScanner();
    final controller = await pumpConnectPage(tester, scanner: scanner);

    expect(controller.scanBlocker, isNull);
    // 权限齐全时不该出现引导卡片，扫描器应被真正启动。
    expect(find.text('需要蓝牙权限才能找到卡片'), findsNothing);
    expect(find.text('手机蓝牙没有打开'), findsNothing);
    expect(scanner.started, isTrue);
  });
}
