import 'dart:async';

import 'package:flutter/services.dart';
import 'package:nfc_manager/nfc_manager.dart';

import '../core/nfc_launch.dart';

/// NFC 碰一碰：写入 `aipassport://points?card=...&mac=...`，并接收原生层唤起。
class NfcUriService {
  NfcUriService._();

  static const MethodChannel _channel = MethodChannel('aipassport/points');

  /// 冷启动时取走 Activity 携带的 URI（取走即清空）。
  static Future<String?> takeLaunchUri() async {
    try {
      return await _channel.invokeMethod<String>('getLaunchUri');
    } on Object {
      return null;
    }
  }

  /// 监听热启动（App 已在前台或后台）时的 NFC 唤起。
  static void listen(void Function(String uri) onLaunch) {
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'nfcIntent') {
        final uri = call.arguments as String?;
        if (uri != null && uri.isNotEmpty) onLaunch(uri);
      }
      return null;
    });
  }

  static Future<bool> isAvailable() async {
    try {
      return await NfcManager.instance.isAvailable();
    } on Object {
      return false;
    }
  }

  /// 等待用户把卡片贴近手机，写入携带卡片标识的 URI 记录。
  ///
  /// [cardName] 是跨平台稳定的定位标识（iOS 只能靠它扫到卡片）；
  /// [mac] 是 Android 的免扫描加速字段，可为空。
  static Future<void> writeTag({
    required String cardName,
    String mac = '',
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (!await isAvailable()) {
      throw const NfcWriteException('这台手机不支持 NFC，或系统 NFC 未开启');
    }
    final uri = NfcLaunch.uriFor(cardName: cardName, mac: mac);
    if (uri.queryParameters.isEmpty) {
      throw const NfcWriteException('还没拿到卡片标识，请先连接卡片');
    }

    final completer = Completer<void>();
    await NfcManager.instance.startSession(
      alertMessage: '把卡片贴在手机背面，写入碰一碰链接',
      onDiscovered: (NfcTag tag) async {
        try {
          final ndef = Ndef.from(tag);
          if (ndef == null) {
            throw const NfcWriteException('这张卡不支持 NDEF 格式');
          }
          if (!ndef.isWritable) {
            throw const NfcWriteException('卡片已加密，无法写入');
          }
          await ndef.write(
            NdefMessage(<NdefRecord>[
              NdefRecord.createUri(uri),
            ]),
          );
          if (!completer.isCompleted) completer.complete();
        } on Object catch (error) {
          if (!completer.isCompleted) {
            completer.completeError(
              error is NfcWriteException
                  ? error
                  : NfcWriteException('写入失败：$error'),
            );
          }
        }
      },
      onError: (NfcError error) async {
        if (!completer.isCompleted) {
          completer.completeError(NfcWriteException(error.message));
        }
      },
    );

    try {
      await completer.future.timeout(
        timeout,
        onTimeout: () => throw const NfcWriteException('等待超时，请把手机贴紧卡片再试'),
      );
    } finally {
      try {
        await NfcManager.instance.stopSession();
      } on Object {
        // 会话已结束时忽略
      }
    }
  }
}

class NfcWriteException implements Exception {
  const NfcWriteException(this.message);

  final String message;

  @override
  String toString() => message;
}
