import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/tx_record.dart';
import 'package:points_pet_card/services/backup/backup_crypto.dart';
import 'package:points_pet_card/services/backup/backup_service.dart';
import 'package:points_pet_card/services/backup/backup_snapshot.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/mock_card.dart';
import 'package:points_pet_card/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

TxRecord record({
  required int index,
  required int delta,
  int reason = Reason.reading,
  int slot = 1,
  int timestamp = 1767192000,
}) =>
    TxRecord(
      index: index,
      timestamp: timestamp,
      delta: delta,
      reasonId: reason,
      meta: (slot & 0x0F) << 4,
    );

/// 造一份「比当前更旧」的快照：3 条流水、99 分。
BackupSnapshot olderSnapshot() => BackupSnapshot(
      cardId: 'AIPASS-DEMO',
      exportedAt: DateTime(2026, 12, 1, 9, 30),
      state: const BackupCardState(
        totalPoints: 99,
        totalEarned: 121,
        writeCount: 3,
        activePetId: 101,
        petElement: PetElement.fire,
        petStage: PetStage.egg,
        warmth: 40,
        growthXp: 0,
        feedCount: 2,
      ),
      history: <TxRecord>[
        record(index: 0, delta: 100, reason: Reason.special, timestamp: 1766700000),
        record(index: 1, delta: -2, reason: Reason.feed, slot: 15, timestamp: 1766800000),
        record(index: 2, delta: 1, reason: Reason.tidy, timestamp: 1766900000),
      ],
    );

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
  TestWidgetsFlutterBinding.ensureInitialized();

  group('偏好设置：备份码', () {
    test('默认备份码回落到家长密码', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await AppPrefs.load();

      await prefs.saveParent(pin: '1234', name: '妈妈');
      expect(prefs.backupCode, '1234');
      expect(prefs.usesParentPinAsBackupCode, isTrue);
      expect(prefs.hasBackupCode, isTrue);
    });

    test('单独设置备份码，可再恢复成家长密码', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await AppPrefs.load();
      await prefs.saveParent(pin: '1234', name: '妈妈');

      await prefs.saveBackupCode('family-2026');
      expect(prefs.backupCode, 'family-2026');
      expect(prefs.usesParentPinAsBackupCode, isFalse);

      await prefs.saveBackupCode('');
      expect(prefs.backupCode, '1234');
      expect(prefs.usesParentPinAsBackupCode, isTrue);
    });

    test('恢复前快照可落本地并可清除', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await AppPrefs.load();
      final at = DateTime(2026, 12, 19, 21, 30);
      await prefs.saveSafetySnapshot('{"version":1}', at);
      expect(prefs.safetySnapshotJson, '{"version":1}');
      expect(prefs.safetySnapshotAt, at);
      await prefs.clearSafetySnapshot();
      expect(prefs.safetySnapshotJson, isNull);
      expect(prefs.safetySnapshotAt, isNull);
    });
  });

  group('快照与加密往返（服务层）', () {
    test('演示卡片快照 + 加密导出 + 解密还原', () async {
      final controller = await demoController();
      final service = BackupService(prefs: controller.prefs, controller: controller);

      final snapshot = service.captureSnapshot();
      expect(snapshot.cardId, 'AIPASS-DEMO');
      expect(snapshot.state.totalPoints, 128);
      expect(snapshot.recordCount, greaterThan(10));
      expect(snapshot.state.feedCount, 0);
      expect(snapshot.state.petStage, PetStage.baby);
      expect(snapshot.state.warmth, 100);

      final bytes = await service.encryptSnapshot(snapshot: snapshot);
      expect(BackupCrypto.looksLikeContainer(bytes), isTrue);
      expect(service.fileNameFor(snapshot), startsWith('AIPASS-DEMO-'));

      final restored = await service.decryptSnapshot(bytes: bytes, code: '1234');
      expect(restored.state.totalPoints, snapshot.state.totalPoints);
      expect(restored.recordCount, snapshot.recordCount);
      expect(restored.history.first.signature, snapshot.history.first.signature);
      expect(restored.state.growthXp, snapshot.state.growthXp);

      controller.dispose();
    });

    test('备份码错误时服务层抛出可读异常', () async {
      final controller = await demoController();
      final service = BackupService(prefs: controller.prefs, controller: controller);
      final bytes = await service.encryptSnapshot(snapshot: service.captureSnapshot());

      await expectLater(
        service.decryptSnapshot(bytes: bytes, code: '9999'),
        throwsA(isA<BackupCodeException>()),
      );
      await expectLater(
        service.decryptSnapshot(bytes: <int>[1, 2, 3], code: '1234'),
        throwsA(isA<BackupServiceException>().having(
          (error) => error.message,
          'message',
          contains('.apbk'),
        )),
      );
      controller.dispose();
    });

    test('未连接卡片时不能生成快照', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await AppPrefs.load();
      final controller = CardController(prefs: prefs);
      final service = BackupService(prefs: prefs, controller: controller);

      expect(
        () => service.captureSnapshot(),
        throwsA(isA<BackupServiceException>().having(
          (error) => error.message,
          'message',
          contains('请先连接卡片'),
        )),
      );
      controller.dispose();
    });
  });

  group('恢复预览', () {
    test('本机更新时提示会回退', () async {
      final controller = await demoController();
      final service = BackupService(prefs: controller.prefs, controller: controller);
      final preview = service.previewOf(olderSnapshot());

      expect(preview.isRollback, isTrue);
      expect(preview.warning, contains('本机数据更新'));
      expect(preview.warning, contains('回退'));
      expect(preview.summary, contains('备份时间：2026年12月1日 09:30'));
      expect(preview.summary, contains('总分：99 分'));
      expect(preview.summary, contains('流水：3 条'));
      expect(preview.summary, contains('宠物阶段：蛋'));
      controller.dispose();
    });

    test('备份比本机新时不告警', () async {
      final controller = await demoController();
      final service = BackupService(prefs: controller.prefs, controller: controller);
      final fresh = BackupSnapshot.fromCard(
        cardId: controller.cardId,
        state: controller.cardState!.copyWith(
          totalPoints: 400,
          writeCount: controller.cardState!.writeCount + 5,
        ),
        history: controller.history,
      );
      final preview = service.previewOf(fresh);
      expect(preview.isRollback, isFalse);
      expect(preview.isForward, isTrue);
      expect(preview.warning, contains('备份比本机新'));
      controller.dispose();
    });
  });

  group('恢复安全保护与写回', () {
    test('恢复前留快照，可回退；本地也留了一份', () async {
      final controller = await demoController();
      final service = BackupService(prefs: controller.prefs, controller: controller);
      final before = service.captureSnapshot();

      await service.captureSafetySnapshot();
      expect(service.safetySnapshot, isNotNull);
      expect(service.safetySnapshot!.state.totalPoints, before.state.totalPoints);

      // 换成别的数据（模拟恢复了一份更旧/别的备份）
      await service.applySnapshot(olderSnapshot());
      expect(controller.totalPoints, 99);
      expect(controller.history.length, 3);

      // 回退
      final safety = service.safetySnapshot!;
      await service.applySnapshot(safety);
      expect(controller.totalPoints, before.state.totalPoints);
      expect(controller.history.length, before.recordCount);

      // 新建一个服务实例（模拟重启 App）也能从本地读到
      final reopened = BackupService(prefs: controller.prefs, controller: controller);
      expect(reopened.safetySnapshot, isNotNull);

      await reopened.clearSafetySnapshot();
      expect(reopened.safetySnapshot, isNull);
      expect(controller.prefs.safetySnapshotJson, isNull);
      controller.dispose();
    });

    test('卡片未开重置窗口时写回失败，提示长按上键 5 秒', () async {
      final controller = await demoController();
      final service = BackupService(prefs: controller.prefs, controller: controller);

      final ok = await service.writeBackToCard();
      expect(ok, isFalse);
      expect(controller.lastError, contains('长按上键 5 秒'));
      controller.dispose();
    });

    test('打开重置窗口后写回成功，卡片状态与流水一致', () async {
      final controller = await demoController();
      final service = BackupService(prefs: controller.prefs, controller: controller);

      final mock = controller.transport as MockCard;
      mock.openResetWindow(window: const Duration(minutes: 5));

      await service.applySnapshot(olderSnapshot());
      final ok = await service.writeBackToCard();
      expect(ok, isTrue, reason: controller.lastError ?? '');

      expect(mock.currentState.totalPoints, 99);
      expect(mock.currentState.writeCount, 3);
      expect(mock.ledger.length, 3);
      expect(mock.ledger.first.delta, 100);
      // 写回后 App 内存态与卡片一致
      expect(controller.totalPoints, 99);
      expect(controller.history.length, 3);
      controller.dispose();
    });

    test('写回卡片：MockCard 整卡恢复会重排索引并拒绝非法数据', () async {
      final card = MockCard(latency: Duration.zero, seed: false);
      await card.connect();
      await card.startNotifications();

      await card.restoreToCard(
        totalPoints: 42,
        totalEarned: 50,
        writeCount: 3,
        activePetId: 101,
        petElement: PetElement.fire,
        petStage: PetStage.egg,
        warmth: 40,
        growthXp: 0,
        feedCount: 2,
        records: <TxRecord>[
          record(index: 5, delta: 10),
          record(index: 9, delta: -2, reason: Reason.feed, slot: 15),
          record(index: 12, delta: 2),
        ],
      );

      expect(card.currentState.totalPoints, 42);
      expect(card.currentState.writeCount, 3);
      expect(card.ledger.map((r) => r.index).toList(), <int>[0, 1, 2]);
      expect(card.currentState.petStage, PetStage.egg);

      await expectLater(
        card.restoreToCard(
          totalPoints: 1,
          totalEarned: 1,
          writeCount: 1,
          activePetId: 0,
          petElement: 0,
          petStage: 7,
          warmth: 0,
          growthXp: 0,
          feedCount: 0,
          records: const <TxRecord>[],
        ),
        throwsA(isA<Object>()),
      );
      await card.dispose();
    });
  });
}
