/*
 * BLE peripheral tên "BusyLight".
 * Service  6f1c0001-3b0e-4d7a-9d2a-6b8e5c1a7f00
 *   State  6f1c0002-...  (read / write / write-without-response)
 *          byte 0: 0 rảnh, 1 bận, 2 chờ bạn, 3 tắt
 *          byte 1 (tuỳ chọn): độ sáng 1..255
 * Mac ghi lại trạng thái mỗi ~10 giây làm heartbeat.
 */
#include <string.h>
#include "esp_log.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"
#include "busy_light.h"

static const char *TAG = "ble";
#define DEVICE_NAME "BusyLight"

/* UUID 128-bit, NimBLE ghi theo thứ tự byte ngược (little-endian). */
static const ble_uuid128_t SVC_UUID = BLE_UUID128_INIT(
    0x00, 0x7f, 0x1a, 0x5c, 0x8e, 0x6b, 0x2a, 0x9d,
    0x7a, 0x4d, 0x0e, 0x3b, 0x01, 0x00, 0x1c, 0x6f);
static const ble_uuid128_t STATE_UUID = BLE_UUID128_INIT(
    0x00, 0x7f, 0x1a, 0x5c, 0x8e, 0x6b, 0x2a, 0x9d,
    0x7a, 0x4d, 0x0e, 0x3b, 0x02, 0x00, 0x1c, 0x6f);

static uint8_t s_state_val[2] = { BL_OFF, 90 };
static uint8_t s_own_addr_type;

static void advertise(void);

static int state_access(uint16_t conn, uint16_t attr, struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        return os_mbuf_append(ctxt->om, s_state_val, sizeof s_state_val) == 0
                   ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    if (ctxt->op == BLE_GATT_ACCESS_OP_WRITE_CHR) {
        uint8_t buf[2];
        uint16_t len = 0;
        if (ble_hs_mbuf_to_flat(ctxt->om, buf, sizeof buf, &len) != 0 || len < 1) {
            return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
        }
        if (buf[0] > BL_OFF) return BLE_ATT_ERR_UNLIKELY;
        if (len >= 2 && buf[1] != s_state_val[1]) {
            s_state_val[1] = buf[1];
            led_set_brightness(buf[1]);
        }
        if (buf[0] != s_state_val[0]) {
            s_state_val[0] = buf[0];
            led_set_state((bl_state_t)buf[0]);
        } else {
            led_note_heartbeat();
        }
        return 0;
    }
    return BLE_ATT_ERR_UNLIKELY;
}

static const struct ble_gatt_svc_def gatt_svcs[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &SVC_UUID.u,
        .characteristics = (struct ble_gatt_chr_def[]) {
            {
                .uuid = &STATE_UUID.u,
                .access_cb = state_access,
                .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP,
            },
            { 0 },
        },
    },
    { 0 },
};

static int gap_event(struct ble_gap_event *ev, void *arg)
{
    switch (ev->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (ev->connect.status == 0) {
            ESP_LOGI(TAG, "Mac da ket noi");
            led_set_connected(1);
        } else {
            advertise();
        }
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        ESP_LOGI(TAG, "mat ket noi (ly do %d), quang ba lai", ev->disconnect.reason);
        led_set_connected(0);
        advertise();
        break;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        advertise();
        break;
    default:
        break;
    }
    return 0;
}

static void advertise(void)
{
    struct ble_hs_adv_fields f = { 0 };
    f.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    f.uuids128 = (ble_uuid128_t *)&SVC_UUID;
    f.num_uuids128 = 1;
    f.uuids128_is_complete = 1;
    int rc = ble_gap_adv_set_fields(&f);
    if (rc) { ESP_LOGE(TAG, "adv fields rc=%d", rc); return; }

    struct ble_hs_adv_fields rsp = { 0 };
    rsp.name = (uint8_t *)DEVICE_NAME;
    rsp.name_len = strlen(DEVICE_NAME);
    rsp.name_is_complete = 1;
    rc = ble_gap_adv_rsp_set_fields(&rsp);
    if (rc) { ESP_LOGE(TAG, "scan rsp rc=%d", rc); return; }

    struct ble_gap_adv_params p = { 0 };
    p.conn_mode = BLE_GAP_CONN_MODE_UND;
    p.disc_mode = BLE_GAP_DISC_MODE_GEN;
    rc = ble_gap_adv_start(s_own_addr_type, NULL, BLE_HS_FOREVER, &p, gap_event, NULL);
    if (rc && rc != BLE_HS_EALREADY) ESP_LOGE(TAG, "adv start rc=%d", rc);
}

static void on_sync(void)
{
    ble_hs_util_ensure_addr(0);
    ble_hs_id_infer_auto(0, &s_own_addr_type);
    advertise();
    ESP_LOGI(TAG, "dang quang ba BLE '%s'", DEVICE_NAME);
}

static void on_reset(int reason) { ESP_LOGW(TAG, "BLE reset, ly do %d", reason); }

static void host_task(void *param)
{
    nimble_port_run();
    nimble_port_freertos_deinit();
}

void ble_start(void)
{
    ESP_ERROR_CHECK(nimble_port_init());
    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.reset_cb = on_reset;
    ble_svc_gap_init();
    ble_svc_gatt_init();
    ESP_ERROR_CHECK(ble_gatts_count_cfg(gatt_svcs));
    ESP_ERROR_CHECK(ble_gatts_add_svcs(gatt_svcs));
    ble_svc_gap_device_name_set(DEVICE_NAME);
    nimble_port_freertos_init(host_task);
}
