// fap_screenshot.h —— USB 串口截屏服务(FAP_SCREENSHOT_V1)
//
// 协议:主机发 ASCII 行 "FAP_SCREENSHOT_V1\n"，
// 设备回 "FAP_SCREENSHOT_V1 <w> <h> RGB565LE <bytes>\n" + 紧排 RGB565LE 像素。
//
// 本固件没有 PSRAM/LVGL 整屏缓冲，因此不做整屏快照，而是复用 LVGL 局部刷新
// 的分块(20 行/块)边刷新边发送；内存开销只有串口环缓冲。
#pragma once

#include <stdint.h>

#include "lvgl.h"

// 启动截屏服务。必须在 LVGL 显示初始化完成后调用；失败只记日志，不影响主程序。
void fap_screenshot_start(void);

// 由显示 flush 回调在每个刷新块送屏前调用(截屏激活时复制原始 RGB565LE 像素)。
void fap_screenshot_before_flush(const lv_area_t *area, const uint8_t *px_map);