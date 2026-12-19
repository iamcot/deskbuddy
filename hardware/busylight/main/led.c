/*
 * Điều khiển 2 LED không cần điện trở.
 *
 * Mỗi LED cắm thẳng vào 2 chân GPIO nằm cạnh nhau trên mạch Super Mini:
 *   - chân dài (+) vào chân "dương", được băm xung PWM để giảm độ sáng
 *   - chân ngắn (-) vào chân "âm", luôn kéo xuống 0V (đóng vai trò GND)
 * Cả 4 chân đặt sức kéo dòng yếu nhất (GPIO_DRIVE_CAP_0) để dòng qua LED nhỏ,
 * thay cho điện trở hạn dòng. Có điện trở 220-330 ohm thì vẫn nên dùng.
 */
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "esp_timer.h"
#include "esp_log.h"
#include "busy_light.h"

#define RED_PLUS    GPIO_NUM_1
#define RED_MINUS   GPIO_NUM_0
#define GREEN_PLUS  GPIO_NUM_4
#define GREEN_MINUS GPIO_NUM_3

#define CH_RED   LEDC_CHANNEL_0
#define CH_GREEN LEDC_CHANNEL_1
#define DUTY_BITS LEDC_TIMER_10_BIT
#define DUTY_MAX  1023

/* Quá lâu không nghe Mac nhắc (heartbeat) thì coi như mất kết nối. */
#define HEARTBEAT_TIMEOUT_US (45LL * 1000 * 1000)

static const char *TAG = "led";

static volatile bl_state_t s_state = BL_OFF;
static volatile uint8_t s_bright = 90;
static volatile int s_connected = 0;
static volatile int64_t s_last_beat = 0;

static void set_duty(ledc_channel_t ch, uint32_t duty)
{
    ledc_set_duty(LEDC_LOW_SPEED_MODE, ch, duty);
    ledc_update_duty(LEDC_LOW_SPEED_MODE, ch);
}

static uint32_t level(void)
{
    return (uint32_t)s_bright * DUTY_MAX / 255;
}

static void show(int red_on, int green_on, uint32_t duty)
{
    set_duty(CH_RED, red_on ? duty : 0);
    set_duty(CH_GREEN, green_on ? duty : 0);
}

static void led_task(void *arg)
{
    uint32_t tick = 0;   /* 1 tick = 50 ms */
    for (;;) {
        int64_t now = esp_timer_get_time();
        int linked = s_connected && (now - s_last_beat) < HEARTBEAT_TIMEOUT_US;
        if (!linked) {
            /* Chưa nối với Mac: chớp xanh rất mờ mỗi 3 giây cho biết mạch còn chạy. */
            show(0, (tick % 60) < 2, level() / 4 + 1);
        } else {
            switch (s_state) {
            case BL_FREE:    show(0, 1, level()); break;
            case BL_BUSY:    show(1, 0, level()); break;
            case BL_WAITING: show((tick % 20) < 10, 0, level()); break;
            default:         show(0, 0, 0); break;
            }
        }
        tick++;
        vTaskDelay(pdMS_TO_TICKS(50));
    }
}

void led_init(void)
{
    /* Hai chân âm: output, luôn ở mức 0. */
    gpio_config_t minus = {
        .pin_bit_mask = (1ULL << RED_MINUS) | (1ULL << GREEN_MINUS),
        .mode = GPIO_MODE_OUTPUT,
    };
    gpio_config(&minus);
    gpio_set_level(RED_MINUS, 0);
    gpio_set_level(GREEN_MINUS, 0);

    ledc_timer_config_t t = {
        .speed_mode = LEDC_LOW_SPEED_MODE,
        .duty_resolution = DUTY_BITS,
        .timer_num = LEDC_TIMER_0,
        .freq_hz = 5000,
        .clk_cfg = LEDC_AUTO_CLK,
    };
    ESP_ERROR_CHECK(ledc_timer_config(&t));

    ledc_channel_config_t c = {
        .speed_mode = LEDC_LOW_SPEED_MODE,
        .timer_sel = LEDC_TIMER_0,
        .duty = 0,
    };
    c.channel = CH_RED;   c.gpio_num = RED_PLUS;   ESP_ERROR_CHECK(ledc_channel_config(&c));
    c.channel = CH_GREEN; c.gpio_num = GREEN_PLUS; ESP_ERROR_CHECK(ledc_channel_config(&c));

    const gpio_num_t pins[] = { RED_PLUS, RED_MINUS, GREEN_PLUS, GREEN_MINUS };
    for (int i = 0; i < 4; i++) gpio_set_drive_capability(pins[i], GPIO_DRIVE_CAP_0);

    ESP_LOGI(TAG, "LED do: + GPIO%d, - GPIO%d | LED xanh: + GPIO%d, - GPIO%d",
             RED_PLUS, RED_MINUS, GREEN_PLUS, GREEN_MINUS);
}

void led_self_test(void)
{
    ESP_LOGI(TAG, "tu kiem tra: DO 1 giay");
    show(1, 0, level());
    vTaskDelay(pdMS_TO_TICKS(1000));
    ESP_LOGI(TAG, "tu kiem tra: XANH 1 giay");
    show(0, 1, level());
    vTaskDelay(pdMS_TO_TICKS(1000));
    show(0, 0, 0);
    xTaskCreate(led_task, "led", 2048, NULL, 5, NULL);
}

void led_set_state(bl_state_t s)
{
    s_state = s;
    led_note_heartbeat();
    static const char *names[] = { "RANH (xanh)", "BAN (do)", "CHO BAN (do nhay)", "TAT" };
    ESP_LOGI(TAG, "trang thai: %s", s <= BL_OFF ? names[s] : "?");
}

void led_set_brightness(uint8_t b) { s_bright = b ? b : 1; }

void led_set_connected(int connected)
{
    s_connected = connected;
    if (connected) led_note_heartbeat();
}

void led_note_heartbeat(void) { s_last_beat = esp_timer_get_time(); }
