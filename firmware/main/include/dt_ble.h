// BLE 数据通道：Nordic UART Service（与 App 现有 NUS 订阅逻辑一致）。
#pragma once

#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

// 设备广播名，形如 DriveTrack-A1B2。
void dt_ble_init(const char *device_name);

bool dt_ble_connected(void);

// 发送一整行 JSON（内部补 '\n' 并按 MTU 分片）。未连接返回 false。
bool dt_ble_send_line(const char *line);

// App 通过 RX 特征下发的指令（一行 JSON），在此注册回调。
typedef void (*dt_ble_cmd_cb_t)(const char *json, size_t len);
void dt_ble_set_cmd_callback(dt_ble_cmd_cb_t cb);

// 二进制帧：RX 写入首字节为 0x01 表示紧随其后的原始字节（OTA 固件块），
// 交给下面的回调，避免 base64 膨胀；其余情况按 JSON 文本命令处理。
typedef void (*dt_ble_bin_cb_t)(const uint8_t *data, size_t len);
void dt_ble_set_bin_callback(dt_ble_bin_cb_t cb);

// ---- RaceChrono DIY 兼容（0x1FF8 独立 GATT 服务）----
// 与 NUS 并存于同一个 BLE 连接，不占用/不改动 NUS 文本通道。
// 只有对方订阅了对应特征时才真正 notify，未订阅时仅做一次布尔判断。
void dt_ble_rc_notify_gps(const uint8_t *main20, const uint8_t *time3);
void dt_ble_rc_notify_can(uint32_t packet_id, const uint8_t *payload,
                          size_t len);
bool dt_ble_rc_gps_subscribed(void);
bool dt_ble_rc_can_subscribed(void);
