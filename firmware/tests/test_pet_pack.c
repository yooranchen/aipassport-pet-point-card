// test_pet_pack.c —— 跨端 .pet 资源包主机测试(纯 C,不依赖 ESP-IDF)
//
// 直接读取 ../app/assets/pets/*.pet 七个真实文件,按 docs/CONTRACT.md §4 与
// pet_store.c 的校验逻辑逐项检查:
//   27,840 B 总长 / "APET" v1 头 / payload 长度 + CRC32 /
//    4 形态 × (6 帧、48×48、4 bpp) / 索引 0 透明 / pet_id ↔ 元素对应 /
//    帧数据非空、庆祝帧与待机帧不同。
//
// 编译(在 firmware/ 下):
//   cc -std=c11 -Wall -Wextra -Werror -Imain tests/test_pet_pack.c -o /tmp/test_pet_pack
// 运行:
//   /tmp/test_pet_pack            # 自动在 ../app/assets/pets 等位置找资源
//   /tmp/test_pet_pack <目录>      # 或显式指定 .pet 所在目录

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PET_PACKAGE_BYTES 27840U
#define PET_HEADER_BYTES  32U
#define PET_PAYLOAD_BYTES (PET_PACKAGE_BYTES - PET_HEADER_BYTES)
#define PET_FORMS         4U
#define PET_FRAMES        6U
#define PET_SIZE          48U
#define PET_BPP           4U
#define PET_FORM_HEADER   8U
#define PET_PALETTE       32U
#define PET_FRAME_BYTES   1152U

typedef struct {
    const char *file;
    uint16_t pet_id;
    uint8_t element;
    const char *name;
} pet_case_t;

static const pet_case_t PET_CASES[7] = {
    { "fire.pet", 101, 1, "火羽团雀" },
    { "water.pet", 102, 2, "浪花小鲸" },
    { "volt.pet", 103, 3, "紫电小貂" },
    { "leaf.pet", 104, 4, "苔藓球宝" },
    { "frost.pet", 105, 5, "霜尾冰狐" },
    { "stone.pet", 106, 6, "晶背小熊" },
    { "star.pet", 107, 7, "星屑小灵" },
};

static int failures;

static void fail(const char *file, const char *what)
{
    printf("FAIL %s: %s\n", file, what);
    failures++;
}

// 与 pet_store.c 的 crc32_update 完全一致的 CRC-32/ISO-HDLC
static uint32_t crc32_iso(const uint8_t *data, size_t length)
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

static uint16_t get_u16(const uint8_t *p)
{
    return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t get_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static int build_path(char *out, size_t cap, const char *dir, const char *file)
{
    int written = snprintf(out, cap, "%s/%s", dir, file);
    return written > 0 && (size_t)written < cap;
}

static int load_package(const char *dir, const char *file, uint8_t *buf)
{
    char path[512];
    if (!build_path(path, sizeof(path), dir, file)) return -1;
    FILE *fp = fopen(path, "rb");
    if (fp == NULL) return -1;
    size_t got = fread(buf, 1, PET_PACKAGE_BYTES, fp);
    uint8_t tail = 0;
    size_t extra = fread(&tail, 1, 1, fp);   // 超过 27,840 的尾巴
    fclose(fp);
    if (got != PET_PACKAGE_BYTES || extra != 0) return -2;
    return 0;
}

static int count_distinct(const uint16_t *values, size_t count)
{
    int distinct = 0;
    for (size_t i = 0; i < count; i++) {
        int seen = 0;
        for (size_t j = 0; j < i; j++) {
            if (values[j] == values[i]) {
                seen = 1;
                break;
            }
        }
        if (!seen) distinct++;
    }
    return distinct;
}

static size_t count_ink(const uint8_t *frame)
{
    size_t ink = 0;
    for (size_t i = 0; i < PET_FRAME_BYTES; i++) {
        if ((frame[i] >> 4) != 0) ink++;
        if ((frame[i] & 0x0FU) != 0) ink++;
    }
    return ink;
}

static void check_package(const char *dir, const pet_case_t *c)
{
    static uint8_t buf[PET_PACKAGE_BYTES + 1];
    char label[64];
    snprintf(label, sizeof(label), "%s(id=%u)", c->file, (unsigned)c->pet_id);

    int loaded = load_package(dir, c->file, buf);
    if (loaded == -1) {
        fail(label, "文件打不开");
        return;
    }
    if (loaded == -2) {
        fail(label, "长度不是 27,840 B");
        return;
    }

    if (memcmp(buf, "APET", 4) != 0) {
        fail(label, "magic 不是 APET");
        return;
    }
    if (buf[4] != 1U) {
        fail(label, "format_ver 不是 1");
        return;
    }
    if (buf[5] != c->element) {
        fail(label, "element 与元素对应关系不符");
        return;
    }
    if (get_u16(buf + 6) != c->pet_id) {
        fail(label, "pet_id 与文件名对应关系不符");
        return;
    }
    if (memcmp(buf + 8, c->name, strlen(c->name)) != 0 ||
        buf[8 + strlen(c->name)] != 0U) {
        fail(label, "name 字段与 App 内置资源不一致");
        return;
    }
    uint32_t payload_len = get_u32(buf + 24);
    uint32_t payload_crc = get_u32(buf + 28);
    if (payload_len != PET_PAYLOAD_BYTES) {
        fail(label, "payload_len 不是 27,808");
        return;
    }
    uint32_t actual_crc = crc32_iso(buf + PET_HEADER_BYTES, PET_PAYLOAD_BYTES);
    if (actual_crc != payload_crc) {
        fail(label, "payload CRC32 不匹配");
        return;
    }

    size_t offset = PET_HEADER_BYTES;
    int total_ink = 0;
    for (unsigned form = 0; form < PET_FORMS; form++) {
        if (offset + PET_FORM_HEADER + PET_PALETTE > PET_PACKAGE_BYTES) {
            fail(label, "形态头越界");
            return;
        }
        uint8_t frame_count = buf[offset];
        uint8_t width = buf[offset + 1];
        uint8_t height = buf[offset + 2];
        uint8_t bpp = buf[offset + 3];
        uint32_t reserved = get_u32(buf + offset + 4);
        if (frame_count != PET_FRAMES || width != PET_SIZE || height != PET_SIZE) {
            fail(label, "形态头不是 6 帧 48×48");
            return;
        }
        if (bpp != PET_BPP) {
            fail(label, "bpp 不是 4");
            return;
        }
        if (reserved != 0U) {
            fail(label, "reserved 不为 0");
            return;
        }
        offset += PET_FORM_HEADER;

        uint16_t palette[16];
        for (int i = 0; i < 16; i++) palette[i] = get_u16(buf + offset + i * 2);
        if (palette[0] != 0x0000U) {
            fail(label, "调色板索引 0 不是透明色");
            return;
        }
        if (count_distinct(palette + 1, 15) < 6) {
            fail(label, "调色板颜色过少，疑似发灰/量化失败");
            return;
        }
        offset += PET_PALETTE;

        const uint8_t *frames = buf + offset;
        if (offset + (size_t)PET_FRAMES * PET_FRAME_BYTES > PET_PACKAGE_BYTES) {
            fail(label, "帧数据越界");
            return;
        }
        for (unsigned frame = 0; frame < PET_FRAMES; frame++) {
            const uint8_t *pixels = frames + frame * PET_FRAME_BYTES;
            size_t ink = count_ink(pixels);
            if (ink < 40) {
                fail(label, "存在空白帧");
                return;
            }
            // 每帧用到的调色板索引必须落在 0..15（4bpp 天然成立，这里确认不是全 0）
            total_ink += (int)ink;
        }
        if (memcmp(frames, frames + 4 * PET_FRAME_BYTES, PET_FRAME_BYTES) == 0) {
            fail(label, "庆祝帧与待机帧完全相同");
            return;
        }
        offset += (size_t)PET_FRAMES * PET_FRAME_BYTES;
    }

    if (offset != PET_PACKAGE_BYTES) {
        fail(label, "4 个形态没有正好铺满 payload");
        return;
    }
    if (total_ink <= 0) {
        fail(label, "没有任何像素");
        return;
    }
    printf("PASS %-10s id=%3u element=%u name=%s\n", c->file,
           (unsigned)c->pet_id, (unsigned)c->element, c->name);
}

static const char *pick_dir(int argc, char **argv, char *scratch, size_t cap)
{
    if (argc > 1) return argv[1];

    const char *env = getenv("PET_PACK_DIR");
    if (env != NULL && env[0] != 0) return env;

    static const char *CANDIDATES[] = {
        "../app/assets/pets",
        "app/assets/pets",
        "../../points-pet-card/app/assets/pets",
        "../../../points-pet-card/app/assets/pets",
    };
    for (size_t i = 0; i < sizeof(CANDIDATES) / sizeof(CANDIDATES[0]); i++) {
        char path[512];
        if (!build_path(path, sizeof(path), CANDIDATES[i], "fire.pet")) continue;
        FILE *fp = fopen(path, "rb");
        if (fp != NULL) {
            fclose(fp);
            snprintf(scratch, cap, "%s", CANDIDATES[i]);
            return scratch;
        }
    }
    return NULL;
}

int main(int argc, char **argv)
{
    char scratch[256];
    const char *dir = pick_dir(argc, argv, scratch, sizeof(scratch));
    if (dir == NULL) {
        printf("FAIL: 找不到 app/assets/pets/*.pet，可用参数指定目录\n");
        return 1;
    }
    printf("pet pack dir: %s\n", dir);

    for (size_t i = 0; i < sizeof(PET_CASES) / sizeof(PET_CASES[0]); i++) {
        check_package(dir, &PET_CASES[i]);
    }

    // 七个包的 pet_id / element 必须各不相同
    for (size_t i = 0; i < 7; i++) {
        for (size_t j = i + 1; j < 7; j++) {
            if (PET_CASES[i].pet_id == PET_CASES[j].pet_id) failures++;
            if (PET_CASES[i].element == PET_CASES[j].element) failures++;
        }
    }

    if (failures != 0) {
        printf("\nFAIL: %d 项不符合契约 §4\n", failures);
        return 1;
    }
    printf("\nPASS: 7/7 .pet 符合契约 §4（27,840 B / 4 形态 × 6 帧 / CRC32 / 元素映射）\n");
    return 0;
}
