import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/crc32.dart';
import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/pet_package.dart';
import 'package:points_pet_card/services/pet_assets.dart';

PetPackage buildPackage({
  int petId = 201,
  int element = PetElement.water,
  String name = '测试水灵',
  int frameCount = 6,
}) {
  final forms = List<PetForm>.generate(PetPackage.formCount, (stage) {
    final palette = List<int>.generate(
      16,
      (i) => rgbTo565((i * 16) % 256, (i * 8) % 256, 250 - i * 12),
    );
    final frames = List<Uint8List>.generate(frameCount, (frame) {
      return Uint8List.fromList(
        List<int>.generate(
          PetPackage.frameWidth * PetPackage.frameHeight ~/ 2,
          (i) => (i + stage * 7 + frame * 13) & 0xFF,
        ),
      );
    });
    return PetForm(palette: palette, frames: frames);
  });
  return PetPackage(
    element: element,
    petId: petId,
    name: name,
    forms: forms,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('.pet 打包 / 解析', () {
    test('编码长度 = 32 + 4 × (8 + 32 + 6 × 1152)', () {
      final bytes = buildPackage().encode();
      expect(bytes.length, 27840);
      expect(
        bytes.length,
        PetPackage.headerLength +
            PetPackage.formCount *
                (8 +
                    PetPackage.paletteSize * 2 +
                    6 * PetPackage.frameByteLengthOf(48, 48, 4)),
      );
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'APET');
    });

    test('打包 → 解析往返一致', () {
      final original = buildPackage(petId: 305, element: PetElement.star, name: '星屑小灵');
      final bytes = original.encode();
      final parsed = PetPackage.parse(bytes);

      expect(parsed.formatVersion, original.formatVersion);
      expect(parsed.petId, 305);
      expect(parsed.element, PetElement.star);
      expect(parsed.name, '星屑小灵');
      expect(parsed.forms.length, PetPackage.formCount);

      for (var stage = 0; stage < PetPackage.formCount; stage++) {
        final left = original.form(stage);
        final right = parsed.form(stage);
        expect(right.width, left.width);
        expect(right.height, left.height);
        expect(right.bpp, left.bpp);
        expect(right.palette, left.palette);
        expect(right.frameCount, left.frameCount);
        for (var frame = 0; frame < left.frames.length; frame++) {
          expect(right.frames[frame], left.frames[frame]);
        }
      }
    });

    test('重新编码后字节完全一致（幂等）', () {
      final bytes = buildPackage(petId: 77).encode();
      expect(PetPackage.parse(bytes).encode(), bytes);
    });

    test('头部 CRC 校验：篡改 payload 会被拒绝', () {
      final bytes = buildPackage().encode();
      bytes[bytes.length - 1] = bytes[bytes.length - 1] ^ 0xFF;
      expect(
        () => PetPackage.parse(bytes),
        throwsA(isA<PetFormatException>()),
      );
    });

    test('magic 不正确会被拒绝', () {
      final bytes = buildPackage().encode();
      bytes[0] = 0x42; // 'B'
      expect(() => PetPackage.parse(bytes), throwsA(isA<PetFormatException>()));
    });

    test('文件过短会被拒绝', () {
      expect(
        () => PetPackage.parse(Uint8List.fromList(<int>[1, 2, 3])),
        throwsA(isA<PetFormatException>()),
      );
    });
  });

  group('像素解码', () {
    test('rgbaFrame 输出 48×48×4 字节，索引 0 透明', () {
      final package = buildPackage();
      final rgba = package.rgbaFrame(PetStage.baby, 0);
      expect(rgba.length, 48 * 48 * 4);
      // 测试数据的第一个字节是 stage*7 + frame*13，baby=1 → 0x07，高低 4 位都不是 0；
      // 这里单独构造一帧全 0，验证透明背景。
      final blank = PetPackage(
        element: PetElement.none,
        petId: 1,
        name: '空白',
        forms: List<PetForm>.generate(
          PetPackage.formCount,
          (_) => PetForm(
            palette: List<int>.filled(16, 0xFFFF),
            frames: <Uint8List>[Uint8List(1152)],
          ),
        ),
      );
      final transparent = blank.rgbaFrame(0, 0);
      expect(transparent.sublist(0, 4), <int>[0, 0, 0, 0]);
      final opaque = blank.rgbaFrame(0, 0, transparentBackground: false);
      expect(opaque.sublist(0, 4), <int>[255, 255, 255, 255]);
    });

    test('rgb565 与 rgb888 互转接近', () {
      final value = rgbTo565(255, 0, 0);
      expect(rgb565ToRgb(value), 0xFF0000);
      final blue = rgb565ToRgb(rgbTo565(0, 0, 255));
      expect(blue & 0xFF, 255);
    });
  });

  group('内置 .pet 资源', () {
    test('7 个资源都可解析且长度正确', () async {
      expect(BuiltInPet.all.length, 7);
      for (final pet in BuiltInPet.all) {
        final bytes = await pet.load();
        expect(bytes.length, 27840, reason: '${pet.name} 长度不对');
        final parsed = PetPackage.parse(bytes);
        expect(parsed.petId, pet.petId);
        expect(parsed.element, pet.element);
        expect(parsed.name, pet.name);
        expect(Crc32.compute(bytes), isNot(0));
      }
    });
  });
}
