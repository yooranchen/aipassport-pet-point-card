import 'dart:typed_data';

import '../core/bytes.dart';
import '../core/crc32.dart';

/// 一个形态（蛋／幼体／成长体／进阶体）的帧数据。
class PetForm {
  const PetForm({
    required this.frames,
    required this.palette,
    this.width = PetPackage.frameWidth,
    this.height = PetPackage.frameHeight,
    this.bpp = PetPackage.bitsPerPixel,
    this.reserved = 0,
  });

  final int width;
  final int height;
  final int bpp;

  /// 16 个 RGB565 调色板颜色。
  final List<int> palette;

  /// 每帧 `width*height*bpp/8` 字节（4-bit 打包，高 4 位为左像素）。
  final List<Uint8List> frames;

  final int reserved;

  int get frameCount => frames.length;

  int get frameByteLength => (width * height * bpp + 7) ~/ 8;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'frameCount': frameCount,
        'width': width,
        'height': height,
        'bpp': bpp,
        'palette': palette,
        'frames': frames,
        'reserved': reserved,
      };
}

/// `.pet` 资源包（契约 §4）：32 B 文件头 + 4 个形态。
class PetPackage {
  PetPackage({
    required this.element,
    required this.petId,
    required this.name,
    required this.forms,
    this.formatVersion = 1,
  }) : assert(forms.length == formCount, '必须正好 4 个形态');

  static const int frameWidth = 48;
  static const int frameHeight = 48;
  static const int bitsPerPixel = 4;
  static const int formCount = 4;
  static const int paletteSize = 16;
  static const int headerLength = 32;
  static const String magic = 'APET';
  static const int idles = 4; // 前 4 帧待机循环
  static const int celebrations = 2; // 第 5~6 帧庆祝

  final int formatVersion;
  final int element;
  final int petId;
  final String name;
  final List<PetForm> forms;

  /// 单帧字节数：48×48×4bit = 1152 B。
  static int frameByteLengthOf(int width, int height, int bpp) =>
      (width * height * bpp + 7) ~/ 8;

  PetForm form(int stage) => forms[stage.clamp(0, formCount - 1)];

  /// 形态分组字节长度：8 B 头 + 32 B 调色板 + N × 帧长。
  static int formByteLength(PetForm form) =>
      8 + paletteSize * 2 + form.frameCount * form.frameByteLength;

  int get payloadLength =>
      forms.fold<int>(0, (sum, form) => sum + formByteLength(form));

  /// 计算 `.pet` 包 32 B 文件头之后 payload 的 CRC32（即契约 §4 文件头内的
  /// `payload_crc32` 字段，头偏移 28）。
  ///
  /// 固件 PET_COMMIT 只校验这段 payload，PET_BEGIN 携带的 crc32 也必须按此
  /// 计算，不能对整包（含 32 B 文件头）算，否则真机 COMMIT 会回 CRC 错误（状态 5）。
  static int payloadCrc32(Uint8List package) =>
      Crc32.computeRange(package, headerLength, package.length);

  /// 解析 `.pet`，任何结构/Crc 问题都会抛 [PetFormatException]。
  factory PetPackage.parse(Uint8List bytes) {
    if (bytes.length < headerLength) {
      throw PetFormatException('文件过短：${bytes.length} < $headerLength');
    }
    final reader = ByteReader(bytes);
    final magic = reader.fixedString(4);
    if (magic != PetPackage.magic) {
      throw PetFormatException('magic 不匹配：$magic');
    }
    final version = reader.u8();
    if (version != 1) {
      throw PetFormatException('不支持的格式版本：$version');
    }
    final element = reader.u8();
    final petId = reader.u16();
    final name = reader.fixedString(16);
    final payloadLen = reader.u32();
    final payloadCrc = reader.u32();

    if (bytes.length - headerLength != payloadLen) {
      throw PetFormatException(
        'payload 长度不符：声明 $payloadLen，实际 ${bytes.length - headerLength}',
      );
    }
    final actualCrc = Crc32.computeRange(bytes, headerLength, bytes.length);
    if (actualCrc != payloadCrc) {
      throw PetFormatException(
        'payload CRC32 不符：声明 ${hex32(payloadCrc)}，实际 ${hex32(actualCrc)}',
      );
    }

    final forms = <PetForm>[];
    for (var i = 0; i < formCount; i++) {
      if (reader.remaining < 8 + paletteSize * 2) {
        throw PetFormatException('形态 $i 头部不完整');
      }
      final frameCount = reader.u8();
      final width = reader.u8();
      final height = reader.u8();
      final bpp = reader.u8();
      final reserved = reader.u32();

      if (width == 0 || height == 0) {
        throw PetFormatException('形态 $i 尺寸非法：${width}x$height');
      }
      if (bpp != bitsPerPixel) {
        throw PetFormatException('形态 $i 仅支持 4bpp，实际 $bpp');
      }

      final palette = <int>[];
      for (var p = 0; p < paletteSize; p++) {
        palette.add(reader.u16());
      }

      final frameBytes = frameByteLengthOf(width, height, bpp);
      final frames = <Uint8List>[];
      for (var f = 0; f < frameCount; f++) {
        frames.add(reader.bytes(frameBytes));
      }
      forms.add(PetForm(
        frames: frames,
        palette: palette,
        width: width,
        height: height,
        bpp: bpp,
        reserved: reserved,
      ));
    }
    if (reader.remaining != 0) {
      throw PetFormatException('payload 尾部多余 ${reader.remaining} 字节');
    }
    return PetPackage(
      element: element,
      petId: petId,
      name: name,
      forms: forms,
      formatVersion: version,
    );
  }

  /// 打包为 `.pet` 字节流，可再次被 [PetPackage.parse] 还原。
  Uint8List encode() {
    if (forms.length != formCount) {
      throw PetFormatException('必须包含 $formCount 个形态，实际 ${forms.length}');
    }
    final payload = ByteWriter();
    for (final form in forms) {
      final expected = form.frameByteLength;
      if (form.frames.length > 0xFF) {
        throw PetFormatException('单形态帧数超过 255');
      }
      payload
        ..u8(form.frames.length)
        ..u8(form.width)
        ..u8(form.height)
        ..u8(form.bpp)
        ..u32(form.reserved);
      for (var p = 0; p < paletteSize; p++) {
        payload.u16(p < form.palette.length ? form.palette[p] : 0);
      }
      for (final frame in form.frames) {
        if (frame.length != expected) {
          throw PetFormatException(
            '帧长度不符：期望 $expected，实际 ${frame.length}',
          );
        }
        payload.bytes(frame);
      }
    }
    final payloadBytes = payload.toBytes();

    final header = ByteWriter()
      ..bytes(PetPackage.magic.codeUnits)
      ..u8(formatVersion)
      ..u8(element & 0xFF)
      ..u16(petId & 0xFFFF)
      ..fixedString(name, 16)
      ..u32(payloadBytes.length)
      ..u32(Crc32.compute(payloadBytes));
    final headerBytes = header.toBytes();
    assert(headerBytes.length == headerLength, '文件头必须是 32 字节');

    final out = Uint8List(headerBytes.length + payloadBytes.length)
      ..setRange(0, headerBytes.length, headerBytes)
      ..setRange(headerBytes.length, headerBytes.length + payloadBytes.length,
          payloadBytes);
    return out;
  }

  /// 取某形态某帧的 4-bit 原始数据。
  Uint8List packedFrame(int stage, int frameIndex) {
    final form = this.form(stage);
    if (form.frames.isEmpty) {
      throw PetFormatException('阶段 $stage 没有帧数据');
    }
    return form.frames[frameIndex % form.frames.length];
  }

  /// 解码为 RGBA8888 像素（供 Flutter `decodeImageFromPixels` 使用）。
  ///
  /// 调色板索引 0 约定为背景色，默认输出透明，方便叠在奶油白卡片上。
  Uint8List rgbaFrame(
    int stage,
    int frameIndex, {
    bool transparentBackground = true,
  }) {
    final form = this.form(stage);
    final packed = packedFrame(stage, frameIndex);
    final out = Uint8List(form.width * form.height * 4);
    final pixels = form.width * form.height;
    for (var i = 0; i < pixels; i++) {
      final byte = packed[i >> 1];
      final nibble = (i & 1) == 0 ? (byte >> 4) & 0x0F : byte & 0x0F;
      final offset = i * 4;
      if (nibble == 0 && transparentBackground) {
        continue; // 全 0 = 透明
      }
      final rgb = rgb565ToRgb(form.palette[nibble]);
      out[offset] = (rgb >> 16) & 0xFF;
      out[offset + 1] = (rgb >> 8) & 0xFF;
      out[offset + 2] = rgb & 0xFF;
      out[offset + 3] = 0xFF;
    }
    return out;
  }
}

/// RGB565 → 0xRRGGBB。
int rgb565ToRgb(int value) {
  final r = (value >> 11) & 0x1F;
  final g = (value >> 5) & 0x3F;
  final b = value & 0x1F;
  final r8 = (r << 3) | (r >> 2);
  final g8 = (g << 2) | (g >> 4);
  final b8 = (b << 3) | (b >> 2);
  return (r8 << 16) | (g8 << 8) | b8;
}

/// RGB888 → RGB565。
int rgbTo565(int r, int g, int b) {
  final r5 = (r * 31 + 127) ~/ 255;
  final g6 = (g * 63 + 127) ~/ 255;
  final b5 = (b * 31 + 127) ~/ 255;
  return (r5 << 11) | (g6 << 5) | b5;
}

/// `.pet` 结构错误。
class PetFormatException implements Exception {
  PetFormatException(this.message);

  final String message;

  @override
  String toString() => 'PetFormatException: $message';
}
