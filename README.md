# AI Passport 儿童积分卡

把 FoloToy AI Passport 做成给孩子的实体积分卡 + 像素宠物养成伙伴：孩子平时携带卡片，屏幕显示大号可用积分和原创像素宠物动画；家长用安卓 App 或网页版通过 BLE 给孩子加分、扣分兑换奖励，孩子再用积分孵化、喂养宠物，推动宠物经历「蛋 → 幼体 → 成长体 → 进阶体」的成长。

- `firmware/`：卡片固件（ESP32-C3 / ESP-IDF 5.5.3），内置 6 系像素宠物、4 槽宠物册与 1 MB 动态宠物仓库（32 槽），支持 NFC 唤起与整卡恢复
- `app/`：家长端安卓 App（Flutter 3.27.4），NFC 碰一碰唤起、蓝牙加分、多家长同步、宠物喂养、`.pet` 导入/分享、CSV 导出、本地加密备份与恢复，并内置隐私同意与意见反馈
- `web/`：免安装 Web Bluetooth 网页版（纯静态 + PWA）
- `docs/CONTRACT.md`：固件、App 与网页版的 BLE / 存储 / `.pet` / 恢复指令对接契约
- `docs/NFC-PLAN.md`：NFC 碰一碰与唤起方案说明

## 界面预览

![AI 积分卡主图](docs/images/cover.jpg)

![卡片屏幕与设备按键](docs/images/card-screen.jpg)

| App 首页 | 写入内置宠物 | 碰一碰唤起 |
| --- | --- | --- |
| ![App 首页](docs/images/app-home.jpg) | ![写入内置宠物](docs/images/app-pet-pack.jpg) | ![碰一碰唤起](docs/images/app-nfc.jpg) |

## 直接使用

> **卡片要配合家长端 App 使用**：只刷固件、不装 App 时卡片只能查看已有积分和用积分喂宠物，无法加分、扣分或兑换奖励。卡片主页长按「确定」→ 菜单 →「下载 App」会直接显示蒲公英二维码，用手机扫码即可安装。

- **安卓正式签名包**（主流手机 arm64）：安装页 <https://www.pgyer.com/aijifenka>（二维码：`docs/community/pgyer-qr.png`）
- **网页版**：把 `web/` 目录原样上传到任意 HTTPS 静态空间即可；本地调试：
  `cd web && python3 -m http.server 8080` 后打开 `http://localhost:8080`
- App 与网页版均内置「演示模式」，默认家长密码 `1234`。

## 卡片连接状态与按键锁

- 手机（App / 网页版）连上卡片后，卡片主页虚线框右上角出现绿色「已连接」小牌，底部提示变成「手机已连接 请用手机操作」，并弹一次「手机已连接」；断开后自动恢复为「上下:明细  确定:宠物  长按:菜单」。
- 连接期间卡片本机按键暂停，避免和家长端同时操作冲突；此时按任意键会提示「请用手机操作」。
- 连接时若卡片停在流水/菜单/宠物页或补领新蛋页，会自动回到主页。
- 长按上键 5 秒打开重置窗口（忘记密码兜底）仍然可用；还没选第一颗蛋的新卡（首次开卡）不锁按键，避免被 App 的连接卡住选蛋。详见 `docs/CONTRACT.md` §3.2。

## 刷固件：默认只刷 app 分区

卡上用户数据全部在 `nvs`（`0x9000`–`0xF000`）：积分、流水、家长绑定、4 槽宠物进度与标题。`full.bin` 从 `0x0` 开始，会覆盖这段并写成 `0xFF`，等于清空数据；`cardid` 与 `pets_data` 在镜像末尾之外，所以“整包刷不丢 cardid”不等于“不丢数据”。

一台设备反复调试时只用 `firmware/tools/flash_app.sh` 刷 app 分区：

```bash
source ~/esp/esp-idf-v5.5.3/export.sh
cd firmware
./tools/flash_app.sh             # 构建 + 自动探测串口 + 确认后写入 0x10000
./tools/flash_app.sh --no-build  # 只刷现有产物
./tools/flash_app.sh --dry-run   # 只打印命令，不连设备
```

脚本会校验镜像是合法 app（首字节 `0xE9`、大小不超过 3 MB 分区），不会把 `full.bin` 写进来。只有首次烧录空片、或分区表本身变化时，才需要整包写入（整包前请先在 App 里做好本地备份）：

```bash
# 仅首次/换片：从 0x0 整包写入（会清空 nvs）
esptool.py --chip esp32c3 -p /dev/cu.usbmodem* -b 460800 \
    write_flash 0x0 firmware/build/FoloToy-AI-Passport-full.bin
```

构建产物位于 `firmware/build/`（未纳入版本库）：
- 日常更新（保留卡上数据）：`firmware/build/FoloToy-AI-Passport.bin`（只写 `0x10000` 应用分区）
- 首次烧录 / 换芯片（会清空积分与宠物进度）：`firmware/build/FoloToy-AI-Passport-full.bin`（从 `0x0` 整包写入）

## 备份与恢复

App「设置 → 备份与恢复」支持导出本地 `.apbk` 加密备份文件（PBKDF2-HMAC-SHA256 + AES-256-GCM），换手机或重装后输入家庭备份码即可恢复，并可一键写回新卡片；备份与恢复全程离线，不依赖任何云服务。

## 重新构建与验证

```bash
# 固件（内核单测 + 7 系 .pet 跨端校验 + 构建与分区保护校验）
export PATH="/opt/homebrew/bin:$PATH"
source ~/esp/esp-idf-v5.5.3/export.sh
cd firmware
./tools/validate.sh --firmware

# 改了界面中文文案后重新生成字库
/usr/bin/python3 tools/build_vpet_font.py

# App（单元测试 + 页面测试 + 正式签名包）
cd ../app && flutter analyze && flutter test && flutter build apk --release --split-per-abi

# 网页版（Node 原生测试）
cd ../web && node --test test/
```
