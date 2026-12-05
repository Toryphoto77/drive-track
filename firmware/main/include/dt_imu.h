// IMU：Bosch BMI088（SPI 双片选），读加速度与角速度并输出姿态角。
#pragma once

#include <stdbool.h>

#include "dt_types.h"

// 返回 false 表示没有找到芯片（接线或片选不对），调用方继续跑其余功能。
bool dt_imu_start(void);

// 初始化与采样任务是否已启动，供 /api/status 如实上报。
bool dt_imu_ready(void);

// 陀螺仪是否已应答并进入采样。加速度计正常但陀螺虚焊/片选不符时为
// false：此时采样任务仍继续输出加速度与姿态，并每 5 s 后台重试陀螺。
bool dt_imu_gyro_ready(void);

// 最近一次 IMU 采样（带统一时基）；未启动/尚无采样时返回 false。
bool dt_imu_read(dt_imu_sample_t *out);

// 开机自动陀螺零偏标定是否完成（静止才标定，运动中不伪造 0 偏置）。
bool dt_imu_calibrated(void);

// ---------------- 安装标定（设备坐标 → 车辆坐标） ----------------
// 盒子在车里可以任意水平摆放；标定后用 GPS 纵向加速度作为“车头”基准，
// 把加速度/角速度旋转到车辆坐标系（X=车头、Y=车身右、Z=向上）。
typedef enum {
    DT_IMU_MOUNT_NONE = 0,   // 未标定，按编译期 DT_IMU_MOUNT_YAW_DEG
    DT_IMU_MOUNT_LEVEL = 1,  // 仅水平面（Z 已知，前向仍按编译期 yaw）
    DT_IMU_MOUNT_FULL = 2,   // 完整（Z 竖直 + X 车头都已标定）
} dt_imu_mount_state_t;

dt_imu_mount_state_t dt_imu_mount_state(void);

// 机器可读文案，供 status JSON 使用：none / level / full。
const char *dt_imu_mount_state_name(void);

// 标定阶段：idle / level / dynamic / done。
const char *dt_imu_mount_phase_name(void);

// 开始一次安装标定：先等静止 2 s 求竖直轴，再等直线加速 2 s 求车头方向。
void dt_imu_mount_cal_start(void);

// 清除已保存的安装标定，恢复按编译期 yaw 处理。
void dt_imu_mount_cal_reset(void);
