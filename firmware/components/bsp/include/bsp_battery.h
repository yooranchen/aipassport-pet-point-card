// components/bsp/include/bsp_battery.h
// CellWise CW2017 电量计:I2C 0x63,与 ES8311 共用总线。
// BSP 写入自定义电池 profile,芯片直接给 SOC%,无需外部分压电阻与查表。
#pragma once

#include "esp_err.h"

// 初始化。内部会调 bsp_i2c_init()(幂等)。
// 芯片不应答时返回 ESP_ERR_NOT_FOUND —— 上层可据此在 UI 上标记该项不可用。
esp_err_t bsp_battery_init(void);

// 剩余电量百分比 0..100;读失败返回 -1。
int bsp_battery_soc(void);

// SOC × 256(0x04 整数% + 0x05 的 1/256%);0..25600,读失败或越界返回 -1。
// 供上层做小幅变化趋势判断,不要拿它当硬件充电检测。
int bsp_battery_soc_q8(void);

// 电池电压 mV;读失败返回 -1。
int bsp_battery_mv(void);

// 让 CW2017 进入睡眠态(CONFIG 0x30 重启后写 0xF0)，供深睡前关闭电量计。
// 未初始化返回 ESP_ERR_INVALID_STATE；寄存器写入失败返回 ESP_FAIL。
esp_err_t bsp_battery_sleep(void);
