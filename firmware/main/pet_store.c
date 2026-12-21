#include "pet_store.h"

#include <string.h>

#include "esp_log.h"
#include "esp_partition.h"
#include "pet_art.h"

#define PET_SLOT_MAGIC 0x30544550U   // "PET0"
#define PET_FILE_MAGIC 0x54455041U   // "APET"
#define PET_FORMAT_VER 1U
#define PET_SLOT_HEADER_BYTES 40
#define PET_STATE_VALID 1U

static const char *TAG = "pet_store";

static const esp_partition_t *s_part;
static bool s_ready;
static uint8_t s_used;

typedef struct {
    bool open;
    uint8_t slot;
    uint16_t pet_id;
    uint32_t total_len;
    uint32_t crc;
    uint32_t received;
} upload_t;

static upload_t s_upload;

static uint8_t s_form_buf[PET_FRAME_BYTES];

static uint16_t get_u16(const uint8_t *p)
{
    return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t get_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static void put_u16(uint8_t *p, uint16_t value)
{
    p[0] = (uint8_t)(value & 0xFFU);
    p[1] = (uint8_t)(value >> 8);
}

static void put_u32(uint8_t *p, uint32_t value)
{
    p[0] = (uint8_t)(value & 0xFFU);
    p[1] = (uint8_t)((value >> 8) & 0xFFU);
    p[2] = (uint8_t)((value >> 16) & 0xFFU);
    p[3] = (uint8_t)((value >> 24) & 0xFFU);
}

static uint32_t crc32_update(uint32_t crc, const void *data, size_t length)
{
    const uint8_t *bytes = (const uint8_t *)data;
    for (size_t i = 0; i < length; i++) {
        crc ^= bytes[i];
        for (uint8_t bit = 0; bit < 8; bit++) {
            crc = (crc >> 1) ^ (0xEDB88320U & (uint32_t)(-(int32_t)(crc & 1U)));
        }
    }
    return crc;
}

static uint32_t slot_base(uint8_t slot)
{
    return (uint32_t)slot * PET_SLOT_BYTES;
}

static bool read_raw(uint32_t offset, void *out, size_t length)
{
    if (!s_ready) return false;
    return esp_partition_read(s_part, offset, out, length) == ESP_OK;
}

static bool write_raw(uint32_t offset, const void *data, size_t length)
{
    if (!s_ready) return false;
    return esp_partition_write(s_part, offset, data, length) == ESP_OK;
}

// ------------------------------------------------------------------ 槽头

static bool read_slot_header(uint8_t slot, uint8_t out[PET_SLOT_HEADER_BYTES])
{
    return read_raw(slot_base(slot), out, PET_SLOT_HEADER_BYTES);
}

static void parse_slot_header(uint8_t slot, const uint8_t *raw, pet_info_t *info)
{
    memset(info, 0, sizeof(*info));
    info->slot = slot;
    info->pet_id = get_u16(raw + 4);
    info->element = raw[6];
    info->total_len = get_u32(raw + 8);
    info->crc = get_u32(raw + 12);
    memcpy(info->name, raw + 16, PET_NAME_BYTES);
    info->name[PET_NAME_BYTES - 1] = '\0';
}

static bool slot_is_valid(uint8_t slot, pet_info_t *info)
{
    uint8_t raw[PET_SLOT_HEADER_BYTES];
    if (!read_slot_header(slot, raw)) return false;
    if (get_u32(raw) != PET_SLOT_MAGIC) return false;
    if (raw[7] != PET_STATE_VALID) return false;
    if (info != NULL) parse_slot_header(slot, raw, info);
    return true;
}

// NOR Flash 只能把 1 写成 0:槽头必须只在擦除后的空槽上一次性写入 VALID,
// 不能先写 UPLOADING 再原地改成 VALID(0x02 & 0x01 == 0,位无法恢复成 1)。
static bool write_slot_header(uint8_t slot, const pet_info_t *info)
{
    uint8_t raw[PET_SLOT_HEADER_BYTES];
    memset(raw, 0xFF, sizeof(raw));
    put_u32(raw, PET_SLOT_MAGIC);
    put_u16(raw + 4, info->pet_id);
    raw[6] = info->element;
    raw[7] = PET_STATE_VALID;
    put_u32(raw + 8, info->total_len);
    put_u32(raw + 12, info->crc);
    memcpy(raw + 16, info->name, PET_NAME_BYTES);
    return write_raw(slot_base(slot), raw, sizeof(raw));
}

static bool erase_slot(uint8_t slot)
{
    return s_ready && esp_partition_erase_range(s_part, slot_base(slot), PET_SLOT_BYTES) == ESP_OK;
}

// 让槽回到无效态:优先整槽擦除;擦除失败时退而清零槽头(NOR 只能 1→0),
// 让 magic/state 失效,避免带 magic 的半写槽头被 recount/上电当成 VALID。
// 返回 true 表示槽已无效(擦除成功或清零成功),false 表示两者都失败。
static bool invalidate_slot(uint8_t slot, const char *reason)
{
    if (erase_slot(slot)) return true;
    uint8_t zero_header[PET_SLOT_HEADER_BYTES];
    memset(zero_header, 0, sizeof(zero_header));
    if (write_raw(slot_base(slot), zero_header, sizeof(zero_header))) {
        ESP_LOGE(TAG, "%s:擦除槽 %u 失败,已清零槽头使其失效", reason, (unsigned)slot);
        return true;
    }
    ESP_LOGE(TAG, "%s:槽 %u 擦除/槽头失效均失败", reason, (unsigned)slot);
    return false;
}

// s_used 必须始终与 flash 上真正有效的 VALID 槽数量一致。
static void recount_used(void)
{
    uint8_t used = 0;
    for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
        if (slot_is_valid(slot, NULL)) used++;
    }
    s_used = used;
}

// ------------------------------------------------------------------ 宠物包

// 定位 payload(文件头之后)与长度
static bool package_layout(uint8_t slot, uint32_t *payload_off, uint32_t *payload_len)
{
    uint8_t header[PET_FILE_HEADER_BYTES];
    pet_info_t info;
    if (!slot_is_valid(slot, &info)) return false;
    if (!read_raw(slot_base(slot) + PET_SLOT_DATA_OFF, header, sizeof(header))) return false;
    if (get_u32(header) == PET_FILE_MAGIC) {
        *payload_off = PET_FILE_HEADER_BYTES;
        *payload_len = get_u32(header + 24);
        return *payload_len > 0 && info.total_len == PET_FILE_HEADER_BYTES + *payload_len;
    }
    *payload_off = 0;
    *payload_len = info.total_len;
    return *payload_len > 0;
}

// 走一遍 payload 结构,顺便算出某个形态的数据起点
static bool walk_forms(uint8_t slot, uint8_t stage, uint32_t *form_off, pet_form_t *form)
{
    uint32_t payload_off = 0;
    uint32_t payload_len = 0;
    if (!package_layout(slot, &payload_off, &payload_len)) return false;

    uint32_t cursor = payload_off;
    uint32_t end = payload_off + payload_len;
    pet_form_t found = { 0, 0, 0, 0 };
    uint32_t found_off = 0;

    for (uint8_t s = 0; s < PET_ART_FORMS; s++) {
        uint8_t header[PET_FORM_HEADER_BYTES];
        if (cursor + sizeof(header) > end) return false;
        if (!read_raw(slot_base(slot) + PET_SLOT_DATA_OFF + cursor, header, sizeof(header))) {
            return false;
        }
        pet_form_t current = { header[0], header[1], header[2], header[3] };
        if (current.frame_count == 0 || current.width != PET_ART_SIZE ||
            current.height != PET_ART_SIZE || current.bpp != 4) {
            return false;
        }
        uint32_t frame_bytes = (uint32_t)current.width * current.height * current.bpp / 8U;
        uint32_t form_bytes = PET_FORM_HEADER_BYTES + PET_PALETTE_BYTES +
                              (uint32_t)current.frame_count * frame_bytes;
        if (cursor + form_bytes > end) return false;
        if (s == stage) {
            found = current;
            found_off = cursor;
        }
        cursor += form_bytes;
    }
    if (cursor != end) return false;

    if (form_off != NULL) *form_off = found_off;
    if (form != NULL) *form = found;
    return true;
}

// ------------------------------------------------------------------ 内置宠物

typedef struct {
    uint16_t pet_id;
    uint8_t element;
    const char *name;
} builtin_t;

static const builtin_t BUILTINS[6] = {
    { 101, POINTS_ELEMENT_FIRE, "火羽团雀" },
    { 102, POINTS_ELEMENT_WATER, "浪花小鲸" },
    { 103, POINTS_ELEMENT_THUNDER, "紫电小貂" },
    { 104, POINTS_ELEMENT_GRASS, "苔藓球宝" },
    { 105, POINTS_ELEMENT_ICE, "霜尾冰狐" },
    { 106, POINTS_ELEMENT_ROCK, "晶背小熊" },
};
#define BUILTIN_COUNT ((uint8_t)(sizeof(BUILTINS) / sizeof(BUILTINS[0])))

static uint32_t builtin_payload_crc(uint8_t element)
{
    // pet_art.c 生成时已把 payload CRC32 算好（与 App 侧 .pet 头里的值相同），
    // 首启写分区与固件升级后的重写都直接用它，避免开机现算 27 KB 数据。
    return pet_art_payload_crc(element);
}

static bool write_builtin(uint8_t slot, uint8_t index)
{
    const builtin_t *pet = &BUILTINS[index];
    pet_info_t info;
    memset(&info, 0, sizeof(info));
    info.pet_id = pet->pet_id;
    info.element = pet->element;
    info.total_len = PET_PACKAGE_BYTES;
    info.crc = builtin_payload_crc(pet->element);
    size_t name_len = strlen(pet->name);
    if (name_len > PET_NAME_BYTES - 1U) name_len = PET_NAME_BYTES - 1U;
    memcpy(info.name, pet->name, name_len);

    if (!erase_slot(slot)) return false;

    uint8_t header[PET_FILE_HEADER_BYTES];
    memset(header, 0, sizeof(header));
    put_u32(header, PET_FILE_MAGIC);
    header[4] = (uint8_t)PET_FORMAT_VER;
    header[5] = pet->element;
    put_u16(header + 6, pet->pet_id);
    memcpy(header + 8, info.name, PET_NAME_BYTES);
    put_u32(header + 24, PET_PAYLOAD_BYTES);
    put_u32(header + 28, info.crc);

    uint32_t base = slot_base(slot) + PET_SLOT_DATA_OFF;
    if (!write_raw(base, header, sizeof(header))) return false;
    uint32_t cursor = sizeof(header);

    uint8_t form_header[PET_FORM_HEADER_BYTES];
    memset(form_header, 0, sizeof(form_header));
    form_header[0] = PET_ART_FRAMES;
    form_header[1] = PET_ART_SIZE;
    form_header[2] = PET_ART_SIZE;
    form_header[3] = 4;

    uint16_t palette[PET_PALETTE_ENTRIES];

    for (uint8_t stage = 0; stage < PET_ART_FORMS; stage++) {
        pet_art_palette_for_stage(pet->element, stage, palette);
        if (!write_raw(base + cursor, form_header, sizeof(form_header))) return false;
        cursor += sizeof(form_header);
        if (!write_raw(base + cursor, palette, sizeof(palette))) return false;
        cursor += sizeof(palette);
        for (uint8_t frame = 0; frame < PET_ART_FRAMES; frame++) {
            pet_art_frame(pet->element, stage, frame, s_form_buf);
            if (!write_raw(base + cursor, s_form_buf, PET_FRAME_BYTES)) return false;
            cursor += PET_FRAME_BYTES;
        }
    }
    return write_slot_header(slot, &info);
}

// ------------------------------------------------------------------ 初始化

// 固件升级后内置宠物的像素可能换了一版：payload CRC 不一致就按原槽重写。
// 只动「名字仍是内置名」的槽，App 上传 / 用户自建的宠物不受影响。
static uint8_t refresh_builtins(void)
{
    static const char *LEGACY_NAMES[4] = { "火苗", "水滴", "雷球", "草芽" };
    uint8_t refreshed = 0;
    for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
        pet_info_t info;
        if (!slot_is_valid(slot, &info)) continue;
        // 旧版占位内置宠物(pet_id 1..4)原槽升级为 101..104
        if (info.pet_id >= 1 && info.pet_id <= 4) {
            uint8_t idx = (uint8_t)(info.pet_id - 1U);
            if (strncmp(info.name, LEGACY_NAMES[idx], PET_NAME_BYTES) == 0) {
                if (write_builtin(slot, idx)) refreshed++;
            }
        }
    }
    for (uint8_t i = 0; i < BUILTIN_COUNT; i++) {
        for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
            pet_info_t info;
            if (!slot_is_valid(slot, &info) || info.pet_id != BUILTINS[i].pet_id) continue;
            if (info.crc != builtin_payload_crc(BUILTINS[i].element)) {
                ESP_LOGW(TAG, "内置宠物 %u 像素已更新，重写槽 %u",
                         (unsigned)BUILTINS[i].pet_id, (unsigned)slot);
                if (write_builtin(slot, i)) refreshed++;
            }
            break;
        }
    }
    return refreshed;
}

bool pet_store_init(void)
{
    s_part = esp_partition_find_first((esp_partition_type_t)ESP_PARTITION_TYPE_DATA,
                                     (esp_partition_subtype_t)0x99, "pets_data");
    if (s_part == NULL) {
        ESP_LOGE(TAG, "pets_data 分区不存在 —— 检查 partitions.csv");
        s_ready = false;
        return false;
    }
    s_ready = true;
    memset(&s_upload, 0, sizeof(s_upload));

    s_used = 0;
    for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
        if (slot_is_valid(slot, NULL)) s_used++;
    }
    ESP_LOGI(TAG, "pets_data %u KB,已用槽 %u", (unsigned)(s_part->size / 1024U), s_used);

    if (s_used == 0) {
        ESP_LOGW(TAG, "首次启动:写入 %u 只内置宠物", (unsigned)BUILTIN_COUNT);
        uint8_t written = 0;
        for (uint8_t i = 0; i < BUILTIN_COUNT; i++) {
            if (write_builtin(i, i)) {
                written++;
            } else {
                ESP_LOGE(TAG, "内置宠物 %u 写入失败", (unsigned)i);
            }
        }
        s_used = written;
    } else {
        uint8_t refreshed = refresh_builtins();
        if (refreshed > 0) {
            s_used = 0;
            for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
                if (slot_is_valid(slot, NULL)) s_used++;
            }
            ESP_LOGI(TAG, "内置宠物像素已重写 %u 只，当前已用槽 %u",
                     (unsigned)refreshed, (unsigned)s_used);
        }
    }
    return true;
}

bool pet_store_ready(void)
{
    return s_ready;
}

uint8_t pet_store_used_count(void)
{
    return s_used;
}

bool pet_store_read_slot(uint8_t slot, pet_info_t *info)
{
    if (slot >= PET_SLOT_COUNT) return false;
    return slot_is_valid(slot, info);
}

int pet_store_slot_of(uint16_t pet_id)
{
    pet_info_t info;
    for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
        if (slot_is_valid(slot, &info) && info.pet_id == pet_id) return (int)slot;
    }
    return -1;
}

bool pet_store_find(uint16_t pet_id, pet_info_t *info)
{
    int slot = pet_store_slot_of(pet_id);
    if (slot < 0) return false;
    return slot_is_valid((uint8_t)slot, info);
}

// ------------------------------------------------------------------ 上传

static int free_slot(void)
{
    for (uint8_t slot = 0; slot < PET_SLOT_COUNT; slot++) {
        if (!slot_is_valid(slot, NULL)) return (int)slot;
    }
    return -1;
}

points_status_t pet_store_begin(uint16_t pet_id, uint32_t total_len, uint32_t crc, uint8_t *slot)
{
    if (!s_ready) return POINTS_ERR_STATE;
    if (pet_id == 0 || total_len == 0 || total_len > PET_SLOT_DATA_BYTES) {
        return POINTS_ERR_NO_SPACE;
    }

    // 优先用空槽:上传期间旧的那份还能正常显示,提交成功后才替换。
    // 没有空槽时只允许"同一 pet_id 的重新上传"覆写它自己的旧槽;
    // 全新 pet_id 且槽满时回 NO_SPACE,绝不擦除其他宠物。
    int target = free_slot();
    if (target < 0) target = pet_store_slot_of(pet_id);
    if (target < 0) return POINTS_ERR_NO_SPACE;

    // BEGIN 只擦除目标槽:槽头保持擦除态(0xFF),上传会话信息只留在 RAM。
    // COMMIT 校验全部通过后再一次性写入 VALID 槽头,避免对同一槽头二次写入。
    // 擦除按 4 KB 扇区执行,可能只擦掉槽头所在扇区后就在后续扇区失败;
    // 无论成败都按 flash 上实际有效的槽重算 s_used。
    bool erased = erase_slot((uint8_t)target);
    recount_used();
    if (!erased) return POINTS_ERR_STATE;

    memset(&s_upload, 0, sizeof(s_upload));
    s_upload.open = true;
    s_upload.slot = (uint8_t)target;
    s_upload.pet_id = pet_id;
    s_upload.total_len = total_len;
    s_upload.crc = crc;
    s_upload.received = 0;
    if (slot != NULL) *slot = (uint8_t)target;
    ESP_LOGI(TAG, "PET_BEGIN id=%u len=%u -> slot %d", pet_id, (unsigned)total_len, target);
    return POINTS_OK;
}

points_status_t pet_store_write(uint32_t offset, const void *data, uint16_t len)
{
    if (!s_ready || !s_upload.open) return POINTS_ERR_STATE;
    if (data == NULL || len == 0) return POINTS_ERR_STATE;
    if (offset > s_upload.total_len || len > s_upload.total_len - offset) return POINTS_ERR_NO_SPACE;

    uint32_t base = slot_base(s_upload.slot) + PET_SLOT_DATA_OFF + offset;
    if (!write_raw(base, data, len)) return POINTS_ERR_STATE;
    if (offset + len > s_upload.received) s_upload.received = offset + len;
    return POINTS_OK;
}

uint32_t pet_store_received(void)
{
    return s_upload.open ? s_upload.received : 0;
}

// 丢弃 RAM 中的上传会话。目标槽在 BEGIN 已擦除,槽头本就是无效态;
// 即使 COMMIT 校验阶段写过 VALID 槽头,那条失败路径也会先擦除再返回。
static points_status_t abort_upload(void)
{
    memset(&s_upload, 0, sizeof(s_upload));
    return POINTS_OK;
}

points_status_t pet_store_abort(void)
{
    if (!s_ready) return POINTS_ERR_STATE;
    if (!s_upload.open) return POINTS_OK;   // 没有进行中的上传会话
    return abort_upload();
}

points_status_t pet_store_commit(uint16_t pet_id)
{
    if (!s_ready || !s_upload.open || s_upload.pet_id != pet_id) return POINTS_ERR_STATE;
    if (s_upload.received != s_upload.total_len) {
        abort_upload();
        return POINTS_ERR_CRC;
    }

    uint8_t slot = s_upload.slot;
    uint32_t base = slot_base(slot) + PET_SLOT_DATA_OFF;

    uint8_t header[PET_FILE_HEADER_BYTES];
    if (!read_raw(base, header, sizeof(header))) {
        abort_upload();
        return POINTS_ERR_STATE;
    }

    uint32_t payload_off = 0;
    uint32_t payload_len = s_upload.total_len;
    pet_info_t info;
    memset(&info, 0, sizeof(info));
    info.pet_id = pet_id;
    info.total_len = s_upload.total_len;
    info.crc = s_upload.crc;
    bool has_file_header = get_u32(header) == PET_FILE_MAGIC;
    uint32_t header_payload_crc = 0;

    if (has_file_header) {
        if (header[4] != PET_FORMAT_VER || get_u16(header + 6) != pet_id) {
            abort_upload();
            return POINTS_ERR_STATE;
        }
        payload_off = PET_FILE_HEADER_BYTES;
        payload_len = get_u32(header + 24);
        // 显式限制 payload_len:既不允许 0(无形态数据),也不允许超过槽内
        // 文件头之后的数据区(PET_SLOT_DATA_BYTES - 32)。用减法避免
        // payload_off + payload_len 的 u32 溢出绕过长度校验,导致后面的
        // CRC 循环越界读分区。
        const uint32_t max_payload = PET_SLOT_DATA_BYTES - PET_FILE_HEADER_BYTES;
        if (s_upload.total_len < PET_FILE_HEADER_BYTES || payload_len == 0 ||
            payload_len > max_payload ||
            payload_len != s_upload.total_len - PET_FILE_HEADER_BYTES) {
            abort_upload();
            return POINTS_ERR_CRC;
        }
        header_payload_crc = get_u32(header + 28);
        info.element = header[5];
        memcpy(info.name, header + 8, PET_NAME_BYTES);
        info.name[PET_NAME_BYTES - 1] = '\0';
    } else if (s_upload.total_len == PET_PAYLOAD_BYTES) {
        // 允许只发 payload 的简化包,元素由 App 稍后 SET_PET 时的界面约定显示
        info.element = 0;
    } else {
        abort_upload();
        return POINTS_ERR_CRC;
    }

    // payload CRC(32 B 文件头之后的部分,与文件头内 payload_crc32 一致)
    uint32_t crc = 0xFFFFFFFFU;
    uint8_t chunk[256];
    uint32_t done = 0;
    while (done < payload_len) {
        uint32_t step = payload_len - done < sizeof(chunk) ? payload_len - done : sizeof(chunk);
        if (!read_raw(base + payload_off + done, chunk, step)) {
            abort_upload();
            return POINTS_ERR_STATE;
        }
        crc = crc32_update(crc, chunk, step);
        done += step;
    }
    crc = ~crc;
    if (crc != s_upload.crc || (has_file_header && header_payload_crc != crc)) {
        ESP_LOGW(TAG, "PET_COMMIT CRC 不符 calc=%08x begin=%08x hdr=%08x",
                 (unsigned)crc, (unsigned)s_upload.crc, (unsigned)header_payload_crc);
        abort_upload();
        return POINTS_ERR_CRC;
    }
    info.crc = crc;

    // 槽头仍是 BEGIN 擦除后的 0xFF:先一次性写入 VALID,再用槽头做结构自检。
    if (!write_slot_header(slot, &info)) {
        // 写头可能已写入 magic 等部分字节:失效兜底(擦除;擦除失败则清零
        // 槽头),避免半写槽头被 recount/上电当成 VALID。
        (void)invalidate_slot(slot, "PET_COMMIT 写槽头失败");
        abort_upload();
        recount_used();
        return POINTS_ERR_STATE;
    }
    // 结构自检:4 形态、48×48、4bpp、帧数 > 0
    if (!walk_forms(slot, 0, NULL, NULL)) {
        bool cleaned = invalidate_slot(slot, "PET_COMMIT 结构校验失败");
        abort_upload();
        recount_used();
        ESP_LOGW(TAG, "PET_COMMIT 结构校验失败");
        return cleaned ? POINTS_ERR_CRC : POINTS_ERR_STATE;
    }

    // 提交成功,把同一只宠物的旧副本清掉(上传用的是新槽时才会出现)
    for (uint8_t i = 0; i < PET_SLOT_COUNT; i++) {
        pet_info_t other;
        if (i == slot) continue;
        if (slot_is_valid(i, &other) && other.pet_id == pet_id) {
            if (!erase_slot(i)) {
                ESP_LOGW(TAG, "PET_COMMIT 清理旧槽 %u 失败", (unsigned)i);
            }
        }
    }

    abort_upload();
    recount_used();
    ESP_LOGI(TAG, "PET_COMMIT id=%u ok (slot %u)", pet_id, (unsigned)slot);
    return POINTS_OK;
}

points_status_t pet_store_delete(uint16_t pet_id, uint16_t active_pet_id)
{
    if (!s_ready) return POINTS_ERR_STATE;
    if (pet_id == active_pet_id) return POINTS_ERR_STATE;   // 当前正在养的宠物禁止删除

    int slot = pet_store_slot_of(pet_id);
    if (slot < 0) return POINTS_ERR_STATE;

    if (s_upload.open && s_upload.slot == (uint8_t)slot) {
        memset(&s_upload, 0, sizeof(s_upload));
    }
    // 擦除可能部分生效(槽头扇区已擦、后续扇区失败),无论成败都按 flash
    // 实际有效槽重算 s_used。
    bool erased = erase_slot((uint8_t)slot);
    recount_used();
    if (!erased) return POINTS_ERR_STATE;
    ESP_LOGI(TAG, "PET_DELETE id=%u (slot %d)", pet_id, slot);
    return POINTS_OK;
}

// ------------------------------------------------------------------ 渲染取数

bool pet_store_form(uint16_t pet_id, uint8_t stage, pet_form_t *form)
{
    int slot = pet_store_slot_of(pet_id);
    if (slot < 0 || stage >= PET_ART_FORMS) return false;
    return walk_forms((uint8_t)slot, stage, NULL, form);
}

bool pet_store_palette(uint16_t pet_id, uint8_t stage, uint16_t out[16])
{
    int slot = pet_store_slot_of(pet_id);
    if (slot < 0 || out == NULL) return false;
    uint32_t form_off = 0;
    if (!walk_forms((uint8_t)slot, stage, &form_off, NULL)) return false;
    return read_raw(slot_base((uint8_t)slot) + PET_SLOT_DATA_OFF + form_off +
                        PET_FORM_HEADER_BYTES,
                    out, PET_PALETTE_BYTES);
}

bool pet_store_frame(uint16_t pet_id, uint8_t stage, uint8_t frame, uint8_t *out)
{
    int slot = pet_store_slot_of(pet_id);
    if (slot < 0 || out == NULL) return false;

    pet_form_t form;
    uint32_t form_off = 0;
    if (!walk_forms((uint8_t)slot, stage, &form_off, &form)) return false;
    if (frame >= form.frame_count) return false;

    uint32_t frame_bytes = (uint32_t)form.width * form.height * form.bpp / 8U;
    uint32_t offset = slot_base((uint8_t)slot) + PET_SLOT_DATA_OFF + form_off +
                      PET_FORM_HEADER_BYTES + PET_PALETTE_BYTES + (uint32_t)frame * frame_bytes;
    return read_raw(offset, out, frame_bytes);
}
