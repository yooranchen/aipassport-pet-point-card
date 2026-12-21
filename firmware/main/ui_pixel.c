#include "ui_pixel.h"

#include <stdio.h>

// ------------------------------------------------------------------ 基础图元

lv_obj_t *ui_pixel_rect(lv_obj_t *parent, int x, int y, int w, int h,
                        uint32_t color)
{
    lv_obj_t *obj = lv_obj_create(parent);
    lv_obj_remove_flag(obj, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_pos(obj, x, y);
    lv_obj_set_size(obj, w, h);
    lv_obj_set_style_radius(obj, 0, 0);
    lv_obj_set_style_border_width(obj, 0, 0);
    lv_obj_set_style_pad_all(obj, 0, 0);
    lv_obj_set_style_bg_color(obj, lv_color_hex(color), 0);
    return obj;
}

lv_obj_t *ui_pixel_label(lv_obj_t *parent, const char *text,
                         const lv_font_t *font, uint32_t color)
{
    lv_obj_t *label = lv_label_create(parent);
    lv_label_set_text(label, text);
    lv_obj_set_style_text_font(label, font, 0);
    lv_obj_set_style_text_color(label, lv_color_hex(color), 0);
    return label;
}

lv_obj_t *ui_pixel_screen_create(const char *title)
{
    (void)title;  // 标题由各页面自己摆放,这里只负责纸面底色。
    lv_obj_t *scr = lv_obj_create(NULL);
    lv_obj_remove_flag(scr, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_style_bg_color(scr, lv_color_hex(UI_PAPER), 0);
    lv_obj_set_style_border_width(scr, 0, 0);
    lv_obj_set_style_pad_all(scr, 0, 0);
    return scr;
}

lv_obj_t *ui_pixel_panel_create(lv_obj_t *parent, int x, int y, int w, int h,
                                uint32_t color)
{
    // 阴影是面板的兄弟节点(不能挂成子节点,否则会被面板裁剪)。把指针存进
    // user_data,让调用方隐藏面板时能一起隐藏阴影,否则阴影会留在屏幕上遮住别的页。
    lv_obj_t *shadow = ui_pixel_rect(parent, x + 4, y + 5, w, h, UI_SHADOW);
    lv_obj_t *panel = ui_pixel_rect(parent, x, y, w, h, color);
    lv_obj_set_user_data(panel, shadow);
    lv_obj_set_style_border_color(panel, lv_color_hex(UI_INK), 0);
    lv_obj_set_style_border_width(panel, 3, 0);
    lv_obj_set_style_pad_all(panel, 7, 0);
    return panel;
}

void ui_pixel_panel_set_hidden(lv_obj_t *panel, bool hidden)
{
    if (panel == NULL) return;
    lv_obj_t *shadow = (lv_obj_t *)lv_obj_get_user_data(panel);
    if (hidden) {
        lv_obj_add_flag(panel, LV_OBJ_FLAG_HIDDEN);
        if (shadow != NULL) lv_obj_add_flag(shadow, LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_remove_flag(panel, LV_OBJ_FLAG_HIDDEN);
        if (shadow != NULL) lv_obj_remove_flag(shadow, LV_OBJ_FLAG_HIDDEN);
    }
}

// ------------------------------------------------------------------ 点阵绘制

// 5×7 数字点阵,每行 5 bit(bit4 = 最左列)。
static const uint8_t DIGITS[10][7] = {
    {0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E},  // 0
    {0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E},  // 1
    {0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F},  // 2
    {0x1E, 0x01, 0x01, 0x0E, 0x01, 0x01, 0x1E},  // 3
    {0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02},  // 4
    {0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E},  // 5
    {0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E},  // 6
    {0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08},  // 7
    {0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E},  // 8
    {0x0E, 0x11, 0x11, 0x0F, 0x01, 0x01, 0x0E},  // 9
};

static uint8_t digit_count(int32_t value)
{
    if (value <= 0) return 1;
    uint8_t n = 0;
    while (value > 0) {
        n++;
        value /= 10;
    }
    return n;
}

int ui_pixel_number_width(uint8_t digits, int scale)
{
    if (digits == 0) digits = 1;
    return (int)(digits * 5U + (digits - 1U)) * scale;
}

int ui_pixel_number_fit_scale(int32_t value, int max_w, int max_h)
{
    uint8_t n = digit_count(value);
    int scale = 10;  // 7 行 ×10 = 70px 高
    while (scale > 1 &&
           (ui_pixel_number_width(n, scale) > max_w || 7 * scale > max_h)) {
        scale--;
    }
    return scale;
}

// 大数字:不用 canvas(240×70 的静态缓冲要 33 KB,会把 C3 的堆压到危险线),
// 也不用「每段一个对象」(主页曾有 ~200 个对象,耗尽 LVGL 内存池)。
// 改成一个透明对象 + 绘制回调:回调里按整数倍直接画像素块,零额外内存。
#define NUMBER_DIGITS_MAX 8

typedef struct {
    int32_t value;
    int scale;
    uint32_t color;
} number_state_t;

static void draw_number_cb(lv_event_t *e)
{
    if (lv_event_get_code(e) != LV_EVENT_DRAW_MAIN) return;
    lv_obj_t *obj = lv_event_get_target(e);
    number_state_t *st = (number_state_t *)lv_obj_get_user_data(obj);
    lv_layer_t *layer = lv_event_get_layer(e);
    if (st == NULL || layer == NULL) return;

    char buf[NUMBER_DIGITS_MAX + 1];
    int n = snprintf(buf, sizeof(buf), "%ld", (long)(st->value < 0 ? 0 : st->value));
    if (n <= 0) return;
    if (n > NUMBER_DIGITS_MAX) n = NUMBER_DIGITS_MAX;

    lv_area_t coords;
    lv_obj_get_coords(obj, &coords);
    int box_w = lv_area_get_width(&coords);
    int total_w = ui_pixel_number_width((uint8_t)n, st->scale);
    int x0 = (box_w - total_w) / 2;
    if (x0 < 0) x0 = 0;

    lv_draw_rect_dsc_t dsc;
    lv_draw_rect_dsc_init(&dsc);
    dsc.bg_color = lv_color_hex(st->color);
    dsc.bg_opa = LV_OPA_COVER;
    dsc.border_width = 0;
    dsc.radius = 0;

    for (int i = 0; i < n; i++) {
        int d = buf[i] - '0';
        if (d < 0 || d > 9) continue;
        int digit_x = coords.x1 + x0 + i * 6 * st->scale;
        for (int r = 0; r < 7; r++) {
            int c = 0;
            while (c < 5) {
                if ((DIGITS[d][r] & (1U << (4 - c))) == 0) { c++; continue; }
                int start = c;
                while (c < 5 && (DIGITS[d][r] & (1U << (4 - c)))) c++;
                lv_area_t a;
                a.x1 = digit_x + start * st->scale;
                a.x2 = digit_x + c * st->scale - 1;
                a.y1 = coords.y1 + r * st->scale;
                a.y2 = a.y1 + st->scale - 1;
                lv_draw_rect(layer, &dsc, &a);
            }
        }
    }
}

lv_obj_t *ui_pixel_number_box(lv_obj_t *parent, int x, int y, int w, int h)
{
    lv_obj_t *box = lv_obj_create(parent);
    lv_obj_remove_flag(box, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_pos(box, x, y);
    lv_obj_set_size(box, w, h);
    lv_obj_set_style_bg_opa(box, LV_OPA_TRANSP, 0);
    lv_obj_set_style_border_width(box, 0, 0);
    lv_obj_set_style_pad_all(box, 0, 0);

    number_state_t *st = lv_malloc(sizeof(number_state_t));
    if (st != NULL) {
        st->value = 0;
        st->scale = 10;
        st->color = UI_INK;
        lv_obj_set_user_data(box, st);
        lv_obj_add_event_cb(box, draw_number_cb, LV_EVENT_DRAW_MAIN, NULL);
    }
    return box;
}

void ui_pixel_number_set(lv_obj_t *box, int32_t value, int scale,
                         uint32_t color)
{
    if (box == NULL) return;
    number_state_t *st = (number_state_t *)lv_obj_get_user_data(box);
    if (st == NULL) return;
    st->value = value < 0 ? 0 : value;  // 余额不会为负,没有负号点阵。
    st->scale = scale;
    st->color = color;
    lv_obj_invalidate(box);
}

// 7×7 四角星芒(胶囊两端的小装饰)。
static const uint8_t STAR_ROWS[7] = {
    0x08,  // ...X...
    0x1C,  // ..XXX..
    0x3E,  // .XXXXX.
    0x7F,  // XXXXXXX
    0x3E,  // .XXXXX.
    0x08,  // ...X...
    0x08,  // ...X...
};

// 星星同样用绘制回调:先画偏移 1 格的深色描边,再画本体。
typedef struct {
    int scale;
} star_state_t;

static void draw_star_cb(lv_event_t *e)
{
    if (lv_event_get_code(e) != LV_EVENT_DRAW_MAIN) return;
    lv_obj_t *obj = lv_event_get_target(e);
    star_state_t *st = (star_state_t *)lv_obj_get_user_data(obj);
    lv_layer_t *layer = lv_event_get_layer(e);
    if (st == NULL || layer == NULL) return;

    lv_area_t coords;
    lv_obj_get_coords(obj, &coords);
    lv_draw_rect_dsc_t dsc;
    lv_draw_rect_dsc_init(&dsc);
    dsc.bg_opa = LV_OPA_COVER;
    dsc.border_width = 0;
    dsc.radius = 0;

    for (int pass = 0; pass < 2; pass++) {
        int off = (pass == 0) ? 1 : 0;
        dsc.bg_color = lv_color_hex(pass == 0 ? UI_INK : UI_STAR);
        for (int r = 0; r < 7; r++) {
            int c = 0;
            while (c < 7) {
                if ((STAR_ROWS[r] & (1U << (6 - c))) == 0) { c++; continue; }
                int start = c;
                while (c < 7 && (STAR_ROWS[r] & (1U << (6 - c)))) c++;
                lv_area_t a;
                a.x1 = coords.x1 + (start + off) * st->scale;
                a.x2 = a.x1 + (c - start) * st->scale - 1;
                a.y1 = coords.y1 + (r + off) * st->scale;
                a.y2 = a.y1 + st->scale - 1;
                lv_draw_rect(layer, &dsc, &a);
            }
        }
    }
}

lv_obj_t *ui_pixel_star_create(lv_obj_t *parent, int x, int y, int scale)
{
    int span = 7 * scale;
    lv_obj_t *obj = lv_obj_create(parent);
    lv_obj_remove_flag(obj, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_pos(obj, x, y);
    lv_obj_set_size(obj, span + scale, span + scale);
    lv_obj_set_style_bg_opa(obj, LV_OPA_TRANSP, 0);
    lv_obj_set_style_border_width(obj, 0, 0);
    lv_obj_set_style_pad_all(obj, 0, 0);

    star_state_t *st = lv_malloc(sizeof(star_state_t));
    if (st != NULL) {
        st->scale = scale;
        lv_obj_set_user_data(obj, st);
        lv_obj_add_event_cb(obj, draw_star_cb, LV_EVENT_DRAW_MAIN, NULL);
    }
    return obj;
}
