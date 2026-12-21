import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/connect_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('连接页内容水平居中', (tester) async {
    tester.view.physicalSize = const Size(1260, 2800);
    tester.view.devicePixelRatio = 3.28125;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final controller = CardController(prefs: prefs);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ConnectPage(controller: controller),
      ),
    );
    await tester.pump();

    final center = tester.getCenter(find.text('连接孩子的积分卡'));
    // 屏宽 384dp，居中应为 192dp
    expect(center.dx, closeTo(192, 1));

    // 卸载页面并停止扫描，推进假时钟清理定时器
    await tester.pumpWidget(const SizedBox.shrink());
    controller.stopScan(notify: false);
    await tester.pump(const Duration(seconds: 1));
  });
}
