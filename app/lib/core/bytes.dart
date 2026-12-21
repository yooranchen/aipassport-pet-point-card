import 'dart:convert';
import 'dart:typed_data';

/// 小端字节写入器（契约要求所有多字节整数均为 LE）。
class ByteWriter {
  final BytesBuilder _builder = BytesBuilder(copy: true);

  int get length => _builder.length;

  void u8(int value) => _builder.addByte(value & 0xFF);

  void u16(int value) {
    _builder.addByte(value & 0xFF);
    _builder.addByte((value >> 8) & 0xFF);
  }

  void u32(int value) {
    _builder.addByte(value & 0xFF);
    _builder.addByte((value >> 8) & 0xFF);
    _builder.addByte((value >> 16) & 0xFF);
    _builder.addByte((value >> 24) & 0xFF);
  }

  void i16(int value) => u16(value & 0xFFFF);

  void i32(int value) => u32(value & 0xFFFFFFFF);

  void bytes(List<int> value) => _builder.add(value);

  /// 定长 UTF-8 字段：超长截断（不留半个字符），不足补 0。
  void fixedString(String value, int byteLength) {
    final encoded = utf8.encode(value);
    if (encoded.length > byteLength) {
      var cut = byteLength;
      // 避免把 UTF-8 多字节字符截断成非法序列。
      while (cut > 0 && (encoded[cut] & 0xC0) == 0x80) {
        cut--;
      }
      _builder.add(encoded.sublist(0, cut));
      _builder.add(Uint8List(byteLength - cut));
      return;
    }
    _builder.add(encoded);
    _builder.add(Uint8List(byteLength - encoded.length));
  }

  Uint8List toBytes() => _builder.toBytes();
}

/// 小端字节读取器，越界抛 [RangeError]。
class ByteReader {
  ByteReader(this._data, [int? length]) : _length = length ?? _data.length;

  final List<int> _data;
  final int _length;
  int _offset = 0;

  int get offset => _offset;
  int get remaining => _length - _offset;
  bool get isDone => _offset >= _length;

  int u8() {
    _ensure(1);
    return _data[_offset++] & 0xFF;
  }

  int u16() {
    _ensure(2);
    final value = (_data[_offset] & 0xFF) | ((_data[_offset + 1] & 0xFF) << 8);
    _offset += 2;
    return value;
  }

  int u32() {
    _ensure(4);
    final value = (_data[_offset] & 0xFF) |
        ((_data[_offset + 1] & 0xFF) << 8) |
        ((_data[_offset + 2] & 0xFF) << 16) |
        ((_data[_offset + 3] & 0xFF) << 24);
    _offset += 4;
    return value;
  }

  int i16() {
    final value = u16();
    return value >= 0x8000 ? value - 0x10000 : value;
  }

  int i32() {
    final value = u32();
    return value >= 0x80000000 ? value - 0x100000000 : value;
  }

  Uint8List bytes(int count) {
    _ensure(count);
    final slice = Uint8List.fromList(_data.sublist(_offset, _offset + count));
    _offset += count;
    return slice;
  }

  void skip(int count) {
    _ensure(count);
    _offset += count;
  }

  /// 读取定长 UTF-8 字段，去掉尾部 0。
  String fixedString(int byteLength) {
    final raw = bytes(byteLength);
    var end = raw.length;
    while (end > 0 && raw[end - 1] == 0) {
      end--;
    }
    return utf8.decode(raw.sublist(0, end), allowMalformed: true);
  }

  void _ensure(int count) {
    if (_offset + count > _length) {
      throw RangeError('需要 $count 字节，仅剩 $remaining 字节');
    }
  }
}

/// i16 → 4 位十六进制（调试与日志用）。
String hex16(int value) =>
    '0x${(value & 0xFFFF).toRadixString(16).padLeft(4, '0')}';

/// u32 → 8 位十六进制（调试与日志用）。
String hex32(int value) =>
    '0x${(value & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}';

/// 字节数组 → 空格分隔的十六进制（调试用）。
String hexDump(List<int> data) =>
    data.map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0')).join(' ');
