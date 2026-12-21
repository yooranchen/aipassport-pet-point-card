import 'dart:convert';
import 'dart:typed_data';

import 'bytes.dart';
import 'protocol.dart';

/// 卡片标题（0x18 TITLE_SET / 0x19 TITLE_GET）的校验与定长编码。
///
/// 协议字段为 `title[26]`：UTF-8 内容 + `\0` 填充；有效内容最多
/// [kCardTitleMaxChars] 个字符且不超过 [kCardTitleMaxUtf8Bytes] 字节
/// （与固件 POINTS_TITLE_MAX_UTF8 = 24 一致）。
class CardTitle {
  CardTitle._();

  /// 按字符数截断到 [kCardTitleMaxChars]；不会切到 UTF-8 多字节字符的一半
  /// （字符边界本身就是编码边界，字节兜底见 [encode]）。
  static String clampChars(
    String input, {
    int maxChars = kCardTitleMaxChars,
  }) {
    final runes = input.runes.take(maxChars);
    return String.fromCharCodes(runes);
  }

  /// 校验输入；合法（含空串，空表示恢复默认标题）时返回 `null`，否则返回可读错误。
  static String? validate(String? value) {
    if (value == null || value.isEmpty) return null;
    if (value.runes.length > kCardTitleMaxChars) {
      return '最多 $kCardTitleMaxChars 个汉字';
    }
    if (utf8.encode(value).length > kCardTitleMaxUtf8Bytes) {
      return '标题最长 $kCardTitleMaxUtf8Bytes 字节';
    }
    return null;
  }

  /// 编码为 26 字节定长字段：先按字符数截断，再按 [kCardTitleMaxUtf8Bytes]
  /// 字节上限在完整 UTF-8 字符边界处截断，最后补 `\0` 到 26 字节。
  static Uint8List encode(String title) {
    final clipped = clampChars(title);
    final bytes = utf8.encode(clipped);
    var end = bytes.length <= kCardTitleMaxUtf8Bytes
        ? bytes.length
        : kCardTitleMaxUtf8Bytes;
    // 避免把 UTF-8 多字节字符截成非法序列：若切点落在某个字符中间
    // （下一字节是 continuation 0x80..0xBF），退回字符边界。
    while (end > 0 && end < bytes.length && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    final out = Uint8List(kCardTitleBytes);
    out.setRange(0, end, bytes.sublist(0, end));
    return out;
  }

  /// 解码 26 字节定长字段，去掉尾部 `\0`；非法字节按宽松解码避免整个读取失败。
  static String decode(List<int> bytes) {
    if (bytes.isEmpty) return '';
    final length =
        bytes.length > kCardTitleBytes ? kCardTitleBytes : bytes.length;
    return ByteReader(bytes).fixedString(length);
  }

  /// 卡片为空标题时，App 展示默认文案「我的积分卡」。
  static String display(String? title) =>
      (title == null || title.isEmpty) ? kDefaultCardTitle : title;
}
