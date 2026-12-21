import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_contact.dart';
import 'reason_deltas.dart';

/// 本地偏好：家长密码、家长名、上次连接的卡片。
///
/// 密码本身保存在卡片上（pin_hash），这里存明文是为了下次打开 App 自动鉴权，
/// 属于家长本机可信存储。
class AppPrefs {
  AppPrefs._(this._prefs);

  static const String _keyPin = 'parent_pin';
  static const String _keyParentName = 'parent_name';
  static const String _keyDeviceId = 'card_device_id';
  static const String _keyDeviceName = 'card_device_name';
  static const String _keyNfcDone = 'nfc_written';
  static const String _keyRegisteredCards = 'registered_cards';
  static const String _keyBackupCode = 'backup_code';
  static const String _keySafetySnapshot = 'restore_safety_snapshot';
  static const String _keySafetySnapshotAt = 'restore_safety_snapshot_at';
  static const String _keyReasonDeltasPrefix = 'reason_deltas_';
  static const String _keyFeedbackEmail = 'feedback_email';
  static const String _keyPrivacyConsentV1 = 'privacy_consent_v1';

  final SharedPreferences _prefs;

  static Future<AppPrefs> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AppPrefs._(prefs);
  }

  String? get pin => _prefs.getString(_keyPin);

  String? get parentName => _prefs.getString(_keyParentName);

  String? get lastDeviceId => _prefs.getString(_keyDeviceId);

  String? get lastDeviceName => _prefs.getString(_keyDeviceName);

  bool get nfcWritten => _prefs.getBool(_keyNfcDone) ?? false;

  bool get hasPin => (pin ?? '').length == 4;

  Future<void> saveParent({required String pin, required String name}) async {
    await _prefs.setString(_keyPin, pin);
    await _prefs.setString(_keyParentName, name);
  }

  Future<void> saveDevice({required String id, required String name}) async {
    await _prefs.setString(_keyDeviceId, id);
    await _prefs.setString(_keyDeviceName, name);
  }

  Future<void> markNfcWritten() async {
    await _prefs.setBool(_keyNfcDone, true);
  }

  bool isCardRegistered(String id) =>
      _prefs.getStringList(_keyRegisteredCards)?.contains(id) ?? false;

  Future<void> markCardRegistered(String id) async {
    final list = _prefs.getStringList(_keyRegisteredCards) ?? <String>[];
    if (!list.contains(id)) {
      await _prefs.setStringList(_keyRegisteredCards, <String>[...list, id]);
    }
  }

  int cardSlot(String id) => _prefs.getInt('card_slot_$id') ?? 0;

  Future<void> setCardSlot(String id, int slot) async {
    await _prefs.setInt('card_slot_$id', slot);
  }

  Future<void> clearCardRegistration(String id) async {
    final list = _prefs.getStringList(_keyRegisteredCards) ?? <String>[];
    await _prefs.setStringList(
        _keyRegisteredCards, list.where((item) => item != id).toList());
    await _prefs.remove('card_slot_$id');
  }

  // ------------------------------------------------------------- 加分项分值

  String _reasonDeltasKey(String cardId) => '$_keyReasonDeltasPrefix$cardId';

  /// 读取某张卡片的自定义分值；没有或内容损坏时回落到默认配置。
  ReasonDeltas loadReasonDeltas(String cardId) {
    try {
      final raw = _prefs.getString(_reasonDeltasKey(cardId));
      if (raw == null || raw.isEmpty) return ReasonDeltas.defaults();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return ReasonDeltas.defaults();
      return ReasonDeltas.fromJson(
        decoded.map((key, value) => MapEntry(key.toString(), value)),
      );
    } on Object {
      return ReasonDeltas.defaults();
    }
  }

  Future<void> saveReasonDeltas(String cardId, ReasonDeltas deltas) async {
    await _prefs.setString(
      _reasonDeltasKey(cardId),
      jsonEncode(deltas.toJson()),
    );
  }

  Future<void> clearReasonDeltas(String cardId) async {
    await _prefs.remove(_reasonDeltasKey(cardId));
  }

  Future<void> clearDevice() async {
    await _prefs.remove(_keyDeviceId);
    await _prefs.remove(_keyDeviceName);
  }

  // ------------------------------------------------------------- 隐私同意

  /// 当前隐私政策版本是否已由用户明确同意。
  bool get hasPrivacyConsent => _prefs.getBool(_keyPrivacyConsentV1) ?? false;

  /// 记录用户已同意当前隐私政策；写入失败时返回 false。
  Future<bool> acceptPrivacyConsent() async {
    try {
      return await _prefs.setBool(_keyPrivacyConsentV1, true);
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------- 意见反馈

  /// 当前生效的反馈邮箱：优先用用户改过的，未设置或内容非法时回落到默认邮箱。
  String get feedbackEmail {
    final value = (_prefs.getString(_keyFeedbackEmail) ?? '').trim();
    return isValidEmailAddress(value) ? value : AppContact.feedbackEmail;
  }

  /// 保存反馈邮箱；成功返回 true，非法值或写入失败返回 false（不抛异常）。
  ///
  /// 传空字符串或默认邮箱时清除自定义值。legacy SharedPreferences 在写平台
  /// 存储前就会更新内存缓存，所以失败时要从磁盘重新加载，避免界面报失败、
  /// 再次进入却显示未真正保存的新邮箱。
  Future<bool> saveFeedbackEmail(String value) async {
    final trimmed = value.trim();
    var saved = false;
    try {
      if (trimmed.isEmpty || trimmed == AppContact.feedbackEmail) {
        saved = await _prefs.remove(_keyFeedbackEmail);
      } else if (isValidEmailAddress(trimmed)) {
        saved = await _prefs.setString(_keyFeedbackEmail, trimmed);
      } else {
        return false;
      }
    } catch (_) {
      saved = false;
    }
    if (!saved) {
      try {
        await _prefs.reload();
      } catch (_) {
        // 重新加载也失败时保持现状，至少不向调用方抛异常。
      }
    }
    return saved;
  }

  // ------------------------------------------------------------- 备份与恢复

  /// 单独设置过的家庭备份码，未设置时为 `null`。
  String? get customBackupCode {
    final value = (_prefs.getString(_keyBackupCode) ?? '').trim();
    return value.isEmpty ? null : value;
  }

  /// 实际使用的家庭备份码：默认与家长密码一致。
  String get backupCode => customBackupCode ?? (pin ?? '');

  bool get hasBackupCode => backupCode.isNotEmpty;

  bool get usesParentPinAsBackupCode => customBackupCode == null;

  /// 保存家庭备份码；传空字符串表示恢复成「与家长密码一致」。
  Future<void> saveBackupCode(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await _prefs.remove(_keyBackupCode);
    } else {
      await _prefs.setString(_keyBackupCode, trimmed);
    }
  }

  /// 恢复前留下的安全快照（明文 JSON，仅存本机）。
  String? get safetySnapshotJson => _prefs.getString(_keySafetySnapshot);

  DateTime? get safetySnapshotAt {
    final raw = _prefs.getString(_keySafetySnapshotAt);
    if (raw == null) return null;
    return DateTime.tryParse(raw);
  }

  Future<void> saveSafetySnapshot(String json, DateTime at) async {
    await _prefs.setString(_keySafetySnapshot, json);
    await _prefs.setString(_keySafetySnapshotAt, at.toIso8601String());
  }

  Future<void> clearSafetySnapshot() async {
    await _prefs.remove(_keySafetySnapshot);
    await _prefs.remove(_keySafetySnapshotAt);
  }

  Future<void> clearAll() async {
    await _prefs.clear();
  }
}
