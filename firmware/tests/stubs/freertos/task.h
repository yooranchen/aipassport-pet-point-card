#pragma once

#include <stdint.h>

#include "FreeRTOS.h"

BaseType_t xTaskCreate(void (*task_fn)(void *), const char *name, uint32_t stack_depth,
                       void *arg, uint32_t priority, TaskHandle_t *out);
void vTaskDelay(TickType_t ticks);
TickType_t xTaskGetTickCount(void);
