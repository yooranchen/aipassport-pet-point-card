// points_view.h —— 主页/流水/菜单/资料四个界面(全部在 LVGL 任务里操作)
//
// 界面只负责"把字符串和像素画出来",不读模型、不碰存储 —— 数据由 points_app 组装。
#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "lvgl.h"

#define POINTS_VIEW_PET_PX 144
// 宠物素材实际占用的显示边长:144 缓冲里只画中间 108px,四周是纸面留白。
// 主页/宠物页的 image 控件都按这个尺寸摆,避免透明边压到下面的数字。
#define POINTS_VIEW_PET_DRAW 108

// 建屏。必须在持有 LVGL 锁时调用。
void points_view_init(void);
void points_view_show_main(void);
void points_view_show_list(void);
void points_view_show_info(void);
void points_view_show_pet(void);
// 扫码下载页:展示蒲公英安装页二维码与短链。
void points_view_show_app(void);
void points_view_set_app_qr(const char *url);

// 左上角标题(空串/NULL 由调用方决定是否回退,这里直接显示传入文本)。
void points_view_set_title(const char *title);

// 宠物页:形态名、进度文案(如 "温暖 20/50"/"成长 60/100")、进度条百分比 0..100。
void points_view_set_pet_page(const char *form, const char *progress, uint8_t percent);
// 宠物页顶部小字:如「第 2/4 只 · 空槽」。
void points_view_set_pet_slot(const char *text);

// 宠物像素缓冲(144×144,RGB565)。直接往里写,再调 points_view_pet_dirty()。
uint16_t *points_view_pet_buffer(void);
void points_view_pet_dirty(void);

void points_view_set_points(int32_t total);
void points_view_set_hint(const char *text);

// 顶部电池:-1 = 读不到电量(空心框),0..100 = 百分比。
// charging 为趋势推断值;为 true 时在电池内叠加像素闪电图标。
void points_view_set_battery(int percent, bool charging);

// 主页绿色事件胶囊;text 为 NULL 或空串时隐藏。
void points_view_set_latest_event(const char *text);

// 手机连接状态:true 时主页右上角显示绿色「已连接」小牌。
void points_view_set_link(bool connected);

// 通用列表页(流水/菜单/选蛋共用)
void points_view_set_list_title(const char *title);
void points_view_set_list_rows(const char *const *rows, uint8_t count, uint8_t selected);
void points_view_set_list_hint(const char *hint);

void points_view_set_info_text(const char *text);

// 浮层提示;ms <= 0 表示常驻(由调用方关闭)
void points_view_toast(const char *text, uint32_t ms);
void points_view_toast_hide(void);
