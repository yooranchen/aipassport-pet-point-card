// pet_store.h —— pets_data 分区(1 MB,32 槽 × 32 KB)的宠物资源仓库
//
// 槽内布局:
//   0x00 槽头 40 B(magic/pet_id/element/state/total_len/crc/name)
//   0x40 宠物包:32 B "APET" 文件头 + 4 形态 × (8 B 形态头 + 32 B 调色板 + 6 帧 × 1152 B)
//
// 上传流程(PET_BEGIN → CHUNK… → PET_COMMIT):
//   BEGIN 优先选真正空闲/无效的槽并只做擦除,槽头保持 0xFF 无效态,会话状态只
//   留在 RAM(含 slot/pet_id/crc/received);没有空槽时仅允许"同一 pet_id 的重新
//   上传"覆写它自己的旧槽;全新 pet_id 且槽满直接回 NO_SPACE,绝不擦除其他宠物。
//   CHUNK 顺序落到 0x40 起的偏移,不依赖槽头。COMMIT 先完成长度/payload CRC
//   (32 B 文件头之后的部分,须同时与 BEGIN 的 crc 及文件头内 payload_crc32 一致)
//   等校验,再用 RAM 组装好的完整信息一次性写入 VALID 槽头(遵守 NOR 只能 1→0,
//   同一槽头绝不二次非擦除写入),随后做结构自检;结构失败则擦除该槽使其无效。
//   半成品上传(断连/中止/失败)只会让目标槽保持无效。有空槽时旧的有效槽不会被
//   提前破坏,提交成功后才替换/去重;满仓重传同一只宠物时原槽会在 BEGIN 被擦除,
//   期间断连/失败后 App 需重新上传。
#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "points_model.h"

#define PET_SLOT_COUNT          32
#define PET_SLOT_BYTES          32768
#define PET_SLOT_DATA_OFF       64
#define PET_SLOT_DATA_BYTES     (PET_SLOT_BYTES - PET_SLOT_DATA_OFF)
#define PET_FILE_HEADER_BYTES   32
#define PET_FORM_HEADER_BYTES   8
#define PET_PALETTE_BYTES       32
#define PET_FRAME_BYTES         1152
#define PET_FORM_BYTES          (PET_FORM_HEADER_BYTES + PET_PALETTE_BYTES + 6 * PET_FRAME_BYTES)
#define PET_PAYLOAD_BYTES       (4 * PET_FORM_BYTES)
#define PET_PACKAGE_BYTES       (PET_FILE_HEADER_BYTES + PET_PAYLOAD_BYTES)
#define PET_NAME_BYTES          16

typedef struct {
    uint16_t pet_id;
    uint8_t element;
    uint8_t slot;
    uint32_t total_len;
    uint32_t crc;
    char name[PET_NAME_BYTES];
} pet_info_t;

typedef struct {
    uint8_t frame_count;
    uint8_t width;
    uint8_t height;
    uint8_t bpp;
} pet_form_t;

// 找分区并扫描槽位;没有任何宠物时预置 6 只内置宠物(101-106,首启格式化)。
// 第 7 只 107"星屑小灵"的美术数据随固件烘焙在 pet_art.c,但资源包不预写入仓库,
// 由 App 经 PET_BEGIN/PET_XFER 传输写入(见 P0-1 的 payload CRC 语义)。
bool pet_store_init(void);
bool pet_store_ready(void);
uint8_t pet_store_used_count(void);
bool pet_store_read_slot(uint8_t slot, pet_info_t *info);
int pet_store_slot_of(uint16_t pet_id);
bool pet_store_find(uint16_t pet_id, pet_info_t *info);

// 上传会话
points_status_t pet_store_begin(uint16_t pet_id, uint32_t total_len, uint32_t crc, uint8_t *slot);
points_status_t pet_store_write(uint32_t offset, const void *data, uint16_t len);
uint32_t pet_store_received(void);
points_status_t pet_store_commit(uint16_t pet_id);
points_status_t pet_store_delete(uint16_t pet_id, uint16_t active_pet_id);
// 丢弃当前未完成的上传会话(断连时调用):只清零 RAM 中的 s_upload,不写槽头、
// 不触碰已 COMMIT 的有效槽(BEGIN 已把目标槽擦成无效态);无进行中会话时为空操作返回 OK。
points_status_t pet_store_abort(void);

// 渲染取数
bool pet_store_form(uint16_t pet_id, uint8_t stage, pet_form_t *form);
bool pet_store_palette(uint16_t pet_id, uint8_t stage, uint16_t out[16]);
bool pet_store_frame(uint16_t pet_id, uint8_t stage, uint8_t frame, uint8_t *out);
