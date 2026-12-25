// main.c —— AI Passport 儿童积分卡固件入口
//
// 上电流程:BSP(屏/触摸灯/按键)→ 音频 → 积分卡应用(存档 + 界面)→ BLE 外设
// 按键:UP/DOWN 翻流水、OK 喂养/菜单、长按 UP 5 秒 = 30 秒重置绑定窗口
#include "app_audio.h"
#include "bsp_battery.h"
#include "bsp_button.h"
#include "bsp_display.h"
#include "bsp_i2c.h"
#include "bsp_pins.h"
#include "esp_log.h"
#include "esp_sleep.h"
#include "fap_screenshot.h"
#include "points_app.h"
#include "points_ble.h"

static const char *TAG = "points_card";

static const char *wakeup_name(esp_sleep_wakeup_cause_t cause)
{
    switch (cause) {
    case ESP_SLEEP_WAKEUP_UNDEFINED: return "power-on";
    case ESP_SLEEP_WAKEUP_GPIO: return "gpio";
    default: return "other";
    }
}

static void on_key(bsp_btn_t button, bsp_btn_ev_t event, void *context)
{
    (void)context;
    points_app_button(button, event);
}

void app_main(void)
{
    ESP_LOGI(TAG, "AI Passport points card starting (wake=%s)",
             wakeup_name(esp_sleep_get_wakeup_cause()));
    bsp_i2c_init();

    if (bsp_display_init() != ESP_OK || bsp_lvgl_init() == NULL) {
        ESP_LOGE(TAG, "Display init failed (MOSI=%d SCLK=%d CS=%d DC=%d BL=%d)",
                 BSP_LCD_MOSI, BSP_LCD_SCLK, BSP_LCD_CS, BSP_LCD_DC, BSP_LCD_BL);
        return;
    }
    bsp_display_backlight(100);

    bool audio_ok = app_audio_start(1);
    bool battery_ok = bsp_battery_init() == ESP_OK;

    esp_err_t app_err = points_app_init();
    if (app_err != ESP_OK) {
        ESP_LOGE(TAG, "积分卡初始化失败: %s", esp_err_to_name(app_err));
        return;
    }

    bool ble_ok = points_ble_init();
    bool button_ok = bsp_button_init(on_key, NULL) == ESP_OK;

    ESP_LOGI(TAG, "ready: app=1 buttons=%d ble=%d audio=%d battery=%d", (int)button_ok,
             (int)ble_ok, (int)audio_ok, (int)battery_ok);

    fap_screenshot_start();
}
