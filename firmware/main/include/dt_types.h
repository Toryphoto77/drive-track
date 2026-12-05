// 各传感器模块与数据处理层之间的公共数据结构。
#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    bool fix;             // 是否已定位
    uint8_t sats;         // 卫星数
    double lat;           // 十进制度，南纬为负
    double lon;           // 十进制度，西经为负
    float alt_m;
    float speed_kph;
    float course_deg;     // 航向，正北 0，顺时针
    float hdop;
    int64_t ts_us;        // 统一时基：收到该帧时的 esp_timer 微秒数
    // 逐样本 GNSS UTC（Unix 毫秒，RMC 日期 + 当前 NMEA 秒内毫秒）；0=尚未获得。
    // 只给 ts_us 时 App 只能用收包墙钟倒推采样时刻，跨设备/长行程会有偏差。
    int64_t utc_ms;
    // v1.8.5 test25：UBX-NAV-PVT 真值（U-blox 芯片直报，单位从 mm → m）。
    // 未收到 NAV-PVT 或该字段无效时 has_accuracy=false，App 端回退 HDOP 估算。
    bool has_accuracy;
    float hacc_m;         // 水平精度（米），NAV-PVT hAcc/1000
    float vacc_m;         // 垂直精度（米），NAV-PVT vAcc/1000
    float sacc_mps;       // 速度精度（米/秒），NAV-PVT sAcc/1000
    uint8_t fix_quality;  // NMEA GGA 质量，RTK 时用 carr 提升为 4/5
    uint8_t fix_type;     // UBX-NAV-PVT fixType：2=2D 3=3D 4=GNSS+DR 5=仅时间
    uint8_t carr_soln;    // 载波相位解：0=none 1=float 2=fixed
} dt_gps_sample_t;

typedef struct {
    float ax, ay, az;     // 加速度，单位 g
    float gx, gy, gz;     // 角速度，单位 deg/s
    float roll_deg;
    float pitch_deg;
    int64_t ts_us;        // 统一时基：采样时的 esp_timer 微秒数
} dt_imu_sample_t;

typedef struct {
    bool has_rpm;
    bool has_speed;
    bool has_throttle;
    bool has_coolant;
    float rpm;
    float speed_kph;
    float throttle_pct;
    float coolant_c;
} dt_obd_sample_t;

// 一段记录结束后的本机汇总。App 侧还会做更完整的走线分析，
// 这里只保留掉线时也能独立给出的关键指标。
typedef struct {
    uint32_t duration_s;
    float distance_m;
    float vmax_kph;
    float vavg_kph;
    float max_lat_g;
    float max_long_g;
    uint32_t samples;
} dt_session_summary_t;
