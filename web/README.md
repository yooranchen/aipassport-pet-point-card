# AI Passport 积分卡 · 网页版

不装 App、不打包、不依赖 npm 的纯静态网页。安卓 Chrome / Edge 打开 HTTPS 网址，即可通过 **Web Bluetooth** 连接 `AIPASS-XXXX` 积分卡：家长鉴权、加分扣分、喂养宠物、查看流水、导出 CSV、管理 32 个宠物槽位。

- 原生 HTML5 + CSS3 + ES Modules，零构建，无外部 CDN
- PWA：可“添加到主屏幕”，静态资源离线缓存
- 演示模式：没有硬件也能完整体验（密码 `1234`）
- 协议严格遵循 `../docs/CONTRACT.md`

> Web Bluetooth 只在**安全上下文**可用：`https://` 网页或本机 `http://localhost`。微信内置浏览器不支持，需要点右上角 `···` →「在浏览器打开」。

---

## 目录结构

```
web/
├── index.html              页面骨架（连接 / 鉴权 / 主应用三屏）
├── styles.css              移动端优先样式
├── app.js                  UI 控制器、路由、宠物动画、CSV 下载
├── ble.js                  Web Bluetooth 传输层（STATE / CONTROL / HISTORY / PET_XFER）
├── card-session.js         统一会话：鉴权、加分、离线补写、喂养、宠物仓库
├── mock-card.js            浏览器内模拟卡片（演示模式）
├── protocol.js             协议常量、字节编解码、行为 / 阶段 / 内置宠物
├── crc32.js                CRC32 与 pin_hash
├── pet-package.js          .pet 解析、校验、RGBA 解码、canvas 绘制
├── history.js              按天分组与 CSV 导出
├── storage.js              localStorage / 内存存储封装
├── manifest.webmanifest    PWA 清单
├── sw.js                   Service Worker 预缓存
├── icons/                  PWA 图标（含 maskable）
├── pets/                   7 只内置宠物：fire/water/volt/leaf/frost/stone/star.pet
├── scripts/make-icons.mjs  图标生成脚本（仅开发用）
├── package.json            仅声明 `"type": "module"` 与测试命令
└── test/                   Node 内置测试运行器的单元测试
```

没有 `node_modules`，没有构建产物。`package.json` 只是让 Node 按 ESM 加载 `.js`，并提供一个测试快捷命令。

---

## 本地调试

在 `web/` 目录启动任意静态服务器：

```bash
cd points-pet-card/web
python3 -m http.server 8080
```

浏览器打开 <http://localhost:8080>。

- **localhost 被视为安全上下文**，可以直接使用 Web Bluetooth。
- 用手机调试时，手机访问电脑的局域网 IP（如 `http://192.168.1.20:8080`）**不是**安全上下文，蓝牙会被浏览器禁用。请改用 HTTPS 隧道（Cloudflare Tunnel、ngrok 等），或先部署到 HTTPS 静态空间。
- 桌面 Chrome 也能打开页面和演示模式，但请以安卓真机验证蓝牙流程。
- 如果之前打开过旧版本，Service Worker 可能命中缓存：DevTools → Application → Service Workers → Update / Unregister，或修改 `sw.js` 里的 `VERSION` 后刷新。

### 运行单元测试

需要 Node 18+（本项目在 v24 上验证）。不安装任何依赖：

```bash
cd points-pet-card/web
node --test test/
```

覆盖内容：CRC32 契约向量、`.pet` 解析与 7 个真实资源、协议编解码、模拟卡幂等 / 喂养进化 / 多家长槽位、会话离线补写、CSV 导出。

---

## 部署

站点是纯静态文件，把 `web/` 目录整体上传即可。以下两种方式都自带 HTTPS，满足 Web Bluetooth 要求。

### GitHub Pages

1. 新建仓库，把 `web/` 里的**全部文件**放到仓库根目录（或把 `web/` 作为独立仓库）。
2. 提交并推送：

   ```bash
   git add .
   git commit -m "feat: AI Passport 积分卡网页版"
   git push origin main
   ```

3. 仓库 **Settings → Pages**：
   - Source 选 `Deploy from a branch`
   - Branch 选 `main`，目录选 `/ (root)`
   - 保存后等待 1～2 分钟
4. 访问 `https://<用户名>.github.io/<仓库名>/`。

注意事项：

- 本站全部使用相对路径，部署在子路径（`/<仓库名>/`）也能正常工作。
- 不需要 Jekyll；若以后新增以 `_` 开头的目录，再加 `.nojekyll`。
- 自定义域名：Settings → Pages → Custom domain，按提示配置 CNAME 与 DNS。

### Cloudflare Pages

1. 把 `web/` 提交到 Git 仓库（GitHub / GitLab 均可）。
2. Cloudflare Dashboard → **Workers & Pages → Create → Pages → Connect to Git**。
3. 构建配置：
   - Framework preset：`None`
   - Build command：**留空**
   - Build output directory：`points-pet-card/web`（如果仓库根就是 web 内容，则填 `/`）
4. 部署完成后使用 `https://<项目名>.pages.dev` 访问。
5. 也可直接拖拽 `web/` 文件夹到 Cloudflare Pages 的 Direct Upload。

### 自有服务器（SSH 上传）

仓库自带部署脚本 `tools/remote_diff.py`，把 `web/` 目录同步到服务器上的站点根目录
（`web/index.html` 对应 `<remotePath>/index.html`）：

1. 复制配置模板并填写服务器信息：`cp tools/sftp.example.json tools/sftp.json`
   （`host` / `username` / `remotePath` / `privateKeyPath`，`remotePath` 为线上站点根目录）。
2. 确认本机可以免密 `ssh` 登录该服务器。
3. 在仓库根目录运行 `python3 tools/remote_diff.py --paths "web/"`（首次部署整站）或
   `python3 tools/remote_diff.py --uncommitted`（日常更新）：先列出文件清单并确认，
   连服务器比对后再次确认才上传；覆盖前自动备份线上原文件，上传后校验哈希。

详见 [tools/README.md](../tools/README.md)。

### 其他静态空间

Netlify、Vercel、对象存储 + CDN、自建 Nginx 均可。要求只有两点：

1. 全站 HTTPS；
2. `.pet` 以 `application/octet-stream` 或任意二进制类型正常返回，`manifest.webmanifest` 返回 `application/manifest+json`（多数静态服务器会自动识别，不影响功能）。

---

## 把网页写进卡片 NFC 标签（碰一碰打开）

目标：孩子用手机碰一下卡片，就打开本网页。NFC 里存的是一个 **NDEF URI 记录**，内容为部署后的 HTTPS 网址。

### 方式 A：用本项目 App 写入

1. 先完成上面的 HTTPS 部署，确认手机浏览器能正常打开。
2. 打开家长 App 的卡片设置 / NFC 页面，选择“写入网址”，粘贴完整网址（例如 `https://example.github.io/aipass/`）。
3. 把手机 NFC 感应区贴近卡片 NFC 天线位置，保持 1～2 秒，听到提示即写入成功。
4. 退出 App，锁屏状态下用手机碰卡片，确认能拉起浏览器打开网页。

### 方式 B：用 NFC Tools（安卓）

1. 安装 **NFC Tools**（wakdev）。
2. 切到 **写 / Write** → **添加记录 / Add a record** → **URL / URI**。
3. 填入完整 HTTPS 网址，点 **写 / Write**，把手机贴近卡片直到成功。
4. 可再写一个纯文本记录作为标签备注（可选）。

注意事项：

- 网址必须是 **HTTPS**，且尽量短；NFC 标签容量有限（常见 NTAG213 约 144 字节）。
- 不要写入 `http://192.168.x.x`，手机碰开后会因非安全上下文无法使用蓝牙。
- 部分安卓机 NFC 天线在摄像头附近，贴卡位置多试几次。
- 写入后建议在系统设置里把标签设为只读，防止孩子误改（一旦锁定不可恢复）。

### 更换网址或重置绑定

- 换域名后重新写一次 NFC 即可。
- 卡片换了手机 / 需要重新登记家长：**长按卡片上键 5 秒**重置绑定，再在网页里重新输入家长密码并登记。
- 重置绑定不会删除历史积分与宠物；家长密码仍以卡片内保存的为准。

---

## 使用流程

1. **连接**：长按卡片上键开机，网页点「连接我的积分卡」，在系统弹窗选择 `AIPASS-XXXX`。
   - 找不到设备时点「显示全部蓝牙设备」。
   - 连过一次后，可在「查看已授权卡片」里一键重连（依赖 `navigator.bluetooth.getDevices()`）。
2. **首次设置**：输入称呼（妈妈 / 爸爸 / 奶奶 / 爷爷）和 4 位家长密码，点「设置并绑定」。
   - 已有绑定则显示「输入家长密码」。
3. **首页**：大号可用积分、宠物像素动画、阶段与成长进度、喂养按钮；下方显示今天 / 本周 / 累计。
4. **加分**：6 个常用行为（睡觉 +2、收拾玩具 +1、阅读 30 分 +2、完成作业 +3、帮忙家务 +2、户外运动 +1），“兑换奖励 -10”，也可自定义 1～99 分并备注。
5. **明细**：按今天 / 昨天 / 日期分组，绿色加分、红色扣分，显示操作家长与同步状态；「导出 CSV」带 UTF-8 BOM，Excel 打开不乱码。
6. **宠物仓库**：查看 32 个槽位；一键写入 7 只内置宠物；从本地导入 `.pet`（校验 `APET` 头、长度与 CRC32）；设置当前宠物、删除宠物（当前正在养的那只不可删）。
7. **帮助**：NFC 写法、重置绑定、常见问题。

### 演示模式

连接页点「进入演示模式」，无需蓝牙。模拟卡初始 128 分、7 只宠物、3 位家长，密码 **1234**。刷新页面会重新生成初始数据；已登记的称呼会保留。

### 离线与待同步

加分时如果蓝牙链路突然断开，记录会进入本地待同步队列（`localStorage`），明细里显示“待同步”。重新连接并鉴权后自动按原 `client_seq` 补写，卡片端幂等，不会重复加分。

---

## 浏览器与协议说明

- 支持：安卓 Chrome / Edge（Web Bluetooth），桌面 Chrome / Edge 可用于演示与调试。
- 不支持：iOS / iPadOS 所有浏览器（系统未开放 Web Bluetooth）；微信、QQ 等内置 WebView。
- 服务 UUID：`0000a195-0000-1000-8000-00805f9b34fb`
  - `a196` STATE：读 + Notify，20 字节小端
  - `a197` CONTROL：Write With Response + Notify，`[op, status, data...]`
  - `a198` HISTORY：Notify，12 字节 / 条
  - `a199` PET_XFER：Write Without Response，`[0x12][offset u32 LE][data]`；Notify 回执 8 字节 `[offset u32][received u32]`
- 流水索引按契约从 **0** 开始，增量同步传 `since = write_count`。
- `pin_hash = crc32("AIPASS" + 4 位密码)`，测试向量：
  - `AIPASS1234` → `0x1897cc42`
  - `AIPASS0000` → `0x8fefe893`
- `.pet`：32 字节文件头（`APET`）+ 4 个形态；每形态 8 字节头 + 32 字节调色板（16 × RGB565）+ `frame_count × 1152` 字节（48×48、4bpp）。当前 7 个内置资源均为 27840 字节、每形态 6 帧。

更多字段与状态码见 `../docs/CONTRACT.md`。网页端不会修改卡片固件，也不会绕过家长密码。

---

## 常见问题

**页面提示“需要 HTTPS”？**
Web Bluetooth 要求安全上下文。请用部署后的 `https://` 地址；本机调试用 `http://localhost`，不要用局域网 IP。

**微信里打不开蓝牙？**
微信内置浏览器不支持。点右上角 `···` →「在浏览器打开」，推荐 Chrome / Edge。

**连接后一直停在鉴权页？**
确认卡片已开机且未被其他手机占用；靠近卡片重试。若刚重置过绑定，首次连接应按「设置家长密码」流程操作。

**加分后明细里显示“待同步”？**
当时蓝牙链路中断，记录已存在本机。重新连接并解锁后会自动补写；也可停留在首页等待同步完成。

**换手机后要重新登记吗？**
是。新手机首次连接会以“新设备登记”方式占用一个家长槽位（最多 8 位）。旧手机仍可用原密码登录。

**CSV 在 Excel 里中文乱码？**
网页导出的 CSV 已带 UTF-8 BOM，直接用 Excel 打开即可；若用其他工具，请选择 UTF-8 编码。
