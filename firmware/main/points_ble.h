// points_ble.h —— NimBLE GATT 外设:手机 App 通过它读写积分卡
//
// 服务 0xa195:
//   * 0xa196 STATE    只读 + Notify,20 B
//   * 0xa197 CONTROL  写 + Notify,指令/响应
//   * 0xa198 HISTORY  只读 + Notify,12 B/条
//   * 0xa199 PET_XFER 写 + Notify,宠物资源分片上传
#pragma once

#include <stdbool.h>

// 启动 NimBLE、注册 GATT、开始广播。返回 false 表示蓝牙没起来(不影响卡片本地使用)。
bool points_ble_init(void);
// 手机是否已连上卡片(连接即锁卡片按键,不要求已鉴权)。可从任意任务轮询。
bool points_ble_connected(void);

// 请求推送一次 STATE。可从任意任务调用,内部只入队,不阻塞。
void points_ble_notify_state(void);
