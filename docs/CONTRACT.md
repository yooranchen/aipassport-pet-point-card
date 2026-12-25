# AI Passport 积分卡 · 固件与 App 对接契约（v1）

> 本文件是 `firmware/` 与 `app/` 的唯一对接标准。所有多字节整数均为**小端（LE）**，CRC32 均为标准 CRC-32/ISO-HDLC（多项式 `0xEDB88320`，初值 `0xFFFFFFFF`，末尾异或 `0xFFFFFFFF`，与 Python `zlib.crc32` 一致）。

## 1. 目录与分工边界
- `firmware/`：ESP32-C3 固件（ESP-IDF 5.5.3）。只改此目录。
- `app/`：Flutter 安卓 App（Flutter 3.27.4 / Dart 3.6.2）。只改此目录。
- `assets/`：AI 美术概念稿（PNG）。`docs/`：契约文档。

## 2. 硬件与分区
- MCU：ESP32-C3，8 MB Flash，无 PSRAM；屏 ST7789P3 240×320 RGB565；按键 GPIO0 ADC（UP/DOWN/OK）。
- 分区表：保留 `nvs@0x9000(0x6000)`、`phy_init@0xf000`、`factory@0x10000(0x300000)`、`cardid@0x356000(0x4000)`；新增 `pets_data, data, 0x99, 0x35A000, 0x100000`（1 MB，首次启动格式化，不放入 merge-bin）。

## 3. BLE GATT
- 广播名：`AIPASS-XXXX`（MAC 后 4 位大写 HEX），Service UUID：`0000a195-0000-1000-8000-00805f9b34fb`。
- 特征值（前缀均为 `0000xxxx-0000-1000-8000-00805f9b34fb`）：
  - `0xa196` STATE（Read + Notify，20 B）：
    `[proto_ver=1(u8), bind_state(u8:0未绑/1未鉴权/2已鉴权), total_points(i32), total_earned(u32), write_count(u32), active_pet_id(u16), pet_element(u8:0无/1火/2水/3雷/4草/5冰/6岩/7星), pet_stage(u8:0蛋/1幼体/2成长/3进阶), growth_xp(u16)]`
  - `0xa197` CONTROL（Write With Response + Notify）：请求 `[op(u8), payload...]`；响应 `[op(u8), status(u8), data...]`。
    `status`：0成功 / 1未鉴权 / 2密码错 / 3已锁定 / 4空间不足 / 5 CRC错误 / 6积分不足 / 7状态不允许。
  - `0xa198` HISTORY（Notify，12 B/条）：`[global_index(u32), unix_ts(u32), delta(i16), reason_id(u8), meta(u8:高4位家长槽1..8,15=卡片喂养;低4位bit0=时间估算)]`
  - `0xa199` PET_XFER（Write Without Response + Notify）：宠物包数据块。
    - App 写入：`[0x12][offset(u32)][data...]`（offset 为 `.pet` 文件内绝对偏移，单包总长不超过协商 MTU-3）。
    - 卡片逐包回执 Notify（在 `0xa199` 上）：`[offset(u32)][received(u32)]`（8 B，出错时 `received=0`）。

### CONTROL 指令

> 鉴权列：`需` = 需家长鉴权（未鉴权回状态 `1`）；`否` = 登录前可用（`0x01`/`0x02` 与
> 登录前读取 STATE、SYNC、PET_LIST、PET_BOOK_GET、TITLE_GET 等）。`0x12`/`0x13`
> 依赖已鉴权开启的上传会话，不在此重复鉴权；`0x06`/`0x08`/`0x09`/`0x0A` 走重置窗口制。

| op | 鉴权 | 请求 payload | 响应 data |
| --- | --- | --- | --- |
| `0x01` BIND | 否 | `pin_hash(u32), name(char[6] UTF-8)` | `parent_slot(u8), role(u8:1管理员)`；**只完成绑定，不建立鉴权会话、也不清除已有会话**（新绑定/当前无会话时 STATE 仍为未鉴权；已鉴权连接上 BIND 新家长不必然掉会话） |
| `0x02` AUTH | 否 | `pin_hash(u32), name(char[6] UTF-8), flags(u8:bit0=1 新设备登记), known_slot(u8:0或1..8)` | `parent_slot(u8:1..8), role(u8:1管理员/0成员)`；同密码多手机凭 `known_slot` 找回各自槽位；密码错5次锁60秒 |
| `0x03` ADD | 需 | `client_seq(u16), delta(i16), reason_id(u8), unix_ts(u32)` | `total_points(i32), write_count(u32)`；同 `client_seq` 幂等 |
| `0x04` SYNC_REQ | 否 | `since_count(u32)`（流水全局索引从 0 起，下次传 `write_count`） | 经 `0xa198` 推送 `index >= since_count` 的流水，结束发 `[0x04,0,latest_count(u32)]` |
| `0x05` FEED | 需 | `unix_ts(u32)` | `total_points(i32), pet_stage(u8), growth_xp(u16)` |
| `0x06` RESET_BIND | 否 | 空 | 忘记密码兜底：卡片长按上键 5 秒打开 30 秒窗口后，在窗口内发此指令（无需鉴权），或直接在卡片上按「确定」键本地重置；均只清空家长密码/绑定，保留积分、流水与宠物 |
| `0x07` SET_PET | 需 | `pet_id(u16)` | `active_pet_id(u16)`；**旧版兼容命令**，新客户端改用 `0x16`/`0x17`；仅重置当前出战槽为新蛋，**不做 `pet_id` 唯一约束**（废弃遗留行为，协议级唯一约束只在 `0x17`）；宠物册落盘失败回状态 `7` 并回滚宠物/镜像 |
| `0x08` RESTORE_BEGIN | 否 | `total_points(i32), total_earned(u32), write_count(u32), pet_id(u16), element(u8), stage(u8), warmth(u16), growth_xp(u16), feed_count(u16), record_count(u16), records_crc32(u32), unix_ts(u32)`（32 B） | 仅未绑定或 30 秒重置窗口内允许；保留现有家长绑定 |
| `0x09` RESTORE_CHUNK | 否 | `offset(u32), data...`（8 B/条的 `[unix_ts(u32), delta(i16), reason_id(u8), meta(u8)]`） | 写入临时缓冲区，COMMIT 校验 CRC32 后整体落盘 |
| `0x0A` RESTORE_COMMIT | 否 | 空 | 校验已接收分片 CRC32 后整体恢复；宠物册落盘失败回状态 `7` 并回滚账本/家长/宠物镜像，不落主存档/刷新界面 |
| `0x10` PET_LIST | 否 | 空 | 固定按物理槽顺序（0..31）推送 32 条 24 B 记录 `[used(u8:0空/1有效), total=32(u8), pet_id(u16), name(char[16]), crc32(u32)]`；空槽 used=0/pet_id=0/name 全 0/crc=0；末帧 `[0xFF,32]` 结束 |
| `0x11` PET_BEGIN | 需 | `pet_id(u16), total_len(u32), crc32(u32)` | `slot(u8)`；`crc32` 覆盖 **32 B 文件头之后的 payload**（与文件头内 `payload_crc32` 一致），`total_len` 为整包长度 |
| `0x12` PET_CHUNK | 否 | `offset(u32), data...` | `received(u32)`；CONTROL 兼容通道，主通道是 `0xa199` PET_XFER |
| `0x13` PET_COMMIT | 否 | `pet_id(u16)` | `pet_id(u16)`（payload CRC 通过才置 VALID） |
| `0x14` PET_DELETE | 需 | `pet_id(u16)` | `pet_id(u16)`；当前出战宠物拒绝删除（状态 `7`）。删除顺序：先清空引用它的非出战宠物册槽并同步落盘（无任何槽引用时不写 NVS），书册落盘失败回状态 `7` 且**不删除资源**；书册落盘成功后再删除资源，资源删除失败时先只读探测资源是否仍有效：仍在则尽力写回旧书册补偿并回错误（补偿写回失败只记录错误日志，不假装成功）；若槽头已失效/资源可能已被部分擦除则**不回滚书册引用**（保持已清引用的新书册为持久状态，避免悬空 `pet_id` 引用），同样回错误并记录告警日志 |
| `0x15` PET_BOOK_GET | 否 | `slot(u8)` | `used(u8:该槽是否有宠物 0/1),active(u8:该槽是否出战 0/1),slot(u8),pet_id(u16),stage(u8),warmth(u16),growth_xp(u16)`（10 B）；仅当该槽 `used=1` 且为当前出战槽时 `active=1`，清空全部宠物后所有槽均为 `used=0/active=0` |
| `0x16` PET_BOOK_SET_ACTIVE | 需 | `slot(u8)` | `active(u8)`；切换出战槽并把该槽进度镜像到 STATE；宠物册落盘失败回状态 `7` 并回滚，不切换出战槽 |
| `0x17` PET_BOOK_SET_SLOT | 需 | `slot(u8),pet_id(u16)` | `slot(u8),pet_id(u16)`；该槽重置为新蛋（stage=0/warmth=0/growth_xp=0），`pet_id=0` 为空槽；非 0 `pet_id` 不可与其他槽重复，否则回状态 `7` 且不改目标槽（写回该 `pet_id` 当前所在槽与清空除外）；命中当前出战槽时同步重置镜像；宠物册落盘失败也复用状态 `7`（不向 App 回 OK） |
| `0x18` TITLE_SET | 需 | `title[26]`（UTF-8，可不足 26 B） | 空；最多 8 个汉字（24 B），按字符边界截断、不足补 0；非法 UTF-8 或宠物册落盘失败回状态 `7`（状态不允许/参数非法）且不改原标题 |
| `0x19` TITLE_GET | 否 | 空 | `title[26]`（定长补 0；空标题为全 0，卡端回退显示「我的积分卡」） |

> 说明：`web/` 目前也是协议实现方之一（历史客户端），本次仅修正 `firmware/` 与 `app/`，
> `web/` 若与上述新语义（32 槽定长推送、payload CRC、鉴权表）不一致，留待后续废弃前处理。
>
> **BIND 与 AUTH 会话语义（`0x01`/`0x02`）**：`BIND` 只创建/更新家长槽位并返回
> `parent_slot/role`，**不会**建立鉴权会话，也不清除已有鉴权会话（固件不改
> `runtime.auth_slot`）。新绑定或当前无会话时，`BIND` 后 STATE 仍为未鉴权，后续
> 所有需鉴权写指令（`0x03`/`0x05`/`0x07`/`0x11`/`0x14`/`0x16`/`0x17`/`0x18` 等）
> 仍会被拒绝为未鉴权（状态 `1`）；若连接已鉴权，连接上 `BIND` 新家长不必然掉会话。
> 客户端在未绑定卡上 `BIND` 成功后，必须立即用同一 `pin_hash`/`name` 补发一次
> `AUTH`（`flags=0`，`known_slot=BIND` 返回的 `parent_slot`），AUTH 成功后才进入
> 已鉴权会话并保存本机卡片注册标记。已绑定卡直接发 `AUTH` 鉴权；10 字节旧形态
> `AUTH`（无 `flags`/`known_slot`）按 PIN 匹配原槽并改名，不另分配新槽。
>
> **宠物上传槽头与满仓覆盖（`0x11`~`0x13`）**：`PET_BEGIN` 只擦除目标槽并保留
> 上传会话于 RAM，槽头保持擦除态（无效），不提前写入 `UPLOADING` 之类状态；`0x12`
> 数据直接写到槽内偏移 64，不依赖槽头；`PET_COMMIT` 先校验长度（APET `payload_len`
> 须为 `1..(PET_SLOT_DATA_BYTES-32)` 且恰等于 `total_len-32`，防止 u32 溢出/越界读）、
> payload CRC（须同时与 `PET_BEGIN` 传入的 `crc32` 及 `.pet` 文件头偏移 28 的
> `payload_crc32` 一致）等，校验通过后才会对擦除态槽头**一次性**写入 `VALID`，随后做
> 结构自检；结构自检失败会擦除该槽（回到无效态）并回 CRC 错误，若擦除也失败则清零
> 槽头使 magic 失效（不留下被 recount 计为正常的 VALID 槽），仍失败回状态 `7`；不再
> 对同一槽头做第二次非擦除写入（NOR Flash 只能 1→0）。`PET_BEGIN` 优先选真正空闲/无效槽，有空槽时旧的有效槽在提交成功前
> 不得被提前破坏；只有槽全满时才允许同一 `pet_id` 覆盖它自己的旧槽，此时旧槽在
> `BEGIN` 即被擦除，若上传期间断连/失败，原宠物数据可能已丢失，App 需重新上传。
> 断连/失败清理只清 RAM 上传会话，不会影响已 `COMMIT` 的有效槽。

- `pin_hash = crc32(ASCII("AIPASS" + 4位数字密码))`。测试向量：`"AIPASS1234"` → `0x1897cc42`；`"AIPASS0000"` → `0x8fefe893`。
- 流水单条 8 B：`[unix_ts(u32), delta(i16), reason_id(u8), meta(u8)]`；NVS 每槽 480 条 + 头部 + CRC32，单页 A/B 双槽。

### 3.1 宠物册（0x15–0x19）

卡上固定 **4 个宠物槽位**（`POINTS_PET_SLOTS=4`），每只各自独立保存
`stage / warmth / growth_xp`，使用独立 NVS blob（key `"pets"`，namespace `"points"`，
`points_pet_book_t` 共 68 B：`magic='PPBK'(u32)、version=1(u8)、active(u8)、used(u8)、
reserved(u8)、title[26]、slots[4]`，每槽 8 B：`pet_id(u16)、stage(u8)、flags(u8)、
warmth(u16)、growth_xp(u16)`）。独立 blob 不占用 `points_state_t` 单槽预算，也**不提升
`POINTS_MODEL_VERSION`**，老卡积分/流水不受影响。

- 卡上宠物页（主页按「确定」进入）：上下键在 4 个槽位之间循环。切到**非空槽**即
  切换出战；切到**空槽**只做预览（显示「空槽 / 按确定选一颗蛋」和灰色虚线蛋），
  **空槽永远不能成为出战**，主页始终显示真正出战的那只。
- 空槽上按「确定」进入 6 系选蛋列表，自动过滤掉已占用元素（不允许同一元素养两只），
  选完写入该槽并成为出战。4 槽全满时不再提供新蛋入口。这是**卡端选蛋 UI 的一层
  元素去重**，与下面的协议级约束相互独立。
- 更换/配置具体是哪 4 只宠物仍可由 App 通过 `0x17 PET_BOOK_SET_SLOT` 完成；
  `pet_id` 必须是卡上真实存在的宠物（`.pet` 上传完成后再写入），否则回状态 `7`。
  协议层另有 **pet_id 级唯一约束**：非 0 `pet_id` 不可同时占用多个槽，若已存在于
  另一个槽则回状态 `7` 且目标槽保持不变；把 `pet_id` 写回它当前所在的同一槽
  （幂等重置为新蛋）与 `pet_id=0` 清空槽位不受此限制。
- `points_state_t.pet` 始终是 `book.active` 指向槽位的**镜像**：出战宠物的
  `pet_id/stage/warmth/growth_xp` 变化都会同步回 STATE，因此 §2 的 20 B STATE、
  `0x05` 喂养、`0x08~0x10` 备份恢复等既有协议保持不变。
- 老卡首次开机若**没有** `"pets"` blob，自动把当前 `state.pet` 迁移为 `slots[0]`、
  `active=0`、标题为空，并立即落盘一次。若 blob 存在但校验失败：magic/version
  可信时读取原始字节并逐项修复（stage/warmth/growth_xp 夹回合法范围、空槽清零、
  标题末字节补 0、`used` 重算、出战槽顺延到非空槽），**不会整体覆盖**，避免一次
  写坏就丢掉另外几只宠物；仅当 magic/version 不可信或长度越界时才整体重建。
- 标题存于 `book.title`（UTF-8，最多 8 个汉字/24 B，线上定长 26 B），卡端只读，
  仅 App 可通过 `0x18` 写入；为空时卡端回退显示「我的积分卡」。卡端 16 px 字库已覆盖
  ASCII 与《通用规范汉字表》BMP 字集（7909 字，含常见姓名用字），标题含表外生僻字、
  emoji 或非 BMP 字符时仍显示方框，属已知限制。

### 3.2 连接状态与卡端锁键

- 手机连上卡片（GAP 连接建立即可，不要求先鉴权）后，卡端主页虚线框右上角显示绿色
  「已连接」小牌，底部提示变为「手机已连接 请用手机操作」；断开后自动恢复。
- 连接期间卡片本机按键暂停（UP/DOWN/OK 的单击、长按均不生效，单击会弹「请用手机操作」），
  避免孩子和 App 同时改积分/宠物；断开后自动解锁。连接时若卡片停在流水/菜单/宠物页/补领新蛋页，
  会自动切回主页（否则按键被锁会困在子页）。
- 两个例外保持可用：
  - 长按上键 5 秒打开 30 秒重置窗口仍然有效（忘记密码兜底，窗口内卡片按 OK 本地重置或 App 发 `0x06` 均可）；
  - 尚未开卡（首次选蛋，`onboarded=false`）时不锁按键，避免首次配置被 App 连接卡住。
- 连接/断开瞬间卡端各弹一次「手机已连接」/「手机已断开」提示；这是卡端 UI 行为，不改变任何 GATT 协议。

## 4. `.pet` 资源包格式
- 文件头（32 B）：`magic="APET"(4B), format_ver=1(u8), element(u8), pet_id(u16), name(char[16] UTF-8), payload_len(u32), payload_crc32(u32)`（CRC 范围：32 B 之后的全部 payload）。
- Payload 固定 4 个形态（蛋/幼体/成长/进阶），每形态：
  - 形态头 8 B：`frame_count(u8), w=48(u8), h=48(u8), bpp=4(u8), reserved(u32)`
  - 调色板 32 B：`uint16 RGB565[16]`（索引 0 在 App 端按透明背景处理）
  - 帧数据：`frame_count × 1152 B`（48×48，每字节 2 像素，高 4 位为左像素，行优先）
  - 帧序列约定：前 4 帧为待机循环（睁眼/眨眼/下沉1px/回弹），第 5~6 帧为加分/喂养庆祝。

## 5. 养成规则
- 行为枚举：`0x00自定义, 0x01按时睡觉+2, 0x02收拾玩具+1, 0x03完成作业+3, 0x04阅读30分+2, 0x05帮忙家务+2, 0x06户外运动+1, 0x07学习进步+5, 0x08礼貌助人+2, 0x10兑换奖励-10, 0x11扣分-1, 0x20喂养宠物, 0xFF特殊奖励`。
- 喂养固定 **5 分/次**（进阶体满级后互动不扣分）。阶段目标为 **50 / 100 / 150 分**：0蛋（10 次，每次 +5 温暖，满 50 破壳，消耗 50 分）→ 1幼体（20 次，每次 +5 成长，满 100 进化，消耗 100 分）→ 2成长体（30 次，每次 +5 成长，满 150 进化，消耗 150 分）→ 3进阶体（满级，可互动仅播动画）。三段合计 **60 次 × 5 分 = 300 分**。破壳后 `warmth` 固定保留蛋阶段上限 `50`，卡端与 App 的蛋阶段进度均按 `当前温暖 / 50` 展示（例如喂养 4 次后为 `20/50`、进度条 40%）。
- 只有 App 能 ADD 正分；喂养与兑换扣同一个 `total_points`；余额不足拒绝且不扣分。
