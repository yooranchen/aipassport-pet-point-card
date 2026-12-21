# AI 积分卡 · 社区上架资料

本目录是提交到 [AI Passport 社区](https://ai-passport.folotoy.cn) 的上架材料。公开源码仓库推送完成后，用官方 publisher 工具提交即可。

> **上架文案重点：** 这是「固件 + 安卓家长端 App」配套项目，不是单刷固件就能用。标题/简介/操作说明/帖子正文都必须显眼放上 App 下载地址或二维码，并说明加分、扣分、兑换奖励都要在 App 里连蓝牙操作；卡片端菜单「下载 App」可显示蒲公英二维码，方便用户直接扫码安装。

## 1. 上架字段

| 字段 | 内容 |
| --- | --- |
| 应用名（slug 建议） | `ai-points-card` |
| 中文标题 | AI 积分卡：靠表现攒积分，养大你的像素宠物 |
| 英文标题 | AI Points Card: Earn Points, Raise a Pixel Pet |
| 中文简介 | 把 AI Passport 变成孩子的成长积分卡。注意：本固件需配合安卓家长端 App 使用——请先扫码或打开 https://www.pgyer.com/aijifenka 安装「AI 积分卡」App（蒲公英公测；卡片菜单内也内置了「下载 App」蒲公英二维码），打开蓝牙连接卡片后才能加分、扣分、兑换奖励和同步数据，单刷固件无法添加积分。完成作业、按时睡觉、阅读、帮忙做家务都能在 App 中加分并保存在卡片里；孩子还能用积分喂养专属像素宠物，从一颗蛋一路养成进阶体。App 支持自定义分值、32 槽宠物仓库与 .pet 宠物包导入分享，记录可导出 CSV。 |
| 英文简介 | Turn AI Passport into a reward card that grows with your child. Important: this firmware must be used with the Android companion app — install the "AI Points Card" app first from https://www.pgyer.com/aijifenka (Pgyer open beta; the card menu also has a built-in "Download App" Pgyer QR code), then connect over Bluetooth to add or deduct points, redeem rewards, and sync data; the card alone cannot add points. Finishing homework, going to bed on time, reading and helping with chores earn points in the app that are saved on the card; kids spend them to feed and evolve a pixel pet from an egg to its final form. The app also offers custom point values, a 32-slot pet storage with importable .pet packs, history tracking, and CSV export. |
| 设备兼容 | `standard`（只用上 / 下 / 确定三个按键；标准版和体感版都能玩） |
| 封面 | `docs/community/ai-points-card-cover.png`（1152×1536，3:4 竖版；当前为临时版，待明日新截图替换） |
| 玩法图（可选，最多 4 张） | `docs/community/images/01-home.png` ～ `04-nfc.png`（`03-pets.png` 已用新版 `s5.jpg` 生成，其余待补） |
| 中文操作说明 | `docs/community/instructions.zh.md` |
| 英文操作说明 | `docs/community/instructions.en.md` |
| 固件 | `firmware/build/FoloToy-AI-Passport-full.bin`（需先按 `./tools/validate.sh --firmware` 重新构建；菜单已内置「下载 App」蒲公英二维码入口） |
| 源码地址 | 待推送到公网 Git 仓库后填写（当前 `origin` 是内网/私有地址，公网会 404） |
| 配套安卓 App（必须配合使用） | <https://www.pgyer.com/aijifenka>（蒲公英公测，arm64-v8a，8.62 MB，v1.0.0 build 2001；下载二维码：`docs/community/pgyer-qr.png`）。社区正文和操作说明都要写明「先装 App 再用卡片」，建议同时把 `pgyer-qr.png` 作为帖子配图上传；固件菜单已内置「下载 App」二维码入口。 |

> 说明：当前封面是以 `design/app-imgs/s3.jpg`（旧版 App 首页截图）为主视觉合成的临时版，文字和元素已检查无截断、无错字；等明天重新截好新图后，直接覆盖 `ai-points-card-cover.png` 和 `images/` 里的预留槽位即可，再重新跑一次 `validate` 与预览。

## 2. 提交前检查

- [ ] 推送到公网 Git 仓库（GitHub / Gitee 等），并确认网页匿名可访问；把仓库地址填到下方命令的 `--source-url`。
- [ ] 在 `points-pet-card/` 下重新构建并校验合并固件：`cd firmware && ./tools/validate.sh --firmware`
- [ ] 用官方授权码完成授权（在官网创作者中心生成，不要把授权码写进仓库）：
      `python3 <publisher>/scripts/publisher.py authorize --code-stdin --profile cn`
- [ ] 先跑一次预览（不加 `--auto`），核对四个文案字段、封面、固件与 slug。
- [ ] 确认社区页面展示的简介/说明里有 App 下载入口（链接 + `pgyer-qr.png` 二维码），并明确写出「先安装 App → 蓝牙连接卡片 → 加分/扣分/兑换」。
- [ ] 确认无误后再加 `--auto --confirmed` 正式提交，并报告返回的 project ID / revision ID / 审核状态（`pending` 表示待审，不是已公开）。

## 3. 提交命令（准备好后执行）

```bash
PUB=/tmp/publisher_skill/folotoy-ai-passport-publisher/scripts/publisher.py
cd /path/to/points-pet-card

# 1) 预检封面与合并固件
python3 "$PUB" validate \
  --firmware firmware/build/FoloToy-AI-Passport-full.bin \
  --cover docs/community/ai-points-card-cover.png

# 2) 预览（不上传）
python3 "$PUB" submit --profile cn --source-locale zh \
  --device-compatibility standard \
  --title-zh 'AI 积分卡：靠表现攒积分，养大你的像素宠物' \
  --title-en 'AI Points Card: Earn Points, Raise a Pixel Pet' \
  --description-zh '把 AI Passport 变成孩子的成长积分卡。注意：本固件需配合安卓家长端 App 使用——请先扫码或打开 https://www.pgyer.com/aijifenka 安装「AI 积分卡」App（蒲公英公测；卡片菜单内也内置了「下载 App」蒲公英二维码），打开蓝牙连接卡片后才能加分、扣分、兑换奖励和同步数据，单刷固件无法添加积分。完成作业、按时睡觉、阅读、帮忙做家务都能在 App 中加分并保存在卡片里；孩子还能用积分喂养专属像素宠物，从一颗蛋一路养成进阶体。App 支持自定义分值、32 槽宠物仓库与 .pet 宠物包导入分享，记录可导出 CSV。' \
  --description-en 'Turn AI Passport into a reward card that grows with your child. Important: this firmware must be used with the Android companion app — install the "AI Points Card" app first from https://www.pgyer.com/aijifenka (Pgyer open beta; the card menu also has a built-in "Download App" Pgyer QR code), then connect over Bluetooth to add or deduct points, redeem rewards, and sync data; the card alone cannot add points. Finishing homework, going to bed on time, reading and helping with chores earn points in the app that are saved on the card; kids spend them to feed and evolve a pixel pet from an egg to its final form. The app also offers custom point values, a 32-slot pet storage with importable .pet packs, history tracking, and CSV export.' \
  --instructions-zh-file docs/community/instructions.zh.md \
  --instructions-en-file docs/community/instructions.en.md \
  --source-url 'https://<公开仓库地址>' \
  --firmware firmware/build/FoloToy-AI-Passport-full.bin \
  --cover docs/community/ai-points-card-cover.png
  # 新截图就位后，可追加最多 4 张 3:4 玩法图：
  # --image docs/community/images/01-home.png \
  # --image docs/community/images/02-add-points.png \
  # --image docs/community/images/03-pets.png \
  # --image docs/community/images/04-nfc.png

# 3) 正式提交（两步确认后加 --auto --confirmed）
```

## 4. 图片素材（预留，待明日替换）

官方要求：封面必填，另可选最多 4 张玩法图；**每张都必须是精确 3:4 竖版**（建议 1152×1536），支持 JPEG / PNG / WebP，单张 ≤ 10 MiB，且 5 张图不要重复。明天截好新图后按下面槽位覆盖同名文件即可：

| 槽位文件 | 画面内容 | 状态 |
| --- | --- | --- |
| `docs/community/ai-points-card-cover.png` | 主封面：App 首页大积分 + 宠物 + 加分/同步标签（3:4） | 临时版，待替换 |
| `docs/community/images/01-home.png` | App 首页：当前积分、出战宠物、本周/累计 | 预留 |
| `docs/community/images/02-add-points.png` | 去加分页：行为选择（完成作业/阅读/按时睡觉等） | 预留 |
| `docs/community/images/03-pets.png` | 宠物页：喂养与成长阶段 / 32 槽宠物仓库 | 预留 |
| `docs/community/images/04-nfc.png` | 碰一碰写入或卡片主页合影（NFC 写入成功页） | 预留 |

> 截图比例不是 3:4 的话，建议放进同色背景画布留白或加外框，不要直接拉伸变形；换图后重新执行 `publisher.py validate` 检查尺寸与比例。

## 5. 配套 APK（蒲公英）

- 安装页：<https://www.pgyer.com/aijifenka>
- 直装链接：<https://www.pgyer.com/1d752a1443fa45e9db46a5fa2340237a>
- App 名称：AI积分卡 / 版本 1.0.0 (2001) / 包名 `cn.aipassport.points.app`
- 上传时间：2026-12-21；基于提交 `767bc76`
- 更新方式：`cd app && ./scripts/upload_pgyer.sh --skip-build -m "<更新说明>" -- --json`（需本机 `pgyer` 已登录）