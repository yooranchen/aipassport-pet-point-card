import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

/// 蓝牙可用状态。原生与 BLE 插件共用同一套语义，UI 直接按状态给引导。
enum BleAvailability {
  /// 蓝牙已开、权限齐全，可以扫描。
  ready,

  /// 缺少运行时权限（Android 12+ 的 SCAN/CONNECT，或旧系统的定位权限）。
  unauthorized,

  /// 权限正常但蓝牙开关处于关闭状态。
  poweredOff,

  /// 这台设备不支持 BLE。
  unsupported,

  /// 还没拿到状态（首次查询中）。
  unknown,
}

/// 蓝牙权限与开关的系统桥接。
///
/// 原生侧 [MethodChannel] 只在 Android 实现；其他平台回退到插件状态，
/// 保证 UI 逻辑单一入口。
class BlePermissionService {
  BlePermissionService._();

  static const MethodChannel _channel = MethodChannel('aipassport/points');

  /// 查询当前状态。Android 走原生（能区分权限/开关），其余平台读插件状态。
  static Future<BleAvailability> check({FlutterReactiveBle? ble}) async {
    try {
      final status = await _channel.invokeMethod<String>('bleStatus');
      final parsed = _fromNative(status);
      if (parsed != null) return parsed;
    } on MissingPluginException {
      // 非 Android：走插件状态。
    } on PlatformException {
      // 原生异常时退到插件状态，避免整个页面卡在 unknown。
    }
    return _fromPlugin(ble ?? FlutterReactiveBle());
  }

  /// 弹出系统权限弹窗；返回用户是否已授权。
  static Future<bool> requestPermissions() async {
    try {
      return await _channel.invokeMethod<bool>('requestBlePermissions') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 跳系统蓝牙设置页（用户手动打开蓝牙）。
  static Future<void> openBluetoothSettings() async {
    try {
      await _channel.invokeMethod<void>('openBluetoothSettings');
    } on Object {
      // 打不开系统设置时静默失败，页面仍保留重试入口。
    }
  }

  /// 跳本 App 的系统设置页（权限被永久拒绝后引导用户手动开启）。
  static Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod<void>('openAppSettings');
    } on Object {
      // 同上。
    }
  }

  static BleAvailability? _fromNative(String? status) {
    switch (status) {
      case 'ready':
        return BleAvailability.ready;
      case 'unauthorized':
        return BleAvailability.unauthorized;
      case 'poweredOff':
        return BleAvailability.poweredOff;
      case 'unsupported':
        return BleAvailability.unsupported;
      default:
        return null;
    }
  }

  static Future<BleAvailability> _fromPlugin(FlutterReactiveBle ble) async {
    try {
      final status = await ble.statusStream.first.timeout(
        const Duration(seconds: 2),
      );
      return _fromPluginStatus(status);
    } on Object {
      return BleAvailability.unknown;
    }
  }

  static BleAvailability _fromPluginStatus(BleStatus status) {
    switch (status) {
      case BleStatus.ready:
        return BleAvailability.ready;
      case BleStatus.unauthorized:
        return BleAvailability.unauthorized;
      case BleStatus.poweredOff:
        return BleAvailability.poweredOff;
      case BleStatus.unsupported:
        return BleAvailability.unsupported;
      case BleStatus.locationServicesDisabled:
        // Android 11 及以下：定位服务关闭同样扫不到广播。
        return BleAvailability.unauthorized;
      case BleStatus.unknown:
        return BleAvailability.unknown;
    }
  }
}
