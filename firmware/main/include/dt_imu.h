// IMU：Bosch BMI088（SPI 双片选），读加速度与角速度并输出姿态角。
#pragma once

#include <stdbool.h>

#include "dt_types.h"

// 返回 false 表示没有找到芯片（接线或片选不对），调用方继续跑其余功能。
bool dt_imu_start(void);

// 初始化与采样任务是否已启动，供 /api/status 如实上报。
bool dt_imu_ready(void);

// 最近一次 IMU 采样（带统一时基）；未启动/尚无采样时返回 false。
bool dt_imu_read(dt_imu_sample_t *out);

// 开机自动陀螺零偏标定是否完成（静止才标定，运动中不伪造 0 偏置）。
bool dt_imu_calibrated(void);

// 安装标定状态（供 status 回包）：当前固件只用编译期 DT_IMU_MOUNT_YAW_DEG，
// 没有运行时标定流程，所以固定返回 "none" / "idle"，不伪造标定进度。
const char *dt_imu_mount_state_name(void);
const char *dt_imu_mount_phase_name(void);
