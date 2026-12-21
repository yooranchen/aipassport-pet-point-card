#include "points_model.h"

#include <string.h>

// ------------------------------------------------------------------ 小工具

static void put_u16(uint8_t *out, uint16_t value)
{
    out[0] = (uint8_t)(value & 0xFFU);
    out[1] = (uint8_t)((value >> 8) & 0xFFU);
}

static void put_u32(uint8_t *out, uint32_t value)
{
    out[0] = (uint8_t)(value & 0xFFU);
    out[1] = (uint8_t)((value >> 8) & 0xFFU);
    out[2] = (uint8_t)((value >> 16) & 0xFFU);
    out[3] = (uint8_t)((value >> 24) & 0xFFU);
}

static void copy_name(char *dst, const char *src)
{
    memset(dst, 0, POINTS_NAME_BYTES);
    if (src == NULL) return;
    size_t length = 0;
    while (length < POINTS_NAME_BYTES - 1U && src[length] != '\0') length++;
    // 不要把 UTF-8 多字节字符截断成半个
    while (length > 0 && ((uint8_t)src[length] & 0xC0U) == 0x80U) length--;
    memcpy(dst, src, length);
}

static uint8_t parent_used(const points_parent_t *parent)
{
    return (uint8_t)(parent->flags & POINTS_PARENT_USED);
}

static uint8_t parent_role(const points_parent_t *parent)
{
    return (uint8_t)((parent->flags & POINTS_PARENT_ROLE_MASK) >> POINTS_PARENT_ROLE_SHIFT);
}

static void parent_set_role(points_parent_t *parent, uint8_t role)
{
    parent->flags = (uint8_t)((parent->flags & (uint8_t)~POINTS_PARENT_ROLE_MASK) |
                              ((role << POINTS_PARENT_ROLE_SHIFT) & POINTS_PARENT_ROLE_MASK));
}

static void parent_set_used(points_parent_t *parent, bool used)
{
    if (used) {
        parent->flags |= POINTS_PARENT_USED;
    } else {
        parent->flags = (uint8_t)(parent->flags & (uint8_t)~POINTS_PARENT_USED);
    }
}

static uint16_t stage_feed_cost(uint8_t stage)
{
    // 蛋/幼体/成长体统一 5 分/次;进阶体满级,互动不扣分。
    if (stage >= POINTS_STAGE_COUNT || stage == POINTS_STAGE_ELDER) return 0;
    return POINTS_FEED_COST;
}

// 结构体线序/存储尺寸自检(改动宠物册布局时会在编译期报错)。
_Static_assert(sizeof(points_pet_slot_t) == 8U, "pet slot must be 8 B");
_Static_assert(sizeof(points_pet_book_t) == 68U, "pet book must be 68 B");

// ------------------------------------------------------------------ CRC / PIN

uint32_t points_model_crc32(const void *data, size_t length)
{
    const uint8_t *bytes = (const uint8_t *)data;
    uint32_t crc = 0xFFFFFFFFU;
    for (size_t i = 0; i < length; i++) {
        crc ^= bytes[i];
        for (uint8_t bit = 0; bit < 8; bit++) {
            crc = (crc >> 1) ^ (0xEDB88320U & (uint32_t)(-(int32_t)(crc & 1U)));
        }
    }
    return ~crc;
}

uint32_t points_model_pin_hash(const char *pin)
{
    char buffer[16];
    memcpy(buffer, "AIPASS", 6);
    size_t length = 6;
    if (pin != NULL) {
        for (size_t i = 0; i < 4 && pin[i] != '\0'; i++) {
            buffer[length++] = pin[i];
        }
    }
    return points_model_crc32(buffer, length);
}

// ------------------------------------------------------------------ 生命周期

void points_model_init(points_model_t *model)
{
    if (model == NULL) return;
    memset(model, 0, sizeof(*model));
    model->state.version = POINTS_MODEL_VERSION;
    model->state.pet.stage = POINTS_STAGE_EGG;
    points_model_reset_runtime(model, 0);
}

void points_model_reset_runtime(points_model_t *model, uint32_t mono_s)
{
    if (model == NULL) return;
    points_runtime_t *run = &model->runtime;
    uint8_t onboarded = model->state.flags;
    memset(run, 0, sizeof(*run));
    run->clock_mono = mono_s;
    // 存档里有历史时间就当作"已知时间",但它是外推的,记录时会带估算位
    model->state.flags = onboarded;
}

size_t points_model_state_size(void)
{
    return sizeof(points_state_t);
}

// ------------------------------------------------------------------ 时间

void points_model_set_clock(points_model_t *model, uint32_t unix_ts, uint32_t mono_s)
{
    if (model == NULL || unix_ts == 0) return;
    model->state.clock_unix = unix_ts;
    model->state.clock_synced = 1;
    model->runtime.clock_mono = mono_s;
}

bool points_model_has_clock(const points_model_t *model)
{
    return model != NULL && model->state.clock_synced != 0 && model->state.clock_unix != 0;
}

uint32_t points_model_now(const points_model_t *model, uint32_t mono_s, bool *estimated)
{
    if (estimated != NULL) *estimated = true;
    if (!points_model_has_clock(model)) return 0;
    uint32_t elapsed = mono_s - model->runtime.clock_mono;
    if (estimated != NULL) *estimated = elapsed > 0;
    return model->state.clock_unix + elapsed;
}

// ------------------------------------------------------------------ 家长

uint8_t points_model_parent_count(const points_model_t *model)
{
    uint8_t count = 0;
    for (uint8_t i = 0; i < POINTS_PARENT_SLOTS; i++) {
        if (parent_used(&model->state.parents[i])) count++;
    }
    return count;
}

uint8_t points_model_bind_state(const points_model_t *model)
{
    if (points_model_parent_count(model) == 0) return POINTS_BIND_NONE;
    return model->runtime.auth_slot != 0 ? POINTS_BIND_AUTH : POINTS_BIND_UNAUTH;
}

uint8_t points_model_auth_slot(const points_model_t *model)
{
    return model->runtime.auth_slot;
}

points_status_t points_model_bind(points_model_t *model, uint32_t pin_hash, const char *name,
                                  uint8_t *slot, uint8_t *role)
{
    if (model == NULL) return POINTS_ERR_STATE;

    // 同一 PIN 重复绑定 = 改名,不占新槽
    for (uint8_t i = 0; i < POINTS_PARENT_SLOTS; i++) {
        points_parent_t *parent = &model->state.parents[i];
        if (parent_used(parent) && parent->pin_hash == pin_hash) {
            copy_name(parent->name, name);
            if (slot != NULL) *slot = (uint8_t)(i + 1U);
            if (role != NULL) *role = parent_role(parent);
            return POINTS_OK;
        }
    }

    uint8_t free_slot = POINTS_PARENT_SLOTS;
    for (uint8_t i = 0; i < POINTS_PARENT_SLOTS; i++) {
        if (!parent_used(&model->state.parents[i])) {
            free_slot = i;
            break;
        }
    }
    if (free_slot >= POINTS_PARENT_SLOTS) return POINTS_ERR_NO_SPACE;

    uint8_t count = points_model_parent_count(model);
    points_parent_t *parent = &model->state.parents[free_slot];
    memset(parent, 0, sizeof(*parent));
    parent->pin_hash = pin_hash;
    copy_name(parent->name, name);
    parent_set_used(parent, true);
    parent_set_role(parent, count == 0 ? 1U : 0U);

    if (slot != NULL) *slot = (uint8_t)(free_slot + 1U);
    if (role != NULL) *role = parent_role(parent);
    return POINTS_OK;
}

points_status_t points_model_auth(points_model_t *model, uint32_t pin_hash, const char *name,
                                  uint32_t mono_s, uint8_t *slot, uint8_t *role)
{
    return points_model_auth_ex(model, pin_hash, name, mono_s, false, 0, slot, role);
}

points_status_t points_model_auth_ex(points_model_t *model, uint32_t pin_hash, const char *name,
                                     uint32_t mono_s, bool register_new, uint8_t known_slot,
                                     uint8_t *slot, uint8_t *role)
{
    if (model == NULL) return POINTS_ERR_STATE;

    if (model->runtime.lock_until_s > mono_s) return POINTS_ERR_LOCKED;

    int match = -1;
    int free_slot = -1;
    for (uint8_t i = 0; i < POINTS_PARENT_SLOTS; i++) {
        points_parent_t *parent = &model->state.parents[i];
        if (!parent_used(parent)) {
            if (free_slot < 0) free_slot = (int)i;
            continue;
        }
        if (parent->pin_hash == pin_hash && match < 0) match = (int)i;
    }

    if (match < 0) {
        if (model->runtime.pin_fails < 255U) model->runtime.pin_fails++;
        if (model->runtime.pin_fails >= POINTS_PIN_FAIL_LIMIT) {
            model->runtime.pin_fails = 0;
            model->runtime.lock_until_s = mono_s + POINTS_PIN_LOCK_SECONDS;
            return POINTS_ERR_LOCKED;
        }
        return POINTS_ERR_PIN;
    }

    if (!register_new && known_slot >= 1U && known_slot <= POINTS_PARENT_SLOTS) {
        points_parent_t *known = &model->state.parents[known_slot - 1U];
        if (parent_used(known) && known->pin_hash == pin_hash) {
            match = (int)(known_slot - 1U);
        }
    }

    int target = match;
    if (register_new) {
        if (free_slot < 0) return POINTS_ERR_NO_SPACE;
        target = free_slot;
        points_parent_t *parent = &model->state.parents[target];
        memset(parent, 0, sizeof(*parent));
        parent->pin_hash = pin_hash;
        parent_set_used(parent, true);
        parent_set_role(parent, 0U);
    }

    model->runtime.pin_fails = 0;
    model->runtime.lock_until_s = 0;
    model->runtime.auth_slot = (uint8_t)(target + 1);
    points_parent_t *parent = &model->state.parents[target];
    if (name != NULL && name[0] != '\0') copy_name(parent->name, name);
    if (slot != NULL) *slot = (uint8_t)(target + 1);
    if (role != NULL) *role = parent_role(parent);
    return POINTS_OK;
}

void points_model_logout(points_model_t *model)
{
    if (model == NULL) return;
    model->runtime.auth_slot = 0;
}

void points_model_clear_parents(points_model_t *model)
{
    if (model == NULL) return;
    memset(model->state.parents, 0, sizeof(model->state.parents));
    model->runtime.auth_slot = 0;
    model->runtime.pin_fails = 0;
    model->runtime.lock_until_s = 0;
}

// ------------------------------------------------------------------ 绑定窗口

void points_model_open_bind_window(points_model_t *model, uint32_t mono_s)
{
    if (model == NULL) return;
    model->runtime.bind_window = 1;
    model->runtime.bind_window_end_s = mono_s + POINTS_BIND_WINDOW_SECONDS;
}

bool points_model_bind_window_open(const points_model_t *model, uint32_t mono_s)
{
    if (model == NULL || model->runtime.bind_window == 0) return false;
    return (int32_t)(model->runtime.bind_window_end_s - mono_s) > 0;
}

uint8_t points_model_bind_window_left(const points_model_t *model, uint32_t mono_s)
{
    if (!points_model_bind_window_open(model, mono_s)) return 0;
    uint32_t left = model->runtime.bind_window_end_s - mono_s;
    return (uint8_t)(left > 255U ? 255U : left);
}

// ------------------------------------------------------------------ 账本

static void append_record(points_ledger_t *ledger, int16_t delta, uint8_t reason_id,
                          uint32_t unix_ts, uint8_t meta)
{
    uint16_t index;
    if (ledger->count < POINTS_HISTORY_CAPACITY) {
        index = (uint16_t)((ledger->start + ledger->count) % POINTS_HISTORY_CAPACITY);
        ledger->count++;
    } else {
        index = ledger->start;
        ledger->start = (uint16_t)((ledger->start + 1U) % POINTS_HISTORY_CAPACITY);
    }
    ledger->records[index].unix_ts = unix_ts;
    ledger->records[index].delta = delta;
    ledger->records[index].reason_id = reason_id;
    ledger->records[index].meta = meta;
    ledger->write_count++;
}

static uint8_t record_meta(const points_model_t *model, bool estimated)
{
    uint8_t slot = model->runtime.auth_slot;
    if (slot == 0 || slot > POINTS_PARENT_SLOTS) slot = POINTS_META_CARD_FEED;
    return (uint8_t)((uint8_t)(slot << 4) | (estimated ? POINTS_META_ESTIMATED : 0U));
}

points_status_t points_model_add(points_model_t *model, uint16_t client_seq, int16_t delta,
                                 uint8_t reason_id, uint32_t unix_ts, bool estimated)
{
    if (model == NULL || delta == 0) return POINTS_ERR_STATE;

    // client_seq 幂等:同一个序号 + 同样的增量 = 重发,直接返回当前账本
    for (uint8_t i = 0; i < POINTS_DEDUPE_SLOTS; i++) {
        if (model->runtime.dedupe_seq[i] == client_seq &&
            model->runtime.dedupe_tag[i] == (uint16_t)delta &&
            model->runtime.dedupe_total[i] == (int32_t)model->state.ledger.total_points) {
            return POINTS_OK;
        }
    }

    int64_t next = (int64_t)model->state.ledger.total_points + delta;
    if (next < 0) return POINTS_ERR_NO_POINTS;
    if (next > POINTS_TOTAL_LIMIT) return POINTS_ERR_STATE;

    if (delta > 0) {
        model->state.ledger.total_earned += (uint32_t)delta;
    }
    model->state.ledger.total_points = (uint32_t)next;
    append_record(&model->state.ledger, delta, reason_id, unix_ts,
                  record_meta(model, estimated));

    uint8_t slot = model->runtime.dedupe_head % POINTS_DEDUPE_SLOTS;
    model->runtime.dedupe_seq[slot] = client_seq;
    model->runtime.dedupe_tag[slot] = (uint16_t)delta;
    model->runtime.dedupe_total[slot] = (int32_t)model->state.ledger.total_points;
    model->runtime.dedupe_count[slot] = model->state.ledger.write_count;
    model->runtime.dedupe_head = (uint8_t)((slot + 1U) % POINTS_DEDUPE_SLOTS);
    return POINTS_OK;
}

points_status_t points_model_feed(points_model_t *model, uint32_t unix_ts, bool estimated)
{
    if (model == NULL || !points_model_onboarded(model)) return POINTS_ERR_STATE;

    points_pet_t *pet = &model->state.pet;
    // 没有宠物时不能喂:否则会对着一个不存在的蛋扣分。
    if (pet->pet_id == 0) return POINTS_ERR_STATE;
    if (pet->stage == POINTS_STAGE_ELDER) return POINTS_OK;   // 满级:可以互动,不扣分

    uint16_t cost = stage_feed_cost(pet->stage);
    if (model->state.ledger.total_points < cost) return POINTS_ERR_NO_POINTS;

    model->state.ledger.total_points -= cost;
    append_record(&model->state.ledger, (int16_t)(-(int16_t)cost), POINTS_REASON_FEED, unix_ts,
                  record_meta(model, estimated));

    pet->feed_count++;
    if (pet->stage == POINTS_STAGE_EGG) {
        uint32_t warmth = (uint32_t)pet->warmth + POINTS_EGG_WARMTH_STEP;
        if (warmth > POINTS_EGG_WARMTH_MAX) warmth = POINTS_EGG_WARMTH_MAX;
        pet->warmth = (uint16_t)warmth;
        if (warmth >= POINTS_EGG_WARMTH_MAX) {
            pet->stage = POINTS_STAGE_BABY;
            pet->warmth = POINTS_EGG_WARMTH_MAX;
            pet->growth_xp = 0;
            pet->feed_count = 0;
        }
    } else if (pet->stage == POINTS_STAGE_BABY) {
        uint32_t xp = (uint32_t)pet->growth_xp + POINTS_BABY_XP_STEP;
        if (xp > POINTS_BABY_XP_MAX) xp = POINTS_BABY_XP_MAX;
        pet->growth_xp = (uint16_t)xp;
        if (xp >= POINTS_BABY_XP_MAX) {
            pet->stage = POINTS_STAGE_CHILD;
            pet->growth_xp = 0;
            pet->feed_count = 0;
        }
    } else if (pet->stage == POINTS_STAGE_CHILD) {
        uint32_t xp = (uint32_t)pet->growth_xp + POINTS_CHILD_XP_STEP;
        if (xp > POINTS_CHILD_XP_MAX) xp = POINTS_CHILD_XP_MAX;
        pet->growth_xp = (uint16_t)xp;
        if (xp >= POINTS_CHILD_XP_MAX) {
            pet->stage = POINTS_STAGE_ELDER;
            pet->growth_xp = POINTS_CHILD_XP_MAX;
            pet->feed_count = 0;
        }
    }
    return POINTS_OK;
}

uint32_t points_model_history_count(const points_model_t *model)
{
    return model != NULL ? model->state.ledger.count : 0;
}

uint32_t points_model_history_total(const points_model_t *model)
{
    return model != NULL ? model->state.ledger.write_count : 0;
}

bool points_model_history_get(const points_model_t *model, uint32_t index, points_record_t *out)
{
    if (model == NULL || out == NULL) return false;
    const points_ledger_t *ledger = &model->state.ledger;
    uint32_t oldest = ledger->write_count - ledger->count;
    if (index < oldest || index >= ledger->write_count) return false;
    uint16_t offset = (uint16_t)((index - oldest) % POINTS_HISTORY_CAPACITY);
    uint16_t slot = (uint16_t)((ledger->start + offset) % POINTS_HISTORY_CAPACITY);
    *out = ledger->records[slot];
    return true;
}

// ------------------------------------------------------------------ 宠物

uint16_t points_model_feed_cost(const points_model_t *model)
{
    if (model == NULL) return 0;
    return stage_feed_cost(model->state.pet.stage);
}

bool points_model_evolvable(const points_model_t *model)
{
    if (model == NULL) return false;
    const points_pet_t *pet = &model->state.pet;
    if (pet->stage == POINTS_STAGE_EGG) {
        return (uint32_t)pet->warmth + POINTS_EGG_WARMTH_STEP >= POINTS_EGG_WARMTH_MAX;
    }
    if (pet->stage == POINTS_STAGE_BABY) {
        return (uint32_t)pet->growth_xp + POINTS_BABY_XP_STEP >= POINTS_BABY_XP_MAX;
    }
    if (pet->stage == POINTS_STAGE_CHILD) {
        return (uint32_t)pet->growth_xp + POINTS_CHILD_XP_STEP >= POINTS_CHILD_XP_MAX;
    }
    return false;
}

uint8_t points_model_growth_percent(const points_model_t *model)
{
    if (model == NULL) return 0;
    const points_pet_t *pet = &model->state.pet;
    uint32_t percent = 0;
    switch (pet->stage) {
    case POINTS_STAGE_EGG:
        percent = (uint32_t)pet->warmth * 100U / POINTS_EGG_WARMTH_MAX;
        break;
    case POINTS_STAGE_BABY:
        percent = (uint32_t)pet->growth_xp * 100U / POINTS_BABY_XP_MAX;
        break;
    case POINTS_STAGE_CHILD:
        percent = (uint32_t)pet->growth_xp * 100U / POINTS_CHILD_XP_MAX;
        break;
    default:
        percent = 100;
        break;
    }
    return (uint8_t)(percent > 100U ? 100U : percent);
}

void points_model_set_pet(points_model_t *model, uint16_t pet_id, uint8_t element)
{
    if (model == NULL) return;
    model->state.pet.pet_id = pet_id;
    model->state.pet.element = element;
    model->state.pet.stage = POINTS_STAGE_EGG;
    model->state.pet.warmth = 0;
    model->state.pet.growth_xp = 0;
    model->state.pet.feed_count = 0;
}

bool points_model_onboarded(const points_model_t *model)
{
    return model != NULL && (model->state.flags & POINTS_FLAG_ONBOARDED) != 0;
}

void points_model_set_onboarded(points_model_t *model, bool onboarded)
{
    if (model == NULL) return;
    if (onboarded) {
        model->state.flags |= POINTS_FLAG_ONBOARDED;
    } else {
        model->state.flags = (uint8_t)(model->state.flags & (uint8_t)~POINTS_FLAG_ONBOARDED);
    }
}

// ------------------------------------------------------------------ 标题

// 严格校验一段 UTF-8(到首个 NUL 或长度结束),并返回字符数与字节长度。
static bool utf8_validate(const uint8_t *src, size_t input_len, size_t *byte_len,
                          uint8_t *char_count)
{
    size_t i = 0;
    uint8_t chars = 0;
    while (i < input_len) {
        uint8_t b = src[i];
        uint32_t cp = 0;
        uint8_t extra = 0;

        if (b < 0x80U) {
            cp = b;
            extra = 0;
        } else if ((b & 0xE0U) == 0xC0U) {
            if (b < 0xC2U) return false;   // 非法前导字节(含过长编码)
            cp = (uint32_t)(b & 0x1FU);
            extra = 1;
        } else if ((b & 0xF0U) == 0xE0U) {
            cp = (uint32_t)(b & 0x0FU);
            extra = 2;
        } else if ((b & 0xF8U) == 0xF0U) {
            if (b > 0xF4U) return false;
            cp = (uint32_t)(b & 0x07U);
            extra = 3;
        } else {
            return false;                 // 孤立 continuation 或非法字节
        }

        if ((size_t)i + extra >= input_len) return false;   // 多字节序列被截断
        for (uint8_t k = 1; k <= extra; k++) {
            uint8_t c = src[i + k];
            if ((c & 0xC0U) != 0x80U) return false;
            cp = (cp << 6) | (uint32_t)(c & 0x3FU);
        }
        // 过长编码 / 代理区 / 越界码点
        if ((extra == 1U && cp < 0x80U) || (extra == 2U && cp < 0x800U) ||
            (extra == 3U && cp < 0x10000U) || (cp >= 0xD800U && cp <= 0xDFFFU) ||
            cp > 0x10FFFFU) {
            return false;
        }

        i += (size_t)extra + 1U;
        if (chars < 255U) chars++;
    }
    if (byte_len != NULL) *byte_len = i;
    if (char_count != NULL) *char_count = chars;
    return true;
}

bool points_title_normalize(char out[POINTS_TITLE_BYTES], const uint8_t *src, size_t len)
{
    if (out == NULL) return false;

    // 线上是定长 26 B,可能没有 '\0';先取到第一个 NUL 或整包长度为止。
    size_t input_len = 0;
    if (src != NULL) {
        while (input_len < len && src[input_len] != 0) input_len++;
    }

    // 先整段校验:非法 UTF-8 时不动 out,保留原标题。
    size_t valid_len = 0;
    if (input_len > 0 &&
        !utf8_validate(src, input_len, &valid_len, NULL)) {
        return false;
    }

    // 按字符边界截到最多 8 个字符 / 24 B。
    size_t used = 0;
    uint8_t chars = 0;
    size_t i = 0;
    while (i < valid_len) {
        uint8_t b = src[i];
        uint8_t seq = 1;
        if ((b & 0x80U) != 0) {
            if ((b & 0xE0U) == 0xC0U) seq = 2;
            else if ((b & 0xF0U) == 0xE0U) seq = 3;
            else seq = 4;
        }
        if (chars >= POINTS_TITLE_MAX_CHARS || used + seq > POINTS_TITLE_MAX_UTF8) break;
        used += seq;
        chars++;
        i += seq;
    }

    memset(out, 0, POINTS_TITLE_BYTES);
    if (used > 0) memcpy(out, src, used);
    // used <= 24,out 已清零,out[used] 为 '\0'。
    return true;
}

// ------------------------------------------------------------------ 整卡恢复

points_status_t points_model_restore(points_model_t *model,
                                     const points_restore_header_t *header,
                                     const points_record_t *records,
                                     uint32_t now_unix, uint32_t mono_s)
{
    if (model == NULL || header == NULL) return POINTS_ERR_STATE;
    if (header->record_count > POINTS_HISTORY_CAPACITY) return POINTS_ERR_STATE;
    if (header->record_count > 0 && records == NULL) return POINTS_ERR_STATE;
    if (header->write_count < header->record_count) return POINTS_ERR_STATE;
    if (header->pet_stage >= POINTS_STAGE_COUNT) return POINTS_ERR_STATE;
    if (header->total_points > (uint32_t)POINTS_TOTAL_LIMIT) return POINTS_ERR_STATE;
    // 恢复必须带一只真实宠物:pet_id == 0 会让 points_app_restore 的
    // book_flush_mirror() 清空当前出战槽,把卡片变成"已 onboard 但没宠物"。
    if (header->pet_id == 0) return POINTS_ERR_STATE;

    points_ledger_t *ledger = &model->state.ledger;
    memset(ledger, 0, sizeof(*ledger));
    ledger->total_points = header->total_points;
    ledger->total_earned = header->total_earned;
    ledger->write_count = header->write_count;
    ledger->count = header->record_count;
    ledger->start = 0;
    if (header->record_count > 0) {
        memcpy(ledger->records, records,
               (size_t)header->record_count * sizeof(points_record_t));
    }

    model->state.pet.pet_id = header->pet_id;
    model->state.pet.element = header->pet_element;
    model->state.pet.stage = header->pet_stage;
    model->state.pet.warmth = header->warmth;
    model->state.pet.growth_xp = header->growth_xp;
    model->state.pet.feed_count = header->feed_count;
    model->state.flags |= POINTS_FLAG_ONBOARDED;

    model->runtime.dedupe_head = 0;
    memset(model->runtime.dedupe_seq, 0, sizeof(model->runtime.dedupe_seq));
    memset(model->runtime.dedupe_tag, 0, sizeof(model->runtime.dedupe_tag));
    if (now_unix != 0) points_model_set_clock(model, now_unix, mono_s);
    return POINTS_OK;
}

// ------------------------------------------------------------------ 线序打包

size_t points_model_encode_state(const points_model_t *model, uint8_t out[20])
{
    if (model == NULL || out == NULL) return 0;
    const points_state_t *state = &model->state;
    uint16_t progress = state->pet.stage == POINTS_STAGE_EGG ? state->pet.warmth
                                                           : state->pet.growth_xp;
    out[0] = POINTS_MODEL_VERSION;
    out[1] = points_model_bind_state(model);
    put_u32(&out[2], state->ledger.total_points);
    put_u32(&out[6], state->ledger.total_earned);
    put_u32(&out[10], state->ledger.write_count);
    put_u16(&out[14], state->pet.pet_id);
    out[16] = state->pet.element;
    out[17] = state->pet.stage;
    put_u16(&out[18], progress);
    return 20;
}

size_t points_model_encode_history(const points_record_t *record, uint32_t index, uint8_t out[12])
{
    if (record == NULL || out == NULL) return 0;
    put_u32(&out[0], index);
    put_u32(&out[4], record->unix_ts);
    put_u16(&out[8], (uint16_t)record->delta);
    out[10] = record->reason_id;
    out[11] = record->meta;
    return 12;
}
