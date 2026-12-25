#include "points_ble.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "esp_log.h"
#include "esp_mac.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "host/ble_att.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "pet_store.h"
#include "points_app.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

static const char *TAG = "points_ble";

#define PTS_OP_BIND 0x01
#define PTS_OP_AUTH 0x02
#define PTS_OP_ADD 0x03
#define PTS_OP_SYNC 0x04
#define PTS_OP_FEED 0x05
#define PTS_OP_RESET_BIND 0x06
#define PTS_OP_SET_PET 0x07
#define PTS_OP_RESTORE_BEGIN 0x08
#define PTS_OP_RESTORE_CHUNK 0x09
#define PTS_OP_RESTORE_COMMIT 0x0A
#define PTS_OP_PET_LIST 0x10
#define PTS_OP_PET_BEGIN 0x11
#define PTS_OP_PET_CHUNK 0x12
#define PTS_OP_PET_COMMIT 0x13
#define PTS_OP_PET_DELETE 0x14
#define PTS_OP_PET_BOOK_GET 0x15
#define PTS_OP_PET_BOOK_SET_ACTIVE 0x16
#define PTS_OP_PET_BOOK_SET_SLOT 0x17
#define PTS_OP_TITLE_SET 0x18
#define PTS_OP_TITLE_GET 0x19

#define PTS_TITLE_BYTES 26U

#define PTS_NOTE_QUEUE 40
#define PTS_NOTE_MAX 32

typedef struct {
    uint16_t handle;
    uint16_t len;
    uint8_t data[PTS_NOTE_MAX];
} note_t;

static const ble_uuid16_t s_uuid_svc = BLE_UUID16_INIT(0xA195);
static const ble_uuid16_t s_uuid_state = BLE_UUID16_INIT(0xA196);
static const ble_uuid16_t s_uuid_ctrl = BLE_UUID16_INIT(0xA197);
static const ble_uuid16_t s_uuid_hist = BLE_UUID16_INIT(0xA198);
static const ble_uuid16_t s_uuid_xfer = BLE_UUID16_INIT(0xA199);

static uint16_t s_state_handle;
static uint16_t s_ctrl_handle;
static uint16_t s_hist_handle;
static uint16_t s_xfer_handle;

static uint8_t s_addr_type;
// 连接状态的唯一来源:多个任务都会读,所以声明 volatile;
// 不再另设一个 s_connected 镜像,避免两处状态漂移。
static volatile uint16_t s_conn = BLE_HS_CONN_HANDLE_NONE;
static volatile bool s_synced;
static volatile bool s_running;
static char s_name[16];
static TaskHandle_t s_note_task;

static QueueHandle_t s_note_q;
static uint8_t s_last_resp[PTS_NOTE_MAX];
static uint8_t s_last_resp_len;
static uint32_t s_upload_total;
static uint32_t s_progress_sent;

// HISTORY / PET_LIST 流式推送(由 note 任务带间隔串行发,避免在 host 任务阻塞或挤爆 mbuf)
static volatile bool s_hist_running;
static volatile uint32_t s_hist_next;
static volatile uint32_t s_hist_end;
static volatile bool s_pet_list_running;
static volatile uint8_t s_pet_list_next;

// 整卡恢复(0x08/0x09/0x0A):最多 480 × 8 B = 3840 B
static points_restore_header_t s_restore_hdr;
static uint32_t s_restore_crc;
static uint32_t s_restore_ts;
static points_record_t *s_restore_buf;
static uint32_t s_restore_received;

static void restore_reset(void)
{
    free(s_restore_buf);
    s_restore_buf = NULL;
    s_restore_received = 0;
}

static uint16_t get_u16(const uint8_t *p)
{
    return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t get_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static void put_u16(uint8_t *p, uint16_t value)
{
    p[0] = (uint8_t)(value & 0xFFU);
    p[1] = (uint8_t)(value >> 8);
}

static void put_u32(uint8_t *p, uint32_t value)
{
    p[0] = (uint8_t)(value & 0xFFU);
    p[1] = (uint8_t)((value >> 8) & 0xFFU);
    p[2] = (uint8_t)((value >> 16) & 0xFFU);
    p[3] = (uint8_t)((value >> 24) & 0xFFU);
}

// ------------------------------------------------------------------ 发送

static bool send_note(uint16_t handle, const uint8_t *data, uint16_t len)
{
    if (s_conn == BLE_HS_CONN_HANDLE_NONE || !s_synced) return false;
    struct os_mbuf *om = ble_hs_mbuf_from_flat(data, len);
    if (om == NULL) return false;
    int rc = ble_gatts_notify_custom(s_conn, handle, om);
    if (rc != 0) {
        ESP_LOGD(TAG, "notify 0x%04x 失败: %d", handle, rc);
        return false;
    }
    return true;
}

static void send_note_reliable(uint16_t handle, const uint8_t *data, uint16_t len)
{
    for (int attempt = 0; attempt < 8; attempt++) {
        if (s_conn == BLE_HS_CONN_HANDLE_NONE || !s_synced) return;
        if (send_note(handle, data, len)) return;
        vTaskDelay(pdMS_TO_TICKS(10));
    }
    ESP_LOGW(TAG, "notify 0x%04x 重试后仍失败", handle);
}

static void enqueue_note(uint16_t handle, const uint8_t *data, uint16_t len)
{
    if (s_note_q == NULL || len > PTS_NOTE_MAX) return;
    note_t note;
    memset(&note, 0, sizeof(note));
    note.handle = handle;
    note.len = len;
    if (len > 0 && data != NULL) memcpy(note.data, data, len);
    if (xQueueSend(s_note_q, &note, 0) != pdTRUE) {
        note_t drop;
        (void)xQueueReceive(s_note_q, &drop, 0);
        (void)xQueueSend(s_note_q, &note, 0);
    }
}

static void wakeup_note_task(void)
{
    if (s_note_q == NULL) return;
    note_t wake;
    memset(&wake, 0, sizeof(wake));
    (void)xQueueSend(s_note_q, &wake, 0);
}

static void reply(uint8_t op, uint8_t status, const uint8_t *data, uint8_t len)
{
    uint8_t frame[PTS_NOTE_MAX];
    if ((size_t)len + 2U > sizeof(frame)) return;
    frame[0] = op;
    frame[1] = status;
    if (len > 0 && data != NULL) memcpy(frame + 2, data, len);
    s_last_resp_len = (uint8_t)(len + 2U);
    memcpy(s_last_resp, frame, s_last_resp_len);
    enqueue_note(s_ctrl_handle, frame, s_last_resp_len);
}

static void reply_status(uint8_t op, uint8_t status)
{
    reply(op, status, NULL, 0);
}

static void push_history_step(void)
{
    if (s_conn == BLE_HS_CONN_HANDLE_NONE) {
        s_hist_running = false;
        return;
    }
    uint32_t latest = s_hist_end;
    if (s_hist_next >= latest) {
        uint8_t frame[6];
        frame[0] = PTS_OP_SYNC;
        frame[1] = 0;
        put_u32(frame + 2, latest);
        s_last_resp_len = sizeof(frame);
        memcpy(s_last_resp, frame, sizeof(frame));
        send_note_reliable(s_ctrl_handle, frame, sizeof(frame));
        s_hist_running = false;
        return;
    }
    uint8_t record[12];
    if (points_app_history(s_hist_next, record)) {
        send_note_reliable(s_hist_handle, record, sizeof(record));
    }
    s_hist_next++;
}

static void push_pet_list_step(void)
{
    if (s_conn == BLE_HS_CONN_HANDLE_NONE) {
        s_pet_list_running = false;
        return;
    }
    uint8_t slot = s_pet_list_next;
    uint8_t frame[PTS_NOTE_MAX];
    frame[0] = PTS_OP_PET_LIST;
    frame[1] = 0;

    if (slot >= PET_SLOT_COUNT) {
        frame[2] = 0xFF;
        frame[3] = PET_SLOT_COUNT;
        s_last_resp_len = 4;
        memcpy(s_last_resp, frame, 4);
        send_note_reliable(s_ctrl_handle, frame, 4);
        s_pet_list_running = false;
        return;
    }

    // 固定推送 32 槽(物理顺序 0..31),每条 24 B:
    // [used(1), total=32, pet_id(u16), name(16), crc32(u32)]。
    pet_info_t info;
    uint8_t *data = frame + 2;
    memset(data, 0, 24);
    data[1] = PET_SLOT_COUNT;
    if (pet_store_read_slot(slot, &info)) {
        data[0] = 1;
        put_u16(data + 2, info.pet_id);
        memcpy(data + 4, info.name, PET_NAME_BYTES);
        put_u32(data + 20, info.crc);
    }
    send_note_reliable(s_ctrl_handle, frame, 26);
    s_pet_list_next++;
}

static void drain_note_queue(void)
{
    note_t note;
    while (xQueueReceive(s_note_q, &note, 0) == pdTRUE) {
        if (note.len > 0) send_note_reliable(note.handle, note.data, note.len);
    }
}

static void note_task(void *arg)
{
    (void)arg;
    note_t note;
    for (;;) {
        if (!s_hist_running && !s_pet_list_running) {
            if (xQueueReceive(s_note_q, &note, portMAX_DELAY) == pdTRUE && note.len > 0) {
                send_note_reliable(note.handle, note.data, note.len);
            }
            continue;
        }
        drain_note_queue();
        if (s_hist_running) push_history_step();
        if (s_pet_list_running) push_pet_list_step();
        if (s_hist_running || s_pet_list_running) {
            // 给 NimBLE mbuf/ACL 留喘息窗口,避免连续 notify 挤爆缓冲丢包
            vTaskDelay(pdMS_TO_TICKS(6));
        }
    }
}

// ------------------------------------------------------------------ 控制指令

// 需要家长鉴权的 CONTROL 写指令(以 App 实际门禁为准)。
// 登录前可用:BIND/AUTH、RESET_BIND(窗口制)、RESTORE_*(窗口制)、
// SYNC/PET_LIST/PET_BOOK_GET/TITLE_GET 等只读,以及 PET_CHUNK/PET_COMMIT
// (依赖已鉴权开启的上传会话,不在此重复鉴权以免打断传输)。
static bool control_requires_auth(uint8_t op)
{
    switch (op) {
    case PTS_OP_ADD:
    case PTS_OP_FEED:
    case PTS_OP_SET_PET:
    case PTS_OP_PET_BEGIN:
    case PTS_OP_PET_DELETE:
    case PTS_OP_PET_BOOK_SET_ACTIVE:
    case PTS_OP_PET_BOOK_SET_SLOT:
    case PTS_OP_TITLE_SET:
        return true;
    default:
        return false;
    }
}

static void handle_control(uint8_t *req, uint16_t len)
{
    if (len < 1) return;
    uint8_t op = req[0];
    const uint8_t *payload = req + 1;
    uint16_t plen = (uint16_t)(len - 1);
    uint8_t data[32];   // 最大响应:TITLE_GET 26 B(帧头 2 B,仍 <= NOTE 32 B)
    uint8_t slot = 0;
    uint8_t role = 0;
    points_status_t status = POINTS_OK;

    // 统一鉴权前置判断:需要鉴权的写指令未解锁直接回 UNAUTH(状态 1)。
    if (control_requires_auth(op) && !points_app_authed()) {
        reply_status(op, POINTS_ERR_UNAUTH);
        return;
    }

    switch (op) {
    case PTS_OP_BIND:
        if (plen < 10) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        status = points_app_bind(get_u32(payload), (const char *)(payload + 4), &slot, &role);
        data[0] = slot;
        data[1] = role;
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 2 : 0);
        break;

    case PTS_OP_AUTH:
        if (plen < 10) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        bool register_new = (plen >= 11) && ((payload[10] & 0x01U) != 0);
        uint8_t known_slot = plen >= 12 ? payload[11] : 0;
        status = points_app_auth(get_u32(payload), (const char *)(payload + 4), register_new,
                                 known_slot, &slot, &role);
        data[0] = slot;
        data[1] = role;
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 2 : 0);
        break;

    case PTS_OP_ADD: {
        if (plen < 9) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        int32_t total = 0;
        uint32_t count = 0;
        status = points_app_add(get_u16(payload), (int16_t)get_u16(payload + 2), payload[4],
                                get_u32(payload + 5), &total, &count);
        put_u32(data, (uint32_t)total);
        put_u32(data + 4, count);
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 8 : 0);
        break;
    }

    case PTS_OP_SYNC: {
        if (plen < 4) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint32_t since = get_u32(payload);
        uint32_t latest = points_app_write_count();
        if (since > latest) since = latest;
        s_hist_next = since;
        s_hist_end = latest;
        s_hist_running = true;
        wakeup_note_task();
        break;   // 历史推完由 note 任务补发 [0x04,0,latest]
    }

    case PTS_OP_FEED: {
        int32_t total = 0;
        uint8_t stage = 0;
        uint16_t xp = 0;
        status = points_app_feed(&total, &stage, &xp);
        put_u32(data, (uint32_t)total);
        data[4] = stage;
        put_u16(data + 5, xp);
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 7 : 0);
        break;
    }

    case PTS_OP_RESET_BIND:
        status = points_app_reset_bind();
        reply_status(op, (uint8_t)status);
        break;

    case PTS_OP_SET_PET: {
        if (plen < 2) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint16_t active = 0;
        status = points_app_set_pet(get_u16(payload), &active);
        put_u16(data, active);
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 2 : 0);
        break;
    }

    case PTS_OP_RESTORE_BEGIN: {
        uint8_t st[20];
        points_app_state(st);
        if (st[1] != POINTS_BIND_NONE && !points_app_bind_window_open()) {
            reply_status(op, POINTS_ERR_UNAUTH);
            return;
        }
        if (plen < 32) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        restore_reset();
        s_restore_hdr.total_points = get_u32(payload);
        s_restore_hdr.total_earned = get_u32(payload + 4);
        s_restore_hdr.write_count = get_u32(payload + 8);
        s_restore_hdr.pet_id = get_u16(payload + 12);
        s_restore_hdr.pet_element = payload[14];
        s_restore_hdr.pet_stage = payload[15];
        s_restore_hdr.warmth = get_u16(payload + 16);
        s_restore_hdr.growth_xp = get_u16(payload + 18);
        s_restore_hdr.feed_count = get_u16(payload + 20);
        s_restore_hdr.record_count = get_u16(payload + 22);
        s_restore_crc = get_u32(payload + 24);
        s_restore_ts = get_u32(payload + 28);
        if (s_restore_hdr.record_count > POINTS_HISTORY_CAPACITY) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint32_t bytes = (uint32_t)s_restore_hdr.record_count * sizeof(points_record_t);
        if (bytes > 0) {
            s_restore_buf = malloc(bytes);
            if (s_restore_buf == NULL) {
                reply_status(op, POINTS_ERR_NO_SPACE);
                return;
            }
        }
        reply_status(op, POINTS_OK);
        break;
    }

    case PTS_OP_RESTORE_CHUNK: {
        if (s_restore_hdr.record_count == 0 || plen < 5) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint32_t offset = get_u32(payload);
        uint16_t chunk = (uint16_t)(plen - 4);
        uint32_t total_bytes = (uint32_t)s_restore_hdr.record_count * sizeof(points_record_t);
        if (s_restore_buf == NULL || offset > total_bytes || chunk > total_bytes - offset) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        memcpy((uint8_t *)s_restore_buf + offset, payload + 4, chunk);
        if (offset + chunk > s_restore_received) s_restore_received = offset + chunk;
        reply_status(op, POINTS_OK);
        break;
    }

    case PTS_OP_RESTORE_COMMIT: {
        uint32_t total_bytes = (uint32_t)s_restore_hdr.record_count * sizeof(points_record_t);
        if (s_restore_received != total_bytes ||
            (total_bytes > 0 && points_model_crc32(s_restore_buf, total_bytes) != s_restore_crc)) {
            restore_reset();
            reply_status(op, POINTS_ERR_CRC);
            return;
        }
        status = points_app_restore(&s_restore_hdr, s_restore_buf, s_restore_ts);
        restore_reset();
        reply_status(op, (uint8_t)status);
        break;
    }

    case PTS_OP_PET_LIST: {
        // 交由 note 任务带间隔串行推送 32 槽 + 末帧 [0xFF,32],
        // 避免在 host 任务阻塞或连发 33 包挤爆 NimBLE mbuf 导致丢包超时。
        s_pet_list_next = 0;
        s_pet_list_running = true;
        wakeup_note_task();
        break;
    }

    case PTS_OP_PET_BEGIN: {
        if (plen < 10) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint8_t target = 0;
        status = pet_store_begin(get_u16(payload), get_u32(payload + 2), get_u32(payload + 6),
                                 &target);
        s_upload_total = get_u32(payload + 2);
        s_progress_sent = 0;
        data[0] = target;
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 1 : 0);
        break;
    }

    case PTS_OP_PET_CHUNK: {
        // 0x12 是 PET_XFER 的 CONTROL 兼容通道(见契约 §3 命令表),主通道仍是 0xa199。
        if (plen < 5) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint32_t offset = get_u32(payload);
        uint16_t chunk = (uint16_t)(plen - 4);
        status = pet_store_write(offset, payload + 4, chunk);
        if (status == POINTS_OK) {
            put_u32(data, pet_store_received());
            reply(op, 0, data, 4);
        } else {
            reply_status(op, (uint8_t)status);
        }
        break;
    }

    case PTS_OP_PET_COMMIT: {
        if (plen < 2) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint16_t pet_id = get_u16(payload);
        status = pet_store_commit(pet_id);
        put_u16(data, pet_id);
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 2 : 0);
        break;
    }

    case PTS_OP_PET_DELETE: {
        if (plen < 2) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint16_t pet_id = get_u16(payload);
        // 应用层编排事务顺序:先清宠物册引用并落盘,再删除宠物资源;
        // 失败时向上回具体错误码,不在资源已删后才报告书册失败。
        status = points_app_pet_delete(pet_id);
        put_u16(data, pet_id);
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 2 : 0);
        break;
    }

    // ------------------------------------------------------------ 宠物册/标题

    case PTS_OP_PET_BOOK_GET: {
        if (plen < 1) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint8_t want = payload[0];
        uint8_t used = 0;
        uint8_t active = 0;
        points_pet_slot_t info;
        status = points_app_book_get_slot(want, &used, &active, &info);
        if (status != POINTS_OK) {
            reply_status(op, (uint8_t)status);
            return;
        }
        data[0] = used;
        data[1] = active;
        data[2] = want;
        put_u16(data + 3, info.pet_id);
        data[5] = info.stage;
        put_u16(data + 6, info.warmth);
        put_u16(data + 8, info.growth_xp);
        reply(op, POINTS_OK, data, 10);
        break;
    }

    case PTS_OP_PET_BOOK_SET_ACTIVE: {
        if (plen < 1) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint8_t active = 0;
        status = points_app_book_set_active(payload[0], &active);
        data[0] = active;
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 1 : 0);
        break;
    }

    case PTS_OP_PET_BOOK_SET_SLOT: {
        if (plen < 3) {
            reply_status(op, POINTS_ERR_STATE);
            return;
        }
        uint8_t which = payload[0];
        uint16_t pet_id = get_u16(payload + 1);
        uint8_t out_slot = which;
        uint16_t out_pet_id = pet_id;
        status = points_app_book_set_slot(which, pet_id, &out_slot, &out_pet_id);
        data[0] = out_slot;
        put_u16(data + 1, out_pet_id);
        reply(op, (uint8_t)status, data, status == POINTS_OK ? 3 : 0);
        break;
    }

    case PTS_OP_TITLE_SET: {
        // 不要把 plen 先硬截到 26 B:27 B(9 个汉字)或 28 B(7 个 emoji)
        // 截在第 26 字节会切断多字节序列,导致整包被当成非法 UTF-8 拒绝。
        // 交给 points_app_title_set 按"8 字符 / 24 B"的字符边界截断。
        uint16_t title_len = plen > 64U ? 64U : plen;
        status = points_app_title_set(payload, title_len);
        reply_status(op, (uint8_t)status);
        break;
    }

    case PTS_OP_TITLE_GET: {
        char title[PTS_TITLE_BYTES];
        points_app_title_get(title);
        reply(op, POINTS_OK, (const uint8_t *)title, PTS_TITLE_BYTES);
        break;
    }

    default:
        ESP_LOGW(TAG, "未知 op 0x%02x", op);
        reply_status(op, POINTS_ERR_STATE);
        break;
    }
}

// ------------------------------------------------------------------ GATT 回调

static int on_state_access(uint16_t conn_handle, uint16_t attr_handle,
                           struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)conn_handle;
    (void)attr_handle;
    (void)arg;
    if (ctxt->op != BLE_GATT_ACCESS_OP_READ_CHR) return BLE_ATT_ERR_UNLIKELY;
    uint8_t state[20];
    points_app_state(state);
    int rc = os_mbuf_append(ctxt->om, state, sizeof(state));
    return rc == 0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
}

static int on_ctrl_access(uint16_t conn_handle, uint16_t attr_handle,
                          struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)conn_handle;
    (void)attr_handle;
    (void)arg;
    static uint8_t buffer[520];

    if (ctxt->op == BLE_GATT_ACCESS_OP_WRITE_CHR) {
        uint16_t len = OS_MBUF_PKTLEN(ctxt->om);
        if (len == 0 || len > sizeof(buffer)) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
        if (os_mbuf_copydata(ctxt->om, 0, len, buffer) != 0) return BLE_ATT_ERR_UNLIKELY;
        points_app_note_activity();
        handle_control(buffer, len);
        return 0;
    }
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        int rc = os_mbuf_append(ctxt->om, s_last_resp, s_last_resp_len);
        return rc == 0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    return BLE_ATT_ERR_UNLIKELY;
}

static int on_hist_access(uint16_t conn_handle, uint16_t attr_handle,
                          struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)conn_handle;
    (void)attr_handle;
    (void)arg;
    if (ctxt->op != BLE_GATT_ACCESS_OP_READ_CHR) return BLE_ATT_ERR_UNLIKELY;
    uint8_t record[12];
    if (!points_app_history(points_app_write_count() == 0 ? 0 : points_app_write_count() - 1,
                            record)) {
        return BLE_ATT_ERR_UNLIKELY;
    }
    int rc = os_mbuf_append(ctxt->om, record, sizeof(record));
    return rc == 0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
}

static int on_xfer_access(uint16_t conn_handle, uint16_t attr_handle,
                          struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)conn_handle;
    (void)attr_handle;
    (void)arg;
    static uint8_t buffer[520];

    if (ctxt->op == BLE_GATT_ACCESS_OP_WRITE_CHR) {
        uint16_t len = OS_MBUF_PKTLEN(ctxt->om);
        if (len == 0 || len > sizeof(buffer)) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
        if (os_mbuf_copydata(ctxt->om, 0, len, buffer) != 0) return BLE_ATT_ERR_UNLIKELY;
        points_app_note_activity();

        uint32_t offset;
        uint8_t *payload;
        uint16_t plen;
        if (buffer[0] == PTS_OP_PET_CHUNK) {
            if (len < 5) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
            offset = get_u32(buffer + 1);
            payload = buffer + 5;
            plen = (uint16_t)(len - 5);
        } else {
            offset = pet_store_received();
            payload = buffer;
            plen = len;
        }

        points_status_t status = pet_store_write(offset, payload, plen);
        uint32_t got = pet_store_received();
        s_progress_sent = got;

        // 在 0xa199 上逐包回执 [offset(u32), received(u32)] 共 8 B,App 据此做流控
        uint8_t ack8[8];
        put_u32(ack8, offset);
        put_u32(ack8 + 4, status == POINTS_OK ? got : 0);
        send_note(s_xfer_handle, ack8, sizeof(ack8));
        return 0;
    }
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        uint8_t progress[4];
        put_u32(progress, pet_store_received());
        int rc = os_mbuf_append(ctxt->om, progress, sizeof(progress));
        return rc == 0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    return BLE_ATT_ERR_UNLIKELY;
}

// ------------------------------------------------------------------ 服务定义

static const struct ble_gatt_svc_def s_services[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &s_uuid_svc.u,
        .characteristics = (struct ble_gatt_chr_def[]) {
            {
                .uuid = &s_uuid_state.u,
                .access_cb = on_state_access,
                .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_NOTIFY,
                .val_handle = &s_state_handle,
            },
            {
                .uuid = &s_uuid_ctrl.u,
                .access_cb = on_ctrl_access,
                .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_WRITE |
                         BLE_GATT_CHR_F_WRITE_NO_RSP | BLE_GATT_CHR_F_NOTIFY,
                .val_handle = &s_ctrl_handle,
            },
            {
                .uuid = &s_uuid_hist.u,
                .access_cb = on_hist_access,
                .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_NOTIFY,
                .val_handle = &s_hist_handle,
            },
            {
                .uuid = &s_uuid_xfer.u,
                .access_cb = on_xfer_access,
                .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_WRITE |
                         BLE_GATT_CHR_F_WRITE_NO_RSP | BLE_GATT_CHR_F_NOTIFY,
                .val_handle = &s_xfer_handle,
            },
            { 0 },
        },
    },
    { 0 },
};

// ------------------------------------------------------------------ GAP

static int start_advertising(void);

static int gap_event(struct ble_gap_event *event, void *arg)
{
    (void)arg;
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status == 0) {
            s_conn = event->connect.conn_handle;
            ESP_LOGI(TAG, "已连接,MTU=%u", (unsigned)ble_att_mtu(s_conn));
            // 协商 15~25 ms 连接间隔(兼顾 Android/iOS 下限),缩短 App 连续交互延迟
            struct ble_gap_upd_params upd = {
                .itvl_min = 12,
                .itvl_max = 20,
                .latency = 0,
                .supervision_timeout = 400,
                .min_ce_len = 0,
                .max_ce_len = 0,
            };
            int upd_rc = ble_gap_update_params(s_conn, &upd);
            if (upd_rc != 0) {
                ESP_LOGD(TAG, "连接参数更新请求失败 %d", upd_rc);
            }
            points_app_note_activity();
        } else {
            ESP_LOGW(TAG, "连接失败 %d", event->connect.status);
            start_advertising();
        }
        break;

    case BLE_GAP_EVENT_DISCONNECT:
        ESP_LOGI(TAG, "断开 (%d)", event->disconnect.reason);
        s_conn = BLE_HS_CONN_HANDLE_NONE;
        s_hist_running = false;
        s_pet_list_running = false;
        restore_reset();
        memset(&s_restore_hdr, 0, sizeof(s_restore_hdr));
        points_app_logout();   // 清鉴权,下一条连接需重新 AUTH
        pet_store_abort();     // 丢弃半成品上传,避免裸 CHUNK 续写
        start_advertising();
        break;

    case BLE_GAP_EVENT_ADV_COMPLETE:
        start_advertising();
        break;

    case BLE_GAP_EVENT_SUBSCRIBE:
        ESP_LOGI(TAG, "订阅 attr=%d notify=%d", event->subscribe.attr_handle,
                 (int)event->subscribe.cur_notify);
        if (event->subscribe.cur_notify && event->subscribe.attr_handle == s_state_handle) {
            points_ble_notify_state();
        }
        break;

    case BLE_GAP_EVENT_MTU:
        ESP_LOGI(TAG, "MTU 更新为 %u", (unsigned)event->mtu.value);
        break;

    default:
        break;
    }
    return 0;
}

static int start_advertising(void)
{
    struct ble_hs_adv_fields fields;
    memset(&fields, 0, sizeof(fields));
    fields.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    fields.uuids16 = (ble_uuid16_t[]){ BLE_UUID16_INIT(0xA195) };
    fields.num_uuids16 = 1;
    fields.uuids16_is_complete = 1;
    fields.name = (const uint8_t *)s_name;
    fields.name_len = (uint8_t)strlen(s_name);
    fields.name_is_complete = 1;

    int rc = ble_gap_adv_set_fields(&fields);
    if (rc != 0) {
        ESP_LOGE(TAG, "adv fields 失败 %d", rc);
        return rc;
    }

    struct ble_gap_adv_params params;
    memset(&params, 0, sizeof(params));
    params.conn_mode = BLE_GAP_CONN_MODE_UND;
    params.disc_mode = BLE_GAP_DISC_MODE_GEN;
    params.itvl_min = BLE_GAP_ADV_ITVL_MS(200);
    params.itvl_max = BLE_GAP_ADV_ITVL_MS(300);

    rc = ble_gap_adv_start(s_addr_type, NULL, BLE_HS_FOREVER, &params, gap_event, NULL);
    if (rc != 0) ESP_LOGE(TAG, "adv start 失败 %d", rc);
    return rc;
}

static void on_reset(int reason)
{
    ESP_LOGW(TAG, "host reset: %d", reason);
    s_synced = false;
    s_conn = BLE_HS_CONN_HANDLE_NONE;
}

static void on_sync(void)
{
    int rc = ble_hs_util_ensure_addr(0);
    if (rc == 0) rc = ble_hs_id_infer_auto(0, &s_addr_type);
    if (rc != 0) {
        ESP_LOGE(TAG, "地址初始化失败 %d", rc);
        return;
    }
    s_synced = true;
    start_advertising();
    ESP_LOGI(TAG, "广播中: %s", s_name);
}

static void host_task(void *arg)
{
    (void)arg;
    nimble_port_run();
    nimble_port_freertos_deinit();
}

// ------------------------------------------------------------------ 对外接口

static void build_name(void)
{
    uint8_t mac[6] = { 0 };
    if (esp_read_mac(mac, ESP_MAC_BT) != ESP_OK) {
        mac[4] = 0xAA;
        mac[5] = 0x55;
    }
    snprintf(s_name, sizeof(s_name), "AIPASS-%02X%02X", mac[4], mac[5]);
}

bool points_ble_connected(void)
{
    return s_running && s_conn != BLE_HS_CONN_HANDLE_NONE;
}

void points_ble_notify_state(void)
{
    if (s_conn == BLE_HS_CONN_HANDLE_NONE || s_note_q == NULL) return;
    uint8_t state[20];
    points_app_state(state);
    enqueue_note(s_state_handle, state, sizeof(state));
}

bool points_ble_init(void)
{
    build_name();

    s_note_q = xQueueCreate(PTS_NOTE_QUEUE, sizeof(note_t));
    if (s_note_q == NULL) return false;

    esp_err_t err = nimble_port_init();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "nimble_port_init 失败: %s", esp_err_to_name(err));
        return false;
    }

    ble_hs_cfg.reset_cb = on_reset;
    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.store_status_cb = NULL;

    ble_svc_gap_init();
    ble_svc_gatt_init();

    int rc = ble_gatts_count_cfg(s_services);
    if (rc == 0) rc = ble_gatts_add_svcs(s_services);
    if (rc != 0) {
        ESP_LOGE(TAG, "注册 GATT 失败 %d", rc);
        return false;
    }
    rc = ble_svc_gap_device_name_set(s_name);
    if (rc != 0) ESP_LOGW(TAG, "设置设备名失败 %d", rc);

    ble_att_set_preferred_mtu(517);

    if (xTaskCreate(note_task, "ble_note", 4096, NULL, 3, &s_note_task) != pdPASS) {
        return false;
    }
    nimble_port_freertos_init(host_task);
    s_running = true;
    ESP_LOGI(TAG, "NimBLE 启动: %s", s_name);
    return true;
}
