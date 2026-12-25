#include "points_battery.h"

#include <stddef.h>
#include <string.h>

// 2 s × 64 = 128 s 历史。比较最近 8 s 与 20..60 s 前同一背光状态的样本,
// 既能在插电后约 20~30 s 给出反馈,又不会把一次熄屏或开屏的电压跳变当成趋势。
#define RECENT_WINDOW_MS       8000U
#define BASELINE_MIN_AGE_MS    20000U
#define BASELINE_MAX_AGE_MS    60000U
#define MIN_RECENT_SAMPLES     2U
#define MIN_BASELINE_SAMPLES   3U
#define MAX_SAMPLE_GAP_MS      30000U

#define RISE_MIN_MV            8
#define RISE_MIN_SOC_Q8        128       // 0.5%
#define DROP_MIN_MV            12
#define DROP_MIN_SOC_Q8        64        // 0.25%
#define RISE_EVIDENCE_FRESH_MS 30000U

#define SOC_MAX_Q8             (100 * 256)
#define CELL_MIN_MV            2500
#define CELL_MAX_MV            4500

static void clear_history(points_battery_monitor_t *monitor)
{
    monitor->head = 0;
    monitor->count = 0;
    monitor->has_last = false;
}

static void append_sample(points_battery_monitor_t *monitor, uint32_t now_ms,
                          int soc_q8, int mv, bool high_load)
{
    points_battery_sample_t sample = {
        .at_ms = now_ms,
        .mv = (int16_t)mv,
        .soc_q8 = (uint16_t)soc_q8,
        .high_load = high_load ? 1U : 0U,
    };

    if (monitor->count < POINTS_BATTERY_HISTORY) {
        uint8_t tail = (uint8_t)((monitor->head + monitor->count) %
                                 POINTS_BATTERY_HISTORY);
        monitor->history[tail] = sample;
        monitor->count++;
    } else {
        monitor->history[monitor->head] = sample;
        monitor->head = (uint8_t)((monitor->head + 1U) % POINTS_BATTERY_HISTORY);
    }
    monitor->last_ms = now_ms;
    monitor->has_last = true;
}

static points_battery_reading_t make_reading(int soc_q8, int mv, bool old_charging,
                                             bool new_charging)
{
    points_battery_reading_t reading = {
        .soc = soc_q8 >= 0 ? soc_q8 / 256 : -1,
        .soc_q8 = soc_q8,
        .mv = mv,
        .charging = new_charging,
        .charging_changed = old_charging != new_charging,
    };
    return reading;
}

void points_battery_monitor_init(points_battery_monitor_t *monitor)
{
    if (monitor != NULL) memset(monitor, 0, sizeof(*monitor));
}

points_battery_reading_t points_battery_monitor_update(
    points_battery_monitor_t *monitor, uint32_t now_ms, int soc_q8, int mv,
    bool high_load)
{
    if (monitor == NULL) {
        return make_reading(-1, -1, false, false);
    }

    const bool soc_ok = soc_q8 >= 0 && soc_q8 <= SOC_MAX_Q8;
    const bool mv_ok = mv >= CELL_MIN_MV && mv <= CELL_MAX_MV;
    if (!soc_ok || !mv_ok) {
        bool was_charging = monitor->charging;
        clear_history(monitor);
        monitor->charging = false;
        return make_reading(soc_ok ? soc_q8 : -1, mv_ok ? mv : -1, was_charging,
                            false);
    }

    bool was_charging = monitor->charging;
    if (monitor->has_last) {
        int32_t gap = (int32_t)(now_ms - monitor->last_ms);
        if (gap < 0 || (uint32_t)gap > MAX_SAMPLE_GAP_MS) {
            clear_history(monitor);
            monitor->charging = false;
        }
    }

    append_sample(monitor, now_ms, soc_q8, mv, high_load);

    int recent_mv_sum = 0;
    int recent_soc_sum = 0;
    int baseline_mv_sum = 0;
    int baseline_soc_sum = 0;
    int recent_count = 0;
    int baseline_count = 0;

    for (uint8_t i = 0; i < monitor->count; i++) {
        const points_battery_sample_t *sample =
            &monitor->history[(monitor->head + i) % POINTS_BATTERY_HISTORY];
        if (sample->high_load != (high_load ? 1U : 0U)) continue;

        uint32_t age_ms = (uint32_t)(now_ms - sample->at_ms);
        if (age_ms <= RECENT_WINDOW_MS) {
            recent_mv_sum += sample->mv;
            recent_soc_sum += sample->soc_q8;
            recent_count++;
        } else if (age_ms >= BASELINE_MIN_AGE_MS &&
                   age_ms <= BASELINE_MAX_AGE_MS) {
            baseline_mv_sum += sample->mv;
            baseline_soc_sum += sample->soc_q8;
            baseline_count++;
        }
    }

    bool rise = false;
    bool drop = false;
    if (recent_count >= (int)MIN_RECENT_SAMPLES &&
        baseline_count >= (int)MIN_BASELINE_SAMPLES) {
        int recent_mv = recent_mv_sum / recent_count;
        int recent_soc = recent_soc_sum / recent_count;
        int baseline_mv = baseline_mv_sum / baseline_count;
        int baseline_soc = baseline_soc_sum / baseline_count;
        int delta_mv = recent_mv - baseline_mv;
        int delta_soc = recent_soc - baseline_soc;

        rise = (delta_mv >= RISE_MIN_MV) ||
               (delta_soc >= RISE_MIN_SOC_Q8 && delta_mv >= -4);
        drop = delta_mv <= -DROP_MIN_MV || delta_soc <= -DROP_MIN_SOC_Q8;
    }

    if (drop && !rise) {
        monitor->charging = false;
    } else if (rise) {
        monitor->charging = true;
        monitor->last_rise_ms = now_ms;
    } else if (monitor->charging &&
               (uint32_t)(now_ms - monitor->last_rise_ms) >=
                   RISE_EVIDENCE_FRESH_MS) {
        monitor->charging = false;
    }

    return make_reading(soc_q8, mv, was_charging, monitor->charging);
}
