import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/crc32.dart';
import 'package:points_pet_card/core/protocol.dart';

void main() {
  group('CRC32', () {
    test('契约测试向量：crc32("AIPASS1234") == 0x1897cc42', () {
      expect(Crc32.ofString('AIPASS1234'), 0x1897CC42);
    });

    test('第二个契约向量：crc32("AIPASS0000") == 0x8fefe893', () {
      expect(Crc32.ofString('AIPASS0000'), 0x8FEFE893);
    });

    test('与标准 CRC-32/ISO-HDLC 向量一致', () {
      // "123456789" 是 CRC-32 的经典校验值。
      expect(Crc32.ofString('123456789'), 0xCBF43926);
      expect(Crc32.compute(<int>[]), 0);
    });

    test('分段区间计算结果与整体一致', () {
      final data = utf8.encode('AIPASS-3F2A\u0000\u0001\u0002payload');
      expect(Crc32.computeRange(data, 0, data.length), Crc32.compute(data));
      expect(
        Crc32.computeRange(data, 6, data.length),
        Crc32.compute(data.sublist(6)),
      );
    });

    test('pinHash 等于 crc32("AIPASS" + pin)', () {
      expect(Crc32.pinHash('1234'), Crc32.ofString('AIPASS1234'));
      expect(pinHash('1234'), 0x1897CC42);
      expect(isValidPin('1234'), isTrue);
      expect(isValidPin('123'), isFalse);
      expect(isValidPin('12a4'), isFalse);
    });
  });
}
