import 'dart:typed_data';

import '../core/protocol.dart';
import '../models/pet_package.dart';

/// 单个 `.pet` 包的体积上限（卡片 pets_data 分区 1 MB，32 槽共享）。
const int maxPetPackageBytes = 512 * 1024;

/// 导入失败（带家长能看懂的中文原因）。
class PetImportException implements Exception {
  PetImportException(this.message);

  final String message;

  @override
  String toString() => 'PetImportException: $message';
}

/// 通过校验的待导入宠物包。
class PetImportPreview {
  const PetImportPreview({required this.package, required this.byteLength});

  final PetPackage package;
  final int byteLength;

  int get petId => package.petId;

  int get element => package.element;

  String get name => package.name.trim().isEmpty
      ? '宠物 #${package.petId}'
      : package.name.trim();

  String get elementLabel => PetElement.labelOf(element);

  int get totalFrames =>
      package.forms.fold<int>(0, (sum, form) => sum + form.frameCount);

  /// 如 `27.2 KB`。
  String get sizeLabel {
    if (byteLength < 1024) return '$byteLength B';
    final kb = byteLength / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    return '${(kb / 1024).toStringAsFixed(2)} MB';
  }

  /// 一句话摘要：`火羽团雀 · 火 · #101 · 27.2 KB`。
  String get summary => '$name · $elementLabel · #$petId · $sizeLabel';

  @override
  String toString() => 'PetImportPreview($summary)';
}

/// 校验并解析 `.pet` 字节流：`APET` 头、声明长度、payload CRC32 与结构。
///
/// 任何不合格都抛 [PetImportException]，调用方直接展示 `message`。
PetImportPreview inspectPetBytes(Uint8List bytes) {
  if (bytes.isEmpty) {
    throw PetImportException('文件是空的，请重新选择 .pet 文件');
  }
  if (bytes.length < PetPackage.headerLength) {
    throw PetImportException(
      '文件太短（${bytes.length} 字节），不是有效的 .pet 宠物包',
    );
  }
  if (bytes.length > maxPetPackageBytes) {
    throw PetImportException(
      '宠物包过大（${(bytes.length / 1024).round()} KB），'
      '请使用不超过 ${maxPetPackageBytes ~/ 1024} KB 的文件',
    );
  }
  final magic = String.fromCharCodes(bytes.sublist(0, 4));
  if (magic != PetPackage.magic) {
    throw PetImportException('不是 .pet 文件：文件头应为 “APET”，实际为 “$magic”');
  }
  try {
    final package = PetPackage.parse(bytes);
    return PetImportPreview(package: package, byteLength: bytes.length);
  } on PetFormatException catch (error) {
    throw PetImportException('宠物包校验失败：${error.message}');
  } on Object catch (error) {
    throw PetImportException('宠物包解析失败：$error');
  }
}

/// 分享用的安全文件名（去掉路径分隔符等非法字符）。
String petShareFileName(int petId, String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '').trim();
  final label = cleaned.isEmpty ? 'pet' : cleaned;
  return '$label-$petId.pet';
}
