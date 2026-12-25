idf_component_register(
    SRCS "main.c"
         "app_audio.c"
         "points_model.c"
         "points_store.c"
         "pet_art.c"
         "pet_store.c"
         "points_app.c"
         "points_battery.c"
         "points_power.c"
         "points_view.c"
         "points_ble.c"
         "fap_screenshot.c"
         "ui_pixel.c"
         "ui_pixel_math.c"
         "vpet_font_16.c"
    INCLUDE_DIRS "."
    REQUIRES bsp bt nvs_flash esp_timer esp_driver_usb_serial_jtag esp_lcd
)
