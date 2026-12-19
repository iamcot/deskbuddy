#pragma once
#include <stdint.h>

/* Trạng thái Mac gửi xuống (byte đầu của characteristic). */
typedef enum {
    BL_FREE    = 0,   /* rảnh: xanh sáng      */
    BL_BUSY    = 1,   /* bận: đỏ sáng         */
    BL_WAITING = 2,   /* Claude chờ bạn: đỏ nháy */
    BL_OFF     = 3,   /* tắt cả hai           */
} bl_state_t;

void led_init(void);
void led_self_test(void);
void led_set_state(bl_state_t s);
void led_set_brightness(uint8_t b);   /* 0..255 */
void led_set_connected(int connected);
void led_note_heartbeat(void);

void ble_start(void);
