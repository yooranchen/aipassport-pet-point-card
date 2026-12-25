#include "points_power.h"

#include "bsp_audio.h"
#include "bsp_battery.h"
#include "bsp_button.h"
#include "bsp_display.h"
#include "bsp_pins.h"
#include "esp_log.h"
#include "esp_sleep.h"
#include "points_store.h"

static const char *TAG = "points_power";

esp_err_t points_power_enter_deep_sleep(uint32_t flush_timeout_ms, uint32_t idle_ms)
{
    if (!points_store_flush(flush_timeout_ms)) {
        ESP_LOGE(TAG, "深睡前存档未落盘，取消本次深睡");
        return ESP_ERR_TIMEOUT;
    }

    esp_err_t wake_err = bsp_button_enable_deep_sleep_wakeup();
    if (wake_err != ESP_OK) {
        ESP_LOGE(TAG, "深睡唤醒配置失败，取消本次深睡: %s", esp_err_to_name(wake_err));
        return wake_err;
    }

    bsp_display_backlight(0);
    esp_err_t disp_err = bsp_display_sleep();
    esp_err_t audio_err = bsp_audio_sleep();
    esp_err_t batt_err = bsp_battery_sleep();
    if (disp_err != ESP_OK || audio_err != ESP_OK || batt_err != ESP_OK) {
        ESP_LOGW(TAG, "深睡外设关闭有失败项: display=%s audio=%s battery=%s",
                 esp_err_to_name(disp_err), esp_err_to_name(audio_err),
                 esp_err_to_name(batt_err));
    }

    ESP_LOGI(TAG, "idle %u ms, entering deep sleep (wake=GPIO%d low)",
             (unsigned)idle_ms, BSP_BTN_ADC_GPIO);
    esp_deep_sleep_start();
    return ESP_OK;
}
