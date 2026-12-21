import 'dart:convert';
import 'dart:typed_data';

/// 标准 CRC-32/ISO-HDLC（多项式 0xEDB88320，初值 0xFFFFFFFF，末尾异或 0xFFFFFFFF）。
///
/// 与 Python `zlib.crc32`、固件 `esp_crc32_le` 结果一致。
class Crc32 {
  Crc32._();

  static final Uint32List _table = _buildTable();

  static Uint32List _buildTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
      }
      table[i] = c;
    }
    return table;
  }

  /// 计算整段数据的 CRC32。
  static int compute(List<int> data) => computeRange(data, 0, data.length);

  /// 计算 [start, end) 区间的 CRC32。
  static int computeRange(List<int> data, int start, [int? end]) {
    final stop = end ?? data.length;
    var crc = 0xFFFFFFFF;
    for (var i = start; i < stop; i++) {
      crc = (_table[(crc ^ data[i]) & 0xFF] ^ (crc >> 8)) & 0xFFFFFFFF;
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  /// 计算 UTF-8 字符串的 CRC32（用于 pin_hash 与名称）。
  static int ofString(String value) => compute(utf8.encode(value));

  /// `pin_hash = crc32(ASCII("AIPASS" + 4 位数字密码))`。
  static int pinHash(String pin) => ofString('AIPASS$pin');
}
