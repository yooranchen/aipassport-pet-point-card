import 'protocol.dart';

/// NFC 碰一碰载荷：`aipassport://points?card=AIPASS-3F2A&mac=AABBCCDDEEFF`。
///
/// 一张标签要同时被 Android 和 iOS 使用，所以主标识是**卡片自己算出来的
/// 广播名** [cardName]，而不是手机侧看到的地址：
/// - iOS 的 `CBPeripheral.identifier` 是每台手机各自生成的随机 UUID，
///   写进共享标签后换台手机必然对不上；
/// - 广播名由固件 `build_name()` 生成，两端扫到的一致。
///
/// [mac] 是 Android 专属的加速字段：有它就能免扫描直连，没有也能按名字扫到。
class NfcLaunch {
  const NfcLaunch({this.cardName = '', this.mac = ''});

  static const String scheme = 'aipassport';
  static const String host = 'points';
  static const String cardParam = 'card';
  static const String macParam = 'mac';

  /// 规范化后的广播名（`AIPASS-3F2A`），空串表示未携带。
  final String cardName;

  /// 规范化后的 MAC（`AA:BB:CC:DD:EE:FF`），空串表示未携带。
  final String mac;

  /// 是否携带了可用于定位卡片的信息。
  bool get hasCardIdentity => cardName.isNotEmpty || mac.isNotEmpty;

  /// 生成唤起链接。
  ///
  /// [cardName] 缺失时用 [mac] 的后两字节推导；两者都无效则退化为
  /// 不带 query 的旧格式（仅唤起 App）。
  static Uri uriFor({String cardName = '', String mac = ''}) {
    final uri = Uri(scheme: scheme, host: host);
    final normalizedMac = normalizeMac(mac);
    final normalizedName = normalizeCardName(cardName).isNotEmpty
        ? normalizeCardName(cardName)
        : advertisedNameForMac(normalizedMac);

    final params = <String, String>{};
    if (normalizedName.isNotEmpty) params[cardParam] = normalizedName;
    if (normalizedMac.isNotEmpty) {
      params[macParam] = normalizedMac.replaceAll(':', '');
    }
    if (params.isEmpty) return uri;
    return uri.replace(queryParameters: params);
  }

  /// 解析唤起 URI；scheme/host 不匹配时返回 `null`。
  static NfcLaunch? parse(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme != scheme || uri.host != host) return null;
    final mac = normalizeMac(uri.queryParameters[macParam] ?? '');
    final cardName = normalizeCardName(uri.queryParameters[cardParam] ?? '');
    return NfcLaunch(
      // 只写了 mac 的旧标签，用 MAC 后两字节补出广播名。
      cardName: cardName.isNotEmpty ? cardName : advertisedNameForMac(mac),
      mac: mac,
    );
  }
}
