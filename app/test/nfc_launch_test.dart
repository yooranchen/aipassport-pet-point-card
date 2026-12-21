import 'package:flutter_test/flutter_test.dart';
import 'package:points_pet_card/core/nfc_launch.dart';
import 'package:points_pet_card/core/protocol.dart';

void main() {
  group('normalizeMac', () {
    test('冒号大写地址原样保留', () {
      expect(normalizeMac('AA:BB:CC:DD:EE:FF'), 'AA:BB:CC:DD:EE:FF');
    });

    test('小写、无分隔、连字符写法都归一', () {
      expect(normalizeMac('aa:bb:cc:dd:ee:ff'), 'AA:BB:CC:DD:EE:FF');
      expect(normalizeMac('aabbccddeeff'), 'AA:BB:CC:DD:EE:FF');
      expect(normalizeMac('AA-BB-CC-DD-EE-FF'), 'AA:BB:CC:DD:EE:FF');
    });

    test('长度不对时返回空串', () {
      expect(normalizeMac(''), '');
      expect(normalizeMac('AABBCC'), '');
      expect(normalizeMac('AABBCCDDEEFF00'), '');
    });
  });

  group('advertisedNameForMac', () {
    test('取后两字节，与固件 build_name() 一致', () {
      expect(advertisedNameForMac('AA:BB:CC:DD:3F:2A'), 'AIPASS-3F2A');
      expect(advertisedNameForMac('aabbccddeeff'), 'AIPASS-EEFF');
    });

    test('非法地址返回空串', () {
      expect(advertisedNameForMac('nope'), '');
    });
  });

  group('normalizeCardName', () {
    test('小写与空格写法归一为大写广播名', () {
      expect(normalizeCardName('aipass-3f2a'), 'AIPASS-3F2A');
      expect(normalizeCardName('  AIPASS-3F2A '), 'AIPASS-3F2A');
    });

    test('不是卡片广播名时返回空串', () {
      expect(normalizeCardName(''), '');
      expect(normalizeCardName('FoloPassport'), '');
      expect(normalizeCardName('AABBCCDDEEFF'), '');
    });
  });

  group('NfcLaunch', () {
    test('写入链接同时携带 card 与 mac', () {
      final uri = NfcLaunch.uriFor(
        cardName: 'AIPASS-3F2A',
        mac: 'aa:bb:cc:dd:ee:ff',
      );
      expect(uri.scheme, 'aipassport');
      expect(uri.host, 'points');
      expect(uri.queryParameters['card'], 'AIPASS-3F2A');
      expect(uri.queryParameters['mac'], 'AABBCCDDEEFF');
    });

    test('只有 card 时也写 card（iOS 也能定位）', () {
      final uri = NfcLaunch.uriFor(cardName: 'aipass-3f2a');
      expect(uri.queryParameters['card'], 'AIPASS-3F2A');
      expect(uri.queryParameters.containsKey('mac'), isFalse);
    });

    test('只有 mac 时按固件规则补出 card', () {
      final uri = NfcLaunch.uriFor(mac: 'aa:bb:cc:dd:3f:2a');
      expect(uri.queryParameters['card'], 'AIPASS-3F2A');
      expect(uri.queryParameters['mac'], 'AABBCCDD3F2A');
    });

    test('card 与 mac 都无效时退化为仅唤起', () {
      final uri = NfcLaunch.uriFor(cardName: '', mac: '');
      expect(uri.toString(), 'aipassport://points');
    });

    test('解析回 card 与 mac', () {
      final launch = NfcLaunch.parse(
        'aipassport://points?card=aipass-3f2a&mac=aabbccddeeff',
      );
      expect(launch, isNotNull);
      expect(launch!.cardName, 'AIPASS-3F2A');
      expect(launch.mac, 'AA:BB:CC:DD:EE:FF');
      expect(launch.hasCardIdentity, isTrue);
    });

    test('旧标签只有 mac 时由 MAC 推导 card', () {
      final launch = NfcLaunch.parse('aipassport://points?mac=aabbccdd3f2a');
      expect(launch, isNotNull);
      expect(launch!.cardName, 'AIPASS-3F2A');
      expect(launch.mac, 'AA:BB:CC:DD:3F:2A');
    });

    test('早期标签没有任何参数时无卡片标识', () {
      final launch = NfcLaunch.parse('aipassport://points');
      expect(launch, isNotNull);
      expect(launch!.cardName, '');
      expect(launch.mac, '');
      expect(launch.hasCardIdentity, isFalse);
    });

    test('scheme 或 host 不匹配返回 null', () {
      expect(NfcLaunch.parse('https://points?mac=AABBCCDDEEFF'), isNull);
      expect(NfcLaunch.parse('aipassport://other?mac=AABBCCDDEEFF'), isNull);
      expect(NfcLaunch.parse('not a uri'), isNull);
    });
  });
}
