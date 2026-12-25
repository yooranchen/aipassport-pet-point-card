#include "points_view.h"

#include <stdio.h>
#include <string.h>

#include "ui_pixel.h"
#include "vpet_fonts.h"

// ------------------------------------------------------------------ 主页坐标
// 240×320,自上而下:标题/电池(y~10) → 虚线框(34..314) → 宠物 → 大分数 →
// 事件胶囊 → 分隔虚线 → 底部提示。
#define HEADER_TITLE_X 12
#define HEADER_TITLE_Y 9

#define FRAME_X        9
#define FRAME_Y        34
#define FRAME_W        222
#define FRAME_H        280     // 底边 y=314
#define FRAME_DASH     6
#define FRAME_GAP      4

#define SEP_Y          283     // 提示区上方的分隔虚线

// 108 宽的控件要水平居中: (240-108)/2 = 66。
// 旧值 54 会让中心落在 108,比屏幕中心 120 偏左 12px。
#define PET_X          66
#define PET_Y          34      // 108px 图 → 底部 142,与分数(y=150)留 8px 间隙

#define SCORE_Y        150     // 5×7 数字 ×10 = 70px 高,底部 220
#define SCORE_H        70
#define SCORE_MAX_W    186     // 给右下角「分」字预留位置
#define FEN_FONT_H     16

#define CAPSULE_X      25
#define CAPSULE_Y      238
#define CAPSULE_W      190
#define CAPSULE_H      34

// 连上手机后显示在虚线框内右上角的「已连接」小牌。
// 108px 宠物居中后右边缘最远到 x≈165(7 只宠物 × 4 形态 × 6 帧实测),
// 所以小牌从 170 起,不压住宠物像素。
#define LINK_X         170
#define LINK_Y         36
#define LINK_W         56
#define LINK_H         24

#define HINT_Y         292

#define LIST_ROWS      6

// 宠物页:大纸面面板 (FRAME_X,FRAME_Y,FRAME_W×FRAME_H),以下坐标相对面板内容区
// (3 px 描边 + pad 0,内容区约 216×274)。
#define PET_IMG_X       36
#define PET_IMG_Y       2
#define PET_FORM_Y      148
#define PET_BAR_X       32
#define PET_BAR_Y       174
#define PET_BAR_W       152
#define PET_BAR_H       12
#define PET_PROGRESS_Y  192
#define PET_HINT_Y      226
#define PET_SLOT_Y      8      // 面板顶部的「第 N/4 只 · 出战/空槽」小字

#define TITLE_MAX_W     187

// 扫码下载页:整块纸面面板(与列表/资料页同一视觉语言)。
// 面板内容区 = 220-6(描边)-14(pad) = 200 宽 × 216-6-14 = 196 高。
// 145 = 29 模块(URL 为 31 B,ECC M 下是 QR v3) × 5 px 整数倍;
// 外面再垫 156×156 纯白底并留出纸面边距,扫码静区足够。
#define APP_PANEL_X     10
#define APP_PANEL_Y     52
#define APP_PANEL_W     220
#define APP_PANEL_H     216
#define APP_QR_SIZE     145
#define APP_QR_X        27
#define APP_QR_Y        25

static lv_obj_t *s_screen;
static lv_obj_t *s_main;
static lv_obj_t *s_list;
static lv_obj_t *s_info;
static lv_obj_t *s_pet_page;
static lv_obj_t *s_app_page;
static lv_obj_t *s_app_qr;

static lv_obj_t *s_title_label;
static lv_obj_t *s_pet_img;
static lv_obj_t *s_pet_page_img;
static lv_obj_t *s_pet_form;
static lv_obj_t *s_pet_bar_fill;
static lv_obj_t *s_pet_progress;
static lv_obj_t *s_pet_slot;
static lv_obj_t *s_score_box;
static lv_obj_t *s_fen_label;
static lv_obj_t *s_hint_label;

static lv_obj_t *s_bat_body;
static lv_obj_t *s_bat_fill;
static lv_obj_t *s_bat_charging;

static lv_obj_t *s_capsule;
static lv_obj_t *s_event_label;

static lv_obj_t *s_link_badge;

static lv_obj_t *s_list_title;
static lv_obj_t *s_list_hint;
static lv_obj_t *s_list_rows[LIST_ROWS];

static lv_obj_t *s_info_text;

static lv_obj_t *s_toast_panel;
static lv_obj_t *s_toast_label;
static lv_timer_t *s_toast_timer;

static uint16_t s_pixels[POINTS_VIEW_PET_PX * POINTS_VIEW_PET_PX];
static lv_image_dsc_t s_pet_dsc;

// ------------------------------------------------------------------ 小部件

static void toast_timeout(lv_timer_t *timer)
{
    (void)timer;
    points_view_toast_hide();
}

// 虚线用 LVGL 原生 line 的 dash 样式画:一条边只有 1 个对象。
// 早期实现给每段虚线都建一个对象(主页 ~200 个),会耗尽 24 KB 的 LVGL 内存池。
static lv_obj_t *dash_line(lv_obj_t *parent, const lv_point_precise_t pts[2])
{
    lv_obj_t *line = lv_line_create(parent);
    lv_line_set_points(line, pts, 2);
    lv_obj_set_style_line_width(line, 2, 0);
    lv_obj_set_style_line_color(line, lv_color_hex(UI_DASH), 0);
    lv_obj_set_style_line_dash_width(line, FRAME_DASH, 0);
    lv_obj_set_style_line_dash_gap(line, FRAME_GAP, 0);
    lv_obj_set_style_line_rounded(line, false, 0);
    return line;
}

// 四角的阶梯状像素点缀(沿对角线排三个 2×2 小块)
static void corner_ornament(lv_obj_t *parent, int cx, int cy, int dx, int dy)
{
    for (int k = 0; k < 3; k++) {
        int bx = (dx > 0) ? cx + 1 + k * 4 : cx - 3 - k * 4;
        int by = (dy > 0) ? cy + 1 + k * 4 : cy - 3 - k * 4;
        ui_pixel_rect(parent, bx, by, 2, 2, UI_DASH);
    }
}

static void build_dashed_frame(lv_obj_t *parent)
{
    const int right = FRAME_X + FRAME_W;
    const int bottom = FRAME_Y + FRAME_H;

    // 四条边都在角上留出装饰块的位置。
    static const lv_point_precise_t top[] = {
        { FRAME_X + 14, FRAME_Y }, { right - 14, FRAME_Y } };
    static const lv_point_precise_t bottom_pts[] = {
        { FRAME_X + 14, bottom - 1 }, { right - 14, bottom - 1 } };
    static const lv_point_precise_t left[] = {
        { FRAME_X + 1, FRAME_Y + 14 }, { FRAME_X + 1, bottom - 14 } };
    static const lv_point_precise_t right_pts[] = {
        { right - 1, FRAME_Y + 14 }, { right - 1, bottom - 14 } };
    dash_line(parent, top);
    dash_line(parent, bottom_pts);
    dash_line(parent, left);
    dash_line(parent, right_pts);

    corner_ornament(parent, FRAME_X, FRAME_Y, +1, +1);
    corner_ornament(parent, right, FRAME_Y, -1, +1);
    corner_ornament(parent, FRAME_X, bottom, +1, -1);
    corner_ornament(parent, right, bottom, -1, -1);

    // 底部提示区上方的分隔虚线。
    static const lv_point_precise_t sep[] = {
        { 28, SEP_Y + 1 }, { 240 - 28, SEP_Y + 1 } };
    dash_line(parent, sep);
    ui_pixel_rect(parent, 20, SEP_Y, 3, 3, UI_DASH);
    ui_pixel_rect(parent, 217, SEP_Y, 3, 3, UI_DASH);
}

static void draw_battery_bolt(lv_event_t *e);

static void build_battery(lv_obj_t *parent)
{
    // 右上角电池:2px 深棕描边 + 右侧小凸点 + 内部电量填充。
    s_bat_body = lv_obj_create(parent);
    lv_obj_remove_flag(s_bat_body, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_pos(s_bat_body, 199, 11);
    lv_obj_set_size(s_bat_body, 26, 14);
    lv_obj_set_style_radius(s_bat_body, 2, 0);
    lv_obj_set_style_border_color(s_bat_body, lv_color_hex(UI_INK), 0);
    lv_obj_set_style_border_width(s_bat_body, 2, 0);
    lv_obj_set_style_bg_color(s_bat_body, lv_color_hex(UI_PAPER), 0);
    lv_obj_set_style_pad_all(s_bat_body, 0, 0);

    ui_pixel_rect(parent, 226, 15, 2, 6, UI_INK);  // 电池正极凸点

    s_bat_fill = ui_pixel_rect(s_bat_body, 2, 2, 20, 8, UI_BATTERY);

    // 充电图标:透明容器 + 绘制回调,避免为了 5 段像素块创建多组 LVGL 对象。
    s_bat_charging = lv_obj_create(s_bat_body);
    lv_obj_remove_flag(s_bat_charging, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_size(s_bat_charging, 9, 10);
    lv_obj_center(s_bat_charging);
    lv_obj_set_style_bg_opa(s_bat_charging, LV_OPA_TRANSP, 0);
    lv_obj_set_style_border_width(s_bat_charging, 0, 0);
    lv_obj_set_style_pad_all(s_bat_charging, 0, 0);
    lv_obj_add_event_cb(s_bat_charging, draw_battery_bolt, LV_EVENT_DRAW_MAIN, NULL);
    lv_obj_add_flag(s_bat_charging, LV_OBJ_FLAG_HIDDEN);
}

static void draw_battery_bolt(lv_event_t *e)
{
    if (lv_event_get_code(e) != LV_EVENT_DRAW_MAIN) return;
    lv_obj_t *obj = lv_event_get_target(e);
    lv_layer_t *layer = lv_event_get_layer(e);
    if (layer == NULL) return;

    static const lv_area_t segments[] = {
        { 3, 0, 5, 2 },
        { 1, 2, 4, 3 },
        { 2, 4, 6, 5 },
        { 4, 5, 6, 7 },
        { 1, 7, 3, 8 },
    };
    lv_area_t coords;
    lv_obj_get_coords(obj, &coords);

    lv_draw_rect_dsc_t shadow;
    lv_draw_rect_dsc_init(&shadow);
    shadow.bg_color = lv_color_hex(UI_INK);
    shadow.bg_opa = LV_OPA_COVER;
    shadow.border_width = 0;
    shadow.radius = 0;

    lv_draw_rect_dsc_t bolt;
    lv_draw_rect_dsc_init(&bolt);
    bolt.bg_color = lv_color_hex(UI_STAR);
    bolt.bg_opa = LV_OPA_COVER;
    bolt.border_width = 0;
    bolt.radius = 0;

    for (size_t i = 0; i < sizeof(segments) / sizeof(segments[0]); i++) {
        lv_area_t a = {
            coords.x1 + segments[i].x1 + 1,
            coords.y1 + segments[i].y1 + 1,
            coords.x1 + segments[i].x2 + 1,
            coords.y1 + segments[i].y2 + 1,
        };
        lv_draw_rect(layer, &shadow, &a);
    }
    for (size_t i = 0; i < sizeof(segments) / sizeof(segments[0]); i++) {
        lv_area_t a = {
            coords.x1 + segments[i].x1,
            coords.y1 + segments[i].y1,
            coords.x1 + segments[i].x2,
            coords.y1 + segments[i].y2,
        };
        lv_draw_rect(layer, &bolt, &a);
    }
}

static void build_capsule(lv_obj_t *parent)
{
    s_capsule = lv_obj_create(parent);
    lv_obj_remove_flag(s_capsule, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_pos(s_capsule, CAPSULE_X, CAPSULE_Y);
    lv_obj_set_size(s_capsule, CAPSULE_W, CAPSULE_H);
    lv_obj_set_style_bg_opa(s_capsule, LV_OPA_TRANSP, 0);
    lv_obj_set_style_border_width(s_capsule, 0, 0);
    lv_obj_set_style_pad_all(s_capsule, 0, 0);

    // 硬阴影(组内子节点,随胶囊一起显隐,不会变成遗留的兄弟阴影)。
    lv_obj_t *shadow = ui_pixel_rect(s_capsule, 18, 5, 158, 30, UI_CAPSULE_DK);
    lv_obj_set_style_radius(shadow, 10, 0);

    lv_obj_t *pill = ui_pixel_rect(s_capsule, 16, 2, 158, 30, UI_CAPSULE);
    lv_obj_set_style_radius(pill, 10, 0);
    lv_obj_set_style_border_color(pill, lv_color_hex(UI_CAPSULE_DK), 0);
    lv_obj_set_style_border_width(pill, 3, 0);

    ui_pixel_star_create(s_capsule, 2, 10, 2);
    ui_pixel_star_create(s_capsule, CAPSULE_W - 16, 10, 2);

    s_event_label = ui_pixel_label(pill, "", VPET_FONT, UI_CAPSULE_INK);
    lv_obj_set_width(s_event_label, 158 - 6);
    lv_obj_set_style_text_align(s_event_label, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_center(s_event_label);

    lv_obj_add_flag(s_capsule, LV_OBJ_FLAG_HIDDEN);
}

static void build_link_badge(lv_obj_t *parent)
{
    s_link_badge = lv_obj_create(parent);
    lv_obj_remove_flag(s_link_badge, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_pos(s_link_badge, LINK_X, LINK_Y);
    lv_obj_set_size(s_link_badge, LINK_W, LINK_H);
    lv_obj_set_style_radius(s_link_badge, 7, 0);
    lv_obj_set_style_border_color(s_link_badge, lv_color_hex(UI_CAPSULE_DK), 0);
    lv_obj_set_style_border_width(s_link_badge, 2, 0);
    lv_obj_set_style_bg_color(s_link_badge, lv_color_hex(UI_CAPSULE), 0);
    lv_obj_set_style_pad_all(s_link_badge, 0, 0);

    lv_obj_t *label = ui_pixel_label(s_link_badge, "已连接", VPET_FONT, UI_CAPSULE_INK);
    lv_obj_center(label);
    lv_obj_add_flag(s_link_badge, LV_OBJ_FLAG_HIDDEN);
}

// ------------------------------------------------------------------ 初始化

void points_view_init(void)
{
    s_screen = ui_pixel_screen_create("");

    // 顶部公共标题(列表/资料/宠物页也保留);文案由 points_app 从宠物册下发。
    s_title_label = ui_pixel_label(s_screen, "我的积分卡", VPET_FONT, UI_INK);
    lv_obj_set_pos(s_title_label, HEADER_TITLE_X, HEADER_TITLE_Y);
    build_battery(s_screen);

    // --- 主页 ---
    s_main = lv_obj_create(s_screen);
    lv_obj_remove_flag(s_main, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_pos(s_main, 0, 0);
    lv_obj_set_size(s_main, 240, 320);
    lv_obj_set_style_bg_opa(s_main, LV_OPA_TRANSP, 0);
    lv_obj_set_style_border_width(s_main, 0, 0);
    lv_obj_set_style_pad_all(s_main, 0, 0);

    build_dashed_frame(s_main);

    // 144 的缓冲里宠物只占中间 108px(见 render_pet),显示框也按 108 摆,
    // 否则 144 高的透明边会压到下方大数字上。
    s_pet_img = lv_image_create(s_main);
    lv_obj_set_pos(s_pet_img, PET_X, PET_Y);
    lv_obj_set_size(s_pet_img, POINTS_VIEW_PET_DRAW, POINTS_VIEW_PET_DRAW);

    s_score_box = ui_pixel_number_box(s_main, 0, SCORE_Y, 240, SCORE_H);

    s_fen_label = ui_pixel_label(s_main, "分", VPET_FONT, UI_INK);
    lv_obj_set_pos(s_fen_label, 200, SCORE_Y + SCORE_H - FEN_FONT_H);

    build_capsule(s_main);
    build_link_badge(s_main);

    s_hint_label = ui_pixel_label(s_main, "", VPET_FONT, UI_HINT);
    lv_obj_set_pos(s_hint_label, 0, HINT_Y);
    lv_obj_set_width(s_hint_label, 240);
    lv_obj_set_style_text_align(s_hint_label, LV_TEXT_ALIGN_CENTER, 0);

    // --- 列表页(流水/菜单/选蛋共用,只换纸面配色,不重排) ---
    s_list = ui_pixel_panel_create(s_screen, 10, 52, 220, 216, UI_PAPER);
    lv_obj_set_style_pad_all(s_list, 8, 0);

    s_list_title = ui_pixel_label(s_list, "", VPET_FONT, UI_INK);
    lv_obj_set_pos(s_list_title, 4, 2);

    for (uint8_t i = 0; i < LIST_ROWS; i++) {
        s_list_rows[i] = ui_pixel_label(s_list, "", VPET_FONT, UI_INK);
        lv_obj_set_pos(s_list_rows[i], 6, 30 + (int)i * 28);
        lv_obj_set_width(s_list_rows[i], 190);
        lv_obj_set_style_radius(s_list_rows[i], 0, 0);
        lv_obj_set_style_pad_all(s_list_rows[i], 2, 0);
        lv_obj_set_style_bg_opa(s_list_rows[i], LV_OPA_TRANSP, 0);
        lv_obj_add_flag(s_list_rows[i], LV_OBJ_FLAG_HIDDEN);
    }

    s_list_hint = ui_pixel_label(s_screen, "", VPET_FONT, UI_HINT);
    lv_obj_set_pos(s_list_hint, 0, 272);
    lv_obj_set_width(s_list_hint, 240);
    lv_obj_set_style_text_align(s_list_hint, LV_TEXT_ALIGN_CENTER, 0);

    // --- 资料页 ---
    s_info = ui_pixel_panel_create(s_screen, 14, 52, 212, 216, UI_PAPER);
    lv_obj_set_style_pad_all(s_info, 8, 0);
    s_info_text = ui_pixel_label(s_info, "", VPET_FONT, UI_INK);
    lv_obj_set_pos(s_info_text, 2, 2);
    lv_obj_set_width(s_info_text, 186);
    lv_obj_set_style_text_line_space(s_info_text, 4, 0);

    // --- 宠物页(形象 + 形态 + 进度条 + 进度文案 + 操作提示) ---
    s_pet_page = ui_pixel_panel_create(s_screen, FRAME_X, FRAME_Y, FRAME_W, FRAME_H, UI_PAPER);
    lv_obj_set_style_pad_all(s_pet_page, 0, 0);

    // 与主页共用同一块 144×144 像素缓冲和图片描述符,只是另一个 image 对象。
    s_pet_page_img = lv_image_create(s_pet_page);
    lv_obj_set_pos(s_pet_page_img, PET_IMG_X, PET_IMG_Y);
    lv_obj_set_size(s_pet_page_img, POINTS_VIEW_PET_PX, POINTS_VIEW_PET_PX);

    // 顶部小字:第 N/4 只 · 出战/空槽,让上下键切换有明确反馈。
    s_pet_slot = ui_pixel_label(s_pet_page, "", VPET_FONT, UI_HINT);
    lv_obj_set_pos(s_pet_slot, 0, PET_SLOT_Y);
    lv_obj_set_width(s_pet_slot, FRAME_W - 6);
    lv_obj_set_style_text_align(s_pet_slot, LV_TEXT_ALIGN_CENTER, 0);

    s_pet_form = ui_pixel_label(s_pet_page, "", VPET_FONT, UI_INK);
    lv_obj_set_pos(s_pet_form, 0, PET_FORM_Y);
    lv_obj_set_width(s_pet_form, FRAME_W - 6);
    lv_obj_set_style_text_align(s_pet_form, LV_TEXT_ALIGN_CENTER, 0);

    // 进度条只用 3 个对象:墨色外框、纸暗底槽、绿色填充(宽度动态设置)。
    ui_pixel_rect(s_pet_page, PET_BAR_X, PET_BAR_Y, PET_BAR_W, PET_BAR_H, UI_INK);
    ui_pixel_rect(s_pet_page, PET_BAR_X + 2, PET_BAR_Y + 2, PET_BAR_W - 4, PET_BAR_H - 4,
                  UI_PAPER_DARK);
    s_pet_bar_fill = ui_pixel_rect(s_pet_page, PET_BAR_X + 2, PET_BAR_Y + 2, 0,
                                   PET_BAR_H - 4, UI_CAPSULE_DK);

    s_pet_progress = ui_pixel_label(s_pet_page, "", VPET_FONT, UI_INK);
    lv_obj_set_pos(s_pet_progress, 0, PET_PROGRESS_Y);
    lv_obj_set_width(s_pet_progress, FRAME_W - 6);
    lv_obj_set_style_text_align(s_pet_progress, LV_TEXT_ALIGN_CENTER, 0);

    lv_obj_t *pet_hint = ui_pixel_label(s_pet_page,
                                        "上下键:切换出战\n确定:喂食  长按OK返回",
                                        VPET_FONT, UI_HINT);
    lv_obj_set_pos(pet_hint, 0, PET_HINT_Y);
    lv_obj_set_width(pet_hint, FRAME_W - 6);
    lv_obj_set_style_text_align(pet_hint, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_set_style_text_line_space(pet_hint, 4, 0);

    // --- 扫码下载 App 页(菜单「下载 App」进入) ---
    s_app_page = ui_pixel_panel_create(s_screen, APP_PANEL_X, APP_PANEL_Y,
                                       APP_PANEL_W, APP_PANEL_H, UI_PAPER);
    lv_obj_t *app_title = ui_pixel_label(s_app_page, "扫码下载家长端 App",
                                         VPET_FONT, UI_INK);
    lv_obj_set_pos(app_title, 0, 0);
    lv_obj_set_width(app_title, APP_PANEL_W - 20);
    lv_obj_set_style_text_align(app_title, LV_TEXT_ALIGN_CENTER, 0);

    // 纯白静区底,避免纸面色略微影响部分扫码器识别。
    ui_pixel_rect(s_app_page, 22, 20, 156, 156, 0xFFFFFF);

    s_app_qr = lv_qrcode_create(s_app_page);
    lv_qrcode_set_size(s_app_qr, APP_QR_SIZE);
    lv_qrcode_set_dark_color(s_app_qr, lv_color_black());
    lv_qrcode_set_light_color(s_app_qr, lv_color_white());
    lv_qrcode_set_quiet_zone(s_app_qr, false);   // 白底 + 纸面边距已提供静区
    lv_obj_set_pos(s_app_qr, APP_QR_X, APP_QR_Y);

    lv_obj_t *app_url = ui_pixel_label(s_app_page, "pgyer.com/aijifenka",
                                       VPET_FONT, UI_HINT);
    lv_obj_set_pos(app_url, 0, 176);
    lv_obj_set_width(app_url, APP_PANEL_W - 20);
    lv_obj_set_style_text_align(app_url, LV_TEXT_ALIGN_CENTER, 0);

    // --- 浮层 ---
    s_toast_panel = ui_pixel_panel_create(s_screen, 24, 116, 192, 46, UI_PAPER);
    s_toast_label = ui_pixel_label(s_toast_panel, "", VPET_FONT, UI_INK);
    lv_obj_set_width(s_toast_label, 178);
    lv_obj_set_style_text_align(s_toast_label, LV_TEXT_ALIGN_CENTER, 0);
    lv_obj_center(s_toast_label);
    ui_pixel_panel_set_hidden(s_toast_panel, true);

    s_toast_timer = lv_timer_create(toast_timeout, 1500, NULL);
    lv_timer_pause(s_toast_timer);

    // 图片描述符
    s_pet_dsc.header.magic = LV_IMAGE_HEADER_MAGIC;
    s_pet_dsc.header.cf = LV_COLOR_FORMAT_RGB565;
    s_pet_dsc.header.flags = 0;
    s_pet_dsc.header.w = POINTS_VIEW_PET_PX;
    s_pet_dsc.header.h = POINTS_VIEW_PET_PX;
    s_pet_dsc.header.stride = POINTS_VIEW_PET_PX * 2;
    s_pet_dsc.header.reserved_2 = 0;
    s_pet_dsc.data_size = sizeof(s_pixels);
    s_pet_dsc.data = (const uint8_t *)s_pixels;
    s_pet_dsc.reserved = NULL;
    s_pet_dsc.reserved_2 = NULL;

    ui_pixel_panel_set_hidden(s_list, true);
    lv_obj_add_flag(s_list_hint, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_info, true);
    ui_pixel_panel_set_hidden(s_pet_page, true);
    ui_pixel_panel_set_hidden(s_app_page, true);

    lv_screen_load(s_screen);
}

void points_view_show_main(void)
{
    lv_obj_remove_flag(s_main, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_list, true);
    lv_obj_add_flag(s_list_hint, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_info, true);
    ui_pixel_panel_set_hidden(s_pet_page, true);
    ui_pixel_panel_set_hidden(s_app_page, true);
}

void points_view_show_list(void)
{
    lv_obj_add_flag(s_main, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_list, false);
    lv_obj_remove_flag(s_list_hint, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_info, true);
    ui_pixel_panel_set_hidden(s_pet_page, true);
    ui_pixel_panel_set_hidden(s_app_page, true);
}

void points_view_show_info(void)
{
    lv_obj_add_flag(s_main, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_list, true);
    lv_obj_add_flag(s_list_hint, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_info, false);
    ui_pixel_panel_set_hidden(s_pet_page, true);
    ui_pixel_panel_set_hidden(s_app_page, true);
}

void points_view_show_pet(void)
{
    lv_obj_add_flag(s_main, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_list, true);
    lv_obj_add_flag(s_list_hint, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_info, true);
    // 面板阴影是兄弟节点,必须走 set_hidden,否则阴影残留遮屏。
    ui_pixel_panel_set_hidden(s_pet_page, false);
    ui_pixel_panel_set_hidden(s_app_page, true);
}

void points_view_show_app(void)
{
    lv_obj_add_flag(s_main, LV_OBJ_FLAG_HIDDEN);
    ui_pixel_panel_set_hidden(s_list, true);
    ui_pixel_panel_set_hidden(s_info, true);
    ui_pixel_panel_set_hidden(s_pet_page, true);
    ui_pixel_panel_set_hidden(s_app_page, false);
    // 底部提示复用 list_hint(二维码页需要「OK 返回」提示)。
    lv_obj_remove_flag(s_list_hint, LV_OBJ_FLAG_HIDDEN);
}

void points_view_set_app_qr(const char *url)
{
    if (s_app_qr == NULL || url == NULL) return;
    lv_qrcode_set_data(s_app_qr, url);
}

uint16_t *points_view_pet_buffer(void)
{
    return s_pixels;
}

void points_view_pet_dirty(void)
{
    // 主页和宠物页各有一个 image 共用同一缓冲,两帧都标记刷新(隐藏的那个无开销)。
    if (s_pet_img != NULL) {
        lv_image_set_src(s_pet_img, &s_pet_dsc);
        lv_obj_invalidate(s_pet_img);
    }
    if (s_pet_page_img != NULL) {
        lv_image_set_src(s_pet_page_img, &s_pet_dsc);
        lv_obj_invalidate(s_pet_page_img);
    }
}

void points_view_set_title(const char *title)
{
    if (s_title_label == NULL || title == NULL) return;
    lv_label_set_text(s_title_label, title);

    // 标题牌宽度随文字自适应,最长 187 px(约 11 个 ASCII / 8 个汉字以内)。
    // 字库等宽汉字 16 px、ASCII 约 8 px;用字符估算即可,避免依赖布局尚未计算。
    int width = 0;
    for (const char *p = title; *p != '\0';) {
        unsigned char c = (unsigned char)*p;
        if (c < 0x80U) {
            width += 8;
            p++;
        } else {
            width += 16;
            if ((c & 0xE0U) == 0xC0U) p += 2;
            else if ((c & 0xF0U) == 0xE0U) p += 3;
            else if ((c & 0xF8U) == 0xF0U) p += 4;
            else p++;
        }
        if (width >= TITLE_MAX_W) { width = TITLE_MAX_W; break; }
    }
    if (width > TITLE_MAX_W) {
        // 超长(理论上 8 个汉字仅 128 px,走不到这里)才定宽裁剪。
        lv_label_set_long_mode(s_title_label, LV_LABEL_LONG_CLIP);
        lv_obj_set_width(s_title_label, TITLE_MAX_W);
    } else {
        lv_label_set_long_mode(s_title_label, LV_LABEL_LONG_WRAP);
        lv_obj_set_width(s_title_label, LV_SIZE_CONTENT);
    }
}

void points_view_set_pet_page(const char *form, const char *progress, uint8_t percent)
{
    if (s_pet_form != NULL && form != NULL) lv_label_set_text(s_pet_form, form);
    if (s_pet_progress != NULL && progress != NULL) {
        lv_label_set_text(s_pet_progress, progress);
    }
    if (s_pet_bar_fill != NULL) {
        if (percent > 100U) percent = 100U;
        int inner_max = PET_BAR_W - 4;
        int fill_w = (inner_max * (int)percent) / 100;
        lv_obj_set_width(s_pet_bar_fill, fill_w);
    }
}

void points_view_set_pet_slot(const char *text)
{
    if (s_pet_slot != NULL && text != NULL) lv_label_set_text(s_pet_slot, text);
}

void points_view_set_points(int32_t total)
{
    if (total < 0) total = 0;

    int scale = ui_pixel_number_fit_scale(total, SCORE_MAX_W, SCORE_H);
    ui_pixel_number_set(s_score_box, total, scale, UI_INK);

    // 「分」贴在数字右下角;位数变化导致数字宽度变化时跟着移动,并夹在虚线框内。
    char digits[12];
    int n = snprintf(digits, sizeof(digits), "%ld", (long)total);
    if (n > 0) {
        int num_w = ui_pixel_number_width((uint8_t)n, scale);
        int right = 120 + num_w / 2;
        int fen_x = right + 4;
        if (fen_x > 240 - FEN_FONT_H - 6) fen_x = 240 - FEN_FONT_H - 6;
        int fen_y = SCORE_Y + 7 * scale - FEN_FONT_H + 2;
        lv_obj_set_pos(s_fen_label, fen_x, fen_y);
    }
}

void points_view_set_hint(const char *text)
{
    lv_label_set_text(s_hint_label, text);
}

void points_view_set_battery(int percent, bool charging)
{
    if (s_bat_body == NULL || s_bat_fill == NULL || s_bat_charging == NULL) return;

    if (percent < 0) {
        // 读不到电量:空心灰棕框,不显示填充。
        lv_obj_set_style_border_color(s_bat_body, lv_color_hex(UI_DASH), 0);
        lv_obj_add_flag(s_bat_fill, LV_OBJ_FLAG_HIDDEN);
        lv_obj_add_flag(s_bat_charging, LV_OBJ_FLAG_HIDDEN);
        return;
    }

    if (percent > 100) percent = 100;
    lv_obj_set_style_border_color(s_bat_body, lv_color_hex(UI_INK), 0);
    lv_obj_remove_flag(s_bat_fill, LV_OBJ_FLAG_HIDDEN);
    lv_obj_set_style_bg_color(s_bat_fill,
        lv_color_hex(percent <= 20 ? UI_DANGER : UI_BATTERY), 0);
    lv_obj_set_width(s_bat_fill, (20 * percent) / 100);
    if (charging) {
        lv_obj_remove_flag(s_bat_charging, LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_add_flag(s_bat_charging, LV_OBJ_FLAG_HIDDEN);
    }
}

void points_view_set_latest_event(const char *text)
{
    if (s_capsule == NULL) return;

    if (text == NULL || text[0] == '\0') {
        lv_obj_add_flag(s_capsule, LV_OBJ_FLAG_HIDDEN);
        return;
    }

    lv_label_set_text(s_event_label, text);
    // 扣分记录("%+d" 负数以 '-' 开头)用红色文字,加分用深绿。
    uint32_t color = (text[0] == '-') ? UI_DANGER : UI_CAPSULE_INK;
    lv_obj_set_style_text_color(s_event_label, lv_color_hex(color), 0);
    lv_obj_remove_flag(s_capsule, LV_OBJ_FLAG_HIDDEN);
}

void points_view_set_link(bool connected)
{
    if (s_link_badge == NULL) return;
    if (connected) {
        lv_obj_remove_flag(s_link_badge, LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_add_flag(s_link_badge, LV_OBJ_FLAG_HIDDEN);
    }
}

void points_view_set_list_title(const char *title)
{
    lv_label_set_text(s_list_title, title);
}

void points_view_set_list_rows(const char *const *rows, uint8_t count, uint8_t selected)
{
    if (count > LIST_ROWS) count = LIST_ROWS;
    for (uint8_t i = 0; i < LIST_ROWS; i++) {
        if (i < count && rows[i] != NULL) {
            lv_label_set_text(s_list_rows[i], rows[i]);
            lv_obj_remove_flag(s_list_rows[i], LV_OBJ_FLAG_HIDDEN);
        } else {
            lv_label_set_text(s_list_rows[i], "");
            lv_obj_add_flag(s_list_rows[i], LV_OBJ_FLAG_HIDDEN);
        }
    }
    for (uint8_t i = 0; i < count; i++) {
        bool on = (i == selected);
        lv_obj_set_style_bg_opa(s_list_rows[i], on ? LV_OPA_COVER : LV_OPA_TRANSP, 0);
        lv_obj_set_style_bg_color(s_list_rows[i],
            lv_color_hex(on ? UI_CAPSULE : UI_PAPER), 0);
    }
}

void points_view_set_list_hint(const char *hint)
{
    lv_label_set_text(s_list_hint, hint);
}

void points_view_set_info_text(const char *text)
{
    lv_label_set_text(s_info_text, text);
}

void points_view_toast(const char *text, uint32_t ms)
{
    lv_label_set_text(s_toast_label, text);
    ui_pixel_panel_set_hidden(s_toast_panel, false);
    lv_obj_move_foreground(s_toast_panel);
    if (ms == 0) {
        if (s_toast_timer != NULL) lv_timer_pause(s_toast_timer);
    } else {
        lv_timer_set_period(s_toast_timer, ms);
        lv_timer_reset(s_toast_timer);
        lv_timer_resume(s_toast_timer);
    }
}

void points_view_toast_hide(void)
{
    if (s_toast_panel == NULL) return;
    ui_pixel_panel_set_hidden(s_toast_panel, true);
    if (s_toast_timer != NULL) lv_timer_pause(s_toast_timer);
}
