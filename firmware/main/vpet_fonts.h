// vpet_fonts.h —— 界面字体
//
// vpet_font_16 是子集字库:ASCII 可见区 + main/ 源码字符串里真正用到的字符
// + tools/vpet_font_charset.txt 里的《通用规范汉字表》BMP 字集(约 7900 字,
// 保证家长自定义的卡片标题/姓名用字不缺字),4bpp,位图约 0.95 MB 直接嵌进固件。
// 注意 LVGL 默认 bitmap_index 只有 20 位(位图上限 1 MB),再加字前先看
// tools/build_vpet_font.py 的校验;源字体为 Noto Sans SC(OFL 1.1)。
// 重新生成:./tools/build_vpet_font.sh
#pragma once

#include "lvgl.h"

LV_FONT_DECLARE(vpet_font_16);

#define VPET_FONT (&vpet_font_16)
