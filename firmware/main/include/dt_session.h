// 会话层：把传感器数据打包成 JSON 行，负责收发、缓存与汇总。
#pragma once

#include <stddef.h>
#include <stdbool.h>

#include "dt_baro.h"
#include "dt_types.h"

void dt_session_init(void);

void dt_session_on_gps(const dt_gps_sample_t *sample);
void dt_session_on_imu(const dt_imu_sample_t *sample);
void dt_session_on_baro(const dt_baro_sample_t *sample);
void dt_session_on_obd(const dt_obd_sample_t *sample);

bool dt_session_active(void);
void dt_session_start(void);
void dt_session_stop(void);

// 最近由 GPS 速度差分得到的纵向加速度（g），约 0.1 s 平滑。
// IMU 姿态滤波用它判断“当前是否在加速/刹车”，避免把运动加速度
// 误当成坡度而从纵向 G 里扣掉；无 GPS 或数据过旧时返回 0。
float dt_session_long_accel_g(void);

// App 下发的 JSON 指令（经 BLE RX 进来）。
void dt_session_handle_command(const char *json, size_t len);

// 把最近一场由设备端 GNSS 判定出的圈速写成 JSON 数组（不含外层对象）。
// 字段：n=圈号、ms=圈速毫秒、utc=过线 Unix 毫秒、sec=分段用时数组。
// 返回写入的圈数；buf 始终以 '\0' 结尾，装不下时只写能放下的完整圈。
int dt_session_laps_json(char *buf, size_t cap);

// 由主循环每秒调用：心跳、缓存自动续传。
void dt_session_tick(void);
