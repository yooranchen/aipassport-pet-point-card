import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// 把内存里的文件写到临时目录，交给系统分享面板（微信 / QQ / 保存到文件）。
class ShareService {
  ShareService._();

  /// 写入 `<缓存目录>/share_plus/aipassport_share/<folder>/<fileName>` 并返回绝对路径。
  ///
  /// `share_plus` 的 FileProvider 只暴露 `<cache>/share_plus/` 下的文件，
  /// 放到别的目录会在分享时抛 "Failed to find configured root"。
  /// 覆盖同名文件；分享完成后由系统/App 缓存清理，不需要调用方删除。
  static Future<String> writeTempFile(
    String fileName,
    Uint8List bytes, {
    String folder = 'share',
  }) async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/share_plus/aipassport_share/$folder');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// 调起系统分享。
  ///
  /// [origin] 为 iPad / 部分 ROM 弹出气泡的锚点，传按钮的全局矩形即可。
  ///
  /// 这里刻意走「无结果」变体 `shareFiles`：Android 的
  /// `shareFilesWithResult` 会占住 Activity 回调，用户切到微信等应用时
  /// 上一次分享可能收不到回调，下一次再分享就会抛
  /// `prior share-sheet did not call back`。我们并不需要分享结果。
  static Future<void> shareFiles(
    List<String> paths, {
    String? subject,
    String? text,
    Rect? origin,
  }) async {
    if (paths.isEmpty) return;
    // ignore: deprecated_member_use
    await Share.shareFiles(
      paths,
      subject: subject,
      text: text,
      sharePositionOrigin: origin,
    );
  }
}
