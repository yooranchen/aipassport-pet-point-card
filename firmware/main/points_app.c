#include "points_app.h"

#include <stdio.h>
#include <string.h>

#include "app_audio.h"
#include "bsp_battery.h"
#include "bsp_button.h"
#include "bsp_display.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "pet_art.h"
#include "pet_store.h"
#include "points_battery.h"
#include "points_ble.h"
#include "points_power.h"
#include "points_store.h"
#include "points_view.h"
#include "ui_pixel.h"

static const char *TAG = "points_app";

#define APP_BATTERY_POLL_MS 2000U
#define APP_IDLE_BACKLIGHT_MS 60000U
#define APP_IDLE_DEEP_SLEEP_MS 300000U
#define APP_SLEEP_RETRY_MS 10000U
#define APP_HOLD_BIND_TICKS 50U          // 100 ms × 50 = 5 s
#define APP_ANIM_IDLE_MS 350U
#define APP_ANIM_FAST_MS 150U
#define APP_CELEBRATE_MS 1400U
// 蒲公英公测安装页;卡片菜单「下载 App」页直接生成该 URL 的二维码。
#define APP_DOWNLOAD_URL "https://www.pgyer.com/aijifenka"
#define MENU_ITEM_COUNT 5U

typedef enum {
    SCREEN_MAIN = 0,
    SCREEN_ONBOARD,
    SCREEN_HISTORY,
    SCREEN_MENU,
    SCREEN_INFO,
    SCREEN_PET,
    SCREEN_APP,
} screen_t;

typedef struct {
    bsp_btn_t btn;
    bsp_btn_ev_t ev;
} btn_event_t;

static points_model_t s_model;
static SemaphoreHandle_t s_mutex;
static QueueHandle_t s_queue;
static TaskHandle_t s_task;

static screen_t s_screen;
static uint8_t s_list_sel;
// 从宠物页空槽进入选蛋时记录目标槽;0xFF = 首次开机(写入出战槽)。
static uint8_t s_egg_target_slot = 0xFF;
// 选蛋列表的可见行(过滤掉已养元素后,最多 6 行)。
static const char *s_egg_rows[6];
static uint8_t s_egg_elements[6];   // 每个可见行对应的元素编号(1..6)
static uint8_t s_egg_count;
// 宠物页当前"预览"的槽。非空槽切换时会真正改出战;空槽只预览,
// 不写 s_book.active,也不清 state.pet —— 空槽永远不能成为出战。
static uint8_t s_pet_view_slot;
static uint32_t s_history_oldest;   // 当前历史页最上面一条的全局索引
static uint32_t s_last_activity_ms;
static volatile bool s_backlight_on = true;
static uint8_t s_hold_ticks;
static bool s_ignore_click;
static uint32_t s_bind_left_shown;
// BLE 链路状态(由 app_task 轮询同步;只在这个任务里读写)。
static bool s_ble_linked;
static uint32_t s_lock_toast_ms;
// 电量缓存由 app_task 每 2 s 更新;界面只读缓存,避免 LVGL 锁内做 I2C。
static points_battery_monitor_t s_battery_mon;
static int s_battery_soc = -1;
static int s_battery_mv = -1;
static bool s_battery_charging;
static bool s_battery_ui_dirty;
static uint32_t s_next_battery_poll_ms;
static uint32_t s_sleep_retry_ms;

// 动画/渲染用(不加锁,只由 LVGL 任务和持有 LVGL 锁的线程访问)
static volatile uint16_t s_ui_pet_id = 1;
static volatile uint8_t s_ui_stage;
static volatile uint8_t s_ui_frame;
static volatile bool s_celebrate;
static uint32_t s_celebrate_until;
static lv_timer_t *s_anim_timer;

static uint8_t s_frame_bits[PET_FRAME_BYTES];
static char s_row_buf[6][64];
static const char *s_rows[6];

// 宠物册(独立 NVS blob);state.pet 始终是 s_book.slots[s_book.active] 的镜像。
// 仅在持有模型锁时读写。68 B,静态分配,不压栈。
static points_pet_book_t s_book;
// 整卡恢复的失败回滚备份:恢复失败时要把账本/家长/宠物镜像整体还原,
// 必须用静态区保存(3972 B+ 不可压在 BLE host 任务栈上);仅在模型锁内使用。
static points_model_t s_restore_backup;

// ------------------------------------------------------------------ 小工具

uint32_t points_app_mono_s(void)
{
    return (uint32_t)(esp_timer_get_time() / 1000000LL);
}

static uint32_t now_ms(void)
{
    return (uint32_t)(esp_timer_get_time() / 1000LL);
}

static void save_now(void)
{
    points_store_save_async(&s_model);
}

static void lock_model(void)
{
    xSemaphoreTakeRecursive(s_mutex, portMAX_DELAY);
}

static void unlock_model(void)
{
    xSemaphoreGiveRecursive(s_mutex);
}

// ------------------------------------------------------------------ 宠物册
// 调用方必须持有模型锁。宠物册是 4 个独立成长槽,state.pet 只是出战槽的镜像:
// 喂养改的是镜像,随后 flush 回 active 槽;切换时把目标槽 load 回镜像。

static uint8_t element_for_pet(uint16_t pet_id)
{
    if (pet_id == 0) return POINTS_ELEMENT_NONE;
    pet_info_t info;
    if (pet_store_find(pet_id, &info)) return info.element;
    // 内置蛋 101..107 与元素 1..7 一一对应(pet_store 尚未初始化时的兜底)。
    // element 仅作系别/去重元数据:上传的 .pet 自带全部帧数据,pet_art.c 也已
    // 烘焙了 1..7 全部元素的美术数据,因此第 7 只 107 不会导致渲染异常。
    if (pet_id >= 101U && pet_id <= 107U) return (uint8_t)(pet_id - 100U);
    return POINTS_ELEMENT_NONE;
}

static void book_recount_used(void)
{
    uint8_t used = 0;
    for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
        if (s_book.slots[i].pet_id != 0) used++;
    }
    s_book.used = used;
}

// 从 from 沿 dir(+1/-1)找下一个槽。空槽也要能切到:孩子需要在空槽上按确定
// 选一颗新蛋,所以这里不再跳过 pet_id == 0 的槽。
static uint8_t book_cycle(uint8_t from, int dir)
{
    for (uint8_t step = 1; step <= POINTS_PET_SLOTS; step++) {
        int idx;
        if (dir < 0) {
            idx = ((int)from - (int)step + (int)POINTS_PET_SLOTS) %
                  (int)POINTS_PET_SLOTS;
        } else {
            idx = ((int)from + (int)step) % (int)POINTS_PET_SLOTS;
        }
        // 跳过自己所在槽;其余槽(含空槽)都可以作为目标。
        if ((uint8_t)idx != from) return (uint8_t)idx;
    }
    return from;
}

static void book_flush_mirror(void)
{
    if (s_book.active >= POINTS_PET_SLOTS) return;
    points_pet_slot_t *slot = &s_book.slots[s_book.active];
    const points_pet_t *pet = &s_model.state.pet;
    // 切到空槽时镜像是空的(pet_id == 0),不能把空槽"写活";
    // 否则 book_recount_used / 下次切换都会把空槽当成有宠物。
    if (pet->pet_id == 0) {
        memset(slot, 0, sizeof(*slot));
        return;
    }
    slot->pet_id = pet->pet_id;
    slot->stage = pet->stage;
    slot->warmth = pet->warmth;
    slot->growth_xp = pet->growth_xp;
    slot->flags = (uint8_t)(pet->element & 0x07U);   // 元素缓存,供 B2 去重
}

static void book_load_active_to_mirror(void)
{
    uint8_t active = s_book.active;
    if (active >= POINTS_PET_SLOTS) active = 0;
    const points_pet_slot_t *slot = &s_book.slots[active];
    points_pet_t *pet = &s_model.state.pet;
    pet->pet_id = slot->pet_id;
    pet->element = element_for_pet(slot->pet_id);
    pet->stage = slot->stage;
    pet->warmth = slot->warmth;
    pet->growth_xp = slot->growth_xp;
    // feed_count 不进宠物册,且每次进化本就清零,切换时归零避免跨宠计数。
    pet->feed_count = 0;
}

// 本地按键切换出战槽:顺序与 BLE 0x16 一致——先同步落册,失败则回滚书册并
// 提示,不更新出战镜像/主存档/LVGL/BLE 通知;成功后才加载镜像并落主存档。
// 调用方持有模型锁与 LVGL 锁。
static bool book_switch_active_local(uint8_t slot)
{
    if (slot >= POINTS_PET_SLOTS || s_book.slots[slot].pet_id == 0) return false;
    if (slot == s_book.active) return true;

    points_pet_book_t old_book = s_book;
    book_flush_mirror();              // 旧槽进度写回宠物册
    s_book.active = slot;
    if (!points_store_save_book(&s_book)) {
        ESP_LOGW(TAG, "宠物册保存失败(本地切换出战 slot=%u)", (unsigned)slot);
        s_book = old_book;
        points_view_toast("保存失败,请重试", 1400);
        return false;
    }
    book_load_active_to_mirror();
    save_now();                      // 镜像 state.pet 落主存档
    points_ble_notify_state();
    return true;
}

// 镜像成长变化后:写回出战槽。宠物册和主存档走同一个异步队列,
// 保证"扣分"和"长进度"在同一次落盘里生效,掉电不会只写一半。
static void book_persist_progress(void)
{
    book_flush_mirror();
    points_store_save_book_async(&s_book);
}

static const char *reason_name(uint8_t id)
{
    switch (id) {
    case POINTS_REASON_CUSTOM: return "自定义";
    case POINTS_REASON_SLEEP: return "睡觉";
    case POINTS_REASON_TIDY: return "整理";
    case POINTS_REASON_HOMEWORK: return "作业";
    case POINTS_REASON_READING: return "阅读";
    case POINTS_REASON_CHORE: return "家务";
    case POINTS_REASON_OUTDOOR: return "户外";
    case POINTS_REASON_PROGRESS: return "进步";
    case POINTS_REASON_POLITE: return "礼貌";
    case POINTS_REASON_REWARD: return "奖励";
    case POINTS_REASON_DEDUCT: return "扣分";
    case POINTS_REASON_FEED: return "喂养";
    case POINTS_REASON_SPECIAL: return "特殊";
    default: return "积分";
    }
}

static const char *stage_name(uint8_t stage)
{
    switch (stage) {
    case POINTS_STAGE_EGG: return "蛋";
    case POINTS_STAGE_BABY: return "幼体";
    case POINTS_STAGE_CHILD: return "成长体";
    default: return "进阶体";
    }
}

static const char *element_name(uint8_t element)
{
    switch (element) {
    case POINTS_ELEMENT_FIRE: return "火";
    case POINTS_ELEMENT_WATER: return "水";
    case POINTS_ELEMENT_THUNDER: return "雷";
    case POINTS_ELEMENT_GRASS: return "草";
    case POINTS_ELEMENT_ICE: return "冰";
    case POINTS_ELEMENT_ROCK: return "岩";
    case POINTS_ELEMENT_STAR: return "星";
    default: return "未知";
    }
}

// unix 时间 → 本地(UTC+8)月日时分
static void unix_to_local(uint32_t ts, int *month, int *day, int *hh, int *mm)
{
    uint32_t local = ts + 8U * 3600U;
    uint32_t days = local / 86400U;
    uint32_t secs = local % 86400U;
    *hh = (int)(secs / 3600U);
    *mm = (int)((secs % 3600U) / 60U);

    int32_t z = (int32_t)days + 719468;
    int32_t era = (z >= 0 ? z : z - 146096) / 146097;
    uint32_t doe = (uint32_t)(z - era * 146097);
    uint32_t yoe = (doe - doe / 1460U + doe / 36524U - doe / 146096U) / 365U;
    uint32_t doy = doe - (365U * yoe + yoe / 4U - yoe / 100U);
    uint32_t mp = (5U * doy + 2U) / 153U;
    *day = (int)(doy - (153U * mp + 2U) / 5U + 1U);
    uint32_t m = mp < 10U ? mp + 3U : mp - 9U;
    *month = (int)m;
}

// ------------------------------------------------------------------ 渲染

static void render_pet(void)
{
    uint16_t pet_id = s_ui_pet_id;
    uint8_t stage = s_ui_stage;
    uint8_t frame = s_ui_frame;

    // 调色板 0 号是 .pet 里的“透明背景”,固件没有 alpha 通道,直接画成纸面色,
    // 否则整只宠物会坐在一块纯黑方块上。
    const uint16_t bg = (uint16_t)((((UI_PAPER >> 16) & 0xF8U) << 8) |
                                   (((UI_PAPER >> 8) & 0xFCU) << 3) |
                                   ((UI_PAPER & 0xFFU) >> 3));

    // 空槽:画一颗灰色虚线蛋,提示"这里还没有宠物"。不能沿用上一只的图,
    // 否则看起来像空槽里还养着一只。
    if (pet_id == 0) {
        uint16_t *dst = points_view_pet_buffer();
        const int size = POINTS_VIEW_PET_PX;
        const int draw = POINTS_VIEW_PET_DRAW;
        const int off = (size - draw) / 2;
        const uint16_t line = (uint16_t)((((UI_DASH >> 16) & 0xF8U) << 8) |
                                         (((UI_DASH >> 8) & 0xFCU) << 3) |
                                         ((UI_DASH & 0xFFU) >> 3));
        for (int i = 0; i < size * size; i++) dst[i] = bg;
        // 椭圆的简单像素近似:逐行按椭圆方程算左右边界,只画虚线轮廓。
        const int cx = size / 2;
        const int cy = size / 2;
        const int rx = draw / 2 - 6;
        const int ry = draw / 2 - 2;
        for (int y = -ry; y <= ry; y++) {
            int half = (int)((long)rx * rx * (ry * ry - y * y) / (ry * ry));
            if (half <= 0) continue;
            int span = 0;
            while ((long)span * span < half) span++;
            if (((y / 3) & 1) == 0) continue;   // 横向虚线
            int py = cy + y;
            if (py < 0 || py >= size) continue;
            int xl = cx - span, xr = cx + span;
            if (xl >= 0) dst[(size_t)py * size + (size_t)xl] = line;
            if (xl + 1 >= 0 && xl + 1 < size) dst[(size_t)py * size + (size_t)(xl + 1)] = line;
            if (xr >= 0 && xr < size) dst[(size_t)py * size + (size_t)xr] = line;
            if (xr - 1 >= 0 && xr - 1 < size) dst[(size_t)py * size + (size_t)(xr - 1)] = line;
        }
        (void)off;
        points_view_pet_dirty();
        return;
    }

    uint16_t palette[PET_PALETTE_ENTRIES];
    if (!pet_store_palette(pet_id, stage, palette)) {
        for (uint8_t i = 0; i < PET_PALETTE_ENTRIES; i++) {
            palette[i] = (uint16_t)(0x8410 | (i << 8));
        }
    }
    palette[0] = bg;
    if (!pet_store_frame(pet_id, stage, frame, s_frame_bits) &&
        !pet_store_frame(pet_id, stage, 0, s_frame_bits)) {
        return;
    }

    uint16_t *dst = points_view_pet_buffer();
    const int size = POINTS_VIEW_PET_PX;
    const int src = size / 3;   // 素材原始边长 48
    // 48px 素材在 144 缓冲里按最近邻放大到 108 并居中。尺寸和
    // POINTS_VIEW_PET_DRAW 保持一致:image 控件只显示这 108px,
    // 四周的透明留白不会压到下方大数字。
    const int draw = POINTS_VIEW_PET_DRAW;
    const int off = (size - draw) / 2;

    for (int i = 0; i < size * size; i++) dst[i] = bg;
    for (int dy = 0; dy < draw; dy++) {
        int sy = dy * src / draw;
        for (int dx = 0; dx < draw; dx++) {
            int sx = dx * src / draw;
            uint8_t packed = s_frame_bits[(sy * src + sx) / 2];
            uint8_t index = ((sx & 1) == 0) ? (uint8_t)(packed >> 4)
                                            : (uint8_t)(packed & 0x0F);
            dst[(size_t)(off + dy) * size + (off + dx)] = palette[index & 0x0F];
        }
    }
    points_view_pet_dirty();
}

static void anim_cb(lv_timer_t *timer)
{
    (void)timer;
    if (!s_backlight_on) return;

    uint32_t now = now_ms();
    if (s_celebrate && now < s_celebrate_until) {
        s_ui_frame = (uint8_t)((s_ui_frame == 4) ? 5 : 4);
        lv_timer_set_period(s_anim_timer, APP_ANIM_FAST_MS);
    } else {
        if (s_celebrate) {
            s_celebrate = false;
            s_ui_frame = 0;
        } else {
            s_ui_frame = (uint8_t)((s_ui_frame + 1U) & 0x03U);
        }
        lv_timer_set_period(s_anim_timer, APP_ANIM_IDLE_MS);
    }
    render_pet();
}

static void celebrate(void)
{
    s_celebrate = true;
    s_celebrate_until = now_ms() + APP_CELEBRATE_MS;
    s_ui_frame = 4;
    lv_timer_set_period(s_anim_timer, APP_ANIM_FAST_MS);
}

// ------------------------------------------------------------------ 界面刷新(调用方持有 LVGL 锁)

static void refresh_header(void)
{
    points_view_set_points((int32_t)s_model.state.ledger.total_points);
    points_view_set_battery(s_battery_soc, s_battery_charging);

    // 主页事件胶囊:账本最后一条,格式 "%+d 原因";没有流水时隐藏。
    uint32_t total = points_model_history_total(&s_model);
    if (total == 0) {
        points_view_set_latest_event("");
        return;
    }

    points_record_t record;
    if (!points_model_history_get(&s_model, total - 1U, &record)) {
        points_view_set_latest_event("");
        return;
    }

    char event[48];
    snprintf(event, sizeof(event), "%+d %s", (int)record.delta,
             reason_name(record.reason_id));
    points_view_set_latest_event(event);
}

static void refresh_hint(void)
{
    char line[48];
    if (s_model.runtime.bind_window != 0) {
        snprintf(line, sizeof(line), "OK重置密码 剩%us", (unsigned)s_bind_left_shown);
    } else if (s_ble_linked) {
        snprintf(line, sizeof(line), "手机已连接 请用手机操作");
    } else {
        snprintf(line, sizeof(line), "上下:明细  确定:宠物  长按:菜单");
    }
    points_view_set_hint(line);
}

// 手机连着时卡片本机暂停操作,避免和 App 同时改积分/宠物。
// 两个例外:长按上键开的重置窗口(忘记密码兜底)、还没选第一颗蛋的新卡。
// 这里直接读 BLE 的实时状态,不走 100 ms 轮询的 s_ble_linked:
// 否则刚连上/刚断开的那一下按键会按旧状态执行。s_ble_linked 只驱动界面。
// 调用方持有模型锁。
static bool card_keys_locked(void)
{
    return points_ble_connected() && points_model_onboarded(&s_model) &&
           s_model.runtime.bind_window == 0;
}

static void refresh_title(void)
{
    // 空标题回退默认;book.title 始终是补 0 的 C 字符串。
    const char *title = s_book.title[0] != '\0' ? s_book.title : "我的积分卡";
    points_view_set_title(title);
}

static void refresh_pet_page(void)
{
    uint8_t slot = s_pet_view_slot < POINTS_PET_SLOTS ? s_pet_view_slot : s_book.active;
    const points_pet_slot_t *view = &s_book.slots[slot];
    char progress[32];

    // 顶部槽位状态:第 N/4 只 · 出战 / 空槽。
    char slot_text[32];
    const char *tag = view->pet_id == 0 ? "空槽"
                      : (slot == s_book.active && s_book.slots[slot].pet_id != 0
                             ? "出战"
                             : "已领养");
    snprintf(slot_text, sizeof(slot_text), "第 %u/%u 只 · %s",
             (unsigned)(slot + 1U), (unsigned)POINTS_PET_SLOTS, tag);
    points_view_set_pet_slot(slot_text);

    if (view->pet_id == 0) {
        // 空槽:画灰色占位蛋 + 引导按确定选蛋(不改出战)。
        s_ui_pet_id = 0;
        s_ui_stage = 0;
        render_pet();
        points_view_set_pet_page("空槽", "按确定选一颗蛋", 0);
        return;
    }

    // 非空槽:直接按该槽自己的进度显示,不再依赖出战镜像。
    uint8_t percent;
    if (view->stage == POINTS_STAGE_EGG) {
        uint16_t warmth = view->warmth > POINTS_EGG_WARMTH_MAX ? POINTS_EGG_WARMTH_MAX
                                                               : view->warmth;
        percent = (uint8_t)((uint32_t)warmth * 100U / POINTS_EGG_WARMTH_MAX);
        snprintf(progress, sizeof(progress), "温暖 %u/%u", (unsigned)warmth,
                 (unsigned)POINTS_EGG_WARMTH_MAX);
    } else if (view->stage == POINTS_STAGE_BABY) {
        percent = (uint8_t)((uint32_t)view->growth_xp * 100U / POINTS_BABY_XP_MAX);
        snprintf(progress, sizeof(progress), "成长 %u/%u", (unsigned)view->growth_xp,
                 (unsigned)POINTS_BABY_XP_MAX);
    } else if (view->stage == POINTS_STAGE_CHILD) {
        percent = (uint8_t)((uint32_t)view->growth_xp * 100U / POINTS_CHILD_XP_MAX);
        snprintf(progress, sizeof(progress), "成长 %u/%u", (unsigned)view->growth_xp,
                 (unsigned)POINTS_CHILD_XP_MAX);
    } else {
        percent = 100;
        snprintf(progress, sizeof(progress), "已经满级啦");
    }
    if (percent > 100U) percent = 100U;
    points_view_set_pet_page(stage_name(view->stage), progress, percent);

    // 宠物图也要跟着预览槽走:切到别只时立刻显示那只。
    s_ui_pet_id = view->pet_id;
    s_ui_stage = view->stage < POINTS_STAGE_COUNT ? view->stage : 0;
    render_pet();
}

static void refresh_pet_identity(void)
{
    const points_pet_t *pet = &s_model.state.pet;
    if (s_screen == SCREEN_PET) {
        // 宠物页:按预览槽显示(可能正在看别的已领养宠物,或空槽占位)。
        refresh_pet_page();
        return;
    }

    // 非宠物页:主页/列表都显示出战宠物。这里不能调 refresh_pet_page(),
    // 否则会把 s_ui_pet_id 改成预览槽、把共享缓冲画成别的宠物。
    s_ui_pet_id = (pet->pet_id == 0) ? 101 : pet->pet_id;
    s_ui_stage = pet->stage < POINTS_STAGE_COUNT ? pet->stage : 0;
    s_ui_frame = 0;
    render_pet();
}

// 构造历史页的行
static void build_history_rows(void)
{
    uint32_t total = points_model_history_total(&s_model);
    uint32_t count = points_model_history_count(&s_model);
    if (count == 0) {
        snprintf(s_row_buf[0], sizeof(s_row_buf[0]), "还没有积分记录");
        s_rows[0] = s_row_buf[0];
        for (uint8_t i = 1; i < 6; i++) s_rows[i] = "";
        points_view_set_list_rows(s_rows, 1, 0);
        return;
    }

    // s_history_oldest 是本页第一条,latest - count 之前的不存在
    uint32_t latest = total == 0 ? 0 : total - 1;
    uint32_t first = latest >= count ? latest - count + 1 : 0;
    if (s_history_oldest < first) s_history_oldest = first;

    uint8_t used = 0;
    for (uint8_t i = 0; i < 6; i++) {
        uint32_t index = s_history_oldest + i;
        if (index > latest) break;
        points_record_t record;
        if (!points_model_history_get(&s_model, index, &record)) break;

        int month = 0, day = 0, hh = 0, mm = 0;
        char when[24];
        if (record.unix_ts != 0) {
            unix_to_local(record.unix_ts, &month, &day, &hh, &mm);
            snprintf(when, sizeof(when), "%d/%d %02d:%02d", month, day, hh, mm);
        } else {
            snprintf(when, sizeof(when), "--:--");
        }
        snprintf(s_row_buf[i], sizeof(s_row_buf[i]), "%s%+d %s %s",
                 (record.meta & POINTS_META_ESTIMATED) ? "~" : "", (int)record.delta,
                 reason_name(record.reason_id), when);
        s_rows[i] = s_row_buf[i];
        used++;
    }
    points_view_set_list_rows(s_rows, used, 0xFF);
}

static void refresh_screen(void)
{
    switch (s_screen) {
    case SCREEN_MAIN:
        // 从宠物页返回时,共享缓冲可能还停在预览槽(甚至空槽的虚线蛋),
        // 必须按出战镜像重画一次,否则主页会一直显示错的那只。
        s_pet_view_slot = s_book.active;
        points_view_set_link(s_ble_linked);
        refresh_pet_identity();
        points_view_show_main();
        refresh_header();
        refresh_hint();
        break;
    case SCREEN_ONBOARD: {
        // 首次开机列全部 6 系;从空槽进入时过滤掉已经在 4 个槽里的元素(B2)。
        static const char *EGG_NAMES[6] = { "火羽团雀(火)", "浪花小鲸(水)",
                                            "紫电小貂(雷)", "苔藓球宝(草)",
                                            "霜尾冰狐(冰)", "晶背小熊(岩)" };
        s_egg_count = 0;
        for (uint8_t e = 1; e <= 6; e++) {
            bool used = false;
            if (s_egg_target_slot != 0xFF) {
                for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
                    const points_pet_slot_t *s = &s_book.slots[i];
                    if (s->pet_id == 0) continue;
                    // 优先用册内缓存的元素(flags),老数据没有缓存才回退查 flash。
                    uint8_t elem = (s->flags & 0x07U) != 0
                                       ? (uint8_t)(s->flags & 0x07U)
                                       : element_for_pet(s->pet_id);
                    if (elem == e) {
                        used = true;
                        break;
                    }
                }
            }
            if (used) continue;
            s_egg_rows[s_egg_count] = EGG_NAMES[e - 1];
            s_egg_elements[s_egg_count] = e;
            s_egg_count++;
        }
        if (s_list_sel >= s_egg_count) s_list_sel = 0;

        char title[24];
        if (s_egg_target_slot == 0xFF) {
            snprintf(title, sizeof(title), "选一只宠物蛋");
        } else {
            snprintf(title, sizeof(title), "给第 %u 只选蛋",
                     (unsigned)(s_egg_target_slot + 1U));
        }
        points_view_set_list_title(title);
        points_view_set_list_rows(s_egg_rows, s_egg_count, s_list_sel);
        points_view_set_list_hint("UP/DOWN 选 · OK 确定");
        points_view_show_list();
        break;
    }
    case SCREEN_HISTORY:
        points_view_set_list_title("积分流水");
        build_history_rows();
        points_view_set_list_hint("UP/DOWN 翻 · OK 返回");
        points_view_show_list();
        break;
    case SCREEN_MENU: {
        char feed[24];
        snprintf(feed, sizeof(feed), "喂食  -%u分", (unsigned)points_model_feed_cost(&s_model));
        const char *items[MENU_ITEM_COUNT] = { feed, "积分流水", "卡资料", "下载 App", "返回" };
        points_view_set_list_title("菜单");
        points_view_set_list_rows(items, MENU_ITEM_COUNT, s_list_sel);
        points_view_set_list_hint("UP/DOWN 选 · OK 确定");
        points_view_show_list();
        break;
    }
    case SCREEN_INFO: {
        char text[256];
        const points_pet_t *pet = &s_model.state.pet;
        const char *bind = points_model_bind_state(&s_model) == POINTS_BIND_AUTH ? "已鉴权" :
                           (points_model_parent_count(&s_model) ? "未鉴权" : "未绑定");
        snprintf(text, sizeof(text),
                 "宠物: %s\n元素: %s\n形态: %s\n成长: %u%%\n"
                 "余额: %ld 分\n累计: %lu 分\n流水: %lu 条\n"
                 "家长: %u 位\n状态: %s",
                 s_model.state.pet.pet_id ? "已选" : "未选", element_name(pet->element),
                 stage_name(pet->stage), (unsigned)points_model_growth_percent(&s_model),
                 (long)s_model.state.ledger.total_points,
                 (unsigned long)s_model.state.ledger.total_earned,
                 (unsigned long)s_model.state.ledger.write_count,
                 (unsigned)points_model_parent_count(&s_model), bind);
        points_view_set_info_text(text);
        points_view_show_info();
        break;
    }
    case SCREEN_PET:
        refresh_pet_page();
        points_view_show_pet();
        break;
    case SCREEN_APP:
        points_view_set_list_hint("手机扫码下载 · OK 返回");
        points_view_set_app_qr(APP_DOWNLOAD_URL);
        points_view_show_app();
        break;
    default:
        break;
    }
}

// ------------------------------------------------------------------ 活动/背光

// 调用方持有模型锁;拿不到 LVGL 锁就保留 dirty,下一个 tick 重试。
static void apply_battery_ui_locked(void)
{
    if (!s_battery_ui_dirty || !bsp_lvgl_lock(100)) return;
    points_view_set_battery(s_battery_soc, s_battery_charging);
    s_battery_ui_dirty = false;
    bsp_lvgl_unlock();
}

static void poll_battery(uint32_t now)
{
    if ((int32_t)(now - s_next_battery_poll_ms) < 0) {
        if (s_battery_ui_dirty) {
            lock_model();
            apply_battery_ui_locked();
            unlock_model();
        }
        return;
    }
    s_next_battery_poll_ms = now + APP_BATTERY_POLL_MS;

    // I2C 失败最多等 2×100 ms,不能占着模型锁阻塞 BLE 写入。
    lock_model();
    bool high_load = s_backlight_on;
    unlock_model();
    int soc_q8 = bsp_battery_soc_q8();
    int mv = bsp_battery_mv();
    points_battery_reading_t reading = points_battery_monitor_update(
        &s_battery_mon, now, soc_q8, mv, high_load);

    lock_model();
    int old_soc = s_battery_soc;
    bool old_charging = s_battery_charging;
    if (s_battery_soc != reading.soc || s_battery_mv != reading.mv ||
        s_battery_charging != reading.charging) {
        s_battery_soc = reading.soc;
        s_battery_mv = reading.mv;
        s_battery_charging = reading.charging;
        s_battery_ui_dirty = true;
    }
    apply_battery_ui_locked();
    unlock_model();

    if (old_soc != reading.soc || old_charging != reading.charging) {
        ESP_LOGI(TAG, "battery: %d%% (%d mV), charging=%d (trend)",
                 reading.soc, reading.mv, (int)reading.charging);
    }
}

void points_app_note_activity(void)
{
    if (s_mutex == NULL) return;
    lock_model();
    s_last_activity_ms = now_ms();
    if (!s_backlight_on) {
        bsp_display_backlight(100);
        s_backlight_on = true;
        // 动画定时器要恢复,拿不到 LVGL 锁就等下一次按键再恢复
        if (s_anim_timer != NULL && bsp_lvgl_lock(50)) {
            lv_timer_resume(s_anim_timer);
            bsp_lvgl_unlock();
        }
    }
    unlock_model();
}

void points_app_toast(const char *text)
{
    if (!text) return;
    if (bsp_lvgl_lock(200)) {
        points_view_toast(text, 1600);
        bsp_lvgl_unlock();
    }
}

// ------------------------------------------------------------------ 喂养

static void do_feed(void)
{
    if (!points_model_onboarded(&s_model)) return;

    uint8_t stage_before = s_model.state.pet.stage;
    bool estimated = false;
    uint32_t now = points_model_now(&s_model, points_app_mono_s(), &estimated);
    points_status_t status = points_model_feed(&s_model, now, estimated);

    if (status == POINTS_ERR_NO_POINTS) {
        app_audio_play(APP_SOUND_ERROR);
        points_view_toast("积分不够啦", 1400);
        return;
    }
    if (status != POINTS_OK) {
        app_audio_play(APP_SOUND_ERROR);
        points_view_toast("现在不能喂", 1400);
        return;
    }

    // 先设置待写宠物册(book_persist_progress 幂等:flush 镜像 + 置 pending),
    // 再 save_now() 把主存档入队;否则单核 save_task 可能先消费主存档,
    // 宠物册 pending 要等下一次 save_now 才写,掉电后扣分与进度不一致。
    book_persist_progress();
    save_now();
    refresh_pet_identity();
    refresh_header();
    if (s_model.state.pet.stage == POINTS_STAGE_ELDER) {
        app_audio_play(APP_SOUND_CONFIRM);
        points_view_toast("已经满级啦", 1400);
        celebrate();
    } else if (s_model.state.pet.stage != stage_before) {
        app_audio_play(APP_SOUND_EVOLVE);
        points_view_toast(s_model.state.pet.stage == POINTS_STAGE_BABY ? "破壳啦!" :
                          (s_model.state.pet.stage == POINTS_STAGE_CHILD ? "进化了!" : "又进化了!"),
                          1600);
        celebrate();
    } else {
        app_audio_play(APP_SOUND_FEED);
        points_view_toast("好吃!", 1000);
        celebrate();
    }
    points_ble_notify_state();
}

// ------------------------------------------------------------------ 按键

static void open_history(void)
{
    uint32_t total = points_model_history_total(&s_model);
    uint32_t count = points_model_history_count(&s_model);
    uint32_t latest = total == 0 ? 0 : total - 1;
    uint32_t first = latest >= count ? latest - count + 1 : 0;
    s_history_oldest = latest >= 5 ? latest - 5 : first;
    s_screen = SCREEN_HISTORY;
}

// 宠物页上下键:在 4 个槽里循环。
//   - 切到非空槽:真正切换出战(写 book.active + 镜像 state.pet)。
//   - 切到空槽:只把"预览槽"指过去,不改出战。空槽不能成为出战,
//     否则主页会变成 0 分空宠物;孩子在这个槽上按确定即可领新蛋。
// 调用方持有模型锁与 LVGL 锁。
static void pet_page_switch(int dir)
{
    uint8_t target = book_cycle(s_pet_view_slot, dir);
    if (target == s_pet_view_slot) return;

    if (s_book.slots[target].pet_id != 0) {
        // 非空槽:真正切出战;落册失败时保持原预览与出战不变。
        if (target != s_book.active && !book_switch_active_local(target)) {
            return;
        }
        s_pet_view_slot = target;
        refresh_pet_identity();
        refresh_header();
    } else {
        // 空槽:只更新宠物页的"空槽"提示,出战与主页都不动。
        s_pet_view_slot = target;
        refresh_pet_page();
    }
}

static void confirm_onboard(void)
{
    if (s_egg_count == 0 || s_list_sel >= s_egg_count) {
        points_view_toast("已经没有可选的了", 1400);
        return;
    }
    uint8_t element = s_egg_elements[s_list_sel];
    uint16_t pet_id = (uint16_t)(100U + element);
    for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
        pet_info_t info;
        if (pet_store_read_slot(slot, &info) && info.element == element) {
            pet_id = info.pet_id;
            break;
        }
    }

    // 先把新蛋写进目标槽并同步落册,失败则回滚书册、不改模型/界面,
    // 避免出现 RAM 里已开卡但重启后宠物册丢失。
    points_pet_book_t old_book = s_book;
    if (s_egg_target_slot != 0xFF && s_egg_target_slot < POINTS_PET_SLOTS) {
        book_flush_mirror();               // 旧出战槽先落册
        s_book.active = s_egg_target_slot;
        memset(&s_book.slots[s_book.active], 0, sizeof(points_pet_slot_t));
    }
    if (s_book.active >= POINTS_PET_SLOTS) s_book.active = 0;
    // 首次选蛋写进出战槽;空槽选蛋写进刚切过去的目标槽。
    points_pet_slot_t *target = &s_book.slots[s_book.active];
    target->pet_id = pet_id;
    target->stage = POINTS_STAGE_EGG;
    target->flags = (uint8_t)(element & 0x07U);
    target->warmth = 0;
    target->growth_xp = 0;
    book_recount_used();
    if (!points_store_save_book(&s_book)) {
        ESP_LOGW(TAG, "宠物册保存失败(选蛋 pet_id=%u)", (unsigned)pet_id);
        s_book = old_book;
        points_view_toast("保存失败,请重试", 1400);
        return;
    }

    points_model_set_pet(&s_model, pet_id, element);
    points_model_set_onboarded(&s_model, true);
    save_now();
    s_pet_view_slot = s_book.active;   // 领完这只后停在它身上
    s_screen = SCREEN_MAIN;
    s_list_sel = 0;
    s_egg_target_slot = 0xFF;
    app_audio_play(APP_SOUND_CONFIRM);
    refresh_pet_identity();
    // 必须切屏:否则界面还停在选蛋列表,而下一次按键已按主页处理(会被当成喂食)。
    refresh_screen();
    points_view_toast("一起来养成吧", 1600);
    points_ble_notify_state();
}

static void handle_click(bsp_btn_t btn)
{
    // 重置窗口内:按 OK 直接在卡片本地清空家长密码(保留积分与宠物);按其他键取消
    if (s_model.runtime.bind_window != 0) {
        s_model.runtime.bind_window = 0;
        if (btn == BSP_BTN_OK) {
            points_model_clear_parents(&s_model);
            save_now();
            app_audio_play(APP_SOUND_CONFIRM);
            points_view_toast("密码已重置", 1600);
            points_ble_notify_state();
        } else {
            points_view_toast("已取消重置", 1200);
        }
        s_screen = SCREEN_MAIN;
        refresh_screen();
        return;
    }

    switch (s_screen) {
    case SCREEN_ONBOARD:
        if (btn == BSP_BTN_UP) {
            if (s_egg_count > 0) {
                s_list_sel = (uint8_t)((s_list_sel + s_egg_count - 1U) % s_egg_count);
            }
        } else if (btn == BSP_BTN_DOWN) {
            if (s_egg_count > 0) {
                s_list_sel = (uint8_t)((s_list_sel + 1U) % s_egg_count);
            }
        } else {
            confirm_onboard();
            return;
        }
        refresh_screen();
        break;

    case SCREEN_MAIN:
        if (btn == BSP_BTN_UP || btn == BSP_BTN_DOWN) {
            open_history();
            refresh_screen();
        } else {
            // OK 不再直接喂食:进入宠物页,喂食/切换都在宠物页完成。
            s_pet_view_slot = s_book.active;   // 从当前出战宠物开始看
            s_screen = SCREEN_PET;
            refresh_screen();
        }
        break;

    case SCREEN_PET:
        if (btn == BSP_BTN_UP) {
            pet_page_switch(-1);
            refresh_screen();
        } else if (btn == BSP_BTN_DOWN) {
            pet_page_switch(+1);
            refresh_screen();
        } else {
            uint8_t slot = s_pet_view_slot < POINTS_PET_SLOTS ? s_pet_view_slot : s_book.active;
            if (s_book.slots[slot].pet_id == 0) {
                // 空槽:进选蛋列表,选完写进这个槽(此时它才成为出战)。
                s_egg_target_slot = slot;
                s_list_sel = 0;
                s_screen = SCREEN_ONBOARD;
                refresh_screen();
            } else {
                // 喂食只作用于出战宠物;若正在预览别的槽,先切过去。
                if (slot != s_book.active && !book_switch_active_local(slot)) {
                    refresh_screen();
                    break;
                }
                do_feed();
            }
        }
        break;

    case SCREEN_HISTORY: {
        uint32_t total = points_model_history_total(&s_model);
        uint32_t count = points_model_history_count(&s_model);
        uint32_t latest = total == 0 ? 0 : total - 1;
        uint32_t first = latest >= count ? latest - count + 1 : 0;
        if (btn == BSP_BTN_UP) {
            s_history_oldest = s_history_oldest > first + 6 ? s_history_oldest - 6 : first;
        } else if (btn == BSP_BTN_DOWN) {
            uint32_t max_first = latest >= 6 ? latest - 6 : first;
            uint32_t next = s_history_oldest + 6;
            s_history_oldest = next > max_first ? max_first : next;
        } else {
            s_screen = SCREEN_MAIN;
            refresh_screen();
            return;
        }
        if (s_history_oldest < first) s_history_oldest = first;
        refresh_screen();
        break;
    }

    case SCREEN_MENU:
        if (s_list_sel >= MENU_ITEM_COUNT) s_list_sel = 0;
        if (btn == BSP_BTN_UP) {
            s_list_sel = (uint8_t)((s_list_sel + MENU_ITEM_COUNT - 1U) % MENU_ITEM_COUNT);
            refresh_screen();
        } else if (btn == BSP_BTN_DOWN) {
            s_list_sel = (uint8_t)((s_list_sel + 1U) % MENU_ITEM_COUNT);
            refresh_screen();
        } else if (s_list_sel == 0) {
            s_screen = SCREEN_MAIN;
            refresh_screen();
            do_feed();
        } else if (s_list_sel == 1) {
            open_history();
            refresh_screen();
        } else if (s_list_sel == 2) {
            s_screen = SCREEN_INFO;
            refresh_screen();
        } else if (s_list_sel == 3) {
            s_screen = SCREEN_APP;
            refresh_screen();
        } else {
            s_screen = SCREEN_MAIN;
            refresh_screen();
        }
        break;

    case SCREEN_INFO:
        s_screen = SCREEN_MAIN;
        refresh_screen();
        break;

    case SCREEN_APP:
        if (btn == BSP_BTN_OK) {
            s_screen = SCREEN_MENU;
            refresh_screen();
        }
        break;

    default:
        break;
    }
}

static void handle_button(bsp_btn_t btn, bsp_btn_ev_t ev)
{
    lock_model();
    if (!bsp_lvgl_lock(300)) {
        unlock_model();
        return;
    }

    if (card_keys_locked() && ev != BSP_BTN_PRESS) {
        // 长按上键开重置窗口时置了 s_ignore_click;这里提前返回,
        // 必须顺手清掉,否则断开后的第一次单击会被误吞。
        if (ev == BSP_BTN_CLICK && s_ignore_click) {
            s_ignore_click = false;
            bsp_lvgl_unlock();
            unlock_model();
            return;
        }
        if (ev == BSP_BTN_CLICK) {
            uint32_t now = now_ms();
            // 0 = 还没提示过;开机头一秒 now 很小,不能用纯时间差判断。
            if (s_lock_toast_ms == 0 || now - s_lock_toast_ms >= 1000U) {
                s_lock_toast_ms = now;
                points_view_toast("请用手机操作", 1200);
            }
        }
        points_app_note_activity();
        bsp_lvgl_unlock();
        unlock_model();
        return;
    }

    switch (ev) {
    case BSP_BTN_CLICK:
        if (s_ignore_click) {
            // 长按开重置窗口的那一次按压,松手时不再触发单击
            s_ignore_click = false;
            break;
        }
        handle_click(btn);
        break;

    case BSP_BTN_LONG:
        // 重置窗口是模态的:窗口内长按不导航,否则能绕开"连接时锁键"去开菜单。
        if (s_model.runtime.bind_window != 0) {
            break;
        }
        if (s_screen == SCREEN_ONBOARD) {
            handle_click(btn);
        } else if (btn == BSP_BTN_OK) {
            if (s_screen == SCREEN_PET) {
                // 宠物页长按 OK 回主页。
                s_screen = SCREEN_MAIN;
            } else {
                s_screen = (s_screen == SCREEN_MENU) ? SCREEN_MAIN : SCREEN_MENU;
                s_list_sel = 0;
            }
            refresh_screen();
        } else if (s_screen != SCREEN_MAIN) {
            s_screen = SCREEN_MAIN;
            refresh_screen();
        }
        break;

    default:
        break;
    }

    points_app_note_activity();
    bsp_lvgl_unlock();
    unlock_model();
}

// 100 ms 节拍:长按 UP 5 秒开重置窗口 + 闲置关屏 + 绑定窗口倒计时
static void handle_tick(void)
{
    poll_battery(now_ms());

    int mv = bsp_button_read_mv();
    if (mv >= 0 && mv < 150) {
        if (s_hold_ticks < 255) s_hold_ticks++;
        if (s_hold_ticks == APP_HOLD_BIND_TICKS) {
            s_ignore_click = true;
            app_audio_play(APP_SOUND_ALERT);
            lock_model();
            points_model_open_bind_window(&s_model, points_app_mono_s());
            s_bind_left_shown = POINTS_BIND_WINDOW_SECONDS;
            if (bsp_lvgl_lock(200)) {
                refresh_hint();
                points_view_toast("重绑窗口已开", 1600);
                bsp_lvgl_unlock();
            }
            unlock_model();
            ESP_LOGI(TAG, "reset-bind window opened");
        }
    } else {
        s_hold_ticks = 0;
    }

    lock_model();
    uint32_t now = now_ms();
    int32_t idle_delta = (int32_t)(now - s_last_activity_ms);
    uint32_t idle_ms = idle_delta > 0 ? (uint32_t)idle_delta : 0;
    if (s_backlight_on && idle_ms > APP_IDLE_BACKLIGHT_MS) {
        if (s_anim_timer != NULL && bsp_lvgl_lock(200)) {
            lv_timer_pause(s_anim_timer);
            bsp_lvgl_unlock();
        }
        bsp_display_backlight(0);
        s_backlight_on = false;
        ESP_LOGI(TAG, "idle %u ms, backlight off", (unsigned)idle_ms);
    } else if (!s_backlight_on && idle_ms > APP_IDLE_DEEP_SLEEP_MS &&
               (int32_t)(now - s_sleep_retry_ms) >= 0) {
        esp_err_t sleep_err = points_power_enter_deep_sleep(2000U, idle_ms);
        if (sleep_err != ESP_OK) {
            ESP_LOGE(TAG, "深睡未执行(%s)，%u ms 后重试",
                     esp_err_to_name(sleep_err), (unsigned)APP_SLEEP_RETRY_MS);
            s_sleep_retry_ms = now + APP_SLEEP_RETRY_MS;
        }
    }

    if (s_model.runtime.bind_window != 0) {
        uint8_t left = points_model_bind_window_left(&s_model, points_app_mono_s());
        if (left == 0) {
            s_model.runtime.bind_window = 0;
            if (bsp_lvgl_lock(200)) {
                refresh_hint();
                bsp_lvgl_unlock();
            }
        } else if (left != s_bind_left_shown) {
            s_bind_left_shown = left;
            if (bsp_lvgl_lock(200)) {
                refresh_hint();
                bsp_lvgl_unlock();
            }
        }
    }
    unlock_model();
}

// 轮询 BLE 连接状态:变化时刷新界面(该锁键时切回主页),并给一次轻提示。
static void sync_link_state(void)
{
    bool linked = points_ble_connected();
    if (linked == s_ble_linked) return;

    lock_model();
    if (!bsp_lvgl_lock(200)) {
        unlock_model();
        return;
    }
    s_ble_linked = linked;
    // 已开卡的卡片一连接就回主页:之后按键会被锁住,不能把人留在子页里出不来。
    // 还没开卡时留在选蛋页(那时不锁键)。
    if (linked && points_model_onboarded(&s_model) && s_screen != SCREEN_MAIN) {
        s_screen = SCREEN_MAIN;
        refresh_screen();
    } else if (s_screen == SCREEN_MAIN) {
        refresh_screen();
    }
    bsp_lvgl_unlock();
    unlock_model();

    points_app_toast(linked ? "手机已连接" : "手机已断开");
}

static void app_task(void *arg)
{
    (void)arg;
    btn_event_t event;
    for (;;) {
        sync_link_state();
        if (xQueueReceive(s_queue, &event, pdMS_TO_TICKS(100)) == pdTRUE) {
            handle_button(event.btn, event.ev);
        } else {
            handle_tick();
        }
    }
}

void points_app_button(bsp_btn_t btn, bsp_btn_ev_t ev)
{
    if (s_queue == NULL) return;
    btn_event_t event = { btn, ev };
    // 队列满了就丢最旧的一条,绝不阻塞按键回调
    if (xQueueSend(s_queue, &event, 0) != pdTRUE) {
        btn_event_t drop;
        (void)xQueueReceive(s_queue, &drop, 0);
        (void)xQueueSend(s_queue, &event, 0);
    }
}

// ------------------------------------------------------------------ BLE 业务

static void after_change(void)
{
    save_now();
    if (bsp_lvgl_lock(150)) {
        if (s_screen == SCREEN_MAIN) refresh_header();
        bsp_lvgl_unlock();
    }
    points_ble_notify_state();
}

points_status_t points_app_bind(uint32_t pin_hash, const char name[6], uint8_t *slot,
                               uint8_t *role)
{
    lock_model();
    points_status_t status = points_model_bind(&s_model, pin_hash, name, slot, role);
    if (status == POINTS_OK) after_change();
    unlock_model();
    return status;
}

points_status_t points_app_auth(uint32_t pin_hash, const char name[6], bool register_new,
                               uint8_t known_slot, uint8_t *slot, uint8_t *role)
{
    lock_model();
    points_status_t status = points_model_auth_ex(&s_model, pin_hash, name, points_app_mono_s(),
                                                  register_new, known_slot, slot, role);
    if (status == POINTS_OK) {
        save_now();
        points_ble_notify_state();
    }
    unlock_model();
    return status;
}

points_status_t points_app_add(uint16_t seq, int16_t delta, uint8_t reason, uint32_t unix_ts,
                              int32_t *total, uint32_t *write_count)
{
    lock_model();
    bool estimated = unix_ts == 0;
    uint32_t ts = unix_ts;
    if (ts == 0) ts = points_model_now(&s_model, points_app_mono_s(), &estimated);
    if (unix_ts != 0) points_model_set_clock(&s_model, unix_ts, points_app_mono_s());

    points_status_t status = points_model_add(&s_model, seq, delta, reason, ts, estimated);
    if (status == POINTS_OK) {
        after_change();
        if (s_screen == SCREEN_MAIN) {
            app_audio_play(delta > 0 ? APP_SOUND_POINTS : APP_SOUND_SELECT);
            if (bsp_lvgl_lock(150)) {
                celebrate();
                bsp_lvgl_unlock();
            }
        }
    }
    if (total != NULL) *total = (int32_t)s_model.state.ledger.total_points;
    if (write_count != NULL) *write_count = s_model.state.ledger.write_count;
    unlock_model();
    return status;
}

points_status_t points_app_feed(int32_t *total, uint8_t *stage, uint16_t *xp)
{
    lock_model();
    bool estimated = false;
    uint32_t now = points_model_now(&s_model, points_app_mono_s(), &estimated);
    points_status_t status = points_model_feed(&s_model, now, estimated);
    if (status == POINTS_OK) {
        // 顺序很重要:先 book_persist_progress() 设置待写宠物册(确保 pending
        // 已就绪),再 after_change()→save_now() 入队主存档;save_task 会在同一次
        // 写入里先落册、再落档,单核下也不会先消费主存档导致掉电后进度回退。
        book_persist_progress();
        after_change();
        if (bsp_lvgl_lock(150)) {
            refresh_pet_identity();
            celebrate();
            bsp_lvgl_unlock();
        }
        app_audio_play(APP_SOUND_FEED);
    }
    if (total != NULL) *total = (int32_t)s_model.state.ledger.total_points;
    if (stage != NULL) *stage = s_model.state.pet.stage;
    if (xp != NULL) {
        *xp = s_model.state.pet.stage == POINTS_STAGE_EGG ? s_model.state.pet.warmth :
              s_model.state.pet.growth_xp;
    }
    unlock_model();
    return status;
}

points_status_t points_app_reset_bind(void)
{
    lock_model();
    if (!points_model_bind_window_open(&s_model, points_app_mono_s())) {
        unlock_model();
        return POINTS_ERR_STATE;
    }
    points_model_clear_parents(&s_model);
    s_model.runtime.bind_window = 0;
    save_now();
    // 重置成功要立刻撤掉「OK重置密码 剩Ns」倒计时,否则提示会一直停在旧文案。
    if (bsp_lvgl_lock(150)) {
        refresh_hint();
        bsp_lvgl_unlock();
    }
    unlock_model();

    app_audio_play(APP_SOUND_CONFIRM);
    points_app_toast("绑定已重置");
    points_ble_notify_state();
    ESP_LOGI(TAG, "parents cleared by BLE");
    return POINTS_OK;
}

points_status_t points_app_set_pet(uint16_t pet_id, uint16_t *active)
{
    lock_model();
    pet_info_t info;
    if (!pet_store_find(pet_id, &info)) {
        unlock_model();
        return POINTS_ERR_STATE;
    }
    // 快照旧宠物册与 state.pet 镜像:宠物册落盘失败时整体回滚,不更新
    // 主存档/UI/通知,与 set_slot 的失败语义一致(回状态 7)。
    points_pet_book_t old_book = s_book;
    points_pet_t old_pet = s_model.state.pet;
    points_model_set_pet(&s_model, pet_id, info.element);
    // 现有 0x07 协议:重置当前出战槽为新蛋,并同步宠物册。
    book_flush_mirror();
    book_recount_used();
    if (!points_store_save_book(&s_book)) {
        ESP_LOGW(TAG, "宠物册保存失败(SET_PET id=%u)", (unsigned)pet_id);
        s_book = old_book;
        s_model.state.pet = old_pet;
        unlock_model();
        return POINTS_ERR_STATE;
    }
    after_change();
    if (bsp_lvgl_lock(150)) {
        refresh_pet_identity();
        // App 选完宠物后卡片还停在选蛋页的话,用户会以为没生效。
        // 只要已经 onboarded 就切回主页。
        if (s_screen == SCREEN_ONBOARD && points_model_onboarded(&s_model)) {
            s_screen = SCREEN_MAIN;
            refresh_screen();
        }
        bsp_lvgl_unlock();
    }
    if (active != NULL) *active = pet_id;
    unlock_model();
    return POINTS_OK;
}

points_status_t points_app_restore(const points_restore_header_t *header,
                                   const points_record_t *records, uint32_t unix_ts)
{
    lock_model();
    points_pet_book_t old_book = s_book;
    s_restore_backup = s_model;
    points_status_t status =
        points_model_restore(&s_model, header, records, unix_ts, points_app_mono_s());
    if (status == POINTS_OK) {
        // 备份恢复只带一只宠物的镜像进度,覆盖当前出战槽;其余三槽保留。
        book_flush_mirror();
        book_recount_used();
        if (!points_store_save_book(&s_book)) {
            ESP_LOGW(TAG, "宠物册保存失败(RESTORE_COMMIT)");
            // 整体回滚模型与宠物册,不落主存档、不刷新界面/通知。
            s_book = old_book;
            s_model = s_restore_backup;
            unlock_model();
            return POINTS_ERR_STATE;
        }
        save_now();
        if (bsp_lvgl_lock(200)) {
            refresh_pet_identity();
            refresh_header();
            refresh_hint();
            refresh_title();
            // 云端恢复/换新卡后同样要从选蛋页切回主页。
            if (s_screen == SCREEN_ONBOARD && points_model_onboarded(&s_model)) {
                s_screen = SCREEN_MAIN;
                refresh_screen();
            }
            bsp_lvgl_unlock();
        }
        points_ble_notify_state();
    }
    unlock_model();
    return status;
}

bool points_app_state(uint8_t out[20])
{
    lock_model();
    points_model_encode_state(&s_model, out);
    unlock_model();
    return true;
}

uint32_t points_app_write_count(void)
{
    lock_model();
    uint32_t count = s_model.state.ledger.write_count;
    unlock_model();
    return count;
}

uint16_t points_app_active_pet(void)
{
    lock_model();
    uint16_t pet = s_model.state.pet.pet_id;
    unlock_model();
    return pet;
}

bool points_app_history(uint32_t index, uint8_t out[12])
{
    lock_model();
    points_record_t record;
    bool ok = points_model_history_get(&s_model, index, &record);
    if (ok) points_model_encode_history(&record, index, out);
    unlock_model();
    return ok;
}

bool points_app_bind_window_open(void)
{
    lock_model();
    bool open = points_model_bind_window_open(&s_model, points_app_mono_s());
    unlock_model();
    return open;
}

// ------------------------------------------------------------------ 宠物册 BLE

bool points_app_authed(void)
{
    if (s_mutex == NULL) return false;
    lock_model();
    bool authed = points_model_auth_slot(&s_model) != 0;
    unlock_model();
    return authed;
}

void points_app_logout(void)
{
    if (s_mutex == NULL) return;
    lock_model();
    points_model_logout(&s_model);
    unlock_model();
}

points_status_t points_app_book_get_slot(uint8_t slot, uint8_t *used, uint8_t *active,
                                         points_pet_slot_t *out)
{
    if (out == NULL) return POINTS_ERR_STATE;
    lock_model();
    if (slot >= POINTS_PET_SLOTS) {
        unlock_model();
        return POINTS_ERR_STATE;
    }
    // 契约(0x15)的 used/active 是"该槽的布尔状态",不是总数/索引:
    //   used   = 这个槽有没有宠物
    //   active = 这个槽是不是当前出战
    // App/Web/Mock 都按 == 1 解析,回总数会让它们把 4 个槽全判成空/全出战。
    bool slot_used = s_book.slots[slot].pet_id != 0;
    if (used != NULL) *used = slot_used ? 1U : 0U;
    // 空槽永远不能标记为出战:清空最后一只宠物后 s_book.active 仍指向该空槽,
    // 但必须返回 used=0 / active=0。
    if (active != NULL) *active = (slot_used && slot == s_book.active) ? 1U : 0U;
    *out = s_book.slots[slot];
    unlock_model();
    return POINTS_OK;
}

points_status_t points_app_book_set_active(uint8_t slot, uint8_t *active)
{
    lock_model();
    if (slot >= POINTS_PET_SLOTS || s_book.slots[slot].pet_id == 0) {
        unlock_model();
        return POINTS_ERR_STATE;
    }

    if (slot != s_book.active) {
        // 快照旧册:先改 s_book.active 并同步落盘,失败整体回滚,不加载镜像、
        // 不落主存档、不刷 UI/通知,回状态 7。
        points_pet_book_t old_book = s_book;
        book_flush_mirror();              // 旧槽进度落册
        s_book.active = slot;
        if (!points_store_save_book(&s_book)) {
            ESP_LOGW(TAG, "宠物册保存失败(PET_BOOK_SET_ACTIVE slot=%u)", (unsigned)slot);
            s_book = old_book;
            unlock_model();
            return POINTS_ERR_STATE;
        }
        book_load_active_to_mirror();
        save_now();                      // 镜像 state.pet 落主存档
        if (bsp_lvgl_lock(150)) {
            refresh_pet_identity();
            refresh_header();
            bsp_lvgl_unlock();
        }
        points_ble_notify_state();
    }
    if (active != NULL) *active = s_book.active;
    unlock_model();
    return POINTS_OK;
}

points_status_t points_app_book_set_slot(uint8_t slot, uint16_t pet_id,
                                         uint8_t *out_slot, uint16_t *out_pet_id)
{
    lock_model();
    if (slot >= POINTS_PET_SLOTS) {
        unlock_model();
        return POINTS_ERR_STATE;
    }

    // pet_id 必须是卡上真实存在的宠物(App 上传完成后再调 0x17)。
    // 否则元素取不到,B2 去重会失效、渲染也会退化成占位色块。
    pet_info_t pet_info;
    if (pet_id != 0 && !pet_store_find(pet_id, &pet_info)) {
        unlock_model();
        return POINTS_ERR_STATE;
    }

    // 同一非 0 pet_id 不允许重复占用多个槽位;写回它当前所在的同一个槽
    // 属于幂等重置,允许;pet_id=0 清空也始终允许。重复时在改动任何字段
    // 之前返回,目标槽保持原样,错误码与"宠物资源不存在"一致。
    if (pet_id != 0) {
        for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
            if (i != slot && s_book.slots[i].pet_id == pet_id) {
                unlock_model();
                return POINTS_ERR_STATE;
            }
        }
    }

    // 先留底:NVS 提交失败时把内存册整体回滚,避免 RAM/出战镜像已更新、
    // 但持久化仍旧数据(重启后书册与 state.pet 镜像不一致)。
    points_pet_book_t old_book = s_book;

    // 该槽重置为一颗新蛋(pet_id=0 即空槽)。
    points_pet_slot_t *target = &s_book.slots[slot];
    target->pet_id = pet_id;
    target->stage = POINTS_STAGE_EGG;
    // 元素缓存在 flags 里(0..7 只占 3 bit),B2 去重直接读册,不用每次查 flash。
    target->flags = pet_id != 0 ? (uint8_t)(pet_info.element & 0x07U) : 0;
    target->warmth = 0;
    target->growth_xp = 0;
    book_recount_used();

    if (s_book.active >= POINTS_PET_SLOTS) s_book.active = 0;
    bool mirror_active = (slot == s_book.active);
    // 当前没有有效出战槽(最后一只被清空后 active 指向空槽)时,
    // 新写入的非空槽自动成为出战槽,避免有宠物却无人出战。
    if (pet_id != 0 && !mirror_active && s_book.slots[s_book.active].pet_id == 0) {
        s_book.active = slot;
        mirror_active = true;
    }
    if (mirror_active) {
        if (pet_id == 0) {
            // 清空的是当前出战槽:顺延到第一个"非空"的其他槽。
            // 不能用 book_cycle —— 它会返回空槽,破坏"空槽不能出战"的不变式。
            for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
                if (i != slot && s_book.slots[i].pet_id != 0) {
                    s_book.active = i;
                    break;
                }
            }
            // 没有其他宠物时保持 active 指向这个已清空的槽(镜像为 0),
            // PET_BOOK_GET 会因 used=0 返回 active=0;之后任一槽写入新宠物时
            // 上面的逻辑会把 active 迁到该槽。
        }
    }

    // 先同步提交宠物册;落盘失败时回滚内存册,且不更新出战镜像/主存档/UI/通知。
    if (!points_store_save_book(&s_book)) {
        ESP_LOGW(TAG, "宠物册保存失败(PET_BOOK_SET_SLOT slot=%u)", (unsigned)slot);
        s_book = old_book;
        unlock_model();
        return POINTS_ERR_STATE;
    }

    if (mirror_active) {
        book_load_active_to_mirror();
        save_now();
        if (bsp_lvgl_lock(150)) {
            refresh_pet_identity();
            refresh_header();
            bsp_lvgl_unlock();
        }
        points_ble_notify_state();
    }

    if (out_slot != NULL) *out_slot = slot;
    if (out_pet_id != NULL) *out_pet_id = pet_id;
    unlock_model();
    return POINTS_OK;
}

points_status_t points_app_pet_delete(uint16_t pet_id)
{
    if (pet_id == 0) return POINTS_ERR_STATE;
    lock_model();
    // 出战中的宠物拒绝删除(保持与 pet_store_delete 相同的状态码)。
    if (pet_id == s_model.state.pet.pet_id || pet_store_slot_of(pet_id) < 0) {
        unlock_model();
        return POINTS_ERR_STATE;
    }

    // 第一步:清理宠物册中引用该 pet_id 的非出战槽并同步落盘。
    // 没有任何槽引用时不写 NVS(避免无意义写入)。落盘失败整体回滚书册,
    // 直接返回错误且不删除宠物资源。
    points_pet_book_t old_book = s_book;
    bool changed = false;
    for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
        if (i == s_book.active) continue;
        if (s_book.slots[i].pet_id == pet_id) {
            memset(&s_book.slots[i], 0, sizeof(s_book.slots[i]));
            changed = true;
        }
    }
    if (changed) {
        book_recount_used();
        if (!points_store_save_book(&s_book)) {
            ESP_LOGW(TAG, "宠物册保存失败(PET_DELETE id=%u)", (unsigned)pet_id);
            s_book = old_book;
            unlock_model();
            return POINTS_ERR_STATE;
        }
    }

    // 第二步:删除宠物资源。失败时先只读探测资源是否仍有效:仍在才回滚
    // 宠物册;若槽已失效(可能已部分擦除),写回旧书册会留下悬空 pet_id 引用,
    // 必须保持第一步已落盘的「已清引用」新书册为持久状态。
    points_status_t status = pet_store_delete(pet_id, s_model.state.pet.pet_id);
    if (status != POINTS_OK) {
        bool resource_present = pet_store_slot_of(pet_id) >= 0;
        if (changed) {
            if (!resource_present) {
                ESP_LOGE(TAG,
                         "宠物资源删除失败且槽已失效(可能已部分擦除),保留已清除引用的宠物册(PET_DELETE id=%u)",
                         (unsigned)pet_id);
            } else if (points_store_save_book(&old_book)) {
                s_book = old_book;
                ESP_LOGW(TAG, "宠物资源删除失败,已回滚宠物册(PET_DELETE id=%u)",
                         (unsigned)pet_id);
            } else {
                ESP_LOGE(TAG,
                         "宠物资源删除失败且宠物册补偿写回失败,槽位已清空但资源仍在(PET_DELETE id=%u)",
                         (unsigned)pet_id);
            }
        } else if (!resource_present) {
            ESP_LOGW(TAG,
                     "宠物资源删除失败且槽已失效(可能已部分擦除)(PET_DELETE id=%u)",
                     (unsigned)pet_id);
        } else {
            ESP_LOGW(TAG, "宠物资源删除失败(PET_DELETE id=%u)",
                     (unsigned)pet_id);
        }
        unlock_model();
        return status;
    }
    unlock_model();
    return POINTS_OK;
}

points_status_t points_app_title_set(const uint8_t *raw, uint16_t len)
{
    lock_model();
    // 先规整到临时缓冲:UTF-8 非法时保留原标题,不写半截。
    char normalized[POINTS_TITLE_BYTES];
    if (!points_title_normalize(normalized, raw, len)) {
        unlock_model();
        return POINTS_ERR_STATE;
    }
    points_pet_book_t old_book = s_book;
    memcpy(s_book.title, normalized, POINTS_TITLE_BYTES);
    if (!points_store_save_book(&s_book)) {
        ESP_LOGW(TAG, "宠物册保存失败(TITLE_SET)");
        s_book = old_book;
        unlock_model();
        return POINTS_ERR_STATE;
    }
    if (bsp_lvgl_lock(150)) {
        refresh_title();
        bsp_lvgl_unlock();
    }
    unlock_model();
    return POINTS_OK;
}

void points_app_title_get(char out[POINTS_TITLE_BYTES])
{
    if (out == NULL) return;
    lock_model();
    memcpy(out, s_book.title, POINTS_TITLE_BYTES);
    unlock_model();
}

// ------------------------------------------------------------------ 初始化

esp_err_t points_app_init(void)
{
    s_mutex = xSemaphoreCreateRecursiveMutex();
    s_queue = xQueueCreate(8, sizeof(btn_event_t));
    if (s_mutex == NULL || s_queue == NULL) return ESP_ERR_NO_MEM;

    bool store_ok = points_store_init();
    if (!store_ok || !points_store_load(&s_model)) {
        points_model_init(&s_model);
        ESP_LOGW(TAG, "没有存档,新开一张卡");
    }
    points_model_reset_runtime(&s_model, points_app_mono_s());
    if (points_model_state_size() > POINTS_STORE_SLOT_MAX - 12U) {
        ESP_LOGE(TAG, "状态 %u B 超预算", (unsigned)points_model_state_size());
    }

    if (!pet_store_init()) {
        ESP_LOGW(TAG, "宠物分区不可用,界面只能显示占位色块");
    }

    // 宠物册三态:只有"从未写过"才迁移;写坏了要尽量修复,不能直接覆盖,
    // 否则一次掉电写坏标题就会把另外 3 只宠物静默清掉。
    points_book_load_t book_load = points_store_load_book(&s_book);
    if (book_load == POINTS_BOOK_ABSENT) {
        memset(&s_book, 0, sizeof(s_book));
        s_book.magic = POINTS_PET_BOOK_MAGIC;
        s_book.version = POINTS_PET_BOOK_VERSION;
        s_book.active = 0;
        s_book.reserved = 0;
        book_flush_mirror();   // slots[0] <- state.pet(pet_id/stage/warmth/growth_xp)
        book_recount_used();   // 空镜像时 used=0,不能硬编码 1
        if (!points_store_save_book(&s_book)) {
            ESP_LOGW(TAG, "pet book migrated save failed (启动继续,下次开机重试迁移)");
        }
        ESP_LOGI(TAG, "pet book migrated: pet_id=%u stage=%u",
                 (unsigned)s_book.slots[0].pet_id, (unsigned)s_book.slots[0].stage);
    } else if (book_load == POINTS_BOOK_CORRUPT) {
        // 读到了但校验失败:逐项修复而不是整体重建,尽量保住还能认的槽。
        // points_store_load_book 已把读到的原始字节(零填充)回传进 s_book。
        ESP_LOGW(TAG, "pet book 校验失败,尝试就地修复");
        points_book_repair_t repair = points_book_repair(&s_book, sizeof(s_book));
        if (repair == POINTS_BOOK_REPAIR_REBUILT) {
            // magic/version 不可信,按"老卡"迁移当前镜像。
            book_flush_mirror();
        }
        book_recount_used();
        if (!points_store_save_book(&s_book)) {
            ESP_LOGE(TAG, "pet book repaired save failed (修复后的宠物册未落盘)");
        }
    }

    // 三个分支(加载成功/迁移/修复)统一收尾:出战槽必须是非空槽,
    // 空槽永远不能成为出战,否则主页会显示空宠物。
    bool active_fixed = false;
    if (s_book.active >= POINTS_PET_SLOTS) {
        s_book.active = 0;
        active_fixed = true;
    }
    if (s_book.slots[s_book.active].pet_id == 0) {
        for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
            if (s_book.slots[i].pet_id != 0) {
                s_book.active = i;
                active_fixed = true;
                break;
            }
        }
    }
    if (active_fixed && !points_store_save_book(&s_book)) {
        ESP_LOGW(TAG, "pet book active fix save failed");
    }
    book_load_active_to_mirror();
    s_pet_view_slot = s_book.active;

    points_battery_monitor_init(&s_battery_mon);
    uint32_t boot_now = now_ms();
    points_battery_reading_t battery = points_battery_monitor_update(
        &s_battery_mon, boot_now, bsp_battery_soc_q8(), bsp_battery_mv(), true);
    s_battery_soc = battery.soc;
    s_battery_mv = battery.mv;
    s_battery_charging = battery.charging;
    s_battery_ui_dirty = false;
    s_next_battery_poll_ms = boot_now + APP_BATTERY_POLL_MS;
    s_sleep_retry_ms = boot_now;

    if (!bsp_lvgl_lock(1000)) return ESP_ERR_TIMEOUT;
    points_view_init();
    refresh_title();
    refresh_pet_identity();
    refresh_header();
    refresh_hint();
    s_screen = points_model_onboarded(&s_model) ? SCREEN_MAIN : SCREEN_ONBOARD;
    refresh_screen();
    s_anim_timer = lv_timer_create(anim_cb, APP_ANIM_IDLE_MS, NULL);
    bsp_lvgl_unlock();

    s_last_activity_ms = now_ms();
    bsp_display_backlight(100);
    s_backlight_on = true;
    app_audio_play(APP_SOUND_SELECT);

    ESP_LOGI(TAG, "battery: %d%% (%d mV), charging=%d (trend)", s_battery_soc,
             s_battery_mv, (int)s_battery_charging);

    BaseType_t ok = xTaskCreate(app_task, "points_app", 6144, NULL, 4, &s_task);
    if (ok != pdPASS) return ESP_ERR_NO_MEM;

    ESP_LOGI(TAG, "ready: onboarded=%d parents=%u pets=%u", (int)points_model_onboarded(&s_model),
             (unsigned)points_model_parent_count(&s_model), (unsigned)pet_store_used_count());
    return ESP_OK;
}
