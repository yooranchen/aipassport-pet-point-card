import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/bytes.dart';
import 'package:points_pet_card/core/card_title.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/pet_slot.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/mock_card.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mock_card_test.dart' show authPayload, buildPackage;

/// 给 MockCard 仓库补一只测试宠物（种子只预置了 101/102/104）。
Future<void> uploadPet(MockCard card, int petId, int element) async {
  final result = await card.uploadPet(
    buildPackage(petId: petId, element: element).encode(),
  );
  expect(result.petId, petId);
}

Future<MockCard> seededCard() async {
  final card = MockCard(latency: Duration.zero);
  await card.connect();
  await card.startNotifications();
  // 演示种子卡已绑定固定密码 1234，走 AUTH 鉴权。
  final auth = await card.control(ControlOp.auth, authPayload('1234', '妈妈'));
  assert(auth.isOk, 'seeded mock auth failed: ${auth.status}');
  return card;
}

Future<CardController> demoController() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await AppPrefs.load();
  final controller = CardController(prefs: prefs);
  await controller.enterDemoMode();
  await controller.authenticate('1234', name: '妈妈');
  await controller.refresh();
  return controller;
}

void main() {
  group('MockCard PET_BOOK 协议', () {
    test('PET_BOOK_GET 空槽返回 10 字节：used/active/slot/pet/stage/warmth/xp',
        () async {
      final card = await seededCard();

      final response = await card.control(
        ControlOp.petBookGet,
        <int>[3],
      );
      expect(response.isOk, isTrue);
      expect(response.data.length, PetBookSlot.responseLength);
      expect(response.data, <int>[0, 0, 3, 0, 0, 0, 0, 0, 0, 0]);

      final slot = PetBookSlot.fromBytes(response.data);
      expect(slot.slot, 3);
      expect(slot.used, isFalse);
      expect(slot.active, isFalse);
      expect(slot.petId, 0);
      await card.dispose();
    });

    test('未鉴权不能设置出战／写入槽位／写标题', () async {
      final card = MockCard(latency: Duration.zero);
      await card.connect();

      final active = await card.control(
        ControlOp.petBookSetActive,
        <int>[0],
      );
      expect(active.status, CardStatus.unauthenticated);

      final assign = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(0)
              ..u16(101))
            .toBytes(),
      );
      expect(assign.status, CardStatus.unauthenticated);

      final title = await card.control(
        ControlOp.titleSet,
        CardTitle.encode('小宝真棒'),
      );
      expect(title.status, CardStatus.unauthenticated);

      // 其余写指令同样要求鉴权(与固件统一鉴权表一致)。
      final feed = await card.control(
        ControlOp.feed,
        (ByteWriter()..u32(1700000000)).toBytes(),
      );
      expect(feed.status, CardStatus.unauthenticated);

      final setPet = await card.control(
        ControlOp.setPet,
        (ByteWriter()..u16(101)).toBytes(),
      );
      expect(setPet.status, CardStatus.unauthenticated);

      final begin = await card.control(
        ControlOp.petBegin,
        (ByteWriter()
              ..u16(101)
              ..u32(100)
              ..u32(0))
            .toBytes(),
      );
      expect(begin.status, CardStatus.unauthenticated);

      final del = await card.control(
        ControlOp.petDelete,
        (ByteWriter()..u16(102)).toBytes(),
      );
      expect(del.status, CardStatus.unauthenticated);

      // 读取不要求鉴权。
      final get = await card.control(ControlOp.titleGet, const <int>[]);
      expect(get.isOk, isTrue);
      expect(get.data.length, kCardTitleBytes);
      await card.dispose();
    });

    test('SET_SLOT 写入仓库宠物并从蛋开始，SET_ACTIVE 切换出战', () async {
      final card = await seededCard();
      // 种子卡上已占用 101/102/104，补一只未上卡的 103 写入空槽 3。
      await uploadPet(card, 103, PetElement.volt);

      final assign = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(3)
              ..u16(103))
            .toBytes(),
      );
      expect(assign.isOk, isTrue);
      expect(assign.data, <int>[3, 103 & 0xFF, 103 >> 8]);

      final slot3 = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[3])).data,
      );
      expect(slot3.used, isTrue);
      expect(slot3.active, isFalse);
      expect(slot3.petId, 103);
      expect(slot3.stage, PetStage.egg);
      expect(slot3.warmth, 0);
      expect(slot3.growthXp, 0);

      final active = await card.control(
        ControlOp.petBookSetActive,
        <int>[3],
      );
      expect(active.isOk, isTrue);
      expect(active.data, <int>[3]);

      final slot3Active = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[3])).data,
      );
      expect(slot3Active.active, isTrue);
      expect(card.currentState.activePetId, 103);
      await card.dispose();
    });

    test('替换已有进度的槽位会重置成长；各槽进度互相独立', () async {
      final card = await seededCard();
      // 104 已在 2 号槽，这里补一只未上卡的 105 用于覆盖 1 号槽。
      await uploadPet(card, 105, PetElement.frost);

      // 1 号槽是 102 蛋（温暖 45），切过去喂 3 次（+15）。
      await card.control(ControlOp.petBookSetActive, <int>[1]);
      for (var i = 0; i < 3; i++) {
        await card.control(
          ControlOp.feed,
          (ByteWriter()..u32(1700000000 + i)).toBytes(),
        );
      }
      final slot1 = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[1])).data,
      );
      expect(slot1.warmth, 60);

      // 切回 0 号槽，幼体成长值仍是种子里的 20。
      await card.control(ControlOp.petBookSetActive, <int>[0]);
      final slot0 = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[0])).data,
      );
      expect(slot0.stage, PetStage.baby);
      expect(slot0.growthXp, 20);

      // 用未占用的 105 覆盖 1 号槽，进度重置为蛋的 0。
      final replace = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(1)
              ..u16(105))
            .toBytes(),
      );
      expect(replace.isOk, isTrue);
      final replaced = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[1])).data,
      );
      expect(replaced.petId, 105);
      expect(replaced.stage, PetStage.egg);
      expect(replaced.warmth, 0);
      expect(replaced.growthXp, 0);
      await card.dispose();
    });

    test('同一 pet_id 不能重复占用其他槽；写回原槽允许；清空后可写入其他槽', () async {
      final card = await seededCard();
      // 种子：0 号槽 101、1 号槽 102（温暖 45）、2 号槽 104、3 号槽空。
      final dupEmpty = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(3)
              ..u16(102))
            .toBytes(),
      );
      expect(dupEmpty.status, CardStatus.notAllowed);
      final stillEmpty = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[3])).data,
      );
      expect(stillEmpty.used, isFalse);
      expect(stillEmpty.petId, 0);

      // 写入已有其他宠物的槽同样被拒，且目标槽内容保持不变（仍是 104）。
      final dupOccupied = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(2)
              ..u16(102))
            .toBytes(),
      );
      expect(dupOccupied.status, CardStatus.notAllowed);
      final slot2 = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[2])).data,
      );
      expect(slot2.used, isTrue);
      expect(slot2.petId, 104);
      expect(slot2.stage, PetStage.egg);

      // 写回 102 当前所在的 1 号槽：允许，并重置为一颗新蛋（温暖归 0）。
      final rewrite = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(1)
              ..u16(102))
            .toBytes(),
      );
      expect(rewrite.isOk, isTrue);
      final reset = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[1])).data,
      );
      expect(reset.used, isTrue);
      expect(reset.petId, 102);
      expect(reset.stage, PetStage.egg);
      expect(reset.warmth, 0);

      // pet_id=0 清空 1 号槽后再写入 3 号槽应成功。
      final clear = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(1)
              ..u16(0))
            .toBytes(),
      );
      expect(clear.isOk, isTrue);
      final cleared = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[1])).data,
      );
      expect(cleared.used, isFalse);
      expect(cleared.petId, 0);

      final moved = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(3)
              ..u16(102))
            .toBytes(),
      );
      expect(moved.isOk, isTrue);
      final slot3 = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[3])).data,
      );
      expect(slot3.used, isTrue);
      expect(slot3.petId, 102);
      expect(slot3.stage, PetStage.egg);
      await card.dispose();
    });

    test('清空当前出战槽会顺延到其他非空槽并更新 STATE 镜像', () async {
      final card = await seededCard();
      // 当前出战是 0 号槽的 101；清空后应顺延到第一个非空槽（1 号槽的 102）。
      final clear = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(0)
              ..u16(0))
            .toBytes(),
      );
      expect(clear.isOk, isTrue);
      expect(card.currentState.activePetId, 102);
      final slot1 = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[1])).data,
      );
      expect(slot1.active, isTrue);
      await card.dispose();
    });

    test('清空全部宠物后没有 active 槽，喂养被拒；重新放入自动成为出战', () async {
      final card = await seededCard();
      // 种子卡上有 0/1/2 三只宠物，依次清空(清空当前出战会顺延到下一只)。
      for (var slot = 0; slot < 3; slot++) {
        final clear = await card.control(
          ControlOp.petBookSetSlot,
          (ByteWriter()
                ..u8(slot)
                ..u16(0))
              .toBytes(),
        );
        expect(clear.isOk, isTrue);
      }
      expect(card.currentState.activePetId, 0);
      for (var slot = 0; slot < kCardPetSlotCount; slot++) {
        final info = PetBookSlot.fromBytes(
          (await card.control(ControlOp.petBookGet, <int>[slot])).data,
        );
        expect(info.used, isFalse, reason: 'slot $slot 应为空');
        expect(info.active, isFalse, reason: '空槽不能 active (slot $slot)');
      }
      // 固件 points_model_feed 在无出战宠物时返回状态 7(notAllowed)。
      final feed = await card.control(
        ControlOp.feed,
        (ByteWriter()..u32(1700000000)).toBytes(),
      );
      expect(feed.status, CardStatus.notAllowed);
      expect(card.currentState.totalPoints, greaterThan(0));

      // 再写入一只宠物(104 仍在仓库里)：空册没有有效出战槽，新槽自动成为出战。
      final assign = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(3)
              ..u16(104))
          .toBytes(),
      );
      expect(assign.isOk, isTrue);
      final slot3 = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[3])).data,
      );
      expect(slot3.used, isTrue);
      expect(slot3.active, isTrue);
      expect(card.currentState.activePetId, 104);
      await card.dispose();
    });

    test('非法槽位与不在仓库的 petId 被拒绝', () async {
      final card = await seededCard();

      final badSlot = await card.control(
        ControlOp.petBookGet,
        <int>[9],
      );
      expect(badSlot.status, CardStatus.notAllowed);

      final unknownPet = await card.control(
        ControlOp.petBookSetSlot,
        (ByteWriter()
              ..u8(0)
              ..u16(999))
            .toBytes(),
      );
      expect(unknownPet.status, CardStatus.notAllowed);

      final activateEmpty = await card.control(
        ControlOp.petBookSetActive,
        <int>[3],
      );
      expect(activateEmpty.status, CardStatus.notAllowed);
      await card.dispose();
    });

    test('删除仓库宠物会清空引用它的非出战宠物册槽', () async {
      final card = await seededCard();
      // 102 在仓库槽 1 与卡上 1 号槽(非出战；出战是 0 号槽的 101)。
      final before = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[1])).data,
      );
      expect(before.used, isTrue);
      expect(before.petId, 102);

      final del = await card.control(
        ControlOp.petDelete,
        (ByteWriter()..u16(102)).toBytes(),
      );
      expect(del.isOk, isTrue);

      final after = PetBookSlot.fromBytes(
        (await card.control(ControlOp.petBookGet, <int>[1])).data,
      );
      expect(after.used, isFalse);
      expect(after.petId, 0);
      await card.dispose();
    });

    test('TITLE_SET / TITLE_GET 为 26 字节定长 UTF-8 字段', () async {
      final card = await seededCard();

      final empty = await card.control(ControlOp.titleGet, const <int>[]);
      expect(empty.data.length, kCardTitleBytes);
      expect(empty.data.every((b) => b == 0), isTrue);

      final payload = CardTitle.encode('小宝真棒');
      expect(payload.length, kCardTitleBytes);
      final set = await card.control(ControlOp.titleSet, payload);
      expect(set.isOk, isTrue);
      expect(set.data, isEmpty);

      final get = await card.control(ControlOp.titleGet, const <int>[]);
      expect(get.data.length, kCardTitleBytes);
      expect(CardTitle.decode(get.data), '小宝真棒');
      // 前 12 字节是 4 个汉字的 UTF-8，后面补 0。
      expect(get.data.sublist(0, 12), payload.sublist(0, 12));
      expect(get.data.sublist(12).every((b) => b == 0), isTrue);
      await card.dispose();
    });
  });

  group('CardController 宠物书与标题方法', () {
    test('fetchPetBookSlot 读到演示种子，setActive/setSlot 成功', () async {
      final controller = await demoController();

      final first = await controller.fetchPetBookSlot(0);
      expect(first, isNotNull);
      expect(first!.used, isTrue);
      expect(first.active, isTrue);
      expect(first.petId, 101);
      expect(first.stage, PetStage.baby);
      expect(first.warmth, 100);
      expect(first.growthXp, 20);

      final empty = await controller.fetchPetBookSlot(3);
      expect(empty!.used, isFalse);

      expect(await controller.setActivePetSlot(1), isTrue);
      final switched = await controller.fetchPetBookSlot(1);
      expect(switched!.active, isTrue);
      expect(controller.petStage, PetStage.egg);

      // 102 已在 1 号槽；补一只 103 写入空槽 3。
      final imported = await controller.importPet(
        buildPackage(petId: 103, element: PetElement.volt).encode(),
      );
      expect(imported, isNotNull);
      expect(await controller.setPetBookSlot(3, 103), isTrue);
      final assigned = await controller.fetchPetBookSlot(3);
      expect(assigned!.petId, 103);
      expect(assigned.stage, PetStage.egg);

      controller.dispose();
    });

    test('重复写入其他槽被拒并给出可读提示，目标槽保持不变', () async {
      final controller = await demoController();

      // 102 已在 1 号槽，再写入空槽 3 应被拒。
      expect(await controller.setPetBookSlot(3, 102), isFalse);
      expect(controller.lastError, contains('其他卡槽'));
      final slot3 = await controller.fetchPetBookSlot(3);
      expect(slot3!.used, isFalse);
      expect(slot3.petId, 0);

      controller.dispose();
    });

    test('宠物不存在或槽位非法返回状态 7 时，不显示「已在其他卡槽」文案', () async {
      final controller = await demoController();

      // 999 不在仓库里 -> 固件/Mock 统一回状态 7，但不是重复占用。
      expect(await controller.setPetBookSlot(3, 999), isFalse);
      expect(controller.lastError, isNot(contains('其他卡槽')));
      expect(controller.lastError, contains('状态 7'));

      // 非法槽位 9：即使 petId 101 在其他槽，也不能误报成重复占用。
      expect(await controller.setPetBookSlot(9, 101), isFalse);
      expect(controller.lastError, isNot(contains('其他卡槽')));
      expect(controller.lastError, contains('状态 7'));

      // 确实重复时才保留「已在其他卡槽」文案。
      expect(await controller.setPetBookSlot(3, 102), isFalse);
      expect(controller.lastError, contains('其他卡槽'));

      controller.dispose();
    });

    test('标题读写往返；超过 8 个字符被 Controller 拒绝', () async {
      final controller = await demoController();

      expect(await controller.fetchTitle(), '');
      expect(await controller.setTitle('小宝真棒'), isTrue);
      expect(await controller.fetchTitle(), '小宝真棒');

      const nineChars = '一二三四五六七八九';
      expect(nineChars.runes.length, 9);
      expect(await controller.setTitle(nineChars), isFalse);
      expect(controller.lastError, contains('8'));

      // 被拒绝后卡片上仍是旧标题。
      expect(await controller.fetchTitle(), '小宝真棒');

      // 空串可清除（恢复默认由 UI 层回退）。
      expect(await controller.setTitle(''), isTrue);
      expect(await controller.fetchTitle(), '');

      controller.dispose();
    });
  });

  group('覆盖卡上槽位确认规则', () {
    PetBookSlot slotOf({
      required bool used,
      int petId = 0,
      int stage = PetStage.egg,
      int warmth = 0,
      int growthXp = 0,
    }) {
      return PetBookSlot(
        slot: 0,
        used: used,
        active: false,
        petId: petId,
        stage: stage,
        warmth: warmth,
        growthXp: growthXp,
      );
    }

    test('未喂过的蛋也视为占用，覆盖前必须确认', () {
      final freshEgg = slotOf(used: true, petId: 102);
      expect(shouldConfirmBookOverwrite(freshEgg, 104), isTrue);
    });

    test('空槽与同一只宠物不弹确认', () {
      expect(shouldConfirmBookOverwrite(null, 104), isFalse);
      expect(shouldConfirmBookOverwrite(slotOf(used: false), 104), isFalse);
      expect(
        shouldConfirmBookOverwrite(slotOf(used: true, petId: 102), 102),
        isFalse,
      );
    });

    test('已有进度或已破壳的宠物同样需要确认', () {
      expect(
        shouldConfirmBookOverwrite(
          slotOf(used: true, petId: 102, warmth: 45),
          104,
        ),
        isTrue,
      );
      expect(
        shouldConfirmBookOverwrite(
          slotOf(used: true, petId: 101, stage: PetStage.baby, growthXp: 20),
          104,
        ),
        isTrue,
      );
    });
  });
}
