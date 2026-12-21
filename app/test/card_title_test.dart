import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/card_title.dart';
import 'package:points_pet_card/core/protocol.dart';

void main() {
  group('CardTitle 字数与 26 字节编码', () {
    test('空标题编码为 26 个 0，解码为空串', () {
      final bytes = CardTitle.encode('');
      expect(bytes.length, kCardTitleBytes);
      expect(bytes.every((b) => b == 0), isTrue);
      expect(CardTitle.decode(bytes), '');
    });

    test('8 个汉字正好 24 字节，补 2 个 0，往返一致', () {
      const title = '一二三四五六七八';
      expect(title.runes.length, 8);
      final bytes = CardTitle.encode(title);
      expect(bytes.length, 26);
      expect(bytes.sublist(0, 24), utf8.encode(title));
      expect(bytes[24], 0);
      expect(bytes[25], 0);
      expect(CardTitle.decode(bytes), title);
    });

    test('9 个汉字按字符截断为 8 个，不按字节切', () {
      const nine = '一二三四五六七八九';
      final clipped = CardTitle.clampChars(nine);
      expect(clipped, '一二三四五六七八');
      expect(clipped.runes.length, 8);

      final bytes = CardTitle.encode(nine);
      expect(bytes.length, 26);
      // 前 24 字节是完整的 8 个汉字，剩余补 0。
      expect(CardTitle.decode(bytes), '一二三四五六七八');
    });

    test('混合中英文也按 Unicode 字符计数（8 个字符）', () {
      const mixed = '小宝ABC123'; // 2 汉字 + 6 字母 = 8
      expect(mixed.runes.length, 8);
      final bytes = CardTitle.encode(mixed);
      expect(bytes.length, 26);
      expect(CardTitle.decode(bytes), mixed);

      const tooMany = '小宝ABC1234'; // 9 字符
      expect(CardTitle.clampChars(tooMany).runes.length, 8);
      expect(CardTitle.clampChars(tooMany), '小宝ABC123');
    });

    test('4 字节 emoji 在 24 字节上限处回退到完整字符，不切半个 UTF-8', () {
      const emoji = '😀😀😀😀😀😀😀😀'; // 8 个 ×4 字节 = 32 字节
      final bytes = CardTitle.encode(emoji);
      expect(bytes.length, 26);

      // 去掉尾部 \0 填充后必须是合法 UTF-8（没有半个多字节字符）。
      var end = bytes.length;
      while (end > 0 && bytes[end - 1] == 0) {
        end--;
      }
      final meaningful = bytes.sublist(0, end);
      expect(() => utf8.decode(meaningful), returnsNormally);
      final decoded = utf8.decode(meaningful);
      expect(decoded.runes.length, 6); // 6×4=24 字节，第 7 个被整体回退
    });

    test('validate：8 字符以内通过，超过返回错误；空串合法（恢复默认）', () {
      expect(CardTitle.validate(null), isNull);
      expect(CardTitle.validate(''), isNull);
      expect(CardTitle.validate('一二三四五六七八'), isNull);
      expect(CardTitle.validate('一二三四五六七八九'), isNotNull);
    });

    test('validate：超过 24 字节被拒绝；encode 预截断到 24 字节字符边界', () {
      // 6 个 emoji(24 B)+ 1 个 ASCII(1 B)= 25 B、7 个字符。
      const over = '😀😀😀😀😀😀A';
      expect(over.runes.length, 7);
      expect(utf8.encode(over).length, 25);
      expect(CardTitle.validate(over), isNotNull);
      expect(CardTitle.validate(over), contains('24'));

      // encode 预截断到 24 B(6 个 emoji)，不产生半个 UTF-8。
      final encoded = CardTitle.encode(over);
      expect(encoded.length, kCardTitleBytes);
      expect(CardTitle.decode(encoded), '😀😀😀😀😀😀');
    });

    test('display：空标题回退默认「我的积分卡」', () {
      expect(CardTitle.display(null), kDefaultCardTitle);
      expect(CardTitle.display(''), kDefaultCardTitle);
      expect(CardTitle.display('小宝的卡'), '小宝的卡');
    });

    test('decode 容忍不足 26 字节与尾部填充', () {
      final short = utf8.encode('你好');
      expect(CardTitle.decode(short), '你好');

      final padded = <int>[...utf8.encode('你好'), 0, 0, 0];
      expect(CardTitle.decode(padded), '你好');
    });
  });
}
