# AI 积分卡 · 家长端（Android）

「AI Passport 儿童积分卡」的家长手机 App：通过 BLE 连接实体积分卡，给孩子的行为加分、查看明细、喂养像素宠物、管理宠物仓库，并把 `aipassport://points?card=<广播名>&mac=<BLE 地址>` 写入卡片 NFC 标签实现「碰一碰」直连。

对接契约见 [`../docs/CONTRACT.md`](../docs/CONTRACT.md)。

## 环境

- Flutter 3.27.4 / Dart 3.6.2
- OpenJDK 17+（本机用 21，已写在 `android/gradle.properties` 的 `org.gradle.java.home`）
- Android SDK 35

依赖版本（受 Dart 3.6.2 约束，不要随手升级）：

| 依赖 | 版本 | 说明 |
| --- | --- | --- |
| `flutter_reactive_ble` | 5.6.0 | BLE GATT 客户端；`reactive_ble_mobile` / `reactive_ble_platform_interface` 通过 `dependency_overrides` 固定 5.4.1，因为 5.6.0 的 mobile 包要求 Dart ≥3.11 |
| `nfc_manager` | 3.5.1 | 3.x 内置 `Ndef`，用于写 URI |
| `shared_preferences` | 2.5.3 | 本地保存家长密码与卡片 id |
| `file_picker` | 6.2.1 | 选微信 / 文件里收到的 `.pet` 宠物包 |
| `share_plus` | 7.2.2 | 系统分享宠物包与积分明细 CSV |
| `path_provider` | 2.1.5 | 临时目录：待分享文件先落盘再分享 |
| `cryptography` | 2.9.0 | 加密备份：PBKDF2-HMAC-SHA256 + AES-256-GCM（纯 Dart 实现，Android 无需额外插件） |
| `url_launcher` | 6.3.2 | 意见反馈：用 `mailto:` 调起系统邮件 App 发送反馈邮件 |

> 新增的三个插件同样锁在兼容 Dart 3.6.2 的版本；`file_picker 6.2.1` 会在 `pub get` 时提示桌面平台缺少内联实现，Android 构建不受影响。

## 运行与验收

```bash
flutter pub get
flutter analyze          # 0 issues
flutter test             # 单元测试 + 页面冒烟测试
flutter build apk --debug
# 产物：build/app/outputs/flutter-apk/app-debug.apk
```

正式包（签名配置见下文「正式签名 Release APK」）：

```bash
flutter build apk --release --split-per-abi
~/Library/Android/sdk/build-tools/35.0.1/apksigner verify --print-certs \
  build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

> 执行 `flutter` 命令时可能看到 `Error detected in pubspec.yaml: Unexpected child "config" found under "flutter"`，这是 `flutter_reactive_ble 5.6.0` 自带的 `flutter: config: enable-swift-package-manager` 字段（Flutter 3.27 尚不识别该字段）导致的提示，不影响分析与 Android 构建。

没有硬件时，在连接页点「进入演示模式」：内置 `MockCard` 会完整模拟积分账本、家长槽位、密码锁定、喂养进化与 32 槽宠物仓库，演示密码 `1234`。演示模式下导入 `.pet` 同样会写进 MockCard 仓库，可以先把分享/导入链路走通。

## 宠物包（.pet）导入与分享

家长之间互发新宠物，用的就是契约 §4 的 `.pet` 原文件，不额外打包。

**导入**：宠物页 →「导入 .pet 文件」→ 系统文件选择器（可从「微信」里选刚接收的文件）→ 本地校验 → 确认弹窗 → `uploadPet` 写入卡片。

- 校验顺序：非空 → 长度 ≥ 32 B → 体积 ≤ 512 KB → 文件头 `APET` → `PetPackage.parse` 校验声明长度、payload CRC32 与四形态结构。任何一步失败都只弹中文原因，不会碰卡片。
- 写入走既有 `PET_BEGIN → PET_XFER 分块 → PET_COMMIT`，与「写入内置宠物」完全同一条链路；演示模式写入 `MockCard`。
- 需要先解锁家长密码（与写内置宠物一致）。

**分享**：宠物页 →「分享宠物包」→ 选一只或「全部 7 只一起分享」。App 会把 `assets/pets/*.pet` 复制到临时目录（`<tmp>/aipassport_share/pets/<名称>-<id>.pet`），再用 `share_plus` 调起系统分享面板（微信 / QQ / 保存到文件）。对方用「导入 .pet 文件」即可收下。

## 积分明细导出 CSV

明细页右上角「导出」把当前**已同步**的流水写成 CSV 并分享 / 保存：

- 编码：UTF-8 **带 BOM**（`EF BB BF`），Excel / WPS 直接打开中文不乱码；行尾 CRLF。
- 列：`序号,时间,事项,分值,操作人,是否估算`；时间为 `YYYY-MM-DD HH:mm:ss`；分值保留正负号（如 `-10`）；喂养记录事项为「喂养宠物」、操作人为「卡片喂养」。
- 含逗号、引号、换行或首尾空格的字段会加双引号并把内部 `"` 翻倍，列数始终为 6。
- 记录按时间正序（最早在前）排列，同秒按卡片索引升序，序号从 1 连续递增。
- 文件名 `积分明细-YYYY-MM-DD-HHmm.csv`，落在 `<tmp>/aipassport_share/csv/`。
- 没有记录时只提示，不生成空文件。

## 加密备份与恢复（本地 `.apbk`）

入口：首页右上角「⋯」→ **备份与恢复**。备份内容 = 卡片状态（余额、累计、写入次数、宠物 id/属性/阶段、成长值、温暖值、喂养次数）+ 全部流水 + 预留的自定义行为配置。

### 用法

「导出本地加密备份」把 `.apbk` 交给系统分享（微信 / 文件 / 收藏）；恢复时「从本地备份文件恢复」选文件 + 输备份码。全程离线，不依赖网络。

### 加密容器（`.apbk`）

```
"APBK1"(5B) | salt(16B) | nonce(12B) | AES-256-GCM 密文 + tag(16B)
```

- 密钥：PBKDF2-HMAC-SHA256，**100,000 次迭代**，从「家庭备份码」+ 每次随机的 16 B salt 派生 32 B；
- 加密：AES-256-GCM，每次随机 12 B nonce，tag 16 B；
- 备份码：默认与家长密码一致，可在页面里单独修改（不影响家长密码）；
- 失败语义：**备份码错**或**密文/标签被改**都抛 `BackupCodeException`（AES-GCM 校验失败，二者不可区分），文件头不对、被截断抛 `BackupContainerException`，两种情况都绝不返回脏数据。

想脱离手机验证一份备份，可用 Python 独立解密（`cryptography` 包）：

```python
import hashlib, json
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

blob = open('AIPASS-3F2A-20261219-215000.apbk', 'rb').read()
assert blob[:5] == b'APBK1'
salt, nonce, body = blob[5:21], blob[21:33], blob[33:]
key = hashlib.pbkdf2_hmac('sha256', '1234'.encode(), salt, 100000, 32)
print(json.loads(AESGCM(key).decrypt(nonce, body, b'')))
```

### 恢复安全保护

1. **预览**：恢复时间、总分、流水条数、宠物阶段，并对照本机当前值；本机 `write_count` 大于备份时红字提示「本机数据更新，恢复将回退」，按钮变成「仍然恢复」；
2. **留底**：确认后先把「恢复前」的快照写进内存 + `SharedPreferences`，页面底部出现「回退到恢复前的数据」；
3. **合并到 App**：内存态立即替换成备份内容（不改卡片）；
4. **询问写回**：弹「同时写回卡片？」→ 调 `transport.restoreToCard`（`0x08 RESTORE_BEGIN → 0x09 RESTORE_CHUNK → 0x0A COMMIT`，写回时按流水重算 `feed_count`、`warmth`）。卡片返回未鉴权时提示「请在卡片上长按上键 5 秒打开重置窗口」，不会静默失败。

### 相关文件

```
lib/services/backup/
  backup_snapshot.dart    快照模型 + JSON（version / card_id / exported_at / state / history / behaviors）
  backup_crypto.dart      APBK1 容器：PBKDF2 + AES-256-GCM
  backup_service.dart     快照 → 加密 → 本地文件；预览、留底、合并、写回
lib/ui/pages/backup_page.dart  备份与恢复界面
```

### 验收

```bash
flutter analyze                                  # 0 issues
flutter test                                     # 含 backup_* 测试文件
```

## 正式签名 Release APK

证书放在仓库根目录的 `keystore/`（`points-pet-card/keystore/`，不在 `app/` 内）：

```
keystore/
  release.jks      # RSA 2048，alias=aipassport，有效期 10000 天
  key.properties   # storePassword / keyPassword / keyAlias / storeFile
  .gitignore       # 忽略 key.properties 与 *.jks
```

`app/android/app/build.gradle` 的读取顺序：

1. `points-pet-card/keystore/key.properties`
2. `app/android/key.properties`（换机器 / CI 时把证书和口令放这里）
3. 都没有 → `signingConfigs.debug`，保证 `flutter build apk --release` 在任何机器都能跑通

`storeFile` 支持绝对路径或相对路径（相对路径先按 `android/` 解析，再按 `key.properties` 所在目录解析），所以 `storeFile=../keystore/release.jks` 在两种放置方式下都指向同一个文件。构建 release 时 Gradle 会打印实际使用的证书来源：`[signing] release 使用正式证书：…`。

验证签名（应为 `CN=AI Passport…`，而不是 `CN=Android Debug`）：

```bash
~/Library/Android/sdk/build-tools/35.0.1/apksigner verify --print-certs \
  build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

注意：`key.properties` 与 `*.jks` 已在 `app/android/.gitignore` 和 `keystore/.gitignore` 中排除，**不要**把证书或口令提交到任何仓库；换机器时靠安全渠道传输，丢失证书将无法覆盖安装升级。

## 目录结构

```
lib/
  main.dart                 启动：读偏好 → PointsApp
  app.dart                  MaterialApp + 控制器 + NFC 唤起处理
  core/
    crc32.dart              标准 CRC-32/ISO-HDLC（pin_hash、.pet、PET_BEGIN 共用）
    bytes.dart              小端读写器
    protocol.dart           UUID / op / 状态码 / 行为枚举 / 阶段 / 元素
  models/
    card_state.dart         20 B STATE
    tx_record.dart          12 B HISTORY + 家长槽
    pet_package.dart        .pet 解析/打包 + RGB565 + RGBA 解码
    pet_slot.dart           24 B PET_LIST 记录
  services/
    card_transport.dart     传输层抽象 + 响应/异常/设备模型
    ble_card_transport.dart 真实 BLE：扫描、连接、MTU 247、订阅、CONTROL 请求响应、HISTORY、PET_XFER
    mock_card.dart          内存模拟卡（演示与测试）
    history_merge.dart      流水合并去重 + 按家长汇总
    preferences.dart        shared_preferences 封装
    pet_assets.dart         7 个内置 .pet
    pet_transfer.dart       .pet 导入校验（APET / 长度 / CRC32）+ 分享文件名
    history_csv.dart        积分明细 CSV（UTF-8 BOM / CRLF / 转义）
    share_service.dart      写临时目录 + share_plus 系统分享
    backup/                 加密备份与恢复（快照 / APBK1 加密 / 编排）
    card_controller.dart    会话状态（ChangeNotifier）
    nfc_service.dart        Ndef 写入 + MethodChannel 唤起
  theme/app_theme.dart      奶油白 / 活力橙 / 薄荷绿
  ui/
    format.dart             中文日期
    widgets/                卡片、按钮、像素宠物、密码键盘、Toast、行为图标
    pages/                  connect / pin / nfc / home_shell / home / add_points / history / pets / backup
assets/pets/*.pet           内置宠物资源（7 × 27840 B）
tool/gen_pets.dart          程序化生成 .pet 的脚本
test/                       crc32 / pet_package / mock_card / parent_merge / history_csv / pet_transfer / ui_smoke / backup_*
```

## 协议实现要点

- BLE：Service `0xa195`，特征 `a196` STATE、`a197` CONTROL、`a198` HISTORY、`a199` PET_XFER；连接后请求 MTU 247。
- CONTROL 为「请求-响应」模式：按 `op` 匹配通知回来的 `[op, status, data...]`，10 秒超时。
- HISTORY：`SYNC_REQ(since_count)` 后收集 12 B 记录，直至 `[0x04, 0, latest_count]` 结束；本地按「时间+分值+行为+meta」签名去重。
- PET_XFER 分块：App 侧定义 `[offset(u32)][data]` 写入，卡片回执 `[offset(u32)][received(u32)]`（8 B 通知），直到整包写完再发 `PET_COMMIT`。
- `.pet` 调色板索引 0 视为背景，解码 RGBA 时输出透明，便于叠在卡片上。
- Android 12+ 使用 `BLUETOOTH_SCAN`（`neverForLocation`）+ `BLUETOOTH_CONNECT`；Android ≤11 回退到定位权限。
- NFC：`MainActivity` 用 `MethodChannel("aipassport/points")` 把冷启动 Intent 与 `onNewIntent` 的 `aipassport://points?card=...&mac=...` 交给 Flutter。`card`（广播名 `AIPASS-XXXX`）是跨平台主标识，`mac` 只是 Android 免扫描加速；Flutter 先按 `mac` 直连，失败再按 `card` 扫描，连上后用本机保存的家长密码自动鉴权，失败才落到密码页。只有 `mac` 的旧标签与无参数标签均兼容。详见 `docs/NFC-PLAN.md`。
