// pet_art.h —— 内置像素宠物的美术数据(纯 C,可在主机上跑)
//
// 每只宠物 4 个形态 × 6 帧,每帧 48×48、4 bpp(每字节 2 像素,高 4 位为左像素),
// 与 docs/CONTRACT.md §4 的 .pet 资源包格式完全一致 —— 首启时直接把这些帧写进
// pets_data 分区,App 侧读到的和用户自己上传的宠物是同一种数据结构。
//
// 像素由 tools/extract_pets.py 从 AI 设计图提取,再由 tools/build_pet_art_c.py
// 从 app/assets/pets/*.pet 烘焙进 pet_art.c,与 App 内置资源逐字节一致。
//
// 帧序列约定(契约):0~3 = 待机循环(睁眼/下沉/回弹/上浮),4~5 = 加分庆祝。
#pragma once

#include <stdint.h>

#define PET_ART_SIZE         48
#define PET_ART_FRAME_BYTES  (PET_ART_SIZE * PET_ART_SIZE / 2)   // 1152
#define PET_ART_FRAMES       6
#define PET_ART_FORMS        4
#define PET_PALETTE_ENTRIES  16

// 元素(1 火 / 2 水 / 3 雷 / 4 草 / 5 冰 / 6 岩 / 7 星) → 16 色调色板(RGB565,下标 0 为透明)
// pet_art_palette() 返回蛋形态的调色板（旧接口，保持兼容）；
// .pet 每个形态有独立调色板，写分区取数请用 pet_art_palette_for_stage()。
void pet_art_palette(uint8_t element, uint16_t out[PET_PALETTE_ENTRIES]);
void pet_art_palette_for_stage(uint8_t element, uint8_t stage,
                               uint16_t out[PET_PALETTE_ENTRIES]);

// 取一帧 48×48/4bpp 位图;未知系别退回火系,越界形态/帧号按 0 处理
void pet_art_frame(uint8_t element, uint8_t stage, uint8_t frame,
                   uint8_t out[PET_ART_FRAME_BYTES]);

// 该元素 .pet 资源包的 payload CRC32(= App 资源头里的值),首启/升级重写时校验
uint32_t pet_art_payload_crc(uint8_t element);
