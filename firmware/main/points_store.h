// points_store.h —— 存档:NVS `points` 命名空间,单页 A/B 双槽 + CRC32
//
// 每次保存都把整份状态写进"另一槽",写完再提交;上电时两槽都读、取序号大且
// CRC 正确的那份。这样掉电只会伤到正在写的那一槽,旧槽仍然可用。
//
// 单槽 = 12 B 槽头 + points_state_t(3972 B)= 3984 B,正好落在 4000 B 预算内,
// 也正好塞进一个 NVS page。
#pragma once

#include <stdbool.h>
#include <stddef.h>

#include "points_model.h"

#define POINTS_STORE_SLOT_MAX 4000U

// 初始化 NVS。返回 false 时上层应进入"只读/临时"模式(积分仍在内存里可用)。
bool points_store_init(void);
// 读存档;没有任何有效槽时返回 false(调用方新建一张卡)。
bool points_store_load(points_model_t *model);

// 宠物册独立 blob(key "pets",同一 namespace)。
// 宠物册加载结果。必须区分"从未写过"和"写坏了":前者可以安全迁移,
// 后者直接覆盖会丢掉另外 3 只宠物的进度。
typedef enum {
    POINTS_BOOK_LOADED = 0,      // 读到且校验通过
    POINTS_BOOK_ABSENT,          // 没有这个 key(全新卡/老卡首次升级)
    POINTS_BOOK_CORRUPT,         // 读到了但 magic/version/字段非法
} points_book_load_t;

// 读取宠物册。校验失败(CORRUPT)时若读到的 blob 长度合理(<= sizeof),
// 会把原始字节(先清零再按实际 length 拷贝)写回 *book 供上层逐项修复;
// 没有 key、打开/读取失败或长度越界时 *book 被清零。
// 仅启动阶段单线程调用。
points_book_load_t points_store_load_book(points_pet_book_t *book);

// 宠物册逐项修复结果。
typedef enum {
    POINTS_BOOK_REPAIR_REBUILT = 0,   // magic/version/长度不可信,已清空并写入合法头
    POINTS_BOOK_REPAIR_FIELDS = 1,    // 结构可信,已夹回非法字段并重算 used
} points_book_repair_t;

// 对读到的宠物册原始字节做逐项修复(纯函数,可主机测试):
// - 长度 > sizeof 或 magic/version 不匹配:整体重建(仅保留合法头,槽与标题清零);
// - 否则:保留其余槽与标题主体里未损坏的内容,非法 stage/warmth/growth_xp
//   夹回合法值,pet_id==0 的槽清零,title 末字节补 0,active 越界回 0,used 重算。
points_book_repair_t points_book_repair(points_pet_book_t *book, size_t length);
// 同步落盘宠物册(仅 68 B,写频次低:切出战/换槽/改标题/喂养后)。
bool points_store_save_book(const points_pet_book_t *book);
// 把宠物册并入下一次异步写入:与主存档同一次 save_task 落盘,保证顺序一致。
// 必须先调用 points_store_save_async() 再调本函数。
void points_store_save_book_async(const points_pet_book_t *book);
// 异步保存:同一时刻只保留最新一份,避免频繁写 flash。
void points_store_save_async(const points_model_t *model);
// 等待队列里的保存落地,并重试最近一次失败写入(关机/重启前用)。
// 超时或主存档/宠物册仍写入失败时返回 false。
bool points_store_flush(uint32_t timeout_ms);
