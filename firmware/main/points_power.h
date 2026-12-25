// points_power.h —— 积分卡深睡门禁与外设关闭顺序
#pragma once

#include <stdint.h>

#include "esp_err.h"

// flush 存档 → 配置 GPIO0 唤醒 → 关闭显示/音频/电量计 → 进入深睡。
// 存档未落盘或唤醒源配置失败时返回错误，不进入深睡；成功进入深睡后不返回。
// 调用方必须持有模型锁，确保 flush 期间没有新的异步存档入队。
esp_err_t points_power_enter_deep_sleep(uint32_t flush_timeout_ms, uint32_t idle_ms);
