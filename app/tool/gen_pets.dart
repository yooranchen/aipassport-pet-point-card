// 生成内置 `.pet` 资源包（48×48 / 4bpp / 4 形态 × 6 帧）。
//
// 用法：dart run tool/gen_pets.dart
// 输出：assets/pets/{fire,water,volt,leaf,frost,stone,star}.pet
//
// 只依赖 lib/models/pet_package.dart，保证 App 内解析器与生成器同源。
// ignore_for_file: library_private_types_in_public_api

import 'dart:io';
import 'dart:typed_data';

import 'package:points_pet_card/core/protocol.dart';
import 'package:points_pet_card/models/pet_package.dart';

const int size = 48;

class _Element {
  const _Element({
    required this.id,
    required this.file,
    required this.name,
    required this.petId,
    required this.base,
    required this.light,
    required this.dark,
    required this.accent,
    required this.accentLight,
    required this.deep,
  });

  final int id;
  final String file;
  final String name;
  final int petId;
  final int base;
  final int light;
  final int dark;
  final int accent;
  final int accentLight;
  final int deep;

  List<int> get palette => <int>[
        0xFFF8EE, // 0 背景（奶油白，App 解码为透明）
        0x2A1A12, // 1 描边
        _mix(base, 0x000000, 0.22), // 2 暗部
        base, // 3 主体
        light, // 4 亮部
        0xFFFDF6, // 5 高光白
        0xFFFFFF, // 6 眼白
        0x2E2420, // 7 瞳孔
        accent, // 8 强调色
        accentLight, // 9 强调亮色
        deep, // 10 深色强调
        0xFF9C8A, // 11 腮红
        0xFFE078, // 12 星光
        0xE6D6C4, // 13 地面阴影
        0xC8B49C, // 14 辅助
        0x8A4A38, // 15 嘴
      ];
}

int _mix(int a, int b, double t) {
  final ar = (a >> 16) & 0xFF, ag = (a >> 8) & 0xFF, ab = a & 0xFF;
  final br = (b >> 16) & 0xFF, bg = (b >> 8) & 0xFF, bb = b & 0xFF;
  int lerp(int x, int y) => (x + (y - x) * t).round().clamp(0, 255);
  return (lerp(ar, br) << 16) | (lerp(ag, bg) << 8) | lerp(ab, bb);
}

const List<_Element> elements = <_Element>[
  _Element(
    id: PetElement.fire,
    file: 'fire',
    name: '火羽团雀',
    petId: 101,
    base: 0xE8603C,
    light: 0xFF9A5E,
    dark: 0xB23A22,
    accent: 0xFFC94A,
    accentLight: 0xFFE8A0,
    deep: 0x78241C,
  ),
  _Element(
    id: PetElement.water,
    file: 'water',
    name: '浪花小鲸',
    petId: 102,
    base: 0x3D9BE9,
    light: 0x7FCCFF,
    dark: 0x22689F,
    accent: 0xA8E6FF,
    accentLight: 0xD8F4FF,
    deep: 0x124670,
  ),
  _Element(
    id: PetElement.volt,
    file: 'volt',
    name: '紫电小貂',
    petId: 103,
    base: 0x8E6FE0,
    light: 0xB79CFF,
    dark: 0x5B45A8,
    accent: 0xFFE066,
    accentLight: 0xFFF4B4,
    deep: 0x3C286E,
  ),
  _Element(
    id: PetElement.leaf,
    file: 'leaf',
    name: '苔藓球宝',
    petId: 104,
    base: 0x4CAF6D,
    light: 0x82D69B,
    dark: 0x2E7A4A,
    accent: 0xC8E6A0,
    accentLight: 0xE8F5CD,
    deep: 0x1E5032,
  ),
  _Element(
    id: PetElement.frost,
    file: 'frost',
    name: '霜尾冰狐',
    petId: 105,
    base: 0x66C6D8,
    light: 0xB8F0F8,
    dark: 0x2E8FA3,
    accent: 0xFFFFFF,
    accentLight: 0xE6FCFF,
    deep: 0x1E5F6E,
  ),
  _Element(
    id: PetElement.stone,
    file: 'stone',
    name: '晶背小熊',
    petId: 106,
    base: 0xA9744F,
    light: 0xD0A17C,
    dark: 0x6E462C,
    accent: 0xE4C79A,
    accentLight: 0xF5E1BE,
    deep: 0x46291A,
  ),
  _Element(
    id: PetElement.star,
    file: 'star',
    name: '星屑小灵',
    petId: 107,
    base: 0xF2B530,
    light: 0xFFE08A,
    dark: 0xB07B12,
    accent: 0xFFF3B0,
    accentLight: 0xFFFADE,
    deep: 0x78500A,
  ),
];

class _Sprite {
  final List<int> px = List<int>.filled(size * size, 0);

  void set(int x, int y, int c) {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    px[y * size + x] = c;
  }

  void rect(int x, int y, int w, int h, int c) {
    for (var j = 0; j < h; j++) {
      for (var i = 0; i < w; i++) {
        set(x + i, y + j, c);
      }
    }
  }

  void fillEllipse(int cx, int cy, int rx, int ry, int c) {
    if (rx <= 0 || ry <= 0) return;
    for (var y = cy - ry; y <= cy + ry; y++) {
      for (var x = cx - rx; x <= cx + rx; x++) {
        final dx = (x - cx) / rx;
        final dy = (y - cy) / ry;
        if (dx * dx + dy * dy <= 1.0) set(x, y, c);
      }
    }
  }

  void ellipseOutline(int cx, int cy, int rx, int ry, int fill, int outline) {
    fillEllipse(cx, cy, rx, ry, outline);
    fillEllipse(cx, cy, rx - 1, ry - 1, fill);
  }

  void sparkle(int cx, int cy, int r, int c) {
    for (var i = 1; i <= r; i++) {
      set(cx + i, cy, c);
      set(cx - i, cy, c);
      set(cx, cy + i, c);
      set(cx, cy - i, c);
    }
    set(cx, cy, 5);
  }

  void eyeOpen(int x, int y) {
    rect(x, y, 3, 4, 6);
    rect(x + 1, y + 1, 2, 3, 7);
    set(x + 1, y + 1, 6);
  }

  void eyeClosed(int x, int y) => rect(x, y + 1, 3, 1, 7);

  void eyeHappy(int x, int y) {
    set(x, y + 1, 7);
    set(x + 1, y, 7);
    set(x + 2, y + 1, 7);
  }

  void mouthSmile(int x, int y) {
    rect(x, y, 3, 1, 15);
    set(x - 1, y - 1, 15);
    set(x + 3, y - 1, 15);
  }

  Uint8List pack() {
    final out = Uint8List(size * size ~/ 2);
    for (var i = 0; i < size * size; i += 2) {
      out[i >> 1] = ((px[i] & 0x0F) << 4) | (px[i + 1] & 0x0F);
    }
    return out;
  }
}

/// 画笔：按形态与帧号绘制。
class _Painter {
  _Painter(this.e);

  final _Element e;

  void draw(_Sprite s, int stage, int frame) {
    final bob = frame == 2 ? 1 : (frame >= 4 ? -1 : 0);
    s.fillEllipse(24, 45, stage == 0 ? 11 : 13, 2, 13);

    switch (stage) {
      case 0:
        _egg(s, frame, bob);
      case 1:
        _baby(s, frame, bob);
      case 2:
        _growing(s, frame, bob);
      default:
        _advanced(s, frame, bob);
    }

    if (frame >= 4) {
      final phase = frame == 4 ? 0 : 3;
      s.sparkle(6 + phase, 10, 2, 12);
      s.sparkle(41 - phase, 8 + phase, 2, 12);
      s.sparkle(38, 38 - phase, 1, 12);
    }
  }

  void _face(_Sprite s, int frame, int leftX, int rightX, int eyeY, int mouthY) {
    if (frame == 1) {
      s.eyeClosed(leftX, eyeY);
      s.eyeClosed(rightX, eyeY);
    } else if (frame >= 4) {
      s.eyeHappy(leftX, eyeY);
      s.eyeHappy(rightX, eyeY);
    } else {
      s.eyeOpen(leftX, eyeY);
      s.eyeOpen(rightX, eyeY);
    }
    s.mouthSmile(23, mouthY);
    s.set(leftX - 3, eyeY + 4, 11);
    s.set(rightX + 4, eyeY + 4, 11);
  }

  void _egg(_Sprite s, int frame, int bob) {
    final cy = 26 + bob;
    s.ellipseOutline(24, cy, 15, 17, 3, 1);
    s.fillEllipse(24, cy + 5, 13, 11, 2);
    s.fillEllipse(19, cy - 4, 4, 3, 4);

    // 蛋壳纹路
    for (var i = 0; i < 5; i++) {
      final y = cy - 9 + i * 5;
      final start = 24 - 12 + (i.isEven ? 2 : 7);
      s.rect(start, y, 5, 2, 8);
      s.rect(start + 10, y + 2, 4, 2, 9);
    }
    if (frame >= 4) {
      // 破壳裂纹
      for (var i = 0; i < 6; i++) {
        s.set(24 + i, cy - 12 + (i.isEven ? 0 : 1), 1);
      }
    }
    _face(s, frame, 18, 27, cy - 2, cy + 8);
  }

  void _baby(_Sprite s, int frame, int bob) {
    final cy = 27 + bob;
    s.fillEllipse(17, 39 + bob, 5, 3, 2);
    s.fillEllipse(31, 39 + bob, 5, 3, 2);
    s.ellipseOutline(24, cy, 13, 12, 3, 1);
    s.fillEllipse(24, cy + 3, 9, 7, 4);
    s.fillEllipse(18, cy - 5, 4, 3, 4);
    _crest(s, 24, cy - 13, 1);
    _face(s, frame, 19, 27, cy - 3, cy + 5);
  }

  void _growing(_Sprite s, int frame, int bob) {
    final cy = 28 + bob;
    // 耳朵 / 尾巴
    s.fillEllipse(14, cy - 13, 4, 6, 2);
    s.fillEllipse(34, cy - 13, 4, 6, 2);
    s.fillEllipse(12, cy + 6, 4, 5, 2);
    s.fillEllipse(37, cy + 5, 5, 6, 2);

    s.fillEllipse(16, 41 + bob, 6, 3, 2);
    s.fillEllipse(32, 41 + bob, 6, 3, 2);
    s.ellipseOutline(24, cy, 16, 13, 3, 1);
    s.fillEllipse(24, cy + 4, 11, 8, 4);
    s.fillEllipse(18, cy - 6, 5, 3, 4);
    _crest(s, 24, cy - 15, 2);
    _face(s, frame, 18, 28, cy - 3, cy + 6);
  }

  void _advanced(_Sprite s, int frame, int bob) {
    final cy = 28 + bob;
    // 翅膀
    s.fillEllipse(8, cy - 2, 5, 9, 2);
    s.fillEllipse(40, cy - 2, 5, 9, 2);
    s.fillEllipse(8, cy - 4, 3, 6, 3);
    s.fillEllipse(40, cy - 4, 3, 6, 3);
    // 角
    s.fillEllipse(17, cy - 16, 2, 4, 8);
    s.fillEllipse(31, cy - 16, 2, 4, 8);

    s.fillEllipse(16, 42 + bob, 6, 3, 2);
    s.fillEllipse(32, 42 + bob, 6, 3, 2);
    s.ellipseOutline(24, cy, 16, 15, 3, 1);
    s.fillEllipse(24, cy + 5, 11, 9, 4);
    s.fillEllipse(18, cy - 7, 5, 3, 4);

    _crest(s, 24, cy - 17, 3);
    _face(s, frame, 17, 29, cy - 3, cy + 7);
    if (frame >= 2) {
      s.sparkle(24, cy - 21, 2, 9);
    }
  }

  void _crest(_Sprite s, int cx, int cy, int stage) {
    final scale = stage;
    switch (e.id) {
      case PetElement.fire:
        s.fillEllipse(cx, cy + 2, 3 + scale, 4 + scale, 8);
        s.fillEllipse(cx, cy + 4, 2 + scale, 2 + scale, 9);
        s.set(cx - 3 - scale, cy - 1 - scale, 8);
        s.set(cx + 3 + scale, cy - 2 - scale, 8);
        break;
      case PetElement.water:
        s.fillEllipse(cx, cy + 2, 3 + scale, 4 + scale, 8);
        s.fillEllipse(cx - 4 - scale, cy + 1, 2, 2, 9);
        s.fillEllipse(cx + 4 + scale, cy, 2, 2, 9);
        break;
      case PetElement.volt:
        for (var i = 0; i < 3 + scale; i++) {
          s.set(cx + (i.isEven ? 0 : 2), cy - i + 2, 8);
          s.set(cx + (i.isEven ? 1 : 3), cy - i + 2, 9);
        }
        break;
      case PetElement.leaf:
        s.fillEllipse(cx - 3 - scale, cy, 3 + scale, 2, 8);
        s.fillEllipse(cx + 3 + scale, cy - 1, 3 + scale, 2, 9);
        s.rect(cx, cy - 1, 1, 4, 10);
        break;
      case PetElement.frost:
        for (var i = -1; i <= 1; i++) {
          s.rect(cx + i * (2 + scale), cy - 2, 1, 4 + scale, 8);
        }
        s.rect(cx - 2, cy + 1, 5, 1, 9);
        break;
      case PetElement.stone:
        s.fillEllipse(cx - 3, cy + 2, 3 + scale, 3, 2);
        s.fillEllipse(cx + 3, cy + 1, 3 + scale, 3, 3);
        s.fillEllipse(cx, cy - 1, 2, 2, 9);
        break;
      default: // star
        s.sparkle(cx, cy + 1, 3 + scale, 8);
        s.set(cx, cy + 1, 9);
        break;
    }
  }
}

PetForm buildForm(_Element element, int stage) {
  final painter = _Painter(element);
  final frames = <Uint8List>[];
  for (var frame = 0; frame < 6; frame++) {
    final sprite = _Sprite();
    painter.draw(sprite, stage, frame);
    frames.add(sprite.pack());
  }
  return PetForm(
    frames: frames,
    palette: element.palette.map((rgb) {
      final r = (rgb >> 16) & 0xFF;
      final g = (rgb >> 8) & 0xFF;
      final b = rgb & 0xFF;
      return rgbTo565(r, g, b);
    }).toList(),
  );
}

void main() {
  final outDir = Directory('assets/pets');
  if (!outDir.existsSync()) outDir.createSync(recursive: true);

  for (final element in elements) {
    final package = PetPackage(
      element: element.id,
      petId: element.petId,
      name: element.name,
      forms: <PetForm>[
        buildForm(element, 0),
        buildForm(element, 1),
        buildForm(element, 2),
        buildForm(element, 3),
      ],
    );
    final bytes = package.encode();
    final file = File('${outDir.path}/${element.file}.pet')
      ..writeAsBytesSync(bytes);
    // 自检：解析回来必须与打包一致
    final reparsed = PetPackage.parse(bytes);
    if (reparsed.encode().length != bytes.length) {
      throw StateError('${element.file}.pet 往返失败');
    }
    stdout.writeln(
      '${file.path}  ${bytes.length} B  name=${reparsed.name}  '
      'crc=${bytes.sublist(28, 32).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}',
    );
  }
}
