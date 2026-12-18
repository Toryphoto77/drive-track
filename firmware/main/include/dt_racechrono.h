// RaceChrono DIY BLE（服务 0x1FF8）兼容层。
//
// 把固件已有的 dt_gps_sample_t / dt_obd_sample_t 按 RaceChrono 官方格式编码，
// 经 dt_ble 的 0x1FF8 服务发出。设计约束：
//   1. 不产生新采样，不碰 GNSS / CAN 的节流与 SD 记录；
//   2. 没有 App 订阅时只做一次布尔判断就返回，CPU 开销可忽略；
//   3. 与 NUS 通道并存，同一 BLE 连接二选一使用，互不干扰。
#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "dt_types.h"

void dt_racechrono_init(void);

/// 在每次 maybe_emit() 放行一帧 GPS 时调用；内部自行判断是否需要上报。
void dt_racechrono_on_gps(const dt_gps_sample_t *sample);

/// 在每次 OBD 样本落地时调用；当前 V4.6 无 CAN 收发器，想法只在未来硬件生效。
void dt_racechrono_on_obd(const dt_obd_sample_t *sample);
