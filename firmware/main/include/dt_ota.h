// BLE 固件升级（无 WiFi / 无 HTTP）。
//
// 协议（与 lib/firmware_update_service.dart 对齐）：
//   App 先发 {"cmd":"ota-begin","size":N,"sha256":"..."}；
//   随后在 NUS RX 特征上写二进制帧：首字节 0x01 + 固件原始字节；
//   App 发 {"cmd":"ota-end"}，设备校验摘要后切换启动分区并重启。
//
// 固件写进当前未运行的 OTA 分区，校验摘要后才切换启动分区，
// 所以升级中途断电只会回到旧版本，不会变砖。
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// 注册 BLE 二进制帧回调（0x01 = OTA 数据）；由 main 在 BLE 初始化前调用。
void dt_ota_start(void);

/// 主循环每秒调用：到点执行延迟重启。
void dt_ota_tick(void);

/// 是否正在接收固件。
bool dt_ota_busy(void);

/// 开始升级：total 为固件字节数，sha256_hex 为 64 位十六进制摘要。
/// 失败时把原因写进 err，返回 false。
bool dt_ota_begin(size_t total, const char *sha256_hex, char *err, size_t errlen);

/// 写入一段固件数据。失败时写 err 并返回 false（调用方应中止）。
bool dt_ota_write(const uint8_t *data, size_t len, char *err, size_t errlen);

/// 校验摘要、结束写入并切换启动分区；成功后 1.5 秒重启。
bool dt_ota_finish(char *err, size_t errlen);

/// 中止升级并释放 OTA 句柄（App 主动取消 / 写失败）。
void dt_ota_abort(void);

size_t dt_ota_written(void);
size_t dt_ota_total(void);
