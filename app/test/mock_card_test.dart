import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/bytes.dart';
import 'package:points_pet_card/core/crc32.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/pet_package.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/card_transport.dart';
import 'package:points_pet_card/services/mock_card.dart';

List<int> bindPayload(String pin, String name) =>
    (ByteWriter()..u32(Crc32.pinHash(pin))..fixedString(name, 6)).toBytes();

List<int> authPayload(String pin, String name) => bindPayload(pin, name);

List<int> authWithSlotPayload(
  String pin,
  String name,
  int knownSlot, {
  bool registerNew = false,
}) =>
    (ByteWriter()
          ..u32(Crc32.pinHash(pin))
          ..fixedString(name, 6)
          ..u8(registerNew ? 1 : 0)
          ..u8(knownSlot))
        .toBytes();

List<int> addPayload({
  required int seq,
  required int delta,
  int reason = Reason.sleep,
  int ts = 1700000000,
}) =>
    (ByteWriter()
          ..u16(seq)
          ..i16(delta)
          ..u8(reason)
          ..u32(ts))
        .toBytes();

Future<MockCard> newCard({
  bool seed = false,
  String deviceName = '小宝的积分卡',
}) async {
  final card = MockCard(
    deviceName: deviceName,
    latency: Duration.zero,
    seed: seed,
  );
  await card.connect();
  await card.startNotifications();
  return card;
}

/// 模拟真实固件流程：未绑定卡先 BIND 建家长槽，再用同一组凭据和
/// BIND 返回的槽位补发 AUTH（register_new=0），AUTH 成功后才进入已鉴权态。
Future<void> bindAndAuth(
  MockCard card, {
  String pin = '1234',
  String name = '妈妈',
}) async {
  final bind = await card.control(ControlOp.bind, bindPayload(pin, name));
  expect(bind.isOk, isTrue, reason: 'BIND 应成功');
  final auth = await card.control(
    ControlOp.auth,
    authWithSlotPayload(pin, name, bind.data[0]),
  );
  expect(auth.isOk, isTrue, reason: 'BIND 后补发 AUTH 应成功');
}

/// 给空仓库的测试卡准备一只出战宠物（上传 + 旧版 0x07 SET_PET）。
Future<void> activatePet(
  MockCard card, {
  int petId = 401,
  int element = PetElement.fire,
}) async {
  await card.uploadPet(buildPackage(petId: petId, element: element).encode());
  final set = await card.control(
    ControlOp.setPet,
    (ByteWriter()..u16(petId)).toBytes(),
  );
  expect(set.isOk, isTrue, reason: 'SET_PET 应成功');
}

PetPackage buildPackage({int petId = 401, int element = PetElement.fire}) {
  return PetPackage(
    element: element,
    petId: petId,
    name: '测试火苗',
    forms: List<PetForm>.generate(
      PetPackage.formCount,
      (stage) => PetForm(
        palette: List<int>.generate(16, (i) => i * 0x0842 & 0xFFFF),
        frames: List<Uint8List>.generate(
          6,
          (frame) => Uint8List.fromList(
            List<int>.generate(1152, (i) => (i * (stage + 1) + frame) & 0xFF),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('MockCard 绑定与鉴权', () {
    test('未绑定卡片用 BIND 建立管理员槽位', () async {
      final card = await newCard();
      expect(card.currentState.isBound, isFalse);

      final response = await card.control(
        ControlOp.bind,
        bindPayload('1234', '妈妈'),
      );
      expect(response.isOk, isTrue);
      expect(response.data[0], 1); // 槽位 1
      expect(response.data[1], ParentRole.admin);
      expect(card.parentNames[1], '妈妈');
      // BIND 只建立家长绑定，不建立鉴权会话（与固件 points_model_bind 一致）。
      expect(card.currentState.isBound, isTrue);
      expect(card.currentState.isAuthenticated, isFalse);
      final blocked = await card.control(
        ControlOp.add,
        addPayload(seq: 1, delta: 2),
      );
      expect(blocked.status, CardStatus.unauthenticated);

      // 客户端须用 known_slot=1 补发 AUTH，才进入已鉴权会话。
      final auth = await card.control(
        ControlOp.auth,
        authWithSlotPayload('1234', '妈妈', 1),
      );
      expect(auth.isOk, isTrue);
      expect(auth.data, <int>[1, ParentRole.admin]);
      expect(card.currentState.isAuthenticated, isTrue);
      final allowed = await card.control(
        ControlOp.add,
        addPayload(seq: 1, delta: 2),
      );
      expect(allowed.isOk, isTrue);
      await card.dispose();
    });

    test('已绑定后用 AUTH 鉴权，密码错误返回 wrongPin', () async {
      final card = await newCard();
      await card.control(ControlOp.bind, bindPayload('1234', '妈妈'));

      final wrong = await card.control(
        ControlOp.auth,
        authPayload('0000', '爸爸'),
      );
      expect(wrong.status, CardStatus.wrongPin);
      expect(wrong.isOk, isFalse);

      // 10 字节旧形态 AUTH(无 flags/known_slot)按 PIN 匹配原槽并改名，
      // 与固件一致：返回原槽 1、原角色 admin，不因称呼不同另分配槽 2。
      final right = await card.control(
        ControlOp.auth,
        authPayload('1234', '爸爸'),
      );
      expect(right.isOk, isTrue);
      expect(right.data, <int>[1, ParentRole.admin]);
      expect(card.parentNames.length, 1);
      expect(card.parentNames[1], '爸爸');
      expect(card.parentNames.containsKey(2), isFalse);
      await card.dispose();
    });

    test('旧 10 字节 AUTH 用同 PIN 的成员账号登录：原槽、原角色、只改名', () async {
      final card = await newCard();
      await card.control(ControlOp.bind, bindPayload('1234', '妈妈'));
      final second =
          await card.control(ControlOp.bind, bindPayload('5678', '爸爸'));
      expect(second.data, <int>[2, ParentRole.member]);

      final auth = await card.control(
        ControlOp.auth,
        authPayload('5678', '老爹'),
      );
      expect(auth.isOk, isTrue);
      expect(auth.data, <int>[2, ParentRole.member]);
      expect(card.parentNames.length, 2);
      expect(card.parentNames[2], '老爹');
      expect(card.parentNames.containsKey(3), isFalse);
      await card.dispose();
    });

    test('已鉴权连接上 BIND 新家长不掉会话（固件 bind 不改 auth_slot）', () async {
      final card = await newCard();
      await card.control(ControlOp.bind, bindPayload('1234', '妈妈'));
      final auth = await card.control(
        ControlOp.auth,
        authWithSlotPayload('1234', '妈妈', 1),
      );
      expect(auth.isOk, isTrue);
      expect(card.currentState.isAuthenticated, isTrue);

      final second = await card.control(
        ControlOp.bind,
        bindPayload('5678', '爸爸'),
      );
      expect(second.isOk, isTrue);
      expect(second.data, <int>[2, ParentRole.member]);
      expect(card.currentState.isAuthenticated, isTrue);
      final allowed = await card.control(
        ControlOp.add,
        addPayload(seq: 1, delta: 2),
      );
      expect(allowed.isOk, isTrue);
      await card.dispose();
    });

    test('未绑定卡 AUTH 失败按 PIN 错误计数，连续 5 次锁定', () async {
      final card = await newCard();
      for (var i = 0; i < 4; i++) {
        final response =
            await card.control(ControlOp.auth, authPayload('1234', '妈妈'));
        expect(response.status, CardStatus.wrongPin);
      }
      final fifth =
          await card.control(ControlOp.auth, authPayload('1234', '妈妈'));
      expect(fifth.status, CardStatus.locked);
      await card.dispose();
    });

    test('register_new 满槽 NO_SPACE 不提前清零 PIN 失败计数', () async {
      final card = await newCard();
      for (var i = 0; i < kParentSlotCount; i++) {
        final response = await card.control(
          ControlOp.bind,
          bindPayload('${1000 + i}', '家长$i'),
        );
        expect(response.isOk, isTrue);
      }
      for (var i = 0; i < 4; i++) {
        final response =
            await card.control(ControlOp.auth, authPayload('9999', '错'));
        expect(response.status, CardStatus.wrongPin);
      }
      // 满槽时 register_new 返回 NO_SPACE，但不得清除前面累计的 4 次失败。
      final noSpace = await card.control(
        ControlOp.auth,
        authWithSlotPayload('1000', '家长0', 0, registerNew: true),
      );
      expect(noSpace.status, CardStatus.noSpace);
      // 第 5 次错误应触发锁定；若 NO_SPACE 提前清零计数，这里只会是 wrongPin。
      final fifth =
          await card.control(ControlOp.auth, authPayload('9999', '错'));
      expect(fifth.status, CardStatus.locked);
      await card.dispose();
    });

    test('同一 PIN 重复 BIND 只改名并返回原槽位/角色，不建立鉴权', () async {
      final card = await newCard();
      final first = await card.control(
        ControlOp.bind,
        bindPayload('1234', '妈妈'),
      );
      expect(first.isOk, isTrue);
      expect(first.data, <int>[1, ParentRole.admin]);

      final again = await card.control(
        ControlOp.bind,
        bindPayload('1234', '爸爸'),
      );
      expect(again.isOk, isTrue);
      expect(again.data, <int>[1, ParentRole.admin]);
      expect(card.parentNames.length, 1);
      expect(card.parentNames[1], '爸爸');
      expect(card.parentNames.containsKey(2), isFalse);
      // 重复 BIND 仍不建立鉴权会话。
      expect(card.currentState.isBound, isTrue);
      expect(card.currentState.isAuthenticated, isFalse);
      await card.dispose();
    });

    test('已绑定后新 PIN BIND 分配空槽且角色为 member', () async {
      final card = await newCard();
      final first = await card.control(
        ControlOp.bind,
        bindPayload('1234', '妈妈'),
      );
      expect(first.data, <int>[1, ParentRole.admin]);

      final second = await card.control(
        ControlOp.bind,
        bindPayload('5678', '爸爸'),
      );
      expect(second.isOk, isTrue);
      expect(second.data, <int>[2, ParentRole.member]);
      expect(card.parentNames[2], '爸爸');
      expect(card.currentState.isAuthenticated, isFalse);

      // 新 PIN 后续可以用 AUTH 登录并得到 member 角色。
      final auth = await card.control(
        ControlOp.auth,
        authWithSlotPayload('5678', '爸爸', 2),
      );
      expect(auth.isOk, isTrue);
      expect(auth.data, <int>[2, ParentRole.member]);
      expect(card.currentState.isAuthenticated, isTrue);
      await card.dispose();
    });

    test('家长槽位已满时再 BIND 新 PIN 返回 noSpace', () async {
      final card = await newCard();
      for (var i = 0; i < kParentSlotCount; i++) {
        final response = await card.control(
          ControlOp.bind,
          bindPayload('${1000 + i}', '家长$i'),
        );
        expect(response.isOk, isTrue);
        expect(
          response.data[1],
          i == 0 ? ParentRole.admin : ParentRole.member,
        );
      }
      expect(card.parentNames.length, kParentSlotCount);

      final overflow = await card.control(
        ControlOp.bind,
        bindPayload('9999', '多余'),
      );
      expect(overflow.status, CardStatus.noSpace);
      expect(card.parentNames.length, kParentSlotCount);
      await card.dispose();
    });

    test('11 字节 AUTH(只有 flags、无 known_slot)也会读取 register flags', () async {
      final card = await newCard();
      await card.control(ControlOp.bind, bindPayload('1234', '妈妈'));

      final payload = (ByteWriter()
            ..u32(Crc32.pinHash('1234'))
            ..fixedString('妈妈', 6)
            ..u8(1))
          .toBytes();
      expect(payload.length, 11);

      final auth = await card.control(ControlOp.auth, payload);
      expect(auth.isOk, isTrue);
      // register_new=1 必须生效：即使称呼与槽 1 相同，也应新分配槽 2(member)，
      // 而不是因缺 known_slot 忽略 flags 直接登录槽 1。
      expect(auth.data, <int>[2, ParentRole.member]);
      expect(card.parentNames.length, 2);
      expect(card.currentState.isAuthenticated, isTrue);
      await card.dispose();
    });

    test('连续 5 次密码错误会锁定 60 秒', () async {
      var now = DateTime(2026, 1, 1, 9);
      final card = MockCard(latency: Duration.zero, clock: () => now);
      await card.connect();
      await card.control(ControlOp.bind, bindPayload('1234', '妈妈'));

      for (var i = 0; i < 4; i++) {
        final response =
            await card.control(ControlOp.auth, authPayload('9999', '爸爸'));
        expect(response.status, CardStatus.wrongPin);
      }
      // 第 5 次错误直接进入锁定状态
      final fifth =
          await card.control(ControlOp.auth, authPayload('9999', '爸爸'));
      expect(fifth.status, CardStatus.locked);
      final locked =
          await card.control(ControlOp.auth, authPayload('1234', '妈妈'));
      expect(locked.status, CardStatus.locked);

      // 60 秒后解锁
      now = now.add(const Duration(seconds: 61));
      final unlocked =
          await card.control(ControlOp.auth, authPayload('1234', '妈妈'));
      expect(unlocked.isOk, isTrue);
      await card.dispose();
    });

    test('未鉴权时加分被拒绝', () async {
      final card = await newCard();
      final response = await card.control(
        ControlOp.add,
        addPayload(seq: 1, delta: 2),
      );
      expect(response.status, CardStatus.unauthenticated);
      await card.dispose();
    });
  });

  group('MockCard 加分', () {
    test('加分返回最新总分与写入次数', () async {
      final card = await newCard();
      await bindAndAuth(card);

      final response = await card.control(
        ControlOp.add,
        addPayload(seq: 1, delta: 3, reason: Reason.homework),
      );
      expect(response.isOk, isTrue);
      final reader = response.reader;
      expect(reader.i32(), 3);
      expect(reader.u32(), 1);
      expect(card.currentState.totalPoints, 3);
      expect(card.currentState.totalEarned, 3);
      expect(card.ledger.length, 1);
      expect(card.ledger.first.reasonId, Reason.homework);
      expect(card.ledger.first.parentSlot, 1);
      await card.dispose();
    });

    test('client_seq 幂等：同一序号的重复请求不重复记账', () async {
      final card = await newCard();
      await bindAndAuth(card);

      final first = await card.control(
        ControlOp.add,
        addPayload(seq: 7, delta: 2),
      );
      final second = await card.control(
        ControlOp.add,
        addPayload(seq: 7, delta: 2),
      );

      expect(first.reader.i32(), 2);
      expect(second.reader.i32(), 2);
      expect(card.currentState.totalPoints, 2);
      expect(card.currentState.writeCount, 1);
      expect(card.ledger.length, 1);
      await card.dispose();
    });

    test('扣分不能把总分扣成负数', () async {
      final card = await newCard();
      await bindAndAuth(card);

      final response = await card.control(
        ControlOp.add,
        addPayload(seq: 2, delta: -10, reason: Reason.reward),
      );
      expect(response.status, CardStatus.insufficientPoints);
      expect(card.currentState.totalPoints, 0);

      await card.control(ControlOp.add, addPayload(seq: 3, delta: 5));
      final ok = await card.control(
        ControlOp.add,
        addPayload(seq: 4, delta: -3, reason: Reason.reward),
      );
      expect(ok.isOk, isTrue);
      expect(card.currentState.totalPoints, 2);
      expect(card.currentState.totalEarned, 5);
      await card.dispose();
    });

    test('流水按 index 递增，超过 480 条后滚动丢弃最旧记录', () async {
      final card = await newCard();
      await bindAndAuth(card);
      for (var i = 1; i <= kHistoryCapacity + 20; i++) {
        final response = await card.control(
          ControlOp.add,
          addPayload(seq: i, delta: 1, ts: 1700000000 + i),
        );
        expect(response.isOk, isTrue);
      }
      expect(card.ledger.length, kHistoryCapacity);
      expect(card.ledger.last.index, kHistoryCapacity + 20);
      expect(card.ledger.first.index, 21);
      await card.dispose();
    });
  });

  group('MockCard 喂养与进化', () {
    test('蛋 → 幼体：20 次喂养（每次 5 XP / 扣 5 分）后进化', () async {
      final card = await newCard();
      await bindAndAuth(card);
      await activatePet(card);
      await card.control(ControlOp.add, addPayload(seq: 1, delta: 200));

      expect(card.currentState.petStage, PetStage.egg);
      for (var i = 0; i < 19; i++) {
        final response = await card.control(
          ControlOp.feed,
          (ByteWriter()..u32(1700000000 + i)).toBytes(),
        );
        expect(response.isOk, isTrue);
      }
      expect(card.currentState.petStage, PetStage.egg);
      expect(card.currentState.growthXp, 95);
      expect(card.currentState.totalPoints, 105);

      final evolved = await card.control(
        ControlOp.feed,
        (ByteWriter()..u32(1700000100)).toBytes(),
      );
      expect(evolved.isOk, isTrue);
      final reader = evolved.reader;
      expect(reader.i32(), 100); // 200 - 20×5
      expect(reader.u8(), PetStage.baby);
      expect(reader.u16(), 0);
      expect(card.currentState.petStage, PetStage.baby);
      await card.dispose();
    });

    test('喂养记录以 slot=15 写入流水，且不计入家长统计', () async {
      final card = await newCard();
      await bindAndAuth(card);
      await activatePet(card);
      await card.control(ControlOp.add, addPayload(seq: 1, delta: 5));
      await card.control(ControlOp.feed, (ByteWriter()..u32(1)).toBytes());

      final feedRecord = card.ledger.last;
      expect(feedRecord.isFeed, isTrue);
      expect(feedRecord.delta, -5);
      expect(feedRecord.reasonId, Reason.feed);
      await card.dispose();
    });

    test('积分不足时喂养失败', () async {
      final card = await newCard();
      await bindAndAuth(card);
      await activatePet(card);
      final response =
          await card.control(ControlOp.feed, (ByteWriter()..u32(1)).toBytes());
      expect(response.status, CardStatus.insufficientPoints);
      await card.dispose();
    });

    test('进阶体不能再喂养', () async {
      final card = await newCard();
      await bindAndAuth(card);
      await activatePet(card);
      await card.control(ControlOp.add, addPayload(seq: 1, delta: 400));
      var guard = 0;
      while (card.currentState.petStage < PetStage.advanced && guard < 200) {
        final response =
            await card.control(ControlOp.feed, (ByteWriter()..u32(1)).toBytes());
        expect(response.isOk, isTrue);
        guard++;
      }
      expect(card.currentState.petStage, PetStage.advanced);
      final blocked =
          await card.control(ControlOp.feed, (ByteWriter()..u32(1)).toBytes());
      expect(blocked.status, CardStatus.notAllowed);
      await card.dispose();
    });
  });

  group('MockCard 宠物仓库', () {
    test('上传 .pet 占用槽位、可切换、不能删除当前宠物', () async {
      final card = await newCard();
      await bindAndAuth(card);

      final package = buildPackage();
      final result = await card.uploadPet(package.encode());
      expect(result.petId, 401);
      expect(result.slot, 0);
      expect(
        card.petSlotInfos.where((slot) => slot.used).length,
        1,
      );
      expect(card.petSlotInfos.first.name, '测试火苗');

      final set =
          await card.control(ControlOp.setPet, (ByteWriter()..u16(401)).toBytes());
      expect(set.isOk, isTrue);
      expect(card.currentState.activePetId, 401);
      expect(card.currentState.petElement, PetElement.fire);
      expect(card.currentState.petStage, PetStage.egg);

      final blocked = await card.control(
        ControlOp.petDelete,
        (ByteWriter()..u16(401)).toBytes(),
      );
      expect(blocked.status, CardStatus.notAllowed);
      await card.dispose();
    });

    test('上传损坏的包会被拒绝（payload CRC 校验）', () async {
      final card = await newCard();
      await bindAndAuth(card);
      final bytes = buildPackage(petId: 402).encode();
      // 在 payload 中间改一个字节：长度不变，但 payload_crc 不匹配
      final broken = Uint8List.fromList(bytes);
      broken[PetPackage.headerLength + 40] ^= 0xFF;
      await expectLater(
        card.uploadPet(broken),
        throwsA(isA<PetFormatException>()),
      );
      expect(card.petSlotInfos.where((slot) => slot.used), isEmpty);
      await card.dispose();
    });

    test('BEGIN 携带 payload CRC：改文件头字节不影响上传', () async {
      final card = await newCard();
      await bindAndAuth(card);

      final a = buildPackage(petId: 420).encode();
      // 仅改 32 B 文件头里的 name 字段(偏移 8)一个字节:payload 完全不变,
      // 因此 payload CRC 不变,整包 CRC 会变。
      final b = Uint8List.fromList(a);
      b[8] ^= 0x01;
      expect(PetPackage.payloadCrc32(a), PetPackage.payloadCrc32(b));
      expect(Crc32.compute(a), isNot(Crc32.compute(b)));

      // 若 BEGIN 误发整包 CRC,COMMIT 会按 payload CRC 校验失败;这里应成功。
      final result = await card.uploadPet(b);
      expect(result.petId, 420);
      expect(card.petSlotInfos.where((slot) => slot.used).length, 1);
      await card.dispose();
    });

    test('多个宠物占多个槽位，删除非当前宠物可释放槽位', () async {
      final card = await newCard();
      await bindAndAuth(card);
      await card.uploadPet(buildPackage(petId: 411).encode());
      await card.uploadPet(
        buildPackage(petId: 412, element: PetElement.water).encode(),
      );
      expect(card.petSlotInfos.where((slot) => slot.used).length, 2);

      await card.control(
        ControlOp.setPet,
        (ByteWriter()..u16(411)).toBytes(),
      );
      await card.deletePet(412);
      final used = card.petSlotInfos.where((slot) => slot.used).toList();
      expect(used.length, 1);
      expect(used.single.petId, 411);
      await card.dispose();
    });
  });

  group('MockCard 同步与复位', () {
    test('syncHistory 增量返回 index ≥ sinceCount 的记录', () async {
      final card = await newCard();
      await bindAndAuth(card);
      for (var i = 1; i <= 3; i++) {
        await card.control(ControlOp.add, addPayload(seq: i, delta: 1, ts: i));
      }
      expect((await card.syncHistory(0)).length, 3);
      expect((await card.syncHistory(2)).map((r) => r.index).toList(), <int>[2, 3]);
      await card.dispose();
    });

    test('RESET_BIND 只在窗口内允许', () async {
      var now = DateTime(2026, 1, 1, 9);
      final card = MockCard(latency: Duration.zero, clock: () => now);
      await card.connect();
      await card.control(ControlOp.bind, bindPayload('1234', '妈妈'));

      final blocked = await card.control(ControlOp.resetBind, const <int>[]);
      expect(blocked.status, CardStatus.notAllowed);

      card.openResetWindow(window: const Duration(seconds: 30));
      now = now.add(const Duration(seconds: 10));
      final ok = await card.control(ControlOp.resetBind, const <int>[]);
      expect(ok.isOk, isTrue);
      expect(card.currentState.isBound, isFalse);
      await card.dispose();
    });

    test('忘记密码重置后积分保留，可用新密码重新绑定', () async {
      final card = await newCard();
      await bindAndAuth(card);
      await card.control(ControlOp.add, addPayload(seq: 1, delta: 8));
      final oldAuth = await card.control(ControlOp.auth, authPayload('1234', '妈妈'));
      expect(oldAuth.isOk, isTrue);

      card.openResetWindow();
      final reset = await card.control(ControlOp.resetBind, const <int>[]);
      expect(reset.isOk, isTrue);
      expect(card.currentState.isBound, isFalse);
      expect(card.currentState.totalPoints, 8);

      final rebind =
          await card.control(ControlOp.bind, bindPayload('5678', '爸爸'));
      expect(rebind.isOk, isTrue);
      expect(rebind.data, <int>[1, ParentRole.admin]);
      final oldPin = await card.control(ControlOp.auth, authPayload('1234', '妈妈'));
      expect(oldPin.status, CardStatus.wrongPin);
      final newPin = await card.control(ControlOp.auth, authPayload('5678', '爸爸'));
      expect(newPin.isOk, isTrue);
      expect(card.currentState.totalPoints, 8);
      await card.dispose();
    });

    test('整卡恢复：未绑定可直接恢复，已绑定需重置窗口且保留家长', () async {
      final card = await newCard();
      final records = <TxRecord>[
        const TxRecord(index: 0, timestamp: 1700000001, delta: 10, reasonId: 0x03, meta: 0x10),
        const TxRecord(index: 1, timestamp: 1700000002, delta: -2, reasonId: 0x20, meta: 0x1F),
      ];
      await card.restoreToCard(
        totalPoints: 8,
        totalEarned: 10,
        writeCount: 2,
        activePetId: 101,
        petElement: PetElement.fire,
        petStage: PetStage.baby,
        warmth: 100,
        growthXp: 20,
        feedCount: 0,
        records: records,
      );
      expect(card.currentState.totalPoints, 8);
      expect(card.currentState.activePetId, 101);
      expect(card.ledger.length, 2);

      await card.control(ControlOp.bind, bindPayload('1234', '妈妈'));
      await expectLater(
        card.restoreToCard(
          totalPoints: 99,
          totalEarned: 99,
          writeCount: 0,
          activePetId: 102,
          petElement: PetElement.water,
          petStage: PetStage.egg,
          warmth: 0,
          growthXp: 0,
          feedCount: 0,
          records: const <TxRecord>[],
        ),
        throwsA(isA<CardException>()),
      );

      card.openResetWindow();
      await card.restoreToCard(
        totalPoints: 99,
        totalEarned: 99,
        writeCount: 0,
        activePetId: 102,
        petElement: PetElement.water,
        petStage: PetStage.egg,
        warmth: 0,
        growthXp: 0,
        feedCount: 0,
        records: const <TxRecord>[],
      );
      expect(card.currentState.totalPoints, 99);
      expect(card.parentNames[1], '妈妈');
      await card.dispose();
    });
  });
}
