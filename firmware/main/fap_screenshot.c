// fap_screenshot.c —— USB 串口截屏服务(FAP_SCREENSHOT_V1)
//
// 设计要点(对应 docs/reference/y2lin/serial-screenshot-protocol.zh_CN.md):
// 1. 先装 USB-Serial-JTAG 驱动再切 VFS 到驱动通道，否则读接口会解引用空驱动；
// 2. 命令按滑动窗口子串匹配，遇到行终结符重置，兼容不发换行的终端；
// 3. 不分配整屏 150 KB 快照缓冲 —— 复用 LVGL 的 20 行局部刷新块，整屏触发器
//    自上而下依次 flush 时把原始 RGB565LE 像素流式发出，内存开销接近 0；
// 4. 载荷按 512 字节分块写入，匹配 tx 环形缓冲容量；
// 5. 二进制窗口期间静音全部日志，发完恢复；失败保持静默，只记日志。
#include "fap_screenshot.h"

#include <stdio.h>
#include <string.h>

#include "bsp_display.h"
#include "driver/usb_serial_jtag.h"
#include "driver/usb_serial_jtag_vfs.h"
#include "esp_lcd_panel_ops.h"
#include "esp_log.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static const char *TAG = "fap_shot";

#define SHOT_W 240
#define SHOT_H 320
#define SHOT_BYTES ((size_t)SHOT_W * (size_t)SHOT_H * 2u)
#define SHOT_CMD "FAP_SCREENSHOT_V1"
#define SHOT_CMD_LEN (sizeof(SHOT_CMD) - 1u)
#define SHOT_TX_CHUNK 512u
#define SHOT_TASK_STACK 8192u   // capture_once 会在本任务里跑 lv_refr_now → LVGL 渲染 → flush,
                                // 4 KB 会栈溢出 panic(实测 SP 越界 260 B)。静态栈在 .bss,
                                // 不吃 heap。
#define SHOT_TASK_PRIO 3  // LVGL 任务优先级为 4，串口辅助任务压在其下

static StaticTask_t s_shot_task_tcb;
static StackType_t s_shot_task_stack[SHOT_TASK_STACK / sizeof(StackType_t)];

static lv_display_t *s_disp;
static volatile bool s_capturing;
static bool s_header_sent;
static bool s_failed;
static int32_t s_expected_y;

static bool write_all(const uint8_t *data, size_t len)
{
    size_t off = 0;
    while (off < len) {
        size_t chunk = len - off;
        if (chunk > SHOT_TX_CHUNK) chunk = SHOT_TX_CHUNK;
        int n = usb_serial_jtag_write_bytes(data + off, chunk, pdMS_TO_TICKS(500));
        if (n <= 0) return false;
        off += (size_t)n;
    }
    return true;
}

static bool send_header(void)
{
    char header[64];
    int n = snprintf(header, sizeof(header), SHOT_CMD " %d %d RGB565LE %u\n", SHOT_W,
                     SHOT_H, (unsigned)SHOT_BYTES);
    if (n <= 0 || n >= (int)sizeof(header)) return false;
    return write_all((const uint8_t *)header, (size_t)n);
}

// 先按原配置(不截屏)把屏幕刷到面板，保持面板正常显示。
static void flush_to_panel(const lv_area_t *area, uint8_t *px_map)
{
    lv_draw_sw_rgb565_swap(px_map, lv_area_get_size(area));
    esp_lcd_panel_draw_bitmap(bsp_display_panel(), area->x1, area->y1, area->x2 + 1,
                              area->y2 + 1, px_map);
}

// 在 swap_bytes 之前调用:此时 px_map 里是 LVGL 原生的 RGB565 小端像素。
void fap_screenshot_before_flush(const lv_area_t *area, const uint8_t *px_map)
{
    if (!s_capturing) return;

    if (area == NULL || px_map == NULL) {
        s_failed = true;
        s_capturing = false;
        return;
    }

    int32_t w = lv_area_get_width(area);
    int32_t h = lv_area_get_height(area);
    // 必须是整宽、自上而下连续的横条；否则说明不是预期的整屏刷新，静默放弃。
    if (area->x1 != 0 || area->x2 != SHOT_W - 1 || area->y1 != s_expected_y ||
        area->y1 > area->y2 || area->y2 >= SHOT_H || w != SHOT_W || h <= 0) {
        s_failed = true;
        s_capturing = false;
        return;
    }

    if (!s_header_sent) {
        // 把静音前已在 TX 队列里的日志送完，再开始二进制响应。
        usb_serial_jtag_wait_tx_done(pdMS_TO_TICKS(200));
        if (!send_header()) {
            s_failed = true;
            s_capturing = false;
            return;
        }
        s_header_sent = true;
    }

    size_t bytes = (size_t)w * (size_t)h * 2u;
    if (!write_all(px_map, bytes)) {
        s_failed = true;
        s_capturing = false;
        return;
    }

    s_expected_y += h;
    if (s_expected_y >= SHOT_H) {
        s_capturing = false;
    }
}

static void capture_once(void)
{
    if (!bsp_lvgl_lock(1000)) {
        ESP_LOGW(TAG, "截屏跳过:LVGL 锁超时");
        return;
    }

    lv_display_t *disp = lv_display_get_default();
    if (disp == NULL) {
        bsp_lvgl_unlock();
        return;
    }

    // 先消化已有局部刷新，再让整屏成为唯一无效区，保证 flush 块从 y=0 连续到 y=319。
    lv_refr_now(disp);

    s_header_sent = false;
    s_failed = false;
    s_expected_y = 0;
    // 只静音本模块的日志。以前用 "*" 静音全局日志,一旦传输中途失败就可能
    // 恢复不到,串口彻底没声,排查时完全看不到设备状态。
    esp_log_level_set(TAG, ESP_LOG_NONE);
    s_capturing = true;

    lv_obj_invalidate(lv_screen_active());
    lv_refr_now(disp);

    bool ok = !s_failed && s_header_sent && s_expected_y == SHOT_H;
    bool sent_any = s_header_sent;
    if (sent_any) {
        usb_serial_jtag_wait_tx_done(pdMS_TO_TICKS(500));
    }
    s_capturing = false;
    esp_log_level_set(TAG, ESP_LOG_INFO);
    bsp_lvgl_unlock();

    if (ok) {
        ESP_LOGI(TAG, "截屏完成 %dx%d (%u bytes)", SHOT_W, SHOT_H, (unsigned)SHOT_BYTES);
    } else if (sent_any) {
        ESP_LOGW(TAG, "截屏发送中断: 已发 %d/%d 行", (int)s_expected_y, SHOT_H);
    } else {
        ESP_LOGW(TAG, "截屏失败:未收到整屏刷新块");
    }
}

static void fap_screenshot_task(void *arg)
{
    (void)arg;
    char window[SHOT_CMD_LEN];
    size_t window_len = 0;
    uint8_t buf[32];

    while (true) {
        if (!usb_serial_jtag_is_driver_installed()) {
            vTaskDelay(pdMS_TO_TICKS(500));
            continue;
        }

        int n = usb_serial_jtag_read_bytes(buf, sizeof(buf), pdMS_TO_TICKS(100));
        if (n < 0) {
            vTaskDelay(pdMS_TO_TICKS(200));
            continue;
        }
        if (n == 0) {
            vTaskDelay(1);
            continue;
        }

        for (int i = 0; i < n; i++) {
            char c = (char)buf[i];
            if (c == '\r' || c == '\n') {
                window_len = 0;
                continue;
            }
            if (window_len < SHOT_CMD_LEN) {
                window[window_len++] = c;
            } else {
                memmove(window, window + 1, SHOT_CMD_LEN - 1);
                window[SHOT_CMD_LEN - 1] = c;
            }
            if (window_len == SHOT_CMD_LEN && memcmp(window, SHOT_CMD, SHOT_CMD_LEN) == 0) {
                window_len = 0;
                capture_once();
            }
        }
    }
}

static void fap_screenshot_flush_cb(lv_display_t *drv, const lv_area_t *area, uint8_t *px_map)
{
    (void)drv;
    fap_screenshot_before_flush(area, px_map);
    flush_to_panel(area, px_map);
}

void fap_screenshot_start(void)
{
    s_disp = lv_display_get_default();
    if (s_disp == NULL) {
        ESP_LOGW(TAG, "无 LVGL 显示，截屏服务未启动");
        return;
    }

    if (!usb_serial_jtag_is_driver_installed()) {
        usb_serial_jtag_driver_config_t cfg = {
            .rx_buffer_size = 256,
            .tx_buffer_size = 1024,
        };
        esp_err_t err = usb_serial_jtag_driver_install(&cfg);
        if (err != ESP_OK) {
            ESP_LOGE(TAG, "USB-Serial-JTAG 驱动安装失败: %s", esp_err_to_name(err));
            return;
        }
    }
    usb_serial_jtag_vfs_use_driver();

    // 用本模块的 flush 包装替代 esp_lvgl_port 的默认回调(保持同样的 swap+送屏行为)。
    if (!bsp_lvgl_lock(1000)) {
        ESP_LOGE(TAG, "截屏初始化失败:LVGL 锁超时");
        return;
    }
    lv_display_set_flush_cb(s_disp, fap_screenshot_flush_cb);
    bsp_lvgl_unlock();

    // 用静态栈创建:C3 无 PSRAM,开机后 heap 只剩十几 KB,8 KB 动态栈会申请失败。
    if (xTaskCreateStatic(fap_screenshot_task, "fap_shot", SHOT_TASK_STACK / sizeof(StackType_t),
                          NULL, SHOT_TASK_PRIO, s_shot_task_stack,
                          &s_shot_task_tcb) == NULL) {
        ESP_LOGE(TAG, "截屏任务创建失败");
        return;
    }
    ESP_LOGI(TAG, "串口截屏就绪 (" SHOT_CMD "), heap=%u", (unsigned)esp_get_free_heap_size());
}
