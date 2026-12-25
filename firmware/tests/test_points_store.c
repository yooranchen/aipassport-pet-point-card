// 主机测试:points_store 宠物册同步写与异步 save_task 的串行化。
//
// 用 pthread 桩出最小 FreeRTOS 任务/队列/互斥量,并用 NVS 内存桩模拟
// "save_task 已取出旧 pending 但尚未提交" 的竞态窗口:验证同步
// points_store_save_book() 写入的最新册不会被随后提交的旧 pending 覆盖。
#define _POSIX_C_SOURCE 200809L

#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "nvs.h"
#include "nvs_flash.h"
#include "points_model.h"
#include "points_store.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"

static int g_checks;
static int g_failures;

#define CHECK(cond)                                                    \
    do {                                                               \
        g_checks++;                                                    \
        if (!(cond)) {                                                 \
            g_failures++;                                              \
            printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);     \
        }                                                              \
    } while (0)

#define CHECK_EQ(a, b)                                                 \
    do {                                                               \
        g_checks++;                                                    \
        long long _va = (long long)(a);                                \
        long long _vb = (long long)(b);                                \
        if (_va != _vb) {                                              \
            g_failures++;                                              \
            printf("FAIL %s:%d: %s (%lld) != %s (%lld)\n", __FILE__,   \
                   __LINE__, #a, _va, #b, _vb);                        \
        }                                                              \
    } while (0)

static void delay_ms(int ms)
{
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long)(ms % 1000) * 1000000L;
    nanosleep(&ts, NULL);
}

// ------------------------------------------------------------------ FreeRTOS 桩

typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t cv;
    size_t length;
    size_t item_size;
    size_t head;
    size_t count;
    uint8_t *storage;
} test_queue_t;

typedef struct {
    pthread_mutex_t mu;
} test_mutex_t;

QueueHandle_t xQueueCreate(size_t length, size_t item_size)
{
    if (length == 0 || item_size == 0) return NULL;
    test_queue_t *q = (test_queue_t *)calloc(1, sizeof(*q));
    if (q == NULL) return NULL;
    pthread_mutex_init(&q->mu, NULL);
    pthread_cond_init(&q->cv, NULL);
    q->length = length;
    q->item_size = item_size;
    q->storage = (uint8_t *)calloc(length, item_size);
    if (q->storage == NULL) {
        free(q);
        return NULL;
    }
    return (QueueHandle_t)q;
}

BaseType_t xQueueReceive(QueueHandle_t handle, void *item, TickType_t ticks)
{
    test_queue_t *q = (test_queue_t *)handle;
    if (q == NULL || item == NULL) return pdFALSE;
    pthread_mutex_lock(&q->mu);
    if (q->count == 0) {
        if (ticks == 0) {
            pthread_mutex_unlock(&q->mu);
            return pdFALSE;
        }
        if (ticks == portMAX_DELAY) {
            while (q->count == 0) pthread_cond_wait(&q->cv, &q->mu);
        } else {
            struct timespec deadline;
            clock_gettime(CLOCK_REALTIME, &deadline);
            deadline.tv_sec += (time_t)(ticks / 1000U);
            deadline.tv_nsec += (long)(ticks % 1000U) * 1000000L;
            if (deadline.tv_nsec >= 1000000000L) {
                deadline.tv_sec += 1;
                deadline.tv_nsec -= 1000000000L;
            }
            while (q->count == 0) {
                if (pthread_cond_timedwait(&q->cv, &q->mu, &deadline) != 0) break;
            }
        }
        if (q->count == 0) {
            pthread_mutex_unlock(&q->mu);
            return pdFALSE;
        }
    }
    memcpy(item, q->storage + q->head * q->item_size, q->item_size);
    q->head = (q->head + 1U) % q->length;
    q->count--;
    pthread_cond_broadcast(&q->cv);
    pthread_mutex_unlock(&q->mu);
    return pdTRUE;
}

BaseType_t xQueueSend(QueueHandle_t handle, const void *item, TickType_t ticks)
{
    (void)ticks;
    test_queue_t *q = (test_queue_t *)handle;
    if (q == NULL || item == NULL) return pdFALSE;
    pthread_mutex_lock(&q->mu);
    if (q->count >= q->length) {
        pthread_mutex_unlock(&q->mu);
        return pdFALSE;
    }
    size_t index = (q->head + q->count) % q->length;
    memcpy(q->storage + index * q->item_size, item, q->item_size);
    q->count++;
    pthread_cond_broadcast(&q->cv);
    pthread_mutex_unlock(&q->mu);
    return pdTRUE;
}

void xQueueOverwrite(QueueHandle_t handle, const void *item)
{
    test_queue_t *q = (test_queue_t *)handle;
    if (q == NULL || item == NULL) return;
    pthread_mutex_lock(&q->mu);
    size_t index = q->count == 0 ? q->head : (q->head + q->count - 1U) % q->length;
    memcpy(q->storage + index * q->item_size, item, q->item_size);
    if (q->count == 0) q->count = 1;
    pthread_cond_broadcast(&q->cv);
    pthread_mutex_unlock(&q->mu);
}

uint32_t uxQueueMessagesWaiting(QueueHandle_t handle)
{
    test_queue_t *q = (test_queue_t *)handle;
    if (q == NULL) return 0;
    pthread_mutex_lock(&q->mu);
    uint32_t count = (uint32_t)q->count;
    pthread_mutex_unlock(&q->mu);
    return count;
}

void vQueueDelete(QueueHandle_t handle)
{
    test_queue_t *q = (test_queue_t *)handle;
    if (q == NULL) return;
    pthread_mutex_destroy(&q->mu);
    pthread_cond_destroy(&q->cv);
    free(q->storage);
    free(q);
}

typedef struct {
    void (*fn)(void *);
    void *arg;
} task_ctx_t;

static void *task_trampoline(void *arg)
{
    task_ctx_t *ctx = (task_ctx_t *)arg;
    void (*fn)(void *) = ctx->fn;
    void *fn_arg = ctx->arg;
    free(ctx);
    fn(fn_arg);
    return NULL;
}

BaseType_t xTaskCreate(void (*task_fn)(void *), const char *name, uint32_t stack_depth,
                       void *arg, uint32_t priority, TaskHandle_t *out)
{
    (void)name;
    (void)stack_depth;
    (void)priority;
    task_ctx_t *ctx = (task_ctx_t *)malloc(sizeof(*ctx));
    if (ctx == NULL) return pdFALSE;
    ctx->fn = task_fn;
    ctx->arg = arg;
    pthread_t thread;
    if (pthread_create(&thread, NULL, task_trampoline, ctx) != 0) {
        free(ctx);
        return pdFALSE;
    }
    pthread_detach(thread);
    if (out != NULL) *out = (TaskHandle_t)(uintptr_t)1;
    return pdPASS;
}

void vTaskDelay(TickType_t ticks)
{
    delay_ms((int)ticks);
}

TickType_t xTaskGetTickCount(void)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (TickType_t)((uint64_t)now.tv_sec * 1000ULL + (uint64_t)now.tv_nsec / 1000000ULL);
}

SemaphoreHandle_t xSemaphoreCreateMutex(void)
{
    test_mutex_t *m = (test_mutex_t *)calloc(1, sizeof(*m));
    if (m == NULL) return NULL;
    pthread_mutex_init(&m->mu, NULL);
    return (SemaphoreHandle_t)m;
}

BaseType_t xSemaphoreTake(SemaphoreHandle_t handle, TickType_t ticks)
{
    (void)ticks;
    test_mutex_t *m = (test_mutex_t *)handle;
    if (m == NULL) return pdFALSE;
    pthread_mutex_lock(&m->mu);
    return pdTRUE;
}

BaseType_t xSemaphoreGive(SemaphoreHandle_t handle)
{
    test_mutex_t *m = (test_mutex_t *)handle;
    if (m == NULL) return pdFALSE;
    pthread_mutex_unlock(&m->mu);
    return pdTRUE;
}

// ------------------------------------------------------------------ NVS 桩

#define TEST_BLOB_MAX 8192

typedef struct {
    bool present;
    size_t length;
    uint8_t data[TEST_BLOB_MAX];
} test_blob_t;

static pthread_mutex_t g_nvs_mu = PTHREAD_MUTEX_INITIALIZER;
static test_blob_t g_slot_blobs[2];
static test_blob_t g_book_blob;

static test_blob_t *blob_for_key(const char *key)
{
    if (key == NULL) return NULL;
    if (strcmp(key, "slot0") == 0) return &g_slot_blobs[0];
    if (strcmp(key, "slot1") == 0) return &g_slot_blobs[1];
    if (strcmp(key, "pets") == 0) return &g_book_blob;
    return NULL;
}

const char *esp_err_to_name(esp_err_t err)
{
    switch (err) {
    case ESP_OK: return "ESP_OK";
    case ESP_ERR_NVS_NOT_FOUND: return "ESP_ERR_NVS_NOT_FOUND";
    case ESP_ERR_NVS_NOT_ENOUGH_SPACE: return "ESP_ERR_NVS_NOT_ENOUGH_SPACE";
    case ESP_ERR_NVS_INVALID_LENGTH: return "ESP_ERR_NVS_INVALID_LENGTH";
    default: return "ESP_ERR_UNKNOWN";
    }
}

esp_err_t nvs_flash_init(void)
{
    return ESP_OK;
}

esp_err_t nvs_flash_erase(void)
{
    pthread_mutex_lock(&g_nvs_mu);
    memset(&g_slot_blobs[0], 0, sizeof(g_slot_blobs[0]));
    memset(&g_slot_blobs[1], 0, sizeof(g_slot_blobs[1]));
    memset(&g_book_blob, 0, sizeof(g_book_blob));
    pthread_mutex_unlock(&g_nvs_mu);
    return ESP_OK;
}

esp_err_t nvs_open(const char *namespace_name, nvs_open_mode_t mode, nvs_handle_t *out_handle)
{
    (void)mode;
    if (namespace_name == NULL || strcmp(namespace_name, "points") != 0) {
        return ESP_ERR_NVS_NOT_FOUND;
    }
    if (out_handle != NULL) *out_handle = 1;
    return ESP_OK;
}

void nvs_close(nvs_handle_t handle)
{
    (void)handle;
}

esp_err_t nvs_get_blob(nvs_handle_t handle, const char *key, void *out_value, size_t *length)
{
    (void)handle;
    if (length == NULL) return ESP_ERR_NVS_INVALID_LENGTH;
    pthread_mutex_lock(&g_nvs_mu);
    test_blob_t *blob = blob_for_key(key);
    if (blob == NULL || !blob->present) {
        pthread_mutex_unlock(&g_nvs_mu);
        return ESP_ERR_NVS_NOT_FOUND;
    }
    if (out_value == NULL) {
        *length = blob->length;
        pthread_mutex_unlock(&g_nvs_mu);
        return ESP_OK;
    }
    if (*length < blob->length) {
        *length = blob->length;
        pthread_mutex_unlock(&g_nvs_mu);
        return ESP_ERR_NVS_INVALID_LENGTH;
    }
    memcpy(out_value, blob->data, blob->length);
    *length = blob->length;
    pthread_mutex_unlock(&g_nvs_mu);
    return ESP_OK;
}

// 竞态测试闸门:让首个写 "pets" 的 save_task 停在 nvs_set_blob 入口之前,
// 模拟「已取出旧 pending,尚未写入提交」的窗口。
static pthread_mutex_t g_hook_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_hook_cv = PTHREAD_COND_INITIALIZER;
static bool g_hook_armed;
static bool g_hook_entered;
static bool g_hook_release;
// >0:接下来 N 次写 "pets" 返回 NVS 失败,用于验证 save_task 失败保留 pending。
static int g_fail_book_writes;

static pthread_mutex_t g_slot_hook_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_slot_hook_cv = PTHREAD_COND_INITIALIZER;
static bool g_slot_hook_armed;
static bool g_slot_hook_entered;
static bool g_slot_hook_release;
// >0:接下来 N 次写 slot key 返回 NVS 失败,用于验证 write_slot 失败反馈与 retry。
static int g_fail_slot_writes;
static int g_slot_writes;

static void hook_arm(void)
{
    pthread_mutex_lock(&g_hook_mu);
    g_hook_armed = true;
    g_hook_entered = false;
    g_hook_release = false;
    pthread_mutex_unlock(&g_hook_mu);
}

static bool hook_wait_entered(int timeout_ms)
{
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += timeout_ms / 1000;
    deadline.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
    if (deadline.tv_nsec >= 1000000000L) {
        deadline.tv_sec += 1;
        deadline.tv_nsec -= 1000000000L;
    }
    pthread_mutex_lock(&g_hook_mu);
    while (!g_hook_entered) {
        if (pthread_cond_timedwait(&g_hook_cv, &g_hook_mu, &deadline) != 0) break;
    }
    bool entered = g_hook_entered;
    pthread_mutex_unlock(&g_hook_mu);
    return entered;
}

static void hook_release(void)
{
    pthread_mutex_lock(&g_hook_mu);
    g_hook_release = true;
    pthread_cond_broadcast(&g_hook_cv);
    pthread_mutex_unlock(&g_hook_mu);
}

static void slot_hook_arm(void)
{
    pthread_mutex_lock(&g_slot_hook_mu);
    g_slot_hook_armed = true;
    g_slot_hook_entered = false;
    g_slot_hook_release = false;
    pthread_mutex_unlock(&g_slot_hook_mu);
}

static bool slot_hook_wait_entered(int timeout_ms)
{
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += timeout_ms / 1000;
    deadline.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
    if (deadline.tv_nsec >= 1000000000L) {
        deadline.tv_sec += 1;
        deadline.tv_nsec -= 1000000000L;
    }
    pthread_mutex_lock(&g_slot_hook_mu);
    while (!g_slot_hook_entered) {
        if (pthread_cond_timedwait(&g_slot_hook_cv, &g_slot_hook_mu, &deadline) != 0) break;
    }
    bool entered = g_slot_hook_entered;
    pthread_mutex_unlock(&g_slot_hook_mu);
    return entered;
}

static void slot_hook_release(void)
{
    pthread_mutex_lock(&g_slot_hook_mu);
    g_slot_hook_release = true;
    pthread_cond_broadcast(&g_slot_hook_cv);
    pthread_mutex_unlock(&g_slot_hook_mu);
}

esp_err_t nvs_set_blob(nvs_handle_t handle, const char *key, const void *value, size_t length)
{
    (void)handle;
    if (key == NULL || value == NULL) return ESP_ERR_NVS_NOT_FOUND;
    if (strcmp(key, "pets") == 0) {
        pthread_mutex_lock(&g_hook_mu);
        if (g_hook_armed) {
            g_hook_armed = false;
            g_hook_entered = true;
            pthread_cond_broadcast(&g_hook_cv);
            while (!g_hook_release) pthread_cond_wait(&g_hook_cv, &g_hook_mu);
        }
        bool fail = false;
        if (g_fail_book_writes > 0) {
            g_fail_book_writes--;
            fail = true;
        }
        pthread_mutex_unlock(&g_hook_mu);
        if (fail) return ESP_ERR_NVS_NOT_ENOUGH_SPACE;
    }
    if (strncmp(key, "slot", 4) == 0) {
        pthread_mutex_lock(&g_slot_hook_mu);
        if (g_slot_hook_armed) {
            g_slot_hook_armed = false;
            g_slot_hook_entered = true;
            pthread_cond_broadcast(&g_slot_hook_cv);
            while (!g_slot_hook_release) pthread_cond_wait(&g_slot_hook_cv, &g_slot_hook_mu);
        }
        bool fail = false;
        if (g_fail_slot_writes > 0) {
            g_fail_slot_writes--;
            fail = true;
        }
        pthread_mutex_unlock(&g_slot_hook_mu);
        if (fail) return ESP_ERR_NVS_NOT_ENOUGH_SPACE;
    }
    if (length > TEST_BLOB_MAX) return ESP_ERR_NVS_NOT_ENOUGH_SPACE;
    pthread_mutex_lock(&g_nvs_mu);
    test_blob_t *blob = blob_for_key(key);
    if (blob == NULL) {
        pthread_mutex_unlock(&g_nvs_mu);
        return ESP_ERR_NVS_NOT_FOUND;
    }
    memcpy(blob->data, value, length);
    blob->length = length;
    blob->present = true;
    if (strncmp(key, "slot", 4) == 0) g_slot_writes++;
    pthread_mutex_unlock(&g_nvs_mu);
    return ESP_OK;
}

esp_err_t nvs_commit(nvs_handle_t handle)
{
    (void)handle;
    return ESP_OK;
}

esp_err_t nvs_erase_key(nvs_handle_t handle, const char *key)
{
    (void)handle;
    pthread_mutex_lock(&g_nvs_mu);
    test_blob_t *blob = blob_for_key(key);
    if (blob != NULL) {
        blob->present = false;
        blob->length = 0;
    }
    pthread_mutex_unlock(&g_nvs_mu);
    return ESP_OK;
}

// ------------------------------------------------------------------ 测试用例

static points_pet_book_t make_book(uint8_t active, const char *title)
{
    points_pet_book_t book;
    memset(&book, 0, sizeof(book));
    book.magic = POINTS_PET_BOOK_MAGIC;
    book.version = POINTS_PET_BOOK_VERSION;
    book.active = active;
    book.used = 0;
    size_t len = strlen(title);
    if (len > POINTS_TITLE_BYTES - 1U) len = POINTS_TITLE_BYTES - 1U;
    memcpy(book.title, title, len);
    return book;
}

static void set_book_slot(points_pet_book_t *book, uint8_t slot, uint16_t pet_id,
                          uint8_t stage, uint16_t warmth, uint16_t growth_xp)
{
    points_pet_slot_t *s = &book->slots[slot];
    memset(s, 0, sizeof(*s));
    s->pet_id = pet_id;
    s->stage = stage;
    s->flags = 1;
    s->warmth = warmth;
    s->growth_xp = growth_xp;
    book->used = 0;
    for (uint8_t i = 0; i < POINTS_PET_SLOTS; i++) {
        if (book->slots[i].pet_id != 0) book->used++;
    }
}

// 直接注入原始 blob,绕过 points_store_save_book 的整册写入逻辑。
static void inject_book_blob(const void *bytes, size_t length)
{
    nvs_handle_t handle;
    CHECK_EQ(nvs_open("points", NVS_READWRITE, &handle), ESP_OK);
    CHECK_EQ(nvs_set_blob(handle, "pets", bytes, length), ESP_OK);
    CHECK_EQ(nvs_commit(handle), ESP_OK);
    nvs_close(handle);
}

typedef struct {
    const points_pet_book_t *book;
    bool ok;
} sync_ctx_t;

static void *sync_writer(void *arg)
{
    sync_ctx_t *ctx = (sync_ctx_t *)arg;
    ctx->ok = points_store_save_book(ctx->book);
    return NULL;
}

int main(void)
{
    nvs_flash_erase();
    CHECK(points_store_init());
    points_model_t model;
    points_model_init(&model);

    // 1) 同步写成功后清掉旧 pending:随后启动的 save_task 不得用旧册覆盖新册。
    points_pet_book_t old_book = make_book(0, "old");
    points_pet_book_t new_book = make_book(1, "new");
    points_store_save_book_async(&old_book);
    CHECK(points_store_save_book(&new_book));
    points_store_save_async(&model);
    CHECK(points_store_flush(1000));
    delay_ms(50);
    points_pet_book_t loaded;
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_LOADED);
    CHECK_EQ(memcmp(&loaded, &new_book, sizeof(loaded)), 0);

    // 2) 竞态窗口:save_task 已取出旧 pending 并持有/等待写锁;此时同步写入新册。
    //    修复后同步写必须等 save_task 提交完旧册再提交新册,最终落盘为新册;
    //    若没有串行化,旧 pending 会在新册之后提交,把新册覆盖回旧册。
    hook_arm();
    points_pet_book_t race_old = make_book(2, "race_old");
    points_pet_book_t race_new = make_book(3, "race_new");
    points_store_save_book_async(&race_old);
    points_store_save_async(&model);
    CHECK(hook_wait_entered(2000));

    sync_ctx_t ctx;
    ctx.book = &race_new;
    ctx.ok = false;
    pthread_t writer;
    CHECK_EQ(pthread_create(&writer, NULL, sync_writer, &ctx), 0);
    delay_ms(100);
    hook_release();
    CHECK_EQ(pthread_join(writer, NULL), 0);
    CHECK(ctx.ok);
    CHECK(points_store_flush(1000));
    delay_ms(100);
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_LOADED);
    CHECK_EQ(memcmp(&loaded, &race_new, sizeof(loaded)), 0);

    // 3) 宠物册瞬时写失败:flush 自动重试一次并确认最终落盘。
    points_pet_book_t retry_book = make_book(1, "retry");
    set_book_slot(&retry_book, 0, 301, 1, 10, 20);
    g_fail_book_writes = 1;
    points_store_save_book_async(&retry_book);
    points_store_save_async(&model);
    CHECK(points_store_flush(1000));
    delay_ms(50);
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_LOADED);
    CHECK_EQ(memcmp(&loaded, &retry_book, sizeof(loaded)), 0);

    // 宠物册连续失败:首次 flush 含一次重试仍失败必须返回 false,下一次 flush
    // 再重试一次后成功;不能对上层谎报“已经全部落盘”。
    points_pet_book_t retry_twice = make_book(1, "retry2");
    g_fail_book_writes = 2;
    points_store_save_book_async(&retry_twice);
    points_store_save_async(&model);
    CHECK(!points_store_flush(1000));
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_LOADED);
    CHECK_EQ(memcmp(&loaded, &retry_book, sizeof(loaded)), 0);
    CHECK(points_store_flush(1000));
    delay_ms(50);
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_LOADED);
    CHECK_EQ(memcmp(&loaded, &retry_twice, sizeof(loaded)), 0);

    // 3b) save_task 已从队列取出但尚未写完主存档时,队列为空也不得让 flush 提前成功。
    int slot_writes_before = g_slot_writes;
    slot_hook_arm();
    points_store_save_async(&model);
    CHECK(slot_hook_wait_entered(2000));
    CHECK(!points_store_flush(30));
    slot_hook_release();
    CHECK(points_store_flush(1000));
    CHECK_EQ(g_slot_writes, slot_writes_before + 1);

    // 主存档写失败同样要反馈给 flush,并在下一次调用中重试。
    // 写槽遇到 NOT_ENOUGH_SPACE 会先删旧槽再重写一次,故 4 次失败覆盖
    // 首次写槽(2 次)与 flush 内部第一轮重试(2 次)。
    g_fail_slot_writes = 4;
    points_store_save_async(&model);
    CHECK(!points_store_flush(1000));
    CHECK(points_store_flush(1000));

    // 4) 损坏宠物册:load_book 返回 CORRUPT 时仍回传读到的原始字节,
    //    逐项修复后保住未损坏的槽与标题主体。
    points_pet_book_t good = make_book(1, "我的卡");
    set_book_slot(&good, 0, 101, 1, 10, 5);
    set_book_slot(&good, 2, 102, 2, 0, 40);
    CHECK_EQ(good.used, 2);
    CHECK(points_store_save_book(&good));
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_LOADED);
    CHECK_EQ(memcmp(&loaded, &good, sizeof(loaded)), 0);

    // 4a) 只改坏 used:回传原始字节保留两槽,修复重算 used 且其余字段不动。
    points_pet_book_t bad_used = good;
    bad_used.used = 0;
    CHECK(points_store_save_book(&bad_used));
    memset(&loaded, 0xA5, sizeof(loaded));
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_CORRUPT);
    CHECK_EQ(memcmp(&loaded, &bad_used, sizeof(loaded)), 0);
    CHECK_EQ(points_book_repair(&loaded, sizeof(loaded)), POINTS_BOOK_REPAIR_FIELDS);
    CHECK_EQ(loaded.used, 2);
    CHECK_EQ(memcmp(&loaded, &good, sizeof(loaded)), 0);

    // 4b) 改坏某槽 stage、warmth、growth_xp 与标题末字节:修复只夹回坏字段,
    //     保留 pet_id/flags/标题主体与另一个槽。
    points_pet_book_t bad_fields = good;
    bad_fields.slots[0].stage = 99;
    bad_fields.slots[0].warmth = 0xFFFF;
    bad_fields.slots[2].growth_xp = 0xFFFF;
    bad_fields.used = 3;
    bad_fields.title[POINTS_TITLE_BYTES - 1U] = 'X';
    CHECK(points_store_save_book(&bad_fields));
    memset(&loaded, 0xA5, sizeof(loaded));
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_CORRUPT);
    CHECK_EQ(memcmp(&loaded, &bad_fields, sizeof(loaded)), 0);
    CHECK(loaded.slots[0].pet_id == 101);
    CHECK_EQ(points_book_repair(&loaded, sizeof(loaded)), POINTS_BOOK_REPAIR_FIELDS);
    CHECK_EQ(loaded.used, 2);
    CHECK_EQ(loaded.slots[0].pet_id, 101);
    CHECK_EQ(loaded.slots[0].stage, POINTS_STAGE_EGG);
    CHECK_EQ(loaded.slots[0].warmth, 0);
    CHECK_EQ(loaded.slots[0].growth_xp, 5);
    CHECK_EQ(loaded.slots[2].pet_id, 102);
    CHECK_EQ(loaded.slots[2].stage, 2);
    CHECK_EQ(loaded.slots[2].growth_xp, 0);
    CHECK_EQ(loaded.slots[1].pet_id, 0);
    CHECK_EQ(memcmp(loaded.title, "我的卡", strlen("我的卡")), 0);
    CHECK_EQ(loaded.title[POINTS_TITLE_BYTES - 1U], '\0');
    // 修复结果可重新通过校验落盘/加载。
    CHECK(points_store_save_book(&loaded));
    CHECK_EQ(points_store_load_book(&bad_used), POINTS_BOOK_LOADED);

    // 4c) magic 损坏:修复返回 REBUILT,整体重置为合法头。
    points_pet_book_t bad_magic = good;
    bad_magic.magic = 0x12345678U;
    inject_book_blob(&bad_magic, sizeof(bad_magic));
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_CORRUPT);
    CHECK_EQ(loaded.magic, 0x12345678U);
    CHECK_EQ(points_book_repair(&loaded, sizeof(loaded)), POINTS_BOOK_REPAIR_REBUILT);
    CHECK_EQ(loaded.magic, POINTS_PET_BOOK_MAGIC);
    CHECK_EQ(loaded.version, POINTS_PET_BOOK_VERSION);
    CHECK_EQ(loaded.used, 0);
    CHECK_EQ(loaded.slots[0].pet_id, 0);

    // 4d) 长度越界 blob(> sizeof):按 CORRUPT 处理且不拷贝,目标清零。
    uint8_t oversize[sizeof(points_pet_book_t) + 8];
    memset(oversize, 0x5A, sizeof(oversize));
    memcpy(oversize, &good, sizeof(good));
    inject_book_blob(oversize, sizeof(oversize));
    memset(&loaded, 0xA5, sizeof(loaded));
    CHECK_EQ(points_store_load_book(&loaded), POINTS_BOOK_CORRUPT);
    points_pet_book_t zeroed;
    memset(&zeroed, 0, sizeof(zeroed));
    CHECK_EQ(memcmp(&loaded, &zeroed, sizeof(loaded)), 0);
    CHECK_EQ(points_book_repair(&loaded, sizeof(loaded)), POINTS_BOOK_REPAIR_REBUILT);
    CHECK_EQ(loaded.magic, POINTS_PET_BOOK_MAGIC);

    if (g_failures == 0) {
        printf("test_points_store: PASS (%d checks)\n", g_checks);
        return 0;
    }
    printf("test_points_store: FAIL (%d/%d checks failed)\n", g_failures, g_checks);
    return 1;
}
