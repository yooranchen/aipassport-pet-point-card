import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/mock_card.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:points_pet_card/theme/app_theme.dart';
import 'package:points_pet_card/ui/pages/pets_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('删除仓库宠物后卡上书册立即刷新，不残留已删除宠物', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532); // 390×844
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await AppPrefs.load();
    final controller = CardController(
      prefs: prefs,
      transportFactory: (_) => MockCard(latency: Duration.zero),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(() async {
      expect(
        await controller.connectTo(
          const DiscoveredCard(id: 'AA:BB:CC:DD:EE:01', name: 'AIPASS-0001', rssi: -50),
        ),
        isTrue,
      );
      expect(await controller.authenticate('1234', name: '妈妈'), isTrue);
      await controller.refresh();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: PetsPage(controller: controller)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 种子：书册 0/1/2 槽分别是 101 火羽团雀 / 102 浪花小鲸 / 104 苔藓球宝。
    expect(find.text('浪花小鲸'), findsOneWidget);
    expect(find.text('空槽位'), findsOneWidget);

    // 仓库里第 2 个宠物图标对应槽位 1 (102 浪花小鲸)。
    final petsIcons = find.byIcon(Icons.pets);
    expect(petsIcons, findsNWidgets(3));
    await tester.ensureVisible(petsIcons.at(1));
    await tester.tap(petsIcons.at(1));
    await tester.pump();
    expect(find.text('删除'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 确认弹窗里的「删除」按钮。
    await tester.tap(find.text('删除').last);
    await tester.pump();
    // 删除+刷新书册包含多轮异步 transport 调用；页面 PixelPet 有周期定时器，
    // 不能用 pumpAndSettle，改为按帧推进直到刷新完成。
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(controller.lastError, isNull);
    expect(controller.pets.any((pet) => pet.petId == 102 && pet.used), isFalse);
    // 删除成功后除清空选中项外还会重读 0x15 书册：102 不再显示，槽位 1 变空。
    expect(find.text('浪花小鲸'), findsNothing);
    expect(find.text('空槽位'), findsNWidgets(2));
    expect(find.text('删除'), findsNothing);
  });
}