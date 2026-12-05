// GNSS：串口读 NMEA 整句，解析定位与速度，转交会话层。
#pragma once

#include <stdbool.h>

#include "dt_types.h"

void dt_gnss_start(void);

// 最近一条 NMEA 的定位状态与卫星数，供 /api/status 使用。
bool dt_gnss_last_fix(void);
int dt_gnss_last_sats(void);

// 取最近一次解析出的完整定位快照（含高度、精度、定位质量）。
// 气压高度校准需要 GPS 的 MSL 高度作为真值参考。
bool dt_gnss_latest(dt_gps_sample_t *out);

// 当前导航/上报频率；只接受硬件支持的 10 / 20 / 25 Hz。
// 设置会写入 NVS，掉电后恢复；非法档位返回 false。
int dt_gnss_rate_hz(void);
bool dt_gnss_set_rate(int hz);

// v1.8.5 test27：GPS 绝对时间（RMC UTC，Unix 毫秒）；0 = 尚未获得。
// SD 脱机记录只有 esp_timer 时基，会话起始行带上它，App 回传后
// 才能还原真实发车时刻。
int64_t dt_gnss_epoch_ms(void);
