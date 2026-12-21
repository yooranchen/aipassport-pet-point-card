// 主机测试:pet_store 上传状态机 + 槽头/计数一致性。
//
// 这里用一块字节数组模拟 NOR Flash,write 严格按「只能 1→0」(按位 AND)
// 实现 —— 若固件对同一槽头做二次非擦除写入(如先写 UPLOADING 再改 VALID),
// 这里的模拟会像真机一样失败,从而复现 P0-1 并防止回归。
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "esp_partition.h"
#include "pet_art.h"
#include "pet_store.h"

static int g_checks;
static int g_failures;

#define CHECK(cond)                                                    \
    do {                                                               \
        g_checks++;                                                    \
        if (!(cond)) {                                                 \
            g_failures++;                                              \
            printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);     \
        }                                                              \
    } while (0)

#define CHECK_EQ(a, b)                                                 \
    do {                                                               \
        g_checks++;                                                    \
        long long _va = (long long)(a);                                \
        long long _vb = (long long)(b);                                \
        if (_va != _vb) {                                              \
            g_failures++;                                              \
            printf("FAIL %s:%d: %s (%lld) != %s (%lld)\n", __FILE__,   \
                   __LINE__, #a, _va, #b, _vb);                        \
        }                                                              \
    } while (0)

static uint8_t g_flash[PET_SLOT_COUNT * PET_SLOT_BYTES];
static bool g_fail_erase;
// >= 0:擦除按 4KB 扇区执行,先成功擦除 N 个扇区再返回失败(模拟部分擦除)。
static int g_fail_erase_after_sectors = -1;
// 注入槽头半写失败:第 count 次写指定槽的 40 B 槽头时只写入前 16 B
// (含 magic 与 state=VALID)再返回错误,之后的写入(如清零兜底)正常执行。
static int g_fail_header_write_slot = -1;
static int g_fail_header_write_count;
static const esp_partition_t g_part = {
    .type = ESP_PARTITION_TYPE_DATA,
    .subtype = (esp_partition_subtype_t)0x99,
    .address = 0,
    .size = sizeof(g_flash),
    .erase_size = 4096,
};

const esp_partition_t *esp_partition_find_first(esp_partition_type_t type,
                                                esp_partition_subtype_t subtype,
                                                const char *label)
{
    if (type != ESP_PARTITION_TYPE_DATA) return NULL;
    if ((int)subtype != 0x99) return NULL;
    if (label == NULL || strcmp(label, "pets_data") != 0) return NULL;
    return &g_part;
}

esp_err_t esp_partition_read(const esp_partition_t *partition, size_t src_offset,
                             void *dst, size_t size)
{
    (void)partition;
    if (src_offset > sizeof(g_flash) || size > sizeof(g_flash) - src_offset) {
        return ESP_ERR_INVALID_SIZE;
    }
    memcpy(dst, g_flash + src_offset, size);
    return ESP_OK;
}

esp_err_t esp_partition_write(const esp_partition_t *partition, size_t dst_offset,
                              const void *src, size_t size)
{
    (void)partition;
    if (dst_offset > sizeof(g_flash) || size > sizeof(g_flash) - dst_offset) {
        return ESP_ERR_INVALID_SIZE;
    }
    const uint8_t *bytes = (const uint8_t *)src;
    if (g_fail_header_write_count > 0 && g_fail_header_write_slot >= 0 &&
        size == 40 &&
        dst_offset == (size_t)g_fail_header_write_slot * PET_SLOT_BYTES) {
        g_fail_header_write_count--;
        // 半写:先写入前 16 B(足够让 magic/state 看起来 VALID),再报失败。
        for (size_t i = 0; i < 16; i++) {
            g_flash[dst_offset + i] &= bytes[i];
        }
        return ESP_ERR_INVALID_SIZE;
    }
    // NOR 语义:只能把位从 1 清成 0,不能把 0 写回 1。
    for (size_t i = 0; i < size; i++) {
        g_flash[dst_offset + i] &= bytes[i];
    }
    return ESP_OK;
}

esp_err_t esp_partition_erase_range(const esp_partition_t *partition, size_t offset,
                                    size_t size)
{
    (void)partition;
    if (offset > sizeof(g_flash) || size > sizeof(g_flash) - offset) {
        return ESP_ERR_INVALID_SIZE;
    }
    if (g_fail_erase) return ESP_ERR_INVALID_SIZE;
    if (offset % g_part.erase_size != 0 || size % g_part.erase_size != 0) {
        return ESP_ERR_INVALID_SIZE;
    }
    size_t sectors = size / g_part.erase_size;
    for (size_t i = 0; i < sectors; i++) {
        if (g_fail_erase_after_sectors >= 0 &&
            (int)i >= g_fail_erase_after_sectors) {
            return ESP_ERR_INVALID_SIZE;
        }
        memset(g_flash + offset + (size_t)i * g_part.erase_size, 0xFF,
               g_part.erase_size);
    }
    return ESP_OK;
}

// pet_art 桩:测试只关心数据结构与头部校验,帧内容用确定性填充。
void pet_art_palette(uint8_t element, uint16_t out[PET_PALETTE_ENTRIES])
{
    for (int i = 0; i < PET_PALETTE_ENTRIES; i++) {
        out[i] = (uint16_t)((element << 8) | (uint8_t)i);
    }
}

void pet_art_palette_for_stage(uint8_t element, uint8_t stage,
                               uint16_t out[PET_PALETTE_ENTRIES])
{
    for (int i = 0; i < PET_PALETTE_ENTRIES; i++) {
        out[i] = (uint16_t)((element << 8) | (stage << 4) | (uint8_t)i);
    }
}

void pet_art_frame(uint8_t element, uint8_t stage, uint8_t frame,
                   uint8_t out[PET_ART_FRAME_BYTES])
{
    for (int i = 0; i < PET_ART_FRAME_BYTES; i++) {
        out[i] = (uint8_t)(element * 17 + stage * 5 + frame + i);
    }
}

uint32_t pet_art_payload_crc(uint8_t element)
{
    return (uint32_t)0xA5000000U | element;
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

static uint32_t test_crc32(const uint8_t *data, size_t length)
{
    uint32_t crc = 0xFFFFFFFFU;
    for (size_t i = 0; i < length; i++) {
        crc ^= data[i];
        for (uint8_t bit = 0; bit < 8; bit++) {
            crc = (crc >> 1) ^ (0xEDB88320U & (uint32_t)(-(int32_t)(crc & 1U)));
        }
    }
    return ~crc;
}

static uint8_t g_payload[PET_PAYLOAD_BYTES];
static uint8_t g_package[PET_PACKAGE_BYTES];

// 构造一个结构合法的 APET 包;可指定形态尺寸用于制造结构校验失败。
static uint8_t build_package(uint16_t pet_id, uint8_t element,
                             uint8_t form_width, uint8_t form_height,
                             bool corrupt_header_crc,
                             uint32_t *out_payload_crc)
{
    memset(g_payload, 0, sizeof(g_payload));
    uint8_t *p = g_payload;
    for (int s = 0; s < PET_ART_FORMS; s++) {
        p[0] = (uint8_t)PET_ART_FRAMES;
        p[1] = form_width;
        p[2] = form_height;
        p[3] = 4;
        p += PET_FORM_BYTES;
    }
    uint32_t payload_crc = test_crc32(g_payload, sizeof(g_payload));
    if (out_payload_crc != NULL) *out_payload_crc = payload_crc;

    memset(g_package, 0, sizeof(g_package));
    put_u32(g_package, 0x54455041U); // "APET"
    g_package[4] = 1;
    g_package[5] = element;
    put_u16(g_package + 6, pet_id);
    memcpy(g_package + 8, "testpet", 7);
    put_u32(g_package + 24, (uint32_t)sizeof(g_payload));
    put_u32(g_package + 28, corrupt_header_crc ? (payload_crc ^ 1U) : payload_crc);
    memcpy(g_package + PET_FILE_HEADER_BYTES, g_payload, sizeof(g_payload));
    return element;
}

// 按 1024 B 分块上传并提交。
static points_status_t upload_package(uint16_t pet_id, uint32_t payload_crc,
                                      uint8_t *out_slot)
{
    uint8_t slot = 0xFF;
    points_status_t status =
        pet_store_begin(pet_id, (uint32_t)sizeof(g_package), payload_crc, &slot);
    if (status != POINTS_OK) return status;
    if (out_slot != NULL) *out_slot = slot;

    uint32_t offset = 0;
    while (offset < sizeof(g_package)) {
        uint32_t step = (uint32_t)sizeof(g_package) - offset;
        if (step > 1024) step = 1024;
        status = pet_store_write(offset, g_package + offset, (uint16_t)step);
        if (status != POINTS_OK) return status;
        offset += step;
    }
    return pet_store_commit(pet_id);
}

static void reset_flash(void)
{
    memset(g_flash, 0xFF, sizeof(g_flash));
    g_fail_erase = false;
    g_fail_erase_after_sectors = -1;
    g_fail_header_write_slot = -1;
    g_fail_header_write_count = 0;
    g_checks = 0;
    g_failures = 0;
}

int main(void)
{
    reset_flash();
    CHECK(pet_store_init());
    CHECK(pet_store_ready());
    CHECK_EQ(pet_store_used_count(), 6);
    pet_info_t info;
    CHECK(pet_store_find(101, &info));
    CHECK_EQ(info.pet_id, 101);
    CHECK_EQ(info.element, POINTS_ELEMENT_FIRE);
    CHECK_EQ(strcmp(info.name, "火羽团雀"), 0);
    pet_form_t form;
    CHECK(pet_store_form(101, 0, &form));
    CHECK_EQ(form.frame_count, PET_ART_FRAMES);
    CHECK_EQ(form.width, PET_ART_SIZE);
    CHECK_EQ(form.height, PET_ART_SIZE);
    CHECK_EQ(form.bpp, 4);

    // 1) 正常上传:优先选第一个空槽;BEGIN 后槽头保持擦除态(0xFF)。
    uint32_t crc201 = 0;
    build_package(201, POINTS_ELEMENT_FIRE, PET_ART_SIZE, PET_ART_SIZE, false, &crc201);
    uint8_t slot = 0xFF;
    CHECK_EQ(pet_store_begin(201, (uint32_t)sizeof(g_package), crc201, &slot), POINTS_OK);
    CHECK_EQ(slot, 6);
    CHECK(!pet_store_read_slot(slot, &info));
    CHECK_EQ(pet_store_used_count(), 6);
    uint32_t offset = 0;
    while (offset < sizeof(g_package)) {
        uint32_t step = (uint32_t)sizeof(g_package) - offset;
        if (step > 777) step = 777;
        CHECK_EQ(pet_store_write(offset, g_package + offset, (uint16_t)step), POINTS_OK);
        offset += step;
    }
    CHECK_EQ(pet_store_received(), (uint32_t)sizeof(g_package));
    CHECK_EQ(pet_store_commit(201), POINTS_OK);
    CHECK_EQ(pet_store_used_count(), 7);
    CHECK(pet_store_read_slot(6, &info));
    CHECK_EQ(info.pet_id, 201);
    CHECK_EQ(info.element, POINTS_ELEMENT_FIRE);
    CHECK_EQ(info.total_len, (uint32_t)sizeof(g_package));
    CHECK_EQ(info.crc, crc201);
    CHECK_EQ(strcmp(info.name, "testpet"), 0);
    CHECK_EQ(pet_store_slot_of(201), 6);
    CHECK(pet_store_find(201, &info));
    CHECK(pet_store_form(201, 0, &form));
    CHECK_EQ(form.width, PET_ART_SIZE);
    uint16_t palette[PET_PALETTE_ENTRIES];
    CHECK(pet_store_palette(201, 0, palette));
    uint8_t frame_buf[PET_FRAME_BYTES];
    CHECK(pet_store_frame(201, 0, 0, frame_buf));

    // 2) 有空槽时重传同一只宠物必须占用新空槽;中途 abort 不能破坏旧 VALID 槽。
    build_package(201, POINTS_ELEMENT_FIRE, PET_ART_SIZE, PET_ART_SIZE, false, &crc201);
    CHECK_EQ(pet_store_begin(201, (uint32_t)sizeof(g_package), crc201, &slot), POINTS_OK);
    CHECK_EQ(slot, 7);
    CHECK(pet_store_read_slot(6, &info));       // 旧槽仍然有效
    CHECK_EQ(pet_store_slot_of(201), 6);
    CHECK(!pet_store_read_slot(7, &info));      // 新槽擦除态
    CHECK_EQ(pet_store_used_count(), 7);
    CHECK_EQ(pet_store_abort(), POINTS_OK);
    CHECK(!pet_store_read_slot(7, &info));
    CHECK_EQ(pet_store_used_count(), 7);
    CHECK_EQ(pet_store_slot_of(201), 6);

    // 3) APET 头 payload_crc32(偏移 28)与真实 payload CRC 不一致 -> CRC 错且不落 VALID。
    uint32_t bad_crc = 0;
    build_package(202, POINTS_ELEMENT_WATER, PET_ART_SIZE, PET_ART_SIZE, true, &bad_crc);
    CHECK_EQ(upload_package(202, bad_crc, &slot), POINTS_ERR_CRC);
    CHECK_EQ(slot, 7);
    CHECK(!pet_store_read_slot(slot, &info));
    CHECK_EQ(pet_store_used_count(), 7);
    CHECK_EQ(pet_store_slot_of(202), -1);

    // 4) CRC 正确但结构非法:写 VALID 槽头后自检失败 -> 擦除该槽回到无效态。
    uint32_t bad_form_crc = 0;
    build_package(203, POINTS_ELEMENT_GRASS, 47, PET_ART_SIZE, false, &bad_form_crc);
    CHECK_EQ(upload_package(203, bad_form_crc, &slot), POINTS_ERR_CRC);
    CHECK_EQ(slot, 7);
    CHECK(!pet_store_read_slot(slot, &info));
    CHECK_EQ(pet_store_used_count(), 7);
    CHECK_EQ(pet_store_slot_of(203), -1);

    // 5) 删除释放槽位并保持 s_used 与有效槽数量一致。
    CHECK_EQ(pet_store_delete(201, 0), POINTS_OK);
    CHECK_EQ(pet_store_used_count(), 6);
    CHECK_EQ(pet_store_slot_of(201), -1);

    // 6) 填满 32 槽:全新 pet_id 直接 NO_SPACE,不擦除任何已有宠物。
    for (uint16_t id = 300; id < 300 + 26; id++) {
        uint32_t crc = 0;
        build_package(id, POINTS_ELEMENT_FIRE, PET_ART_SIZE, PET_ART_SIZE, false, &crc);
        uint8_t s = 0xFF;
        CHECK_EQ(upload_package(id, crc, &s), POINTS_OK);
        CHECK_EQ(pet_store_slot_of((int)id), (int)s);
    }
    CHECK_EQ(pet_store_used_count(), 32);
    build_package(999, POINTS_ELEMENT_ROCK, PET_ART_SIZE, PET_ART_SIZE, false, &crc201);
    CHECK_EQ(pet_store_begin(999, (uint32_t)sizeof(g_package), crc201, &slot),
             POINTS_ERR_NO_SPACE);
    CHECK_EQ(pet_store_used_count(), 32);
    CHECK(pet_store_find(300, &info));

    // 7) 满仓重传同一只宠物:只能覆盖它自己的旧槽;BEGIN 即擦除旧槽(掉电/断连风险),
    //    abort 后原宠物确实消失、计数与 VALID 槽一致,重新上传可恢复。
    build_package(300, POINTS_ELEMENT_FIRE, PET_ART_SIZE, PET_ART_SIZE, false, &crc201);
    CHECK_EQ(pet_store_begin(300, (uint32_t)sizeof(g_package), crc201, &slot), POINTS_OK);
    CHECK_EQ(slot, 6);
    CHECK(!pet_store_read_slot(6, &info));
    CHECK_EQ(pet_store_used_count(), 31);
    CHECK_EQ(pet_store_abort(), POINTS_OK);
    CHECK_EQ(pet_store_used_count(), 31);
    CHECK_EQ(pet_store_slot_of(300), -1);
    CHECK_EQ(upload_package(300, crc201, &slot), POINTS_OK);
    CHECK_EQ(pet_store_used_count(), 32);
    CHECK_EQ(pet_store_slot_of(300), 6);

    // 8) 满仓重传同一只宠物并提交成功:计数仍为 32、旧槽内容更新。
    build_package(300, POINTS_ELEMENT_ICE, PET_ART_SIZE, PET_ART_SIZE, false, &crc201);
    CHECK_EQ(upload_package(300, crc201, &slot), POINTS_OK);
    CHECK_EQ(slot, 6);
    CHECK_EQ(pet_store_used_count(), 32);
    CHECK(pet_store_read_slot(6, &info));
    CHECK_EQ(info.pet_id, 300);
    CHECK_EQ(info.element, POINTS_ELEMENT_ICE);

    // 9) 畸形 APET payload_len:u32 溢出(0xFFFFFFFF)使旧的 32+len 回绕成
    //    total_len=31,必须在进入 CRC 循环前被长度范围校验拒绝,且不留 VALID 槽。
    uint8_t malformed[31];
    memset(malformed, 0, sizeof(malformed));
    put_u32(malformed, 0x54455041U); // "APET"
    malformed[4] = 1;
    malformed[5] = POINTS_ELEMENT_FIRE;
    put_u16(malformed + 6, 300);
    put_u32(malformed + 24, 0xFFFFFFFFU);
    CHECK_EQ(pet_store_begin(300, (uint32_t)sizeof(malformed), 0, &slot), POINTS_OK);
    CHECK_EQ(slot, 6);
    CHECK_EQ(pet_store_write(0, malformed, (uint16_t)sizeof(malformed)), POINTS_OK);
    CHECK_EQ(pet_store_commit(300), POINTS_ERR_CRC);
    CHECK_EQ(pet_store_used_count(), 31);
    CHECK(!pet_store_read_slot(6, &info));
    CHECK_EQ(pet_store_slot_of(300), -1);

    // 10) 结构自检失败且 erase_slot 也失败:应清零槽头使该槽失效(不能再被
    //     recount/上电当成 VALID),并返回错误而不是走正常成功路径。
    uint32_t bad_form_crc2 = 0;
    build_package(300, POINTS_ELEMENT_GRASS, 47, PET_ART_SIZE, false, &bad_form_crc2);
    CHECK_EQ(pet_store_begin(300, (uint32_t)sizeof(g_package), bad_form_crc2, &slot),
             POINTS_OK);
    CHECK_EQ(slot, 6);
    uint32_t write_off = 0;
    while (write_off < sizeof(g_package)) {
        uint32_t step = (uint32_t)sizeof(g_package) - write_off;
        if (step > 1024) step = 1024;
        CHECK_EQ(pet_store_write(write_off, g_package + write_off, (uint16_t)step), POINTS_OK);
        write_off += step;
    }
    g_fail_erase = true;
    CHECK_EQ(pet_store_commit(300), POINTS_ERR_CRC);
    g_fail_erase = false;
    CHECK_EQ(pet_store_used_count(), 31);
    CHECK(!pet_store_read_slot(6, &info));
    CHECK_EQ(pet_store_slot_of(300), -1);

    // 11) 删除资源时擦除部分失败(槽头扇区已擦、后续扇区失败):
    //     槽头失效 => 资源不可用,recount 必须把 s_used 从 32 降到 31,
    //     且 slot_of 返回 -1(调用方据此不回滚宠物册引用)。
    uint32_t crc500 = 0;
    build_package(500, POINTS_ELEMENT_FIRE, PET_ART_SIZE, PET_ART_SIZE, false, &crc500);
    CHECK_EQ(upload_package(500, crc500, &slot), POINTS_OK);
    CHECK_EQ(slot, 6);
    CHECK_EQ(pet_store_used_count(), 32);
    g_fail_erase_after_sectors = 1;
    CHECK_EQ(pet_store_delete(500, 0), POINTS_ERR_STATE);
    g_fail_erase_after_sectors = -1;
    CHECK_EQ(pet_store_used_count(), 31);
    CHECK(!pet_store_read_slot(6, &info));
    CHECK_EQ(pet_store_slot_of(500), -1);
    CHECK(pet_store_find(101, &info));

    // 12) 满仓重传同一只宠物: BEGIN 擦除部分失败(槽头扇区已擦) =>
    //     返回错误,且 recount 把 s_used 从 32 降到 31,不留幽灵计数。
    uint32_t crc501 = 0;
    build_package(501, POINTS_ELEMENT_WATER, PET_ART_SIZE, PET_ART_SIZE, false, &crc501);
    CHECK_EQ(upload_package(501, crc501, &slot), POINTS_OK);
    CHECK_EQ(slot, 6);
    CHECK_EQ(pet_store_used_count(), 32);
    build_package(501, POINTS_ELEMENT_WATER, PET_ART_SIZE, PET_ART_SIZE, false, &crc501);
    g_fail_erase_after_sectors = 1;
    CHECK_EQ(pet_store_begin(501, (uint32_t)sizeof(g_package), crc501, &slot),
             POINTS_ERR_STATE);
    g_fail_erase_after_sectors = -1;
    CHECK_EQ(pet_store_used_count(), 31);
    CHECK(!pet_store_read_slot(6, &info));
    CHECK_EQ(pet_store_slot_of(501), -1);
    CHECK_EQ(pet_store_received(), 0);
    CHECK(pet_store_find(101, &info));

    // 13) COMMIT 写 VALID 槽头半写失败(已写入 magic/state 等前 16 B)+
    //     擦除兜底也失败:必须清零槽头使该槽失效,不能被 recount 当成 VALID。
    uint32_t crc502 = 0;
    build_package(502, POINTS_ELEMENT_GRASS, PET_ART_SIZE, PET_ART_SIZE, false, &crc502);
    CHECK_EQ(pet_store_begin(502, (uint32_t)sizeof(g_package), crc502, &slot),
             POINTS_OK);
    CHECK_EQ(slot, 6);
    uint32_t off = 0;
    while (off < sizeof(g_package)) {
        uint32_t step = (uint32_t)sizeof(g_package) - off;
        if (step > 1024) step = 1024;
        CHECK_EQ(pet_store_write(off, g_package + off, (uint16_t)step), POINTS_OK);
        off += step;
    }
    g_fail_header_write_slot = 6;
    g_fail_header_write_count = 1;
    g_fail_erase = true;
    CHECK_EQ(pet_store_commit(502), POINTS_ERR_STATE);
    g_fail_erase = false;
    g_fail_header_write_slot = -1;
    g_fail_header_write_count = 0;
    CHECK_EQ(pet_store_used_count(), 31);
    CHECK(!pet_store_read_slot(6, &info));
    CHECK_EQ(pet_store_slot_of(502), -1);
    // 槽头前 16 B 已被清零(magic 失效),不是半写的 VALID 槽头。
    CHECK_EQ(g_flash[(size_t)6 * PET_SLOT_BYTES], 0);
    CHECK_EQ(g_flash[(size_t)6 * PET_SLOT_BYTES + 3], 0);
    CHECK_EQ(g_flash[(size_t)6 * PET_SLOT_BYTES + 7], 0);

    if (g_failures == 0) {
        printf("test_pet_store: PASS (%d checks)\n", g_checks);
        return 0;
    }
    printf("test_pet_store: FAIL (%d/%d checks failed)\n", g_failures, g_checks);
    return 1;
}
