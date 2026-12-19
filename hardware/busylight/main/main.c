#include "nvs_flash.h"
#include "esp_log.h"
#include "busy_light.h"

void app_main(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        nvs_flash_erase();
        nvs_flash_init();
    }
    led_init();
    led_self_test();          /* đỏ 1 giây rồi xanh 1 giây: kiểm tra lắp đúng chiều */
    ble_start();
    ESP_LOGI("busy_light", "san sang, dang cho Mac ket noi (ten BLE: BusyLight)");
}
