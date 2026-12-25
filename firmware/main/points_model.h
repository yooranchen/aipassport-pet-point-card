// points_model.h —— 积分卡业务内核(纯 C,不依赖 ESP-IDF / LVGL)
//
// 这一层只做"账本 + 家长鉴权 + 宠物状态机",不做 IO、不碰线程、不碰界面,
// 因此可以在 macOS 上用 cc 直接编译并跑主机单元测试(tests/test_points_model.c)。
//
// 与 App 的字节级约定见 docs/CONTRACT.md:
//   * 流水单条 8 B:[unix_ts(u32), delta(i16), reason_id(u8), meta(u8)],最多 480 条;
//   * meta 高 4 位 = 家长槽 1..8,15 = 卡片喂养;低 4 位 bit0 = 时间估算;
//   * 多字节整数一律小端。
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// ------------------------------------------------------------------ 规格常量

#define POINTS_MODEL_VERSION      1U
#define POINTS_HISTORY_CAPACITY   480U   // 环形缓冲容量(与契约一致)
#define POINTS_PARENT_SLOTS       8U     // 家长槽位上限
#define POINTS_PIN_FAIL_LIMIT     5U     // 连续失败次数上限
#define POINTS_PIN_LOCK_SECONDS   60U    // 达到上限后锁定时长
#define POINTS_BIND_WINDOW_SECONDS 30U   // 重置绑定窗口
#define POINTS_NAME_BYTES         7U     // 线上 char[6] + 本地 '\0'(容纳 2 个 UTF-8 汉字)
#define POINTS_META_CARD_FEED     15U    // meta 高 4 位:卡片喂养
#define POINTS_META_ESTIMATED     0x01U  // meta 低 4 位 bit0:时间估算
#define POINTS_DEDUPE_SLOTS       8U     // client_seq 幂等窗口
#define POINTS_TOTAL_LIMIT        9999999L // 显示上限,同时防溢出

// 宠物形态
enum {
    POINTS_STAGE_EGG = 0,
    POINTS_STAGE_BABY = 1,
    POINTS_STAGE_CHILD = 2,
    POINTS_STAGE_ELDER = 3,
    POINTS_STAGE_COUNT = 4,
};

// 养成数值(契约 §5):固定 5 分/次;蛋/幼体/成长体目标 50/100/150,
// 对应 10/20/30 次,合计仍为 60 次 × 5 分 = 300 分。三段步长均为 5,
// 但分别命名,避免以后某一段调整时共用同一个宏。
#define POINTS_FEED_COST         5U
#define POINTS_EGG_WARMTH_MAX    50U    // 10 次 × +5 温暖,每次 5 分 = 50 分
#define POINTS_EGG_WARMTH_STEP   5U
#define POINTS_BABY_XP_MAX       100U   // 20 次 × +5 成长,每次 5 分 = 100 分
#define POINTS_BABY_XP_STEP      5U
#define POINTS_CHILD_XP_MAX      150U   // 30 次 × +5 成长,每次 5 分 = 150 分
#define POINTS_CHILD_XP_STEP     5U

// 宠物册(独立 NVS blob "pets",不塞进 points_state_t)
#define POINTS_PET_SLOTS         4U
#define POINTS_TITLE_BYTES       26U    // 8 个汉字(24 B)+ '\0' + 对齐
#define POINTS_TITLE_MAX_CHARS   8U
#define POINTS_TITLE_MAX_UTF8    24U

#define POINTS_PET_BOOK_MAGIC    0x4B425050U  // 'PPBK'
#define POINTS_PET_BOOK_VERSION  1U

// 元素
enum {
    POINTS_ELEMENT_NONE = 0,
    POINTS_ELEMENT_FIRE = 1,
    POINTS_ELEMENT_WATER = 2,
    POINTS_ELEMENT_THUNDER = 3,
    POINTS_ELEMENT_GRASS = 4,
    POINTS_ELEMENT_ICE = 5,
    POINTS_ELEMENT_ROCK = 6,
    POINTS_ELEMENT_STAR = 7,
};

// 行为枚举(契约 §5)
enum {
    POINTS_REASON_CUSTOM = 0x00,
    POINTS_REASON_SLEEP = 0x01,
    POINTS_REASON_TIDY = 0x02,
    POINTS_REASON_HOMEWORK = 0x03,
    POINTS_REASON_READING = 0x04,
    POINTS_REASON_CHORE = 0x05,
    POINTS_REASON_OUTDOOR = 0x06,
    POINTS_REASON_PROGRESS = 0x07,
    POINTS_REASON_POLITE = 0x08,
    POINTS_REASON_REWARD = 0x10,
    POINTS_REASON_DEDUCT = 0x11,
    POINTS_REASON_FEED = 0x20,
    POINTS_REASON_SPECIAL = 0xFF,
};

// 返回值与 CONTROL 响应里的 status 一一对应
typedef enum {
    POINTS_OK = 0,
    POINTS_ERR_UNAUTH = 1,     // 未鉴权
    POINTS_ERR_PIN = 2,        // 密码错
    POINTS_ERR_LOCKED = 3,     // 已锁定
    POINTS_ERR_NO_SPACE = 4,   // 空间不足(家长槽满/宠物槽满)
    POINTS_ERR_CRC = 5,        // CRC 错
    POINTS_ERR_NO_POINTS = 6,  // 积分不足
    POINTS_ERR_STATE = 7,      // 状态不允许/参数非法
} points_status_t;

// 绑定状态(契约 STATE 特征第 2 字节)
enum {
    POINTS_BIND_NONE = 0,      // 未绑定
    POINTS_BIND_UNAUTH = 1,    // 已绑定但本次会话未鉴权
    POINTS_BIND_AUTH = 2,      // 已鉴权
};

// ------------------------------------------------------------------ 数据结构

// 单条流水:8 B,直接就是线上字节序(小端主机上 memcpy 即可)
typedef struct {
    uint32_t unix_ts;
    int16_t delta;
    uint8_t reason_id;
    uint8_t meta;
} points_record_t;

typedef struct {
    uint32_t pin_hash;
    char name[POINTS_NAME_BYTES];
    uint8_t flags;             // bit0 = used,bit1..3 = role(1 管理员),其余保留
} points_parent_t;

#define POINTS_PARENT_USED 0x01U
#define POINTS_PARENT_ROLE_SHIFT 1U
#define POINTS_PARENT_ROLE_MASK 0x0EU

typedef struct {
    uint16_t pet_id;
    uint8_t element;
    uint8_t stage;
    uint16_t warmth;           // 蛋的温暖值 0..50
    uint16_t growth_xp;        // 幼体 0..100 / 成长体 0..150
    uint16_t feed_count;
} points_pet_t;

// 宠物册单槽:8 B。只保存每只宠物独立的成长进度;元素由 pet_id 查宠物仓库得到,
// feed_count 仅在单次形态内累计、进化即清零,不进册。
typedef struct {
    uint16_t pet_id;           // 0 = 空槽
    uint8_t stage;             // POINTS_STAGE_*
    uint8_t flags;             // 元素缓存(pet element & 0x07),B2 去重直接读册不查 flash
    uint16_t warmth;           // 蛋 0..50
    uint16_t growth_xp;        // 幼体 0..100 / 成长体 0..150
} points_pet_slot_t;

// 宠物册整体:68 B,作为独立 NVS blob(key "pets",namespace "points")。
// 注意:不要嵌进 points_state_t(实测 3972 B,单 NVS 页只剩 16 B),也因此
// 不需要升 POINTS_MODEL_VERSION,老卡积分/流水不受影响。
typedef struct {
    uint32_t magic;            // POINTS_PET_BOOK_MAGIC
    uint8_t version;           // POINTS_PET_BOOK_VERSION
    uint8_t active;            // 出战槽 0..3
    uint8_t used;              // 已用槽数(pet_id != 0)
    uint8_t reserved;
    char title[POINTS_TITLE_BYTES];
    points_pet_slot_t slots[POINTS_PET_SLOTS];
} points_pet_book_t;

typedef struct {
    uint32_t total_points;     // 当前余额(可为 0,不会为负)
    uint32_t total_earned;     // 历史累计获得(只增)
    uint32_t write_count;      // 历史流水总条数(单调递增 = 全局索引上界)
    uint16_t start;            // 环形缓冲起点
    uint16_t count;            // 当前缓存的条数(<= 480)
    points_record_t records[POINTS_HISTORY_CAPACITY];
} points_ledger_t;

// 持久化状态:points_store 原样存进 NVS,所以它必须是自包含、无指针的 POD。
// 注意:改字段要同步 +1 POINTS_MODEL_VERSION,旧存档会被丢弃重新开卡。
typedef struct {
    uint8_t version;
    uint8_t flags;
    points_pet_t pet;
    points_ledger_t ledger;
    points_parent_t parents[POINTS_PARENT_SLOTS];
    uint32_t clock_unix;       // 最近一次已知的 unix 时间(0 = 从未同步)
    uint8_t clock_synced;
    uint8_t reserved[3];
} points_state_t;

// 模型标志
#define POINTS_FLAG_ONBOARDED 0x01U   // 已经选过蛋(否则进入首次运行选蛋页)

// 运行期状态(不进 NVS)
typedef struct {
    uint8_t auth_slot;         // 0 = 未鉴权,1..8 = 已鉴权的家长槽
    uint8_t pin_fails;
    uint8_t bind_window;       // 1 = 重置绑定窗口打开
    uint8_t dedupe_head;
    uint16_t dedupe_seq[POINTS_DEDUPE_SLOTS];
    uint16_t dedupe_tag[POINTS_DEDUPE_SLOTS];  // 记录时用的 reason_id,防止复用误判
    int32_t dedupe_total[POINTS_DEDUPE_SLOTS];
    uint32_t dedupe_count[POINTS_DEDUPE_SLOTS];
    uint32_t clock_mono;       // 上一次对时时的单调秒数
    uint32_t bind_window_end_s;
    uint32_t lock_until_s;
} points_runtime_t;

typedef struct {
    points_state_t state;
    points_runtime_t runtime;
} points_model_t;

// ------------------------------------------------------------------ 生命周期

// 开一张全新的卡(所有数值清零,宠物成长重置)。
void points_model_init(points_model_t *model);
// 载入存档后修复运行期字段(鉴权、去重窗口、锁定计时、对时基准)。
// mono_s = 自开机起的单调秒数,用于把存档里的 unix 时间接回当前时钟。
void points_model_reset_runtime(points_model_t *model, uint32_t mono_s);

// 存档尺寸自检:points_store 要求整块状态 <= 4000 B。
size_t points_model_state_size(void);

// ------------------------------------------------------------------ 时间

// 用外部真实时间校准(mono_s = 自开机起的单调秒数)。
void points_model_set_clock(points_model_t *model, uint32_t unix_ts, uint32_t mono_s);
// 当前估算时间;*estimated 表示"这个时间不是真实同步来的"。
uint32_t points_model_now(const points_model_t *model, uint32_t mono_s, bool *estimated);
bool points_model_has_clock(const points_model_t *model);

// ------------------------------------------------------------------ 家长

uint32_t points_model_crc32(const void *data, size_t length);
// pin_hash = crc32("AIPASS" + 4 位数字)
uint32_t points_model_pin_hash(const char *pin);

uint8_t points_model_parent_count(const points_model_t *model);
uint8_t points_model_bind_state(const points_model_t *model);
uint8_t points_model_auth_slot(const points_model_t *model);

// 绑定新家长;成功时 *slot = 1..8,*role = 1 表示管理员。
points_status_t points_model_bind(points_model_t *model, uint32_t pin_hash, const char *name,
                                  uint8_t *slot, uint8_t *role);
// 鉴权;连续 5 次失败锁 60 秒。*slot/*role 可传 NULL。
points_status_t points_model_auth(points_model_t *model, uint32_t pin_hash, const char *name,
                                 uint32_t mono_s, uint8_t *slot, uint8_t *role);
// register_new = true 时,若家庭密码匹配且还有空槽,为新手机登记独立的家长槽位;
// 同密码多手机时,已登记手机通过 known_slot(1..8) 找回自己的槽位
points_status_t points_model_auth_ex(points_model_t *model, uint32_t pin_hash, const char *name,
                                    uint32_t mono_s, bool register_new, uint8_t known_slot,
                                    uint8_t *slot, uint8_t *role);
void points_model_logout(points_model_t *model);
void points_model_clear_parents(points_model_t *model);

// 重置绑定窗口(卡片上长按 UP 5 秒触发;三键共用单路 ADC,无法区分组合键)
void points_model_open_bind_window(points_model_t *model, uint32_t mono_s);
bool points_model_bind_window_open(const points_model_t *model, uint32_t mono_s);
uint8_t points_model_bind_window_left(const points_model_t *model, uint32_t mono_s);

// ------------------------------------------------------------------ 积分

// 追加流水(App 的 ADD / 卡片喂养都走这里)。
// client_seq: 防重;delta: 可正可负;reason_id: 见 POINTS_REASON_*。
points_status_t points_model_add(points_model_t *model, uint16_t client_seq, int16_t delta,
                                uint8_t reason_id, uint32_t unix_ts, bool estimated);

// 喂养:按阶段扣分并推进成长。余额不足返回 POINTS_ERR_NO_POINTS 且不扣分。
points_status_t points_model_feed(points_model_t *model, uint32_t unix_ts, bool estimated);

uint32_t points_model_history_count(const points_model_t *model);
uint32_t points_model_history_total(const points_model_t *model);   // = write_count
bool points_model_history_get(const points_model_t *model, uint32_t index,
                              points_record_t *out);

// ------------------------------------------------------------------ 宠物

uint16_t points_model_feed_cost(const points_model_t *model);
bool points_model_evolvable(const points_model_t *model);
// 成长进度百分比 0..100(蛋看温暖,幼体/成长体看成长值)
uint8_t points_model_growth_percent(const points_model_t *model);
void points_model_set_pet(points_model_t *model, uint16_t pet_id, uint8_t element);
bool points_model_onboarded(const points_model_t *model);
void points_model_set_onboarded(points_model_t *model, bool onboarded);

// 校验 App 下发的 UTF-8 标题,按字符边界截到最多 8 个字符 / 24 B,不足补 0,
// 始终以 '\0' 结尾写入 out(POINTS_TITLE_BYTES)。src 允许含内嵌 '\0'(按长度取,
// 首个 NUL 之后忽略)。UTF-8 非法时返回 false 且不修改 out。
bool points_title_normalize(char out[POINTS_TITLE_BYTES], const uint8_t *src, size_t len);

// ------------------------------------------------------------------ 整卡恢复

typedef struct {
    uint32_t total_points;
    uint32_t total_earned;
    uint32_t write_count;
    uint16_t pet_id;
    uint8_t pet_element;
    uint8_t pet_stage;
    uint16_t warmth;
    uint16_t growth_xp;
    uint16_t feed_count;
    uint16_t record_count;     // 0..480
} points_restore_header_t;

// 从云端/新手机备份恢复账本与宠物(保留现有家长绑定,重置幂等窗口)
points_status_t points_model_restore(points_model_t *model,
                                     const points_restore_header_t *header,
                                     const points_record_t *records,
                                     uint32_t now_unix, uint32_t mono_s);

// ------------------------------------------------------------------ 线序打包

// STATE 特征 20 B
size_t points_model_encode_state(const points_model_t *model, uint8_t out[20]);
// HISTORY 特征 12 B
size_t points_model_encode_history(const points_record_t *record, uint32_t index, uint8_t out[12]);
