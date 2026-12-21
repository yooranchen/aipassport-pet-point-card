import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 备份加解密失败的基类，`message` 直接展示给家长。
class BackupCryptoException implements Exception {
  const BackupCryptoException(this.message);

  final String message;

  @override
  String toString() => 'BackupCryptoException: $message';
}

/// 容器格式不对（不是 `.apbk`、头部被截断、版本不认识）。
class BackupContainerException extends BackupCryptoException {
  const BackupContainerException(super.message);
}

/// 备份码错误，或密文被篡改（AES-GCM 校验失败，二者无法区分）。
class BackupCodeException extends BackupCryptoException {
  const BackupCodeException([super.message = '备份码不正确，或备份文件已损坏']);
}

/// 本地加密备份（`.apbk`）的编解码器。
///
/// 密钥派生：PBKDF2-HMAC-SHA256，100,000 次迭代，16 B 随机 salt → 32 B 密钥。
/// 加密：AES-256-GCM，12 B 随机 nonce，认证标签 16 B 附在密文尾部。
///
/// 二进制容器（与 `cloud/` 文档一致，便于第三方实现解密）：
/// ```
/// "APBK1" (5B) | salt (16B) | nonce (12B) | ciphertext + tag (N+16B)
/// ```
class BackupCrypto {
  BackupCrypto._();

  /// 容器魔数，同时代表容器版本 1。
  static const String magic = 'APBK1';

  static const List<int> magicBytes = <int>[0x41, 0x50, 0x42, 0x4B, 0x31];

  static const int saltLength = 16;

  static const int nonceLength = 12;

  static const int keyLength = 32;

  static const int iterations = 100000;

  static const int tagLength = 16;

  /// 固定头长度：magic + salt + nonce。
  static const int headerLength = 5 + saltLength + nonceLength;

  /// 最小合法容器长度（头 + 空明文也有 16 B 标签）。
  static const int minLength = headerLength + tagLength;

  static final AesGcm _aes = AesGcm.with256bits();

  static final Pbkdf2 _kdf = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: keyLength * 8,
  );

  /// 是否为加密备份容器（只看魔法头）。
  static bool looksLikeContainer(List<int> bytes) {
    if (bytes.length < magicBytes.length) return false;
    for (var i = 0; i < magicBytes.length; i++) {
      if (bytes[i] != magicBytes[i]) return false;
    }
    return true;
  }

  /// 由「家庭备份码」派生 32 B 密钥（salt 参与派生，明文密钥不落盘）。
  static Future<List<int>> deriveKey(String code, List<int> salt) async {
    final normalized = _normalize(code);
    if (normalized.isEmpty) {
      throw const BackupCodeException('请先设置家庭备份码');
    }
    if (salt.length != saltLength) {
      throw const BackupContainerException('备份文件的 salt 长度不正确');
    }
    final key = await _kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(normalized)),
      nonce: salt,
    );
    return key.extractBytes();
  }

  /// 加密明文；[salt] / [nonce] 仅供测试注入固定向量，生产路径使用安全随机数。
  static Future<Uint8List> encrypt({
    required String code,
    required List<int> plaintext,
    List<int>? salt,
    List<int>? nonce,
  }) async {
    final normalized = _normalize(code);
    if (normalized.isEmpty) {
      throw const BackupCodeException('请先设置家庭备份码');
    }
    final saltBytes =
        salt == null ? _randomBytes(saltLength) : List<int>.from(salt);
    final nonceBytes =
        nonce == null ? _randomBytes(nonceLength) : List<int>.from(nonce);
    if (saltBytes.length != saltLength) {
      throw ArgumentError('salt 必须是 $saltLength 字节');
    }
    if (nonceBytes.length != nonceLength) {
      throw ArgumentError('nonce 必须是 $nonceLength 字节');
    }

    final keyBytes = await _kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(normalized)),
      nonce: saltBytes,
    );
    final box = await _aes.encrypt(
      plaintext,
      secretKey: keyBytes,
      nonce: nonceBytes,
    );

    final output = BytesBuilder(copy: false)
      ..add(magicBytes)
      ..add(saltBytes)
      ..add(nonceBytes)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return output.toBytes();
  }

  /// 解密容器；备份码错误或密文被篡改都会抛 [BackupCodeException]。
  static Future<Uint8List> decrypt({
    required String code,
    required List<int> container,
  }) async {
    if (container.length < magicBytes.length) {
      throw const BackupContainerException('这不是积分卡备份文件');
    }
    if (!looksLikeContainer(container)) {
      throw const BackupContainerException('这不是积分卡备份文件（文件头不是 APBK1）');
    }
    if (container.length < minLength) {
      throw const BackupContainerException('备份文件不完整，可能下载或传输时被截断');
    }
    final normalized = _normalize(code);
    if (normalized.isEmpty) {
      throw const BackupCodeException('请先输入家庭备份码');
    }

    final salt = container.sublist(5, 5 + saltLength);
    final nonce = container.sublist(5 + saltLength, headerLength);
    final body = container.sublist(headerLength);
    if (body.length < tagLength) {
      throw const BackupContainerException('备份文件不完整，缺少校验标签');
    }
    final cipherText = body.sublist(0, body.length - tagLength);
    final tag = body.sublist(body.length - tagLength);

    final keyBytes = await _kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(normalized)),
      nonce: salt,
    );
    try {
      final clear = await _aes.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(tag)),
        secretKey: keyBytes,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const BackupCodeException();
    }
  }

  static String _normalize(String code) => code.trim();

  static List<int> _randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }
}
