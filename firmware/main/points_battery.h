// points_battery.h —— 电量采样与充电趋势推断(纯 C,可主机测试)
//
// CW2017 只给电压和 SOC,板上没有接到 MCU 的 charger CHRG 引脚。
// 本模块把 2 秒采样历史按"背光开/关"分组比较:只有同负载下电压或
// 0.5% 步进 SOC 持续上升,才推断为"正在充电",避免把熄屏后的电压回弹当成充电。
// 这是 UI 趋势推断,不是硬件充电真值。
#pragma once

#include <stdbool.h>
#include <stdint.h>

#define POINTS_BATTERY_HISTORY 64U

typedef struct {
    uint32_t at_ms;
    int16_t mv;
    uint16_t soc_q8;       // SOC × 256,主机下用 1/256% 精度看趋势
    uint8_t high_load;     // 采样时背光是否点亮
} points_battery_sample_t;

typedef struct {
    points_battery_sample_t history[POINTS_BATTERY_HISTORY];
    uint8_t head;
    uint8_t count;
    uint32_t last_ms;
    uint32_t last_rise_ms;
    bool has_last;
    bool charging;
} points_battery_monitor_t;

typedef struct {
    int soc;               // 0..100;不可用为 -1
    int soc_q8;            // 0..25600;不可用为 -1
    int mv;                // 电池电压 mV;不可用为 -1
    bool charging;         // 趋势推断值,非硬件充电状态
    bool charging_changed;
} points_battery_reading_t;

void points_battery_monitor_init(points_battery_monitor_t *monitor);

// 追加一次采样。建议每 2 秒调用一次;now_ms 为单调毫秒(允许 32 位回绕)。
// soc_q8/mv 任一越界时会清空趋势历史并把充电状态降级为 false。
points_battery_reading_t points_battery_monitor_update(
    points_battery_monitor_t *monitor, uint32_t now_ms, int soc_q8, int mv,
    bool high_load);
