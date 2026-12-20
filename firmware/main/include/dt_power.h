// 电源与指示灯：VBAT 采样、状态灯、低电提示灯。
#pragma once

#include <stdbool.h>

// 启动 ADC 采样与灯控任务。返回 false 表示 ADC 初始化失败。
bool dt_power_start(void);

// 最近一次电池电压（mV）。未采样到返回 0。
int dt_power_batt_mv(void);

// 由电压估算的剩余电量百分比（0~100）。未采样到返回 -1。
int dt_power_batt_percent(void);

// 是否检测到正在充电（电压持续被抬高）。充电期间 dt_power_batt_percent()
// 冻结在充电前的显示值，App 用 charging 字段提示“充电中”。
bool dt_power_is_charging(void);
