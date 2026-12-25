import 'dart:typed_data';

import 'crc32.dart';

/// 卡片 GATT 服务与特征值 UUID（契约 §3）。
class CardUuids {
  CardUuids._();

  static const String service = '0000a195-0000-1000-8000-00805f9b34fb';
  static const String state = '0000a196-0000-1000-8000-00805f9b34fb';
  static const String control = '0000a197-0000-1000-8000-00805f9b34fb';
  static const String history = '0000a198-0000-1000-8000-00805f9b34fb';
  static const String petXfer = '0000a199-0000-1000-8000-00805f9b34fb';

  /// 广播名前缀：`AIPASS-XXXX`。
  static const String advertisedNamePrefix = 'AIPASS-';
}

/// CONTROL 指令字（契约 §3 表）。
class ControlOp {
  ControlOp._();

  static const int bind = 0x01;
  static const int auth = 0x02;
  static const int add = 0x03;
  static const int syncReq = 0x04;
  static const int feed = 0x05;
  static const int resetBind = 0x06;
  static const int setPet = 0x07;
  static const int petList = 0x10;
  static const int petBegin = 0x11;
  static const int petCommit = 0x13;
  static const int petDelete = 0x14;

  /// 卡上 4 槽宠物书：查询单槽 / 设置出战槽 / 写入槽位。
  static const int petBookGet = 0x15;
  static const int petBookSetActive = 0x16;
  static const int petBookSetSlot = 0x17;

  /// 卡片标题读写（title[26] UTF-8）。
  static const int titleSet = 0x18;
  static const int titleGet = 0x19;

  static String describe(int op) {
    switch (op) {
      case bind:
        return 'BIND';
      case auth:
        return 'AUTH';
      case add:
        return 'ADD';
      case syncReq:
        return 'SYNC_REQ';
      case feed:
        return 'FEED';
      case resetBind:
        return 'RESET_BIND';
      case setPet:
        return 'SET_PET';
      case petList:
        return 'PET_LIST';
      case petBegin:
        return 'PET_BEGIN';
      case petCommit:
        return 'PET_COMMIT';
      case petDelete:
        return 'PET_DELETE';
      case petBookGet:
        return 'PET_BOOK_GET';
      case petBookSetActive:
        return 'PET_BOOK_SET_ACTIVE';
      case petBookSetSlot:
        return 'PET_BOOK_SET_SLOT';
      case titleSet:
        return 'TITLE_SET';
      case titleGet:
        return 'TITLE_GET';
      default:
        return 'OP_0x${op.toRadixString(16).padLeft(2, '0')}';
    }
  }
}

/// CONTROL 响应状态码（契约 §3）。
class CardStatus {
  CardStatus._();

  static const int ok = 0;
  static const int unauthenticated = 1;
  static const int wrongPin = 2;
  static const int locked = 3;
  static const int noSpace = 4;
  static const int crcError = 5;
  static const int insufficientPoints = 6;
  static const int notAllowed = 7;

  static String describe(int status) {
    switch (status) {
      case ok:
        return '成功';
      case unauthenticated:
        return '未鉴权';
      case wrongPin:
        return '密码错误';
      case locked:
        return '已锁定';
      case noSpace:
        return '空间不足';
      case crcError:
        return 'CRC 错误';
      case insufficientPoints:
        return '积分不足';
      case notAllowed:
        return '状态不允许';
      default:
        return '未知状态($status)';
    }
  }
}

/// 绑定状态（STATE.bind_state）。
class BindState {
  BindState._();

  static const int unbound = 0;
  static const int unauthenticated = 1;
  static const int authenticated = 2;
}

/// 家长角色。
class ParentRole {
  ParentRole._();

  static const int member = 0;
  static const int admin = 1;
}

/// 家长槽位上限（契约 §3：1..8）。
const int kParentSlotCount = 8;

/// 卡片流水容量（契约 §3：480 条）。
const int kHistoryCapacity = 480;

/// 宠物仓库槽位（契约 §3：32）。
const int kPetSlotCount = 32;

/// 卡上固定宠物槽位（契约 §3：4，各自独立成长，可切换出战）。
const int kCardPetSlotCount = 4;

/// 卡片标题字段字节容量（线上 title[26]，UTF-8 + `\0` 填充）。
const int kCardTitleBytes = 26;

/// 卡片标题有效内容的 UTF-8 字节上限（固件 POINTS_TITLE_MAX_UTF8 = 24，
/// 即 8 个汉字）。校验/编码按此截断，字段本身仍按 [kCardTitleBytes] 补 0。
const int kCardTitleMaxUtf8Bytes = 24;

/// 卡片标题最多 8 个字符（汉字／Unicode 字符，按 rune 计）。
const int kCardTitleMaxChars = 8;

/// 卡片标题为空时 App 与固件展示的默认文案。
const String kDefaultCardTitle = '我的积分卡';

/// 卡片喂养在 HISTORY.meta 高 4 位中的标记。
const int kFeedMetaSlot = 15;

/// 行为枚举（契约 §5）。
class Reason {
  const Reason({
    required this.id,
    required this.label,
    required this.delta,
    required this.icon,
    required this.tone,
  });

  final int id;
  final String label;

  /// 默认分值（自定义为 0，运行时由 UI 决定）。
  final int delta;

  /// UI 图标 key（对应 [ReasonIcons]）。
  final String icon;

  /// UI 配色 key。
  final String tone;

  static const int custom = 0x00;
  static const int sleep = 0x01;
  static const int tidy = 0x02;
  static const int homework = 0x03;
  static const int reading = 0x04;
  static const int chores = 0x05;
  static const int outdoor = 0x06;
  static const int progress = 0x07;
  static const int polite = 0x08;
  static const int reward = 0x10;
  static const int deduct = 0x11;
  static const int feed = 0x20;
  static const int special = 0xFF;

  /// 加分页 2×3 行为网格（与设计稿顺序一致）。
  static const List<Reason> quickGrid = <Reason>[
    Reason(id: sleep, label: '按时睡觉', delta: 2, icon: 'moon', tone: 'yellow'),
    Reason(id: tidy, label: '收拾玩具', delta: 1, icon: 'teddy', tone: 'mint'),
    Reason(id: reading, label: '阅读30分', delta: 2, icon: 'book', tone: 'blue'),
    Reason(id: homework, label: '完成作业', delta: 3, icon: 'pencil', tone: 'pink'),
    Reason(id: chores, label: '帮忙家务', delta: 2, icon: 'broom', tone: 'purple'),
    Reason(id: outdoor, label: '户外运动', delta: 1, icon: 'run', tone: 'peach'),
  ];

  static const Reason rewardReason =
      Reason(id: reward, label: '兑换奖励', delta: -10, icon: 'gift', tone: 'pink');
  static const Reason customReason = Reason(
      id: custom, label: '自定义分值', delta: 0, icon: 'star', tone: 'yellow');
  static const Reason deductReason =
      Reason(id: deduct, label: '扣分', delta: -1, icon: 'minus', tone: 'pink');

  static const List<Reason> all = <Reason>[
    customReason,
    ...quickGrid,
    Reason(id: progress, label: '学习进步', delta: 5, icon: 'star', tone: 'yellow'),
    Reason(id: polite, label: '礼貌助人', delta: 2, icon: 'heart', tone: 'mint'),
    rewardReason,
    deductReason,
    Reason(id: feed, label: '喂养宠物', delta: 0, icon: 'pet', tone: 'peach'),
    Reason(id: special, label: '特殊奖励', delta: 0, icon: 'gift', tone: 'purple'),
  ];

  static Reason? byId(int id) {
    for (final reason in all) {
      if (reason.id == id) return reason;
    }
    return null;
  }

  static String labelOf(int id) => byId(id)?.label ?? '其他行为';
}

/// 宠物形态／成长阶段（契约 §5）。
class PetStage {
  PetStage._();

  static const int egg = 0;
  static const int baby = 1;
  static const int growing = 2;
  static const int advanced = 3;

  static const List<String> labels = <String>['蛋', '幼体', '成长体', '进阶体'];

  static String labelOf(int stage) =>
      stage >= 0 && stage < labels.length ? labels[stage] : '未知';

  /// 该阶段单次喂养消耗的积分：蛋／幼体／成长体统一 5 分，进阶体不可喂养。
  static int feedCost(int stage) => stage >= egg && stage <= growing ? 5 : 0;

  /// 该阶段单次喂养增加的经验（蛋为温暖值，幼体／成长体为成长值）：
  /// 每次 +5，三段目标依次为 50／100／150。
  static int feedXp(int stage) => stage >= egg && stage <= growing ? 5 : 0;

  /// 该阶段进化所需的累计经验：50／100／150（10／20／30 次喂养）。
  static int stageGoal(int stage) {
    switch (stage) {
      case egg:
        return 50;
      case baby:
        return 100;
      case growing:
        return 150;
      default:
        return 0;
    }
  }
}

/// 元素系别（契约 §3 STATE.pet_element）。
class PetElement {
  PetElement._();

  static const int none = 0;
  static const int fire = 1;
  static const int water = 2;
  static const int volt = 3;
  static const int leaf = 4;
  static const int frost = 5;
  static const int stone = 6;
  static const int star = 7;

  static const Map<int, String> labels = <int, String>{
    none: '无',
    fire: '火系',
    water: '水系',
    volt: '雷系',
    leaf: '草系',
    frost: '冰系',
    stone: '岩系',
    star: '星系',
  };

  static const Map<int, String> assets = <int, String>{
    fire: 'assets/pets/fire.pet',
    water: 'assets/pets/water.pet',
    volt: 'assets/pets/volt.pet',
    leaf: 'assets/pets/leaf.pet',
    frost: 'assets/pets/frost.pet',
    stone: 'assets/pets/stone.pet',
    star: 'assets/pets/star.pet',
  };

  static String labelOf(int element) => labels[element] ?? '未知';

  /// 元素在 UI 中的主色。
  static const Map<int, int> argbColors = <int, int>{
    fire: 0xFFE8603C,
    water: 0xFF3D9BE9,
    volt: 0xFF8E6FE0,
    leaf: 0xFF4CAF6D,
    frost: 0xFF66C6D8,
    stone: 0xFFA9744F,
    star: 0xFFF2B530,
  };
}

/// `pin_hash = crc32(ASCII("AIPASS" + 4 位密码))`。
int pinHash(String pin) => Crc32.pinHash(pin);

/// 4 位纯数字密码校验。
bool isValidPin(String pin) => RegExp(r'^\d{4}$').hasMatch(pin);

/// 判断广播名/设备名是否为积分卡。
bool looksLikeCardName(String name) =>
    name.toUpperCase().startsWith(CardUuids.advertisedNamePrefix);

/// 从 `AIPASS-3F2A` 中取出后 4 位。
String cardSuffix(String name) {
  final upper = name.toUpperCase();
  final index = upper.indexOf(CardUuids.advertisedNamePrefix);
  if (index < 0) return '';
  return upper.substring(index + CardUuids.advertisedNamePrefix.length);
}

/// 规范化 BLE MAC：接受 `AA:BB:CC:DD:EE:FF`、`aabbccddeeff` 等写法，
/// 统一成大写冒号格式；不是 6 字节地址时返回空串。
String normalizeMac(String raw) {
  final hex = raw.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
  if (hex.length != 12) return '';
  return <String>[
    for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2),
  ].join(':');
}

/// MAC 后两字节 → 卡片广播名 `AIPASS-XXXX`（与固件 `build_name()` 一致）。
String advertisedNameForMac(String mac) {
  final normalized = normalizeMac(mac);
  if (normalized.isEmpty) return '';
  final hex = normalized.replaceAll(':', '');
  return '${CardUuids.advertisedNamePrefix}${hex.substring(hex.length - 4)}';
}

/// 规范化卡片广播名：`aipass-3f2a` → `AIPASS-3F2A`，非法返回空串。
///
/// 这是**跨平台稳定**的卡片标识：由固件 `build_name()` 用卡片自己的 BT MAC
/// 算出，Android 与 iOS 扫到的广播名一致。iOS 的 `CBPeripheral.identifier`
/// 是每台手机各自生成的随机 UUID，不能写进共享标签，所以定位卡片只认名字。
String normalizeCardName(String raw) {
  final upper = raw.trim().toUpperCase();
  if (!looksLikeCardName(upper)) return '';
  return upper;
}

/// 把字节序列安全转换为 Uint8List。
Uint8List asBytes(List<int> data) =>
    data is Uint8List ? data : Uint8List.fromList(data);
