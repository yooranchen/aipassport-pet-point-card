#include "points_store.h"

#include <stddef.h>
#include <string.h>

#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "nvs.h"
#include "nvs_flash.h"

#define POINTS_STORE_MAGIC 0x50544E53U   // "PTNS"

static const char *TAG = "points_store";
static const char *NAMESPACE = "points";
static const char *SLOT_KEY[2] = { "slot0", "slot1" };
static const char *BOOK_KEY = "pets";

typedef struct {
    uint32_t magic;
    uint32_t sequence;
    uint32_t crc;
    points_state_t state;
} points_slot_t;

// 单槽必须 <= POINTS_STORE_SLOT_MAX(4000 B)
typedef char points_store_slot_fits[(sizeof(points_slot_t) <= POINTS_STORE_SLOT_MAX) ? 1 : -1];

static QueueHandle_t s_queue;
static uint32_t s_sequence;
static bool s_ready;
// 异步任务已出队但尚未 commit 完时仍为 true;flush 必须等到这一步结束,
// 不能只看队列为空就允许深睡。
static volatile bool s_save_busy;
// 宠物册快照:主存档和宠物册必须按同一顺序落盘,否则掉电后可能出现
// "积分没扣、宠物却长大了"(册先写)或"扣了分、进度没长"(档先写)。
static points_pet_book_t s_pending_book;
static bool s_pending_book_valid;
// 最近一次异步保存的状态；写入失败后保留，供 points_store_flush() 在深睡前重试。
// 与 s_pending_book 一样只由 s_book_mutex 保护。
static points_state_t s_retry_state;
static bool s_retry_state_valid;
// 宠物册写入串行化:同步 points_store_save_book() 与 save_task 的
// 「取 pending + 清标志 + nvs_set_blob/commit」必须互斥,否则 save_task
// 先取出旧 pending,随后同步写入更新册,旧 pending 提交时会把新册覆盖。
// 锁顺序固定:points_app 模型锁 -> s_book_mutex;save_task 只取 s_book_mutex,
// 绝不取模型锁,因此不会形成反向加锁。
static SemaphoreHandle_t s_book_mutex;

static bool slot_valid(const points_slot_t *slot, size_t length)
{
    if (length != sizeof(*slot)) return false;
    if (slot->magic != POINTS_STORE_MAGIC) return false;
    if (slot->state.version != POINTS_MODEL_VERSION) return false;
    if (slot->crc != points_model_crc32(slot, offsetof(points_slot_t, crc))) return false;
    if (slot->state.ledger.count > POINTS_HISTORY_CAPACITY) return false;
    if (slot->state.ledger.start >= POINTS_HISTORY_CAPACITY) return false;
    if (slot->state.pet.stage >= POINTS_STAGE_COUNT) return false;
    return true;
}

bool points_store_init(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_LOGW(TAG, "nvs init retry: %s", esp_err_to_name(err));
        nvs_flash_erase();
        err = nvs_flash_init();
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "nvs init failed: %s", esp_err_to_name(err));
        return false;
    }
    if (s_book_mutex == NULL) {
        s_book_mutex = xSemaphoreCreateMutex();
        if (s_book_mutex == NULL) {
            ESP_LOGE(TAG, "book mutex create failed");
            return false;
        }
    }
    s_ready = true;
    return true;
}

bool points_store_load(points_model_t *model)
{
    if (model == NULL || !s_ready) return false;

    nvs_handle_t handle;
    if (nvs_open(NAMESPACE, NVS_READONLY, &handle) != ESP_OK) return false;

    // 单槽约 4 KB,两槽放栈上会撑爆 main 任务默认栈(3.5 KB),必须用静态区。
    static points_slot_t slot_a;
    static points_slot_t slot_b;
    size_t length_a = sizeof(slot_a);
    size_t length_b = sizeof(slot_b);
    bool ok_a = nvs_get_blob(handle, SLOT_KEY[0], &slot_a, &length_a) == ESP_OK &&
                slot_valid(&slot_a, length_a);
    bool ok_b = nvs_get_blob(handle, SLOT_KEY[1], &slot_b, &length_b) == ESP_OK &&
                slot_valid(&slot_b, length_b);
    nvs_close(handle);

    if (!ok_a && !ok_b) return false;

    const points_slot_t *chosen = ok_a && (!ok_b || slot_a.sequence >= slot_b.sequence) ? &slot_a
                                                                                       : &slot_b;
    model->state = chosen->state;
    s_sequence = chosen->sequence;
    ESP_LOGI(TAG, "loaded slot seq=%u points=%u write=%u",
             (unsigned)s_sequence, (unsigned)model->state.ledger.total_points,
             (unsigned)model->state.ledger.write_count);
    return true;
}

// ------------------------------------------------------------------ 宠物册

static bool book_valid(const points_pet_book_t *book, size_t length)
{
    if (length != sizeof(*book)) return false;
    if (book->magic != POINTS_PET_BOOK_MAGIC) return false;
    if (book->version != POINTS_PET_BOOK_VERSION) return false;
    if (book->active >= POINTS_PET_SLOTS) return false;
    // used 必须等于真实非空槽数,否则 App 拿到的"已用槽"会与实际不符。
    uint8_t recount = 0;
    for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
        if (book->slots[i].pet_id != 0) recount++;
    }
    if (book->used != recount) return false;
    // title 定长且写入时一定补 0;最后一字节必须是 NUL,避免脏数据越界显示。
    if (book->title[POINTS_TITLE_BYTES - 1U] != '\0') return false;
    for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
        if (book->slots[i].stage >= POINTS_STAGE_COUNT) return false;
        if (book->slots[i].warmth > POINTS_EGG_WARMTH_MAX) return false;
        if (book->slots[i].growth_xp > POINTS_CHILD_XP_MAX) return false;
    }
    return true;
}

// 仅在启动阶段由 points_app_init() 在创建 save_task 之前单线程调用,
// 此时不存在并发写;故这里不取 s_book_mutex(也避免初始化期加锁顺序问题)。
points_book_load_t points_store_load_book(points_pet_book_t *book)
{
    if (book == NULL || !s_ready) return POINTS_BOOK_CORRUPT;
    // 先清零目标:ABSENT/读失败时回传确定的全零结构,也让短 blob 按实际
    // length 拷贝后尾部为 0。
    memset(book, 0, sizeof(*book));

    nvs_handle_t handle;
    if (nvs_open(NAMESPACE, NVS_READONLY, &handle) != ESP_OK) return POINTS_BOOK_ABSENT;

    // 宠物册仅 68 B,按约定可直接上栈(两个 ~4 KB 大槽才必须 static)。
    points_pet_book_t stored;
    memset(&stored, 0, sizeof(stored));
    size_t length = sizeof(stored);
    esp_err_t err = nvs_get_blob(handle, BOOK_KEY, &stored, &length);
    nvs_close(handle);

    if (err == ESP_ERR_NVS_NOT_FOUND) return POINTS_BOOK_ABSENT;
    if (err != ESP_OK) {
        ESP_LOGW(TAG, "book load failed: %s", esp_err_to_name(err));
        return POINTS_BOOK_CORRUPT;
    }
    // 长度越界(> 结构大小)不可信,不拷贝;长度合理时无论校验是否通过都把
    // 原始字节回传给调用方,避免校验失败后只能拿到零值而丢掉其余槽。
    if (length <= sizeof(stored)) {
        *book = stored;
    } else {
        ESP_LOGW(TAG, "book length %u exceeds struct %u",
                 (unsigned)length, (unsigned)sizeof(stored));
    }
    if (length != sizeof(stored) || !book_valid(&stored, length)) {
        return POINTS_BOOK_CORRUPT;
    }
    return POINTS_BOOK_LOADED;
}

points_book_repair_t points_book_repair(points_pet_book_t *book, size_t length)
{
    if (book == NULL) return POINTS_BOOK_REPAIR_REBUILT;
    bool trusted = length <= sizeof(*book) &&
                   book->magic == POINTS_PET_BOOK_MAGIC &&
                   book->version == POINTS_PET_BOOK_VERSION;
    if (!trusted) {
        memset(book, 0, sizeof(*book));
        book->magic = POINTS_PET_BOOK_MAGIC;
        book->version = POINTS_PET_BOOK_VERSION;
        return POINTS_BOOK_REPAIR_REBUILT;
    }
    if (length < sizeof(*book)) {
        memset((uint8_t *)book + length, 0, sizeof(*book) - length);
    }
    for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
        points_pet_slot_t *slot = &book->slots[i];
        if (slot->pet_id == 0) {
            memset(slot, 0, sizeof(*slot));
            continue;
        }
        if (slot->stage >= POINTS_STAGE_COUNT) slot->stage = POINTS_STAGE_EGG;
        if (slot->warmth > POINTS_EGG_WARMTH_MAX) slot->warmth = 0;
        if (slot->growth_xp > POINTS_CHILD_XP_MAX) slot->growth_xp = 0;
    }
    if (book->active >= POINTS_PET_SLOTS) book->active = 0;
    // title 定长且写入时一定补 0;末字节坏了只修末字节,保留标题主体。
    book->title[POINTS_TITLE_BYTES - 1U] = '\0';
    uint8_t used = 0;
    for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
        if (book->slots[i].pet_id != 0) used++;
    }
    book->used = used;
    return POINTS_BOOK_REPAIR_FIELDS;
}

static void book_lock(void)
{
    if (s_book_mutex != NULL) xSemaphoreTake(s_book_mutex, portMAX_DELAY);
}

static void book_unlock(void)
{
    if (s_book_mutex != NULL) xSemaphoreGive(s_book_mutex);
}

// 调用方必须已持有 s_book_mutex,锁覆盖完整的 nvs_set_blob + nvs_commit。
static bool write_book_nvs(const points_pet_book_t *book)
{
    if (book == NULL || !s_ready) return false;

    nvs_handle_t handle;
    if (nvs_open(NAMESPACE, NVS_READWRITE, &handle) != ESP_OK) return false;
    esp_err_t err = nvs_set_blob(handle, BOOK_KEY, book, sizeof(*book));
    if (err == ESP_OK) err = nvs_commit(handle);
    nvs_close(handle);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "book save failed: %s", esp_err_to_name(err));
        return false;
    }
    return true;
}

bool points_store_save_book(const points_pet_book_t *book)
{
    if (book == NULL || !s_ready) return false;
    book_lock();
    bool ok = write_book_nvs(book);
    // 同步写的是调用方此刻最新的整册;成功后清掉更旧的 pending 快照,
    // 避免 save_task 稍后用旧册把刚写入的新册覆盖。失败时保留 pending 不动。
    if (ok) s_pending_book_valid = false;
    book_unlock();
    return ok;
}

// 把宠物册并入下一次异步写入:和主存档同一次 save_task 落盘,保证顺序。
void points_store_save_book_async(const points_pet_book_t *book)
{
    if (book == NULL) return;
    book_lock();
    s_pending_book = *book;
    s_pending_book_valid = true;
    book_unlock();
}

static bool write_slot(const points_state_t *state, uint32_t sequence)
{
    nvs_handle_t handle;
    if (nvs_open(NAMESPACE, NVS_READWRITE, &handle) != ESP_OK) return false;

    // 只有 save_task 会调用这里,静态区即可,避免 4 KB 结构体压栈。
    static points_slot_t slot;
    memset(&slot, 0, sizeof(slot));
    slot.magic = POINTS_STORE_MAGIC;
    slot.sequence = sequence;
    slot.state = *state;
    slot.crc = points_model_crc32(&slot, offsetof(points_slot_t, crc));

    uint8_t index = (uint8_t)(sequence & 1U);
    esp_err_t err = nvs_set_blob(handle, SLOT_KEY[index], &slot, sizeof(slot));
    if (err == ESP_ERR_NVS_NOT_ENOUGH_SPACE) {
        // 另一槽占着页面:先删掉它再写,宁可退回上一版也不要丢整张卡
        nvs_erase_key(handle, SLOT_KEY[index ^ 1U]);
        err = nvs_set_blob(handle, SLOT_KEY[index], &slot, sizeof(slot));
    }
    if (err == ESP_OK) err = nvs_commit(handle);
    nvs_close(handle);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "save failed: %s", esp_err_to_name(err));
        return false;
    }
    return true;
}

static void save_task(void *context)
{
    (void)context;
    static points_state_t pending;
    static points_state_t newer;
    for (;;) {
        if (xQueueReceive(s_queue, &pending, portMAX_DELAY) != pdTRUE) continue;
        // 排队期间又改了:只写最后一份
        while (xQueueReceive(s_queue, &newer, 0) == pdTRUE) {
            pending = newer;
        }
        // 先写宠物册再写主存档:两份数据描述同一时刻的状态,顺序固定后
        // 掉电最多回退到"上一次一致点",不会出现账本与宠物进度互相矛盾。
        // s_book_mutex 覆盖「取 pending + 清标志 + NVS 写入提交」全过程,
        // 与同步 points_store_save_book() 串行化,旧 pending 不会晚于新册落盘。
        points_pet_book_t book;
        bool has_book;
        bool book_ok = true;
        book_lock();
        has_book = s_pending_book_valid;
        if (has_book) {
            book = s_pending_book;
            s_pending_book_valid = false;
            if (!write_book_nvs(&book)) {
                // NVS 瞬时失败:恢复 pending 标志(持锁期间 s_pending_book
                // 未被改写,仍是这份 book),让下一次 save_task/同步写重试。
                s_pending_book_valid = true;
                book_ok = false;
                ESP_LOGW(TAG, "book save failed in save_task, keep pending for retry");
            }
        }
        book_unlock();
        bool slot_ok = write_slot(&pending, ++s_sequence);
        // 与 save_async 的入队共用 book_lock:只有队列真空且没有新请求时才结束忙碌态。
        book_lock();
        if (uxQueueMessagesWaiting(s_queue) == 0) {
            s_save_busy = false;
            if (book_ok && slot_ok) {
                s_retry_state_valid = false;
            } else {
                s_retry_state = pending;
                s_retry_state_valid = true;
            }
        }
        book_unlock();
    }
}

void points_store_save_async(const points_model_t *model)
{
    if (model == NULL) return;
    if (!s_ready) return;
    if (s_queue == NULL) {
        s_queue = xQueueCreate(1, sizeof(points_state_t));
        if (s_queue == NULL) return;
        if (xTaskCreate(save_task, "points_save", 4096, NULL, 3, NULL) != pdPASS) {
            vQueueDelete(s_queue);
            s_queue = NULL;
            return;
        }
    }
    // 队列深度 1:满了就覆盖,避免堆积写放大。busy/入队与 save_task 收尾
    // 共用 book_lock,flush 因而不会在“刚出队、还没开始写”的窗口误判为空闲。
    book_lock();
    s_retry_state = model->state;
    s_retry_state_valid = true;
    s_save_busy = true;
    if (xQueueSend(s_queue, &model->state, 0) != pdTRUE) {
        xQueueOverwrite(s_queue, &model->state);
    }
    book_unlock();
}

bool points_store_flush(uint32_t timeout_ms)
{
    if (s_queue == NULL) return true;
    TickType_t deadline = xTaskGetTickCount() + pdMS_TO_TICKS(timeout_ms);
    bool retried_unsaved = false;
    for (;;) {
        book_lock();
        bool idle = uxQueueMessagesWaiting(s_queue) == 0 && !s_save_busy;
        if (idle && s_retry_state_valid && !retried_unsaved) {
            // 第一次 flush 检查到上次写入失败时补发一次重试；仍失败则直接返回，
            // 由上层延后重试，避免在 NVS 持续故障时空转写 Flash。
            s_save_busy = true;
            if (xQueueSend(s_queue, &s_retry_state, 0) != pdTRUE) {
                xQueueOverwrite(s_queue, &s_retry_state);
            }
            retried_unsaved = true;
            idle = false;
        } else if (idle && s_pending_book_valid && !s_retry_state_valid) {
            book_unlock();
            ESP_LOGE(TAG, "book pending without retry state");
            return false;
        } else if (idle && s_retry_state_valid) {
            book_unlock();
            return false;
        }
        book_unlock();
        if (idle) return true;
        if (xTaskGetTickCount() > deadline) return false;
        vTaskDelay(pdMS_TO_TICKS(5));
    }
}
