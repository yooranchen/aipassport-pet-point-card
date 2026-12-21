import 'package:flutter/material.dart';

import '../../core/app_contact.dart';
import '../../theme/app_theme.dart';
import '../widgets/app_contact_block.dart';
import '../widgets/primary_button.dart';
import '../widgets/soft_card.dart';

/// App 内可离线查看的隐私政策，内容与「上架合规文档/隐私政策.html」保持一致。
class PrivacyPolicyPage extends StatelessWidget {
  const PrivacyPolicyPage({super.key});

  static const List<_PolicySection> _sections = <_PolicySection>[
    _PolicySection(
      '一、适用范围与同意',
      paragraphs: <String>[
        '本政策适用于个人开发者 yooranchen 开发和运营的“AI积分卡”家长端移动应用（包名：cn.aipassport.points.app，以下简称“本 App”）。',
        '首次使用本 App 前，我们会以显著弹窗请您阅读并确认本政策。如您不同意，可停止使用本 App。蓝牙、NFC、文件读取等权限会在具体功能场景中另行申请，拒绝后仅影响对应功能。',
      ],
    ),
    _PolicySection(
      '二、我们处理的信息',
      bullets: <String>[
        '家长资料与鉴权信息：家长称呼、家长密码 / PIN、家长槽位和绑定设备标识，用于身份校验、多家长区分和自动连接。',
        '蓝牙与 NFC 信息：设备广播名、蓝牙 MAC / 设备标识、连接状态、通信数据及 NFC 连接参数，用于扫描、连接和“碰一碰”唤起。',
        '积分与宠物数据：积分余额、流水、操作家长槽位、宠物属性、阶段、成长值和宠物仓库，主要保存在配套硬件卡片中。',
        '您主动导出的文件：积分明细 CSV、.pet 宠物包及您主动选择的保存或分享目标，由系统文件选择器、分享面板或第三方应用处理。',
        '意见反馈与联系：您主动发送的发件邮箱、邮件主题、反馈内容和附件，仅用于回复、排查问题和改进产品。',
        '当前正式版本未接入第三方统计、崩溃上报、广告、推送、支付或地图 SDK。',
      ],
    ),
    _PolicySection(
      '三、系统权限',
      bullets: <String>[
        '蓝牙扫描与连接：用于查找、连接积分卡并读写本地业务数据。',
        '定位权限：仅 Android 11 及以下系统在 BLE 扫描时由系统要求，本 App 不收集或使用地理位置。',
        '文件读取权限：仅 Android 12 及以下系统在您主动选择 .pet 文件时读取所选文件，不扫描其他文件。',
        'NFC：用于读取碰一碰链接和写入连接信息；不使用 NFC 时不主动读取标签。',
        '震动：用于连接、写入或操作反馈。',
      ],
      paragraphs: <String>[
        '2026 年 12 月 21 日构建的 release 合并 Manifest 未声明互联网访问权限；调试构建的联网权限仅用于 Flutter 开发工具。',
      ],
    ),
    _PolicySection(
      '四、第三方组件与系统能力',
      bullets: <String>[
        'flutter_reactive_ble、nfc_manager：完成本地蓝牙连接和 NFC 读写。',
        'shared_preferences：保存家长称呼、设备标识、功能开关与本地配置。',
        'file_picker、share_plus、path_provider：处理您主动选择的文件、系统分享和临时文件。',
        'url_launcher：通过 mailto: 调起系统邮件 App；邮件由您确认后通过所选邮件 App 发送。',
        'cryptography：用于源码中保留的本地 .apbk 加密备份模块；当前设置页未提供入口，不上传云端。',
        '系统剪贴板：仅在您点击“复制”时写入反馈邮箱，不读取剪贴板中的其他内容。',
      ],
    ),
    _PolicySection(
      '五、共享、转让与公开披露',
      paragraphs: <String>[
        '我们不会出售您的个人信息，也不会将当前版本的积分、家长信息或宠物数据上传至开发者服务器。',
        '当您主动通过系统分享、邮件或第三方应用发送文件时，相关数据由您选择的第三方处理，适用其自身隐私政策。',
        '如法律法规或有权机关依法要求，我们会在法律允许范围内核验并配合。',
      ],
    ),
    _PolicySection(
      '六、儿童个人信息保护',
      paragraphs: <String>[
        '本 App 是面向家长或其他监护人的积分卡管理工具，不向不满十四周岁儿童提供独立账号、社交、广告或消费服务。',
        '请监护人仅在家庭教育所需范围内录入儿童信息，避免录入身份证号、学校、住址、人脸、声纹等敏感信息。',
      ],
    ),
    _PolicySection(
      '七、保存、删除与卸载',
      bullets: <String>[
        '积分、流水和宠物成长记录主要保存在硬件卡片中，可通过硬件恢复出厂或擦除流程删除。',
        '家长称呼、鉴权信息、设备标识和自定义配置保存在本机，可通过系统“清除存储”或卸载 App 删除。',
        '导出的 CSV、.pet 文件和通过第三方应用发送的副本，需要在对应位置手动删除。',
        '源码保留的离线加密备份模块仅处理本地 .apbk 文件，当前版本未开放设置入口，也不会上传云端。',
      ],
    ),
    _PolicySection(
      '八、您的权利',
      paragraphs: <String>[
        '您可以在 App 内查看积分、流水和配置，在系统设置中撤回蓝牙、定位、NFC 等权限，清除 App 数据或卸载 App，也可以通过硬件重置处理卡片数据。',
        '如需进一步查阅、更正、删除信息或投诉举报，可通过本政策末尾方式联系我们。',
      ],
    ),
    _PolicySection(
      '九、安全措施与政策更新',
      paragraphs: <String>[
        '我们采用家长 PIN 校验、近场通信和文件格式校验等与本地硬件工具相匹配的安全措施，但任何存储方式都无法保证绝对安全，请妥善保管设备、卡片和家长密码。',
        '当功能、权限、第三方组件或法律要求发生变化时，我们可能更新本政策，并通过 App 内提示或商店更新说明告知。',
        '若未来新增云备份、账号、统计、广告、推送或其他联网服务，本政策将同步重写，并重新评估 APP 备案与监护人同意要求。',
      ],
    ),
    _PolicySection(
      '十、联系我们',
      paragraphs: <String>[
        '开发者 / 运营者：${AppContact.developerLabel}',
        '我们会在核实身份后的合理期限内处理您的请求。',
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            PageHeader(
              title: '隐私政策',
              onBack: () => Navigator.of(context).maybePop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SoftCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'AI积分卡家长端隐私政策',
                            style: AppTheme.title.copyWith(fontSize: 21),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '版本 V1.0 · 更新日期 2026-12-21 · 生效日期 2026-12-21',
                            style: AppTheme.hint.copyWith(fontSize: 12),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '当前版本无账号、无自有服务器。App 通过蓝牙 / NFC 与配套硬件本地通信，积分和宠物数据主要保存在卡片中；CSV、宠物包由您通过系统能力主动导出。',
                            style: AppTheme.body.copyWith(height: 1.55),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    for (final section in _sections) ...<Widget>[
                      _PolicySectionView(section: section),
                      const SizedBox(height: 18),
                    ],
                    SoftCard(
                      padding: const EdgeInsets.all(14),
                      child: AppContactBlock(),
                    ),
                    const SizedBox(height: 18),
                    PrimaryButton(
                      label: '我已了解',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PolicySection {
  const _PolicySection(
    this.title, {
    this.paragraphs = const <String>[],
    this.bullets = const <String>[],
  });

  final String title;
  final List<String> paragraphs;
  final List<String> bullets;
}

class _PolicySectionView extends StatelessWidget {
  const _PolicySectionView({required this.section});

  final _PolicySection section;

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            section.title,
            style: AppTheme.headline.copyWith(fontSize: 16),
          ),
          const SizedBox(height: 10),
          for (final paragraph in section.paragraphs) ...<Widget>[
            SelectableText(
              paragraph,
              style: AppTheme.body.copyWith(height: 1.55),
            ),
            const SizedBox(height: 8),
          ],
          for (final bullet in section.bullets) ...<Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text('•', style: TextStyle(color: AppColors.orange)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    bullet,
                    style: AppTheme.body.copyWith(height: 1.5),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}
