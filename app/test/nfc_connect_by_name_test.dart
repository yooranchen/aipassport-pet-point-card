import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/ble_card_transport.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/mock_card.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 固定返回一批设备的假扫描器，用来验证「按广播名匹配」这一步。
class _FakeScanner implements CardScanner {
  _FakeScanner(this.devices);

  final List<DiscoveredCard> devices;

  @override
  Stream<List<DiscoveredCard>> scan({Duration? timeout}) async* {
    yield devices;
  }
}

Future<CardController> newController(List<DiscoveredCard> devices) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await AppPrefs.load();
  return CardController(
    prefs: prefs,
    scannerFactory: () => _FakeScanner(devices),
    // 用内存卡替代真机 GATT，避免测试环境缺 BLE 插件。
    transportFactory: (card) => MockCard(
      deviceName: card.displayName,
      latency: Duration.zero,
    ),
  );
}

void main() {
  group('connectByCardName', () {
    test('扫到同名广播名后连接成功', () async {
      final controller = await newController(<DiscoveredCard>[
        const DiscoveredCard(id: 'AA:BB:CC:DD:3F:2A', name: 'AIPASS-3F2A', rssi: -50),
      ]);

      final connected = await controller.connectByCardName('AIPASS-3F2A');

      expect(connected, isTrue);
      expect(controller.stage, CardStage.ready);
      expect(controller.cardName, 'AIPASS-3F2A');
      controller.dispose();
    });

    test('同名卡片排在后面也能匹配到', () async {
      final controller = await newController(<DiscoveredCard>[
        const DiscoveredCard(id: 'AA:BB:CC:DD:EE:FF', name: 'AIPASS-EEFF', rssi: -40),
        const DiscoveredCard(id: 'AA:BB:CC:DD:3F:2A', name: 'AIPASS-3F2A', rssi: -80),
      ]);

      expect(await controller.connectByCardName('aipass-3f2a'), isTrue);
      expect(controller.cardName, 'AIPASS-3F2A');
      controller.dispose();
    });

    test('扫描不到同名卡片时提示未找到', () async {
      final controller = await newController(<DiscoveredCard>[
        const DiscoveredCard(id: 'AA:BB:CC:DD:EE:FF', name: 'AIPASS-EEFF', rssi: -60),
      ]);

      final connected = await controller.connectByCardName('AIPASS-3F2A');

      expect(connected, isFalse);
      expect(controller.lastError, contains('没找到 AIPASS-3F2A'));
      controller.dispose();
    });

    test('非法广播名直接失败', () async {
      final controller = await newController(const <DiscoveredCard>[]);
      expect(await controller.connectByCardName('not-a-card'), isFalse);
      controller.dispose();
    });
  });
}
