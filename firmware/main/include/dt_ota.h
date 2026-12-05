// OTA 双通道：
//   1) WiFi 热点 + HTTP（老通道，dt_ota_start 常驻）
//   2) BLE NUS 直传（App 固件升级页当前走这条）
//
// BLE 协议（与 lib/firmware_update_service.dart 对齐）：
//   RX 写一行 JSON {"cmd":"ota-begin","size":N,"sha256":"..."} -> 回 {"t":"ota","ev":"begin",...}
//   RX 写二进制帧 [0x01][固件字节...]，首字节 0x01 由 dt_ble 剥掉后转给 dt_ota_on_bin
//   RX 写一行 JSON {"cmd":"ota-end"} -> 校验摘要、写备用分区、切启动分区并重启
//   RX 写一行 JSON {"cmd":"ota-abort"} -> 放弃本次升级
// 分区表为双 OTA 各 4 MB，写入的是当前未运行的分区；中途断电 bootloader 自动回退。
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// 启动 WiFi 热点 + HTTP OTA 服务（老通道）。
void dt_ota_start(void);

// ---- BLE OTA 会话（由 dt_api.c 的 ota-begin / ota-end / ota-abort 调用）----

// 开始一次 BLE 升级：size 为固件字节数，sha256_hex 为 64 位十六进制摘要。
// 成功后进入接收态，后续二进制帧经 dt_ota_on_bin 写入备用分区。
// 失败时把原因写进 err（最多 err_len-1 字节）。
bool dt_ota_begin(size_t total, const char *sha256_hex, char *err, size_t err_len);

// 写入一片固件数据（dt_ota_on_bin 收到的一帧，已剥掉 0x01 标记）。
// 未处于升级态时静默丢弃。返回是否写入成功。
bool dt_ota_write(const uint8_t *data, size_t len);

// dt_ble 的二进制帧回调入口：升级中才转给 dt_ota_write。
void dt_ota_on_bin(const uint8_t *data, size_t len);

// 结束升级：校验摘要、esp_ota_end、切换启动分区，延迟重启让回包发出去。
bool dt_ota_finish(char *err, size_t err_len);

// 放弃升级，释放 OTA 句柄，保留旧启动分区。
void dt_ota_abort(void);

// 会话状态查询：是否升级中 / 声明的总字节数 / 已收字节数。
bool dt_ota_busy(void);
size_t dt_ota_total(void);
size_t dt_ota_written(void);

// 主循环每秒调用：升级超时保护（长时间无数据自动 abort，避免卡死）。
void dt_ota_tick(void);
