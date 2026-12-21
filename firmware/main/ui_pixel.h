#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "lvgl.h"

// 纸面像素主题(配色从 card-screen-design-v1.png 右侧设计稿采样)
#define UI_PAPER       0xFAF0DE   // 纸面底色
#define UI_PAPER_DARK  0xF2E4CB   // 纸面暗部/内框
#define UI_INK         0x46251A   // 深棕文字/描边
#define UI_DASH        0xC9A882   // 虚线框
#define UI_CAPSULE     0xA8D060   // 事件胶囊绿
#define UI_CAPSULE_DK  0x7FA83C   // 胶囊描边绿
#define UI_CAPSULE_INK 0x35601C   // 胶囊正向文字深绿
#define UI_BATTERY     0x4CAF50   // 电池绿
#define UI_STAR        0xFFD34D   // 星星黄
#define UI_DANGER      0xC8463A   // 扣分/低电量红
#define UI_HINT        0x9A8266   // 底部提示灰棕
#define UI_SHADOW      0xE3D1B4   // 面板硬阴影(暖棕)

lv_obj_t *ui_pixel_screen_create(const char *title);
lv_obj_t *ui_pixel_panel_create(lv_obj_t *parent, int x, int y, int w, int h,
                                uint32_t color);
// 面板与它的硬像素阴影一起显隐(阴影是兄弟节点,单独隐藏面板会留下阴影)。
void ui_pixel_panel_set_hidden(lv_obj_t *panel, bool hidden);
lv_obj_t *ui_pixel_label(lv_obj_t *parent, const char *text,
                         const lv_font_t *font, uint32_t color);

// 无圆角、无边框、无内边距的纯色像素块。
lv_obj_t *ui_pixel_rect(lv_obj_t *parent, int x, int y, int w, int h,
                        uint32_t color);

// 5×7 点阵大数字。number_box 是透明容器,ui_pixel_number_set() 会清空后
// 按整数倍像素重建,数字在容器内水平居中、顶部对齐。
lv_obj_t *ui_pixel_number_box(lv_obj_t *parent, int x, int y, int w, int h);
void ui_pixel_number_set(lv_obj_t *box, int32_t value, int scale,
                         uint32_t color);
// 按可用宽高选择最大整数放大倍数(常规 1~3 位时为 10,字高 70px)。
int ui_pixel_number_fit_scale(int32_t value, int max_w, int max_h);
// n 位数字在 scale 下的总宽(每字 5 列,字间空 1 列)。
int ui_pixel_number_width(uint8_t digits, int scale);

// 7×7 小像素星(带右下硬阴影),尺寸 7*scale。
lv_obj_t *ui_pixel_star_create(lv_obj_t *parent, int x, int y, int scale);
