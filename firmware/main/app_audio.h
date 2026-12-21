// app_audio.h —— 音效:16 kHz 单声道合成音,放在独立任务里,不阻塞 UI
//
// 音效全部由代码合成(方波/三角波/噪声),不占 Flash 资源;播放走独立任务,
// 任何调用点都可以安全地"发一条就返回"。
#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef enum {
    APP_SOUND_SELECT = 0,   // 翻页/选中
    APP_SOUND_CONFIRM,      // 确认
    APP_SOUND_FEED,         // 喂食
    APP_SOUND_POINTS,       // 加分到账
    APP_SOUND_EVOLVE,       // 进化/破壳
    APP_SOUND_ERROR,        // 余额不足/操作不允许
    APP_SOUND_ALERT,        // 提示(重置窗口等)
    APP_SOUND_COUNT,
} app_sound_t;

bool app_audio_start(uint8_t level);
void app_audio_play(app_sound_t sound);
void app_audio_set_level(uint8_t level);   // 0=静音 1=低 2=中 3=高
