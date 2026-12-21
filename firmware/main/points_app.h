// points_app.h —— 业务服务层:唯一修改模型的地方
//
// 按键任务和 BLE 写入都调这里的接口;内部用互斥锁保护模型,再把结果画到
// points_view 上(LVGL 锁在互斥锁之内,顺序固定为 model -> LVGL)。
#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "bsp_button.h"
#include "esp_err.h"
#include "points_model.h"

// 读存档 + 建界面。必须在 bsp_lvgl_init() 之后调用。
esp_err_t points_app_init(void);

// 按键事件入口:可在按钮回调里直接调,内部只投队列,不阻塞。
void points_app_button(bsp_btn_t btn, bsp_btn_ev_t ev);

// 自开机起的单调秒数
uint32_t points_app_mono_s(void);

// 有 BLE 写入时唤醒背光/重置闲置计时
void points_app_note_activity(void);

// ------------------------------------------------------------------ BLE 业务
// pin_hash = crc32("AIPASS" + 4 位 PIN),由 App 算好传上来
points_status_t points_app_bind(uint32_t pin_hash, const char name[6], uint8_t *slot,
                                uint8_t *role);
points_status_t points_app_auth(uint32_t pin_hash, const char name[6], bool register_new,
                                uint8_t known_slot, uint8_t *slot, uint8_t *role);
points_status_t points_app_add(uint16_t seq, int16_t delta, uint8_t reason, uint32_t unix_ts,
                               int32_t *total, uint32_t *write_count);
points_status_t points_app_feed(int32_t *total, uint8_t *stage, uint16_t *xp);
points_status_t points_app_reset_bind(void);
// 旧版 0x07:重置当前出战槽为新蛋。宠物册落盘失败回 POINTS_ERR_STATE 并回滚。
points_status_t points_app_set_pet(uint16_t pet_id, uint16_t *active);
// 整卡恢复:宠物册落盘失败时整体回滚模型/书册并回 POINTS_ERR_STATE。
points_status_t points_app_restore(const points_restore_header_t *header,
                                   const points_record_t *records, uint32_t unix_ts);
bool points_app_state(uint8_t out[20]);
uint32_t points_app_write_count(void);
uint16_t points_app_active_pet(void);
bool points_app_history(uint32_t index, uint8_t out[12]);

// 本次 BLE 会话是否已鉴权(0x16/0x17/0x18 等写指令的门禁)。
bool points_app_authed(void);

// 断开连接时清理本次会话鉴权(下一条连接需重新 AUTH)。
void points_app_logout(void);

// 宠物册(4 槽独立成长)。get 读取指定槽,同时回传 used/active。
points_status_t points_app_book_get_slot(uint8_t slot, uint8_t *used, uint8_t *active,
                                         points_pet_slot_t *out);
// 切换出战槽:把目标槽进度镜像进 state.pet 并落盘。目标必须非空。
// 先同步保存宠物册;失败时整体回滚并回 POINTS_ERR_STATE,不更新镜像/主存档/UI/通知。
points_status_t points_app_book_set_active(uint8_t slot, uint8_t *active);
// 配置某槽的宠物(pet_id=0 清空),该槽重置为新蛋;若命中当前出战槽则同步镜像。
// 非 0 pet_id 已在其他槽时拒绝(返回 POINTS_ERR_STATE,目标槽不变);写回当前槽允许。
points_status_t points_app_book_set_slot(uint8_t slot, uint16_t pet_id,
                                         uint8_t *out_slot, uint16_t *out_pet_id);
// 删除宠物(0x14 编排):出战中的宠物拒绝删除(返回 POINTS_ERR_STATE)。
// 顺序:先把宠物册中引用该 pet_id 的非出战槽清空并同步落盘(无引用时不写 NVS),
// 书册保存失败直接回 POINTS_ERR_STATE 且不删除资源;书册保存成功后再删除宠物资源,
// 若资源删除失败则尽力把旧书册写回补偿并回错误(补偿写回失败只记录错误日志)。
points_status_t points_app_pet_delete(uint16_t pet_id);
// 自定义标题:校验/截断后写入宠物册。落盘失败回 POINTS_ERR_STATE 并恢复原标题。
points_status_t points_app_title_set(const uint8_t *raw, uint16_t len);
// 取线上定长标题(26 B,始终补 0);空标题也返回全 0,由显示层回退默认文案。
void points_app_title_get(char out[POINTS_TITLE_BYTES]);

// 在卡片上弹一条提示(累计显示,不阻塞)
void points_app_toast(const char *text);

bool points_app_bind_window_open(void);
