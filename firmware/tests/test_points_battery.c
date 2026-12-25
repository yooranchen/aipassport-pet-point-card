#include <assert.h>
#include <stdbool.h>
#include <stdint.h>

#include "points_battery.h"

static points_battery_reading_t feed(points_battery_monitor_t *monitor,
                                     uint32_t now_ms, int soc_q8, int mv,
                                     bool high_load)
{
    return points_battery_monitor_update(monitor, now_ms, soc_q8, mv, high_load);
}

static void test_invalid_clears_charging(void)
{
    points_battery_monitor_t monitor;
    points_battery_monitor_init(&monitor);

    for (uint32_t i = 0; i < 50; i++) {
        uint32_t t = i * 2000U;
        int mv = 3800 + (int)i * 3;
        int soc_q8 = 40 * 256 + (int)i * 24;
        points_battery_reading_t r = feed(&monitor, t, soc_q8, mv, true);
        if (i == 49) {
            assert(r.soc == 44);
            assert(r.mv == mv);
            assert(r.charging);
        }
    }

    points_battery_reading_t invalid = feed(&monitor, 100000U, -1, 4000, true);
    assert(invalid.soc == -1);
    assert(invalid.soc_q8 == -1);
    assert(invalid.mv == 4000);
    assert(!invalid.charging);
    assert(invalid.charging_changed);
}

static void test_stable_battery_is_not_charging(void)
{
    points_battery_monitor_t monitor;
    points_battery_monitor_init(&monitor);

    for (uint32_t i = 0; i < 100; i++) {
        points_battery_reading_t r =
            feed(&monitor, i * 2000U, 50 * 256, 4000, true);
        assert(!r.charging);
    }
}

static void test_rising_battery_infers_charging_and_times_out(void)
{
    points_battery_monitor_t monitor;
    points_battery_monitor_init(&monitor);

    uint32_t t = 0;
    for (uint32_t i = 0; i < 30; i++, t += 2000U) {
        points_battery_reading_t r = feed(&monitor, t, 40 * 256, 3800, true);
        assert(!r.charging);
    }

    int mv = 3800;
    int soc_q8 = 40 * 256;
    bool saw_charging = false;
    for (uint32_t i = 0; i < 40; i++, t += 2000U) {
        mv += 3;
        soc_q8 += 24;
        points_battery_reading_t r = feed(&monitor, t, soc_q8, mv, true);
        if (r.charging) saw_charging = true;
    }
    assert(saw_charging);

    // 充满后趋势停住:再保持 3 分钟,推断电量应退出充电态。
    for (uint32_t i = 0; i < 90; i++, t += 2000U) {
        points_battery_reading_t r = feed(&monitor, t, soc_q8, mv, true);
        if (i == 89) assert(!r.charging);
    }
}

static void test_backlight_rebound_is_not_charging(void)
{
    points_battery_monitor_t monitor;
    points_battery_monitor_init(&monitor);

    uint32_t t = 0;
    for (uint32_t i = 0; i < 60; i++, t += 2000U) {
        assert(!feed(&monitor, t, 60 * 256, 4000, true).charging);
    }

    // 熄屏时电压自然回弹 30 mV;不同负载状态不能互相比较。
    for (uint32_t i = 0; i < 40; i++, t += 2000U) {
        assert(!feed(&monitor, t, 60 * 256, 4030, false).charging);
    }
}

static void test_soc_only_rise_is_charging(void)
{
    points_battery_monitor_t monitor;
    points_battery_monitor_init(&monitor);

    bool saw_charging = false;
    for (uint32_t i = 0; i < 60; i++) {
        uint32_t t = i * 2000U;
        int soc_q8 = 30 * 256 + (int)i * 24;   // 每 2 s 增加约 0.094%
        points_battery_reading_t r = feed(&monitor, t, soc_q8, 3900, false);
        if (r.charging) saw_charging = true;
    }
    assert(saw_charging);
}

static void test_soc_rise_with_voltage_drop_is_not_charging(void)
{
    points_battery_monitor_t monitor;
    points_battery_monitor_init(&monitor);

    uint32_t t = 0;
    for (uint32_t i = 0; i < 60; i++, t += 2000U) {
        assert(!feed(&monitor, t, 50 * 256, 4000, true).charging);
    }

    // 电压整体下跌 8 mV,但尚未达到 12 mV 的清除阈值;只有 SOC 在上升。
    // 这不能单独触发充电图标,否则会把放电过程中的电量计抖动误判成充电。
    for (uint32_t i = 0; i < 8; i++, t += 2000U) {
        int soc_q8 = 50 * 256 + (int)i * 64;
        points_battery_reading_t r = feed(&monitor, t, soc_q8, 3992, true);
        assert(!r.charging);
    }
}

static void test_monotonic_clock_wrap(void)
{
    points_battery_monitor_t monitor;
    points_battery_monitor_init(&monitor);

    uint32_t t = UINT32_MAX - 60000U;
    bool saw_charging = false;
    for (uint32_t i = 0; i < 90; i++, t += 2000U) {
        int mv = 3900 + (int)i * 2;
        int soc_q8 = 50 * 256 + (int)i * 16;
        if (feed(&monitor, t, soc_q8, mv, true).charging) saw_charging = true;
    }
    assert(saw_charging);
}

int main(void)
{
    test_invalid_clears_charging();
    test_stable_battery_is_not_charging();
    test_rising_battery_infers_charging_and_times_out();
    test_backlight_rebound_is_not_charging();
    test_soc_only_rise_is_charging();
    test_soc_rise_with_voltage_drop_is_not_charging();
    test_monotonic_clock_wrap();
    return 0;
}
