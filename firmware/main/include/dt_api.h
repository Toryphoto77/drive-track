// 设备管理命令（BLE 私有协议，替代原来的 WiFi / HTTP 接口）。
//
// App 在 NUS RX 上写一行 JSON，例如 {"cmd":"info","id":1}；
// 设备在 TX 上回一行带相同 id 的 JSON。所有命令都不会启动 WiFi。
#pragma once

#include <stdbool.h>
#include <stddef.h>

#include "cJSON.h"

// 处理一条已解析的命令。返回 true 表示命令已被本模块识别并回包。
// 未识别返回 false，由调用方回 {"t":"ack","cmd":"unknown"}。
bool dt_api_handle_root(const cJSON *root);

// 主循环调用：处理延迟关机等动作。
void dt_api_tick(void);
