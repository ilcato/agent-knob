idf_component_register(SRC_DIRS "." "ui" "ui/fonts"
                       INCLUDE_DIRS "." "ui"
                       REQUIRES knob_board knob_wireless esp_driver_gpio esp_driver_gptimer esp_driver_uart esp_timer
                                esp_hal_systimer esp_wifi esp_event esp_netif nvs_flash esp_websocket_client tcp_transport mbedtls cjson
                                esp_app_format esp_codec_dev esp_lcd_touch
                                freertos lvgl)
