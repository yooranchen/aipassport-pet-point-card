/// 应用信息与联系方式，集中维护，发版前如需更换邮箱只改这里。
class AppContact {
  AppContact._();

  /// 公开开发者名称。
  static const String developerName = 'yooranchen';

  /// 关于弹窗中展示的开发者称谓。
  static const String developerLabel = '个人开发者 $developerName';

  /// 意见反馈邮箱（发版前替换为公开联系邮箱）。
  static const String feedbackEmail = 'yooranchen@gmail.com';

  /// 项目公开仓库地址。
  static const String githubUrl =
      'https://github.com/yooranchen/aipassport-pet-point-card';

  /// 关于弹窗中展示的 GitHub 文本。
  static const String githubLabel =
      'github.com/yooranchen/aipassport-pet-point-card';

  /// 安卓安装包蒲公英下载页（公测）。
  static const String pgyerUrl = 'https://www.pgyer.com/aijifenka';

  /// 关于弹窗中展示的蒲公英下载文本。
  static const String pgyerLabel = 'pgyer.com/aijifenka';

  /// 设置面板「关于」与反馈邮件正文里展示的版本信息。
  static const String versionLabel = '积分卡家长端 v1.0 · 协议 v1';
}

/// 邮箱地址最大长度（RFC 5321 限制）。
const int maxEmailLength = 254;

final RegExp _localPartPattern = RegExp(
  r"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*$",
);
final RegExp _domainLabelPattern =
    RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$');
final RegExp _tldPattern = RegExp(r'^[A-Za-z]{2,63}$');

/// 邮箱格式校验：`本地部分@域名.后缀`。
///
/// 规则：总长不超过 254、本地部分不超过 64 且点号不能连续／首尾出现、
/// 域名至少两段且每段不以连字符开头结尾、后缀为 2–63 位字母。
bool isValidEmailAddress(String value) {
  final email = value.trim();
  if (email.isEmpty || email.length > maxEmailLength) return false;
  final at = email.indexOf('@');
  if (at <= 0 || at != email.lastIndexOf('@')) return false;

  final local = email.substring(0, at);
  if (local.length > 64 || !_localPartPattern.hasMatch(local)) return false;

  final domain = email.substring(at + 1);
  if (domain.isEmpty || domain.length > 253) return false;
  final labels = domain.split('.');
  if (labels.length < 2) return false;
  if (!labels.every(_domainLabelPattern.hasMatch)) return false;
  return _tldPattern.hasMatch(labels.last);
}
