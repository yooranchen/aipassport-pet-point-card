import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/services/backup/backup_crypto.dart';

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final salt = List<int>.generate(16, (i) => i);
  final plain = Uint8List.fromList(utf8.encode('{"card_id":"AIPASS-3F2A","n":128}'));

  group('密钥派生', () {
    test('PBKDF2-HMAC-SHA256 / 100000 次 / 32 B 与参考实现一致', () async {
      final key = await BackupCrypto.deriveKey('1234', salt);
      expect(key.length, 32);
      // 参考向量：python3 hashlib.pbkdf2_hmac('sha256', b'1234', bytes(range(16)), 100000, 32)
      expect(hex(key), '869e6c8350c5beb0acc399fbaac3b60d220433896b26a647734d0d8f1586e1fa');
    });

    test('换 salt 会得到不同密钥', () async {
      final a = await BackupCrypto.deriveKey('1234', salt);
      final b = await BackupCrypto.deriveKey('1234', List<int>.generate(16, (i) => 255 - i));
      expect(hex(a), isNot(hex(b)));
    });

    test('空备份码直接拒绝', () async {
      await expectLater(
        BackupCrypto.deriveKey('  ', salt),
        throwsA(isA<BackupCodeException>()),
      );
    });
  });

  group('AES-256-GCM 容器', () {
    test('加密 - 解密 往返一致，且头部结构符合 APBK1 规范', () async {
      final container = await BackupCrypto.encrypt(code: '1234', plaintext: plain);
      expect(container.length, BackupCrypto.headerLength + plain.length + 16);
      expect(utf8.decode(container.sublist(0, 5)), 'APBK1');
      expect(BackupCrypto.looksLikeContainer(container), isTrue);
      expect(container.sublist(5, 21), isNot(everyElement(0)));

      final clear = await BackupCrypto.decrypt(code: '1234', container: container);
      expect(utf8.decode(clear), utf8.decode(plain));
    });

    test('每次加密的 salt 与 nonce 都随机', () async {
      final a = await BackupCrypto.encrypt(code: '1234', plaintext: plain);
      final b = await BackupCrypto.encrypt(code: '1234', plaintext: plain);
      expect(a.sublist(5, 21), isNot(b.sublist(5, 21)));
      expect(a.sublist(21, 33), isNot(b.sublist(21, 33)));
      expect(a.sublist(33), isNot(b.sublist(33)));
    });

    test('固定 salt/nonce 时密文可复现（容器格式稳定）', () async {
      final nonce = List<int>.generate(12, (i) => 200 + i);
      final a = await BackupCrypto.encrypt(
        code: '1234',
        plaintext: plain,
        salt: salt,
        nonce: nonce,
      );
      final b = await BackupCrypto.encrypt(
        code: '1234',
        plaintext: plain,
        salt: salt,
        nonce: nonce,
      );
      expect(hex(a), hex(b));
    });

    test('备份码错误 → BackupCodeException，不返回脏数据', () async {
      final container = await BackupCrypto.encrypt(code: '1234', plaintext: plain);
      await expectLater(
        BackupCrypto.decrypt(code: '1235', container: container),
        throwsA(isA<BackupCodeException>().having(
          (error) => error.message,
          'message',
          contains('备份码不正确'),
        )),
      );
    });

    test('密文被篡改 1 位 → 校验失败', () async {
      final container = await BackupCrypto.encrypt(code: '1234', plaintext: plain);
      final tampered = Uint8List.fromList(container);
      tampered[BackupCrypto.headerLength] ^= 0x01;
      await expectLater(
        BackupCrypto.decrypt(code: '1234', container: tampered),
        throwsA(isA<BackupCodeException>()),
      );
    });

    test('认证标签被篡改 → 校验失败', () async {
      final container = await BackupCrypto.encrypt(code: '1234', plaintext: plain);
      final tampered = Uint8List.fromList(container);
      tampered[tampered.length - 1] ^= 0x80;
      await expectLater(
        BackupCrypto.decrypt(code: '1234', container: tampered),
        throwsA(isA<BackupCodeException>()),
      );
    });

    test('文件头不对 / 文件被截断 → 容器异常（不当作密码错）', () async {
      final container = await BackupCrypto.encrypt(code: '1234', plaintext: plain);

      final wrongMagic = Uint8List.fromList(container);
      wrongMagic[0] = 0x42; // 'B'
      await expectLater(
        BackupCrypto.decrypt(code: '1234', container: wrongMagic),
        throwsA(isA<BackupContainerException>()),
      );

      await expectLater(
        BackupCrypto.decrypt(code: '1234', container: container.sublist(0, 40)),
        throwsA(isA<BackupContainerException>()),
      );

      await expectLater(
        BackupCrypto.decrypt(code: '1234', container: const <int>[]),
        throwsA(isA<BackupContainerException>()),
      );
    });

    test('空备份码解密时提示先输入', () async {
      final container = await BackupCrypto.encrypt(code: '1234', plaintext: plain);
      await expectLater(
        BackupCrypto.decrypt(code: '   ', container: container),
        throwsA(isA<BackupCodeException>().having(
          (error) => error.message,
          'message',
          contains('请先输入家庭备份码'),
        )),
      );
    });

    test('备份码首尾空格会被忽略', () async {
      final container = await BackupCrypto.encrypt(code: ' 1234 ', plaintext: plain);
      final clear = await BackupCrypto.decrypt(code: '1234', container: container);
      expect(utf8.decode(clear), utf8.decode(plain));
    });
  });
}
