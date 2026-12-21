# NFC 碰一碰：跨平台载荷设计（card 为主 + mac 加速）

> 状态：**已落地**。当前只编译 Android，但标签内容对 iOS 同样有效，
> 将来接 iOS 不需要重写标签。
>
> 一句话：标签主标识是**卡片自己的广播名** `AIPASS-XXXX`；BLE MAC 只是
> Android 的免扫描加速字段。

## 1. 标签格式

```text
aipassport://points?card=AIPASS-3F2A&mac=AABBCCDDEEFF
```

| 参数 | 必填 | 含义 |
| --- | --- | --- |
| `card` | 是 | 卡片广播名，跨平台稳定，是定位卡片的唯一可靠依据 |
| `mac` | 否 | Android 免扫描直连用；iOS 忽略 |

兼容规则：

- 只写 `mac` 的旧标签 → 由 MAC 后两字节推导 `card`，仍然可用。
- 两者都缺 → 仅唤起 App 并刷新（最早只写 scheme 的标签）。

## 2. 为什么主标识不能是 MAC

| 平台 | `DiscoveredDevice.id` 含义 |
| --- | --- |
| Android | 真实 BLE MAC，`AA:BB:CC:DD:EE:FF` |
| iOS | `CBPeripheral.identifier`，系统为每个外设随机生成，每台手机不同 |

iOS 上 CoreBluetooth **不暴露 MAC**，`identifier` 还会随「删 App / 重置网络 /
换手机」变化。写进共享标签后，换台手机必然对不上。

而广播名由固件 `points_ble.c` 的 `build_name()` 用**卡片自己的 BT MAC** 生成
（`AIPASS-%02X%02X`），Android 与 iOS 扫到的一致，且不需要改固件。

## 3. 连接策略

```text
碰一碰 → 解析 card / mac
  ├─ 已连着同一张卡 → 只刷新数据
  ├─ 有 mac  → connectByMac()        // Android 免扫描直连
  │     └─ 失败 → connectByCardName()
  └─ 无 mac  → connectByCardName()   // iOS 走这条，扫到广播名再连
        └─ 12 s 超时 → 提示「没找到 AIPASS-XXXX」
```

连上后用本机保存的家长密码 `authenticateSaved()` 自动鉴权进主壳；
没有本地密码或卡片未绑定则落到密码页。全部失败回扫描页。

## 4. 实现位置

| 文件 | 职责 |
| --- | --- |
| `app/lib/core/nfc_launch.dart` | 载荷生成与解析（`uriFor` / `parse`） |
| `app/lib/core/protocol.dart` | `normalizeMac`、`advertisedNameForMac`、`normalizeCardName` |
| `app/lib/services/nfc_service.dart` | NDEF 写入 + 原生唤起桥接 |
| `app/lib/services/card_controller.dart` | `cardName` / `bleMac`、`connectByMac`、`connectByCardName` |
| `app/lib/app.dart` | `_handleLaunch` 双路径回退与自动鉴权 |
| `app/lib/ui/pages/nfc_page.dart` | 展示实际写入的 URI，未连卡时禁用写入 |

## 5. 将来接 iOS 需要补的工程配置

- `Info.plist`：`NSBluetoothAlwaysUsageDescription`、`NFCReaderUsageDescription`。
- NFC 写入：`com.apple.developer.nfc.readersession.formats` entitlement（`NDEF`）。
- 唤起：Xcode 注册 `aipassport://` URL Type；`AppDelegate` 把
  `application(_:open:options:)` 的 URL 经 MethodChannel 转给 Flutter
  （对齐 Android 的 `getLaunchUri` / `nfcIntent`）。
- CoreBluetooth 不支持后台按名字扫描，碰一碰时 App 需在前台或刚被唤起。

## 6. 验收

| 场景 | 期望 |
| --- | --- |
| Android 碰一碰（新标签） | 免扫描直连，自动鉴权进主壳 |
| Android 碰一碰（旧标签，仅 mac） | 同上 |
| Android 碰一碰（卡片换了 MAC） | 直连失败，按 `card` 扫描成功 |
| iOS 碰一碰 | 扫到 `AIPASS-XXXX` 后连接，不依赖 UUID |
| 卡片关机 | 12 s 后提示未找到，落到扫描页 |
| 早期标签（无 query） | 仅唤起 App 并刷新 |

对应单测：`test/nfc_launch_test.dart`（载荷与归一化）、
`test/nfc_connect_by_name_test.dart`（按广播名扫描匹配）。

## 7. 已知边界

- 广播名只含 MAC 后两字节，约 1/65536 撞名；多卡同场时按 `card` 扫描
  可能连错，需要时再升级为广播携带完整短 ID（要改固件）。
- 标签内容写卡时固定，换卡需重写标签。
