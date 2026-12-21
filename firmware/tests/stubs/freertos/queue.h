#pragma once

#include <stddef.h>
#include <stdint.h>

#include "FreeRTOS.h"

QueueHandle_t xQueueCreate(size_t length, size_t item_size);
BaseType_t xQueueReceive(QueueHandle_t queue, void *item, TickType_t ticks);
BaseType_t xQueueSend(QueueHandle_t queue, const void *item, TickType_t ticks);
void xQueueOverwrite(QueueHandle_t queue, const void *item);
uint32_t uxQueueMessagesWaiting(QueueHandle_t queue);
void vQueueDelete(QueueHandle_t queue);
