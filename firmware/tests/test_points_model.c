// tests/test_points_model.c —— 积分内核主机测试(不依赖 ESP-IDF,cc 直接编)
#include <inttypes.h>
#include <stdio.h>
#include <string.h>

#include "points_model.h"

static int g_checks;
static int g_failures;

#define CHECK(cond)                                                                    \
    do {                                                                               \
        g_checks++;                                                                    \
        if (!(cond)) {                                                                 \
            g_failures++;                                                              \
            printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);                     \
        }                                                                              \
    } while (0)

#define CHECK_EQ(actual, expected)                                                     \
    do {                                                                               \
        g_checks++;                                                                    \
        long long a_ = (long long)(actual);                                            \
        long long e_ = (long long)(expected);                                          \
        if (a_ != e_) {                                                                \
            g_failures++;                                                              \
            printf("FAIL %s:%d: %s = %lld, expected %lld\n", __FILE__, __LINE__,        \
                   #actual, a_, e_);                                                   \
        }                                                                              \
    } while (0)

static void test_crc_and_pin_hash(void)
{
    CHECK_EQ(points_model_crc32("123456789", 9), 0xCBF43926U);
    CHECK_EQ(points_model_pin_hash("1234"), 0x1897CC42U);
    CHECK_EQ(points_model_pin_hash("0000"), 0x8FEFE893U);
    CHECK(points_model_pin_hash("1234") != points_model_pin_hash("1235"));
}

static void test_state_size(void)
{
    // points_store 单槽上限 4000 B,槽头 12 B,故状态本身必须 <= 3988 B
    printf("  points_state_t = %u bytes\n", (unsigned)points_model_state_size());
    CHECK(points_model_state_size() <= 3988U);
}

static void test_add_and_history(void)
{
    points_model_t model;
    points_model_init(&model);
    points_model_set_clock(&model, 1700000000U, 0);

    CHECK_EQ(points_model_add(&model, 1, 10, POINTS_REASON_HOMEWORK, 1700000001U, false),
             POINTS_OK);
    CHECK_EQ(model.state.ledger.total_points, 10);
    CHECK_EQ(model.state.ledger.total_earned, 10);
    CHECK_EQ(model.state.ledger.write_count, 1);

    points_record_t record;
    CHECK(points_model_history_get(&model, 0, &record));
    CHECK_EQ(record.unix_ts, 1700000001U);
    CHECK_EQ(record.delta, 10);
    CHECK_EQ(record.reason_id, POINTS_REASON_HOMEWORK);
    CHECK_EQ(record.meta, 0xF0);   // 卡片喂养槽 = 15,非估算

    // 负分:兑换奖励
    CHECK_EQ(points_model_add(&model, 2, -4, POINTS_REASON_REWARD, 1700000002U, false),
             POINTS_OK);
    CHECK_EQ(model.state.ledger.total_points, 6);
    CHECK_EQ(model.state.ledger.total_earned, 10);   // 累计获得不因扣减而减少

    // 余额不足
    CHECK_EQ(points_model_add(&model, 3, -7, POINTS_REASON_REWARD, 1700000003U, false),
             POINTS_ERR_NO_POINTS);
    CHECK_EQ(model.state.ledger.total_points, 6);
    CHECK_EQ(model.state.ledger.write_count, 2);

    // 0 增量非法
    CHECK_EQ(points_model_add(&model, 4, 0, POINTS_REASON_CUSTOM, 1700000004U, false),
             POINTS_ERR_STATE);

    // 估算时间位
    CHECK_EQ(points_model_add(&model, 5, 2, POINTS_REASON_READING, 0, true), POINTS_OK);
    CHECK(points_model_history_get(&model, 2, &record));
    CHECK_EQ(record.meta, 0xF1);
}

static void test_idempotent_add(void)
{
    points_model_t model;
    points_model_init(&model);

    CHECK_EQ(points_model_add(&model, 42, 5, POINTS_REASON_CHORE, 1700000100U, false), POINTS_OK);
    CHECK_EQ(points_model_add(&model, 42, 5, POINTS_REASON_CHORE, 1700000100U, false), POINTS_OK);
    CHECK_EQ(model.state.ledger.write_count, 1);
    CHECK_EQ(model.state.ledger.total_points, 5);
    CHECK_EQ(points_model_history_count(&model), 1);

    // 序号重复但增量不同 = 新的记账(防 App 重启后序号复用丢分)
    CHECK_EQ(points_model_add(&model, 42, 3, POINTS_REASON_TIDY, 1700000101U, false), POINTS_OK);
    CHECK_EQ(model.state.ledger.write_count, 2);
    CHECK_EQ(model.state.ledger.total_points, 8);
}

static void test_ring_buffer(void)
{
    points_model_t model;
    points_model_init(&model);

    const uint32_t total = POINTS_HISTORY_CAPACITY + 40U;
    for (uint32_t i = 0; i < total; i++) {
        CHECK_EQ(points_model_add(&model, (uint16_t)(i + 1U), 1, POINTS_REASON_READING,
                                  1700000000U + i, false),
                 POINTS_OK);
    }
    CHECK_EQ(points_model_history_count(&model), POINTS_HISTORY_CAPACITY);
    CHECK_EQ(points_model_history_total(&model), total);
    CHECK_EQ(model.state.ledger.total_points, total);

    points_record_t record;
    CHECK(!points_model_history_get(&model, 0, &record));
    CHECK(!points_model_history_get(&model, 39, &record));
    CHECK(points_model_history_get(&model, 40, &record));
    CHECK_EQ(record.unix_ts, 1700000000U + 40U);
    CHECK(points_model_history_get(&model, total - 1U, &record));
    CHECK_EQ(record.unix_ts, 1700000000U + total - 1U);
    CHECK(!points_model_history_get(&model, total, &record));
}

static void test_parents_and_lock(void)
{
    points_model_t model;
    points_model_init(&model);
    CHECK_EQ(points_model_bind_state(&model), POINTS_BIND_NONE);

    uint8_t slot = 0;
    uint8_t role = 0;
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("1111"), "妈妈", &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 1);
    CHECK_EQ(role, 1);   // 第一位家长是管理员
    CHECK_EQ(points_model_bind_state(&model), POINTS_BIND_UNAUTH);

    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("2222"), "爸爸", &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 2);
    CHECK_EQ(role, 0);
    CHECK_EQ(points_model_parent_count(&model), 2);

    // 同一 PIN 再绑 = 改名,不占新槽
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("2222"), "老爹", &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 2);
    CHECK_EQ(points_model_parent_count(&model), 2);

    // 密码错 4 次仍是"密码错"
    for (int i = 0; i < 4; i++) {
        CHECK_EQ(points_model_auth(&model, points_model_pin_hash("9999"), "x", 100, &slot, &role),
                 POINTS_ERR_PIN);
    }
    // 第 5 次触发锁定
    CHECK_EQ(points_model_auth(&model, points_model_pin_hash("9999"), "x", 100, &slot, &role),
             POINTS_ERR_LOCKED);
    // 锁定期内正确密码也进不来
    CHECK_EQ(points_model_auth(&model, points_model_pin_hash("1111"), "妈妈", 130, &slot, &role),
             POINTS_ERR_LOCKED);
    CHECK_EQ(points_model_auth(&model, points_model_pin_hash("1111"), "妈妈", 159, &slot, &role),
             POINTS_ERR_LOCKED);
    // 60 秒后恢复
    CHECK_EQ(points_model_auth(&model, points_model_pin_hash("1111"), "妈妈", 160, &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 1);
    CHECK_EQ(role, 1);
    CHECK_EQ(points_model_bind_state(&model), POINTS_BIND_AUTH);
    CHECK_EQ(points_model_auth_slot(&model), 1);

    // 鉴权后的加分 meta 带上槽位号
    CHECK_EQ(points_model_add(&model, 7, 3, POINTS_REASON_TIDY, 1700000200U, false), POINTS_OK);
    points_record_t record;
    CHECK(points_model_history_get(&model, 0, &record));
    CHECK_EQ(record.meta, 0x10);

    // 8 个槽满后再绑
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("3333"), "a", &slot, &role), POINTS_OK);
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("4444"), "b", &slot, &role), POINTS_OK);
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("5555"), "c", &slot, &role), POINTS_OK);
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("6666"), "d", &slot, &role), POINTS_OK);
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("7777"), "e", &slot, &role), POINTS_OK);
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("8888"), "f", &slot, &role), POINTS_OK);
    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("9998"), "g", &slot, &role),
             POINTS_ERR_NO_SPACE);

    // 清空家长保留积分
    uint32_t points_before = model.state.ledger.total_points;
    points_model_clear_parents(&model);
    CHECK_EQ(points_model_parent_count(&model), 0);
    CHECK_EQ(points_model_bind_state(&model), POINTS_BIND_NONE);
    CHECK_EQ(model.state.ledger.total_points, points_before);
}

static void test_shared_pin_multi_device(void)
{
    points_model_t model;
    points_model_init(&model);
    uint8_t slot = 0, role = 0;

    CHECK_EQ(points_model_bind(&model, points_model_pin_hash("1234"), "妈妈", &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 1);

    // 第二台手机用同一个家庭密码登记 -> 占新槽位 2,不覆盖妈妈
    CHECK_EQ(points_model_auth_ex(&model, points_model_pin_hash("1234"), "爸爸", 100, true, 0,
                                  &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 2);
    CHECK_EQ(role, 0);
    CHECK_EQ(points_model_parent_count(&model), 2);

    // 已登记设备再次鉴权(带 known_slot) -> 回到自己的槽位,不互相覆盖名字
    CHECK_EQ(points_model_auth_ex(&model, points_model_pin_hash("1234"), "妈妈", 110, false, 1,
                                  &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 1);
    CHECK_EQ(points_model_parent_count(&model), 2);
    CHECK_EQ(strcmp(model.state.parents[0].name, "妈妈"), 0);
    CHECK_EQ(strcmp(model.state.parents[1].name, "爸爸"), 0);

    // 占满 8 槽后,新设备登记返回空间不足,但已登记设备仍能鉴权
    for (int i = 3; i <= 8; i++) {
        CHECK_EQ(points_model_auth_ex(&model, points_model_pin_hash("1234"), "长辈", 120, true, 0,
                                      &slot, &role),
                 POINTS_OK);
        CHECK_EQ(slot, i);
    }
    CHECK_EQ(points_model_auth_ex(&model, points_model_pin_hash("1234"), "第九台", 130, true, 0,
                                  &slot, &role),
             POINTS_ERR_NO_SPACE);
    CHECK_EQ(points_model_auth_ex(&model, points_model_pin_hash("1234"), "爸爸", 140, false, 2,
                                  &slot, &role),
             POINTS_OK);
    CHECK_EQ(slot, 2);
    CHECK_EQ(strcmp(model.state.parents[1].name, "爸爸"), 0);
}

static void test_bind_window(void)
{
    points_model_t model;
    points_model_init(&model);
    CHECK(!points_model_bind_window_open(&model, 1000));

    points_model_open_bind_window(&model, 1000);
    CHECK(points_model_bind_window_open(&model, 1000));
    CHECK(points_model_bind_window_open(&model, 1029));
    CHECK(!points_model_bind_window_open(&model, 1030));
    CHECK_EQ(points_model_bind_window_left(&model, 1010), 20);
}

static void give_points(points_model_t *model, int32_t amount)
{
    uint16_t seq = (uint16_t)(model->state.ledger.write_count + 1U);
    CHECK_EQ(points_model_add(model, seq, (int16_t)amount, POINTS_REASON_SPECIAL, 1700000300U,
                              false),
             POINTS_OK);
}

static void test_pet_growth(void)
{
    // 已 onboarded 但没有出战宠物(pet_id=0)时不能喂养(状态 7),也不扣分不记账。
    points_model_t empty_model;
    points_model_init(&empty_model);
    points_model_set_onboarded(&empty_model, true);
    CHECK_EQ(points_model_feed(&empty_model, 1700000400U, false), POINTS_ERR_STATE);
    CHECK_EQ(empty_model.state.ledger.write_count, 0U);
    CHECK_EQ(empty_model.state.ledger.total_points, 0);

    points_model_t model;
    points_model_init(&model);
    points_model_set_pet(&model, 1, POINTS_ELEMENT_FIRE);

    // 未选蛋(首次运行)不允许喂养
    CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_ERR_STATE);
    points_model_set_onboarded(&model, true);
    CHECK_EQ(model.state.pet.stage, POINTS_STAGE_EGG);

    // 余额不足:5 分/次,只有 1 分,不扣分、不记账
    give_points(&model, 1);
    CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_ERR_NO_POINTS);
    CHECK_EQ(model.state.ledger.total_points, 1);
    CHECK_EQ(model.state.ledger.write_count, 1);

    give_points(&model, 299);   // 共 300 分 = 60 次 × 5 分
    CHECK_EQ(model.state.ledger.total_points, 300);

    // 蛋:5 分/次,+5 温暖,10 次破壳(前 9 次仍是蛋)
    for (int i = 1; i <= 9; i++) {
        CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_OK);
        CHECK_EQ(model.state.pet.stage, POINTS_STAGE_EGG);
        CHECK_EQ(model.state.pet.warmth, 5 * i);
        CHECK_EQ(points_model_growth_percent(&model), 10 * i);
    }
    CHECK(points_model_evolvable(&model));
    CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_OK);
    CHECK_EQ(model.state.pet.stage, POINTS_STAGE_BABY);
    CHECK_EQ(model.state.pet.warmth, POINTS_EGG_WARMTH_MAX);
    CHECK_EQ(model.state.pet.growth_xp, 0);

    points_record_t record;
    CHECK(points_model_history_get(&model, model.state.ledger.write_count - 1U, &record));
    CHECK_EQ(record.delta, -5);
    CHECK_EQ(record.reason_id, POINTS_REASON_FEED);

    // 幼体:5 分/次,+5 成长,20 次进化
    for (int i = 1; i <= 19; i++) {
        CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_OK);
        CHECK_EQ(model.state.pet.stage, POINTS_STAGE_BABY);
        CHECK_EQ(model.state.pet.growth_xp, 5 * i);
        CHECK_EQ(points_model_growth_percent(&model), 5 * i);
    }
    CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_OK);
    CHECK_EQ(model.state.pet.stage, POINTS_STAGE_CHILD);
    CHECK_EQ(model.state.pet.growth_xp, 0);

    // 成长体:同样 5 分/次,+5 成长,30 次满级
    for (int i = 1; i <= 29; i++) {
        CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_OK);
        CHECK_EQ(model.state.pet.stage, POINTS_STAGE_CHILD);
        CHECK_EQ(model.state.pet.growth_xp, 5 * i);
        CHECK_EQ(points_model_growth_percent(&model), (5 * i * 100) / 150);
    }
    CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_OK);
    CHECK_EQ(model.state.pet.stage, POINTS_STAGE_ELDER);
    CHECK_EQ(model.state.pet.growth_xp, POINTS_CHILD_XP_MAX);
    CHECK_EQ(points_model_growth_percent(&model), 100);

    // 三段 10/20/30 次共 60 次 × 5 分 = 300 分,余额清零;
    // 2 笔加分 + 60 笔喂养 = 62 条流水。
    CHECK_EQ(model.state.ledger.total_points, 0);
    CHECK_EQ(model.state.ledger.write_count, 62);

    // 满级:可互动不扣分、不记账
    uint32_t elder_points = model.state.ledger.total_points;
    uint32_t elder_writes = model.state.ledger.write_count;
    CHECK_EQ(points_model_feed(&model, 1700000400U, false), POINTS_OK);
    CHECK_EQ(model.state.ledger.total_points, elder_points);
    CHECK_EQ(model.state.ledger.write_count, elder_writes);
}

static void test_title_normalize(void)
{
    char out[POINTS_TITLE_BYTES];

    // 8 个汉字 = 24 B,原样保留并补 NUL。
    static const char eight[] = "一二三四五六七八";
    CHECK_EQ(strlen(eight), 24U);
    CHECK(points_title_normalize(out, (const uint8_t *)eight, strlen(eight)));
    CHECK_EQ(strlen(out), 24U);
    CHECK_EQ(memcmp(out, eight, 24), 0);
    CHECK_EQ(out[24], '\0');

    // 9 个汉字按字符边界截到 8 个,不能切出半个 UTF-8。
    static const char nine[] = "一二三四五六七八九";
    CHECK(points_title_normalize(out, (const uint8_t *)nine, strlen(nine)));
    CHECK_EQ(strlen(out), 24U);
    CHECK_EQ(memcmp(out, eight, 24), 0);

    // ASCII 短标题:拷贝并把剩余字节清零(定长 26 B)。
    CHECK(points_title_normalize(out, (const uint8_t *)"abc", 3));
    CHECK_EQ(strcmp(out, "abc"), 0);
    for (unsigned i = 3; i < POINTS_TITLE_BYTES; i++) CHECK_EQ(out[i], '\0');

    // 内嵌 NUL:只取 NUL 之前。
    uint8_t embedded[10] = { 'a', 'b', 0, 'x', 'x', 'x', 'x', 'x', 'x', 'x' };
    CHECK(points_title_normalize(out, embedded, sizeof(embedded)));
    CHECK_EQ(strcmp(out, "ab"), 0);

    // 空输入得到全 0。
    CHECK(points_title_normalize(out, NULL, 0));
    CHECK_EQ(out[0], '\0');

    // 非法 UTF-8:孤立 continuation / 被截断的三字节序列,均拒绝且不改写。
    strcpy(out, "keep");
    static const uint8_t bad1[] = { 0x80 };
    CHECK(!points_title_normalize(out, bad1, sizeof(bad1)));
    CHECK_EQ(strcmp(out, "keep"), 0);
    static const uint8_t bad2[] = { 0xE4, 0xB8 };
    CHECK(!points_title_normalize(out, bad2, sizeof(bad2)));
    CHECK_EQ(strcmp(out, "keep"), 0);
}

static void test_clock(void)
{
    points_model_t model;
    points_model_init(&model);

    bool estimated = false;
    CHECK_EQ(points_model_now(&model, 0, &estimated), 0);
    CHECK(estimated);

    points_model_set_clock(&model, 1700000000U, 500);
    CHECK_EQ(points_model_now(&model, 500, &estimated), 1700000000U);
    CHECK(!estimated);
    CHECK_EQ(points_model_now(&model, 530, &estimated), 1700000030U);
    CHECK(estimated);
    CHECK(points_model_has_clock(&model));
}

static void test_encode(void)
{
    points_model_t model;
    points_model_init(&model);
    points_model_set_pet(&model, 3, POINTS_ELEMENT_THUNDER);
    give_points(&model, 300);
    points_model_set_onboarded(&model, true);

    uint8_t state[20];
    CHECK_EQ(points_model_encode_state(&model, state), 20);
    CHECK_EQ(state[0], 1);                       // proto_ver
    CHECK_EQ(state[1], POINTS_BIND_NONE);
    CHECK_EQ(state[2] | (state[3] << 8) | (state[4] << 16) | (state[5] << 24), 300);
    CHECK_EQ(state[6] | (state[7] << 8) | (state[8] << 16) | (state[9] << 24), 300);
    CHECK_EQ(state[10] | (state[11] << 8) | (state[12] << 16) | (state[13] << 24), 1);
    CHECK_EQ(state[14] | (state[15] << 8), 3);
    CHECK_EQ(state[16], POINTS_ELEMENT_THUNDER);
    CHECK_EQ(state[17], POINTS_STAGE_EGG);
    CHECK_EQ(state[18] | (state[19] << 8), 0);

    points_record_t record = { .unix_ts = 0x11223344U, .delta = -7, .reason_id = 0x10,
                               .meta = 0xA1 };
    uint8_t history[12];
    CHECK_EQ(points_model_encode_history(&record, 0x01020304U, history), 12);
    CHECK_EQ(history[0], 0x04);
    CHECK_EQ(history[1], 0x03);
    CHECK_EQ(history[4], 0x44);
    CHECK_EQ(history[7], 0x11);
    CHECK_EQ((int16_t)(history[8] | (history[9] << 8)), -7);
    CHECK_EQ(history[10], 0x10);
    CHECK_EQ(history[11], 0xA1);
}

static void test_restore(void)
{
    points_model_t src, dst;
    points_model_init(&src);
    points_model_init(&dst);
    uint8_t slot = 0, role = 0;

    // 源卡:绑定妈妈,加分后选火系,喂到幼体 30 成长。
    // 新曲线下需 10 次蛋期(50 分)+ 6 次幼体(30 分)= 16 次 × 5 = 80 分。
    points_model_bind(&src, points_model_pin_hash("1234"), "妈妈", &slot, &role);
    points_model_add(&src, 1, 20, POINTS_REASON_HOMEWORK, 1700000001U, false);
    points_model_add(&src, 2, 130, POINTS_REASON_READING, 1700000002U, false);
    points_model_set_pet(&src, 101, POINTS_ELEMENT_FIRE);
    points_model_set_onboarded(&src, true);
    for (int i = 0; i < 16; i++) {
        CHECK_EQ(points_model_feed(&src, 1700000010U + (uint32_t)i, false), POINTS_OK);
    }
    CHECK_EQ(src.state.pet.stage, POINTS_STAGE_BABY);
    CHECK_EQ(src.state.pet.growth_xp, 30);

    // 目标卡:已绑定爸爸(恢复后应保留爸爸绑定)
    points_model_bind(&dst, points_model_pin_hash("5678"), "爸爸", &slot, &role);
    points_record_t records[POINTS_HISTORY_CAPACITY];
    uint32_t count = points_model_history_count(&src);
    for (uint32_t i = 0; i < count; i++) {
        uint32_t oldest = src.state.ledger.write_count - count;
        CHECK(points_model_history_get(&src, oldest + i, &records[i]));
    }

    points_restore_header_t hdr = {
        .total_points = src.state.ledger.total_points,
        .total_earned = src.state.ledger.total_earned,
        .write_count = src.state.ledger.write_count,
        .pet_id = src.state.pet.pet_id,
        .pet_element = src.state.pet.element,
        .pet_stage = src.state.pet.stage,
        .warmth = src.state.pet.warmth,
        .growth_xp = src.state.pet.growth_xp,
        .feed_count = src.state.pet.feed_count,
        .record_count = (uint16_t)count,
    };
    CHECK_EQ(points_model_restore(&dst, &hdr, records, 1700000100U, 50), POINTS_OK);
    CHECK_EQ(dst.state.ledger.total_points, src.state.ledger.total_points);
    CHECK_EQ(dst.state.ledger.write_count, 18);   // 2 笔加分 + 16 笔喂养
    CHECK_EQ(dst.state.pet.pet_id, 101);
    CHECK_EQ(dst.state.pet.stage, POINTS_STAGE_BABY);
    CHECK_EQ(dst.state.pet.warmth, POINTS_EGG_WARMTH_MAX);
    CHECK_EQ(dst.state.pet.growth_xp, 30);
    CHECK_EQ(points_model_parent_count(&dst), 1);
    CHECK_EQ(strcmp(dst.state.parents[0].name, "爸爸"), 0);
    CHECK_EQ(dst.state.clock_unix, 1700000100U);

    points_record_t rec;
    CHECK(points_model_history_get(&dst, 0, &rec));
    CHECK_EQ(rec.unix_ts, 1700000001U);
    CHECK_EQ(rec.delta, 20);
    CHECK(points_model_history_get(&dst, dst.state.ledger.write_count - 1U, &rec));
    CHECK_EQ(rec.reason_id, POINTS_REASON_FEED);

    // 非法恢复头拒绝且不破坏现有数据
    points_restore_header_t bad = hdr;
    bad.record_count = POINTS_HISTORY_CAPACITY + 1;
    CHECK_EQ(points_model_restore(&dst, &bad, records, 0, 50), POINTS_ERR_STATE);
    bad = hdr;
    bad.write_count = 1;
    CHECK_EQ(points_model_restore(&dst, &bad, records, 0, 50), POINTS_ERR_STATE);
    bad = hdr;
    bad.pet_stage = 9;
    CHECK_EQ(points_model_restore(&dst, &bad, records, 0, 50), POINTS_ERR_STATE);
    CHECK_EQ(dst.state.ledger.write_count, 18);
}

int main(void)
{
    test_crc_and_pin_hash();
    test_state_size();
    test_add_and_history();
    test_idempotent_add();
    test_ring_buffer();
    test_parents_and_lock();
    test_shared_pin_multi_device();
    test_bind_window();
    test_pet_growth();
    test_title_normalize();
    test_clock();
    test_restore();
    test_encode();

    if (g_failures == 0) {
        printf("test_points_model: PASS (%d checks)\n", g_checks);
        return 0;
    }
    printf("test_points_model: FAIL (%d/%d checks failed)\n", g_failures, g_checks);
    return 1;
}
