import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/ble_card_transport.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 记录 `startScan` 实际传给扫描器的 timeout。
class RecordingScanner implements CardScanner {
  RecordingScanner(this._stream);

  final Stream<List<DiscoveredCard>> _stream;
  final List<Duration?> timeouts = <Duration?>[];

  @override
  Stream<List<DiscoveredCard>> scan({Duration? timeout}) {
    timeouts.add(timeout);
    return _stream;
  }
}

void main() {
  test('startScan 默认持续扫描（timeout 为 null），不会 12 秒自停', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final sink = StreamController<List<DiscoveredCard>>.broadcast();
    final scanner = RecordingScanner(sink.stream);
    final controller = CardController(
      prefs: prefs,
      scannerFactory: () => scanner,
    );

    await controller.startScan();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // 首页卡片可能比页面晚开机，扫描必须一直挂着直到订阅被取消。
    expect(scanner.timeouts, <Duration?>[null]);

    await controller.stopScan(notify: false);
    await sink.close();
    controller.dispose();
  });
}
