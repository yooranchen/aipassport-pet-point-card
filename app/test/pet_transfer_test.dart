import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/crc32.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/pet_package.dart';
import 'package:points_pet_card/services/pet_assets.dart';
import 'package:points_pet_card/services/pet_transfer.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:points_pet_card/services/card_controller.dart';
import 'package:points_pet_card/services/preferences.dart';

PetPackage buildPackage({
  int petId = 301,
  int element = PetElement.star,
  String name = '星屑小灵',
  int frameCount = 6,
}) {
  final forms = List<PetForm>.generate(
    PetPackage.formCount,
    (stage) => PetForm(
      palette: List<int>.generate(16, (i) => rgbTo565((i * 12) % 256, 200 - i, i * 9)),
      frames: List<Uint8List>.generate(
        frameCount,
        (frame) => Uint8List.fromList(
          List<int>.generate(1152, (i) => (i + stage * 3 + frame * 11) & 0xFF),
        ),
      ),
    ),
  );
  return PetPackage(element: element, petId: petId, name: name, forms: forms);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('.pet 导入校验', () {
    test('合法包通过校验并给出可展示的摘要', () {
      final bytes = buildPackage(petId: 301, name: '星屑小灵').encode();
      final preview = inspectPetBytes(bytes);

      expect(preview.petId, 301);
      expect(preview.element, PetElement.star);
      expect(preview.name, '星屑小灵');
      expect(preview.elementLabel, '星系');
      expect(preview.byteLength, 27840);
      expect(preview.sizeLabel, '27.2 KB');
      expect(preview.totalFrames, 24);
      expect(preview.summary, contains('星屑小灵'));
      expect(preview.summary, contains('#301'));
    });

    test('空文件被拒绝', () {
      expect(
        () => inspectPetBytes(Uint8List(0)),
        throwsA(isA<PetImportException>().having(
          (error) => error.message,
          'message',
          contains('空'),
        )),
      );
    });

    test('过短文件被拒绝', () {
      final bytes = Uint8List.fromList('APET'.codeUnits);
      expect(
        () => inspectPetBytes(bytes),
        throwsA(isA<PetImportException>().having(
          (error) => error.message,
          'message',
          contains('太短'),
        )),
      );
    });

    test('文件头不是 APET 时报「不是 .pet 文件」', () {
      final bytes = buildPackage().encode();
      bytes.setRange(0, 4, 'JPEG'.codeUnits);
      expect(
        () => inspectPetBytes(bytes),
        throwsA(isA<PetImportException>().having(
          (error) => error.message,
          'message',
          contains('APET'),
        )),
      );
    });

    test('声明长度与实际长度不符时报长度错误', () {
      final full = buildPackage().encode();
      final truncated = Uint8List.sublistView(full, 0, full.length - 16);
      expect(
        () => inspectPetBytes(truncated),
        throwsA(isA<PetImportException>().having(
          (error) => error.message,
          'message',
          allOf(contains('校验失败'), contains('长度')),
        )),
      );
    });

    test('payload 被篡改时报 CRC32 错误', () {
      final bytes = buildPackage().encode();
      bytes[PetPackage.headerLength + 100] ^= 0xFF;
      expect(
        () => inspectPetBytes(bytes),
        throwsA(isA<PetImportException>().having(
          (error) => error.message,
          'message',
          contains('CRC32'),
        )),
      );
    });

    test('文件头 CRC 字段被篡改时也能识别', () {
      final bytes = buildPackage().encode();
      final wrongCrc = Crc32.compute(bytes.sublist(PetPackage.headerLength)) ^ 0x1;
      bytes[28] = wrongCrc & 0xFF;
      bytes[29] = (wrongCrc >> 8) & 0xFF;
      bytes[30] = (wrongCrc >> 16) & 0xFF;
      bytes[31] = (wrongCrc >> 24) & 0xFF;
      expect(
        () => inspectPetBytes(bytes),
        throwsA(isA<PetImportException>().having(
          (error) => error.message,
          'message',
          contains('CRC32'),
        )),
      );
    });

    test('超过 512 KB 的包被拒绝（避免写爆卡片分区）', () {
      final big = Uint8List(maxPetPackageBytes + 1);
      big.setRange(0, 4, 'APET'.codeUnits);
      expect(
        () => inspectPetBytes(big),
        throwsA(isA<PetImportException>().having(
          (error) => error.message,
          'message',
          contains('过大'),
        )),
      );
    });

    test('内置 7 只宠物包都能通过导入校验', () async {
      expect(BuiltInPet.all.length, 7);
      for (final pet in BuiltInPet.all) {
        final bytes = await BuiltInPet.loadBytes(pet.asset);
        final preview = inspectPetBytes(bytes);
        expect(preview.petId, pet.petId, reason: pet.asset);
        expect(preview.element, pet.element, reason: pet.asset);
        expect(preview.name, isNotEmpty, reason: pet.asset);
        expect(preview.package.forms.length, PetPackage.formCount);
      }
    });

    test('分享文件名去掉路径与空白，保留中文与编号', () {
      expect(petShareFileName(101, '火羽团雀'), '火羽团雀-101.pet');
      expect(petShareFileName(102, ' 浪花/小鲸 '), '浪花小鲸-102.pet');
      expect(petShareFileName(103, ''), 'pet-103.pet');
    });
  });

  group('演示模式导入写入 MockCard', () {
    testWidgets('导入合法包后进入仓库，坏包只报错不写入', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await AppPrefs.load();
      final controller = CardController(prefs: prefs);
      await tester.runAsync(() async {
        await controller.enterDemoMode();
        await controller.authenticate('1234', name: '妈妈');

        final bytes = buildPackage(petId: 777, name: '测试星星').encode();
        final preview = await controller.importPet(bytes);
        expect(preview, isNotNull);
        expect(preview!.name, '测试星星');
        expect(
          controller.pets.any((pet) => pet.used && pet.petId == 777),
          isTrue,
        );

        final broken = buildPackage(petId: 778).encode();
        broken.setRange(0, 4, 'XXXX'.codeUnits);
        final failed = await controller.importPet(broken);
        expect(failed, isNull);
        expect(controller.lastError, contains('APET'));
        expect(controller.pets.any((pet) => pet.petId == 778), isFalse);

        await controller.disconnect();
      });
    });
  });
}
