// 会话层：把传感器数据打成 JSON 行，实时经 BLE 推送，同时按需落盘；
// 记录结束后给出本机汇总（里程、极速、最大侧向/纵向 G）。
// 真正的走线对比与完整分析在 App 侧做，这里只保证原始数据足够密、足够准。
#include "dt_session.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "cJSON.h"
#include "esp_log.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"

#include "dt_api.h"
#include "dt_ble.h"
#include "dt_config.h"
#include "dt_gnss.h"
#include "dt_power.h"
#include "dt_racechrono.h"
#include "dt_store.h"
#include "dt_types.h"

static const char *TAG = "dt_session";

#define SESSION_LINE_MAX 320
#define G 9.80665f
#define DEG2RAD 0.01745329252
#define LAP_MAX 256
#define LAP_SECTOR_MAX 2

// 设备端计时线：点 + 行车方向单位向量（东 / 北分量）+ 判定半宽。
// App 开录前经 BLE `lap-line` 下发，固件用自己的 GNSS 判断过线。
typedef struct {
    bool set;
    double lat;
    double lon;
    double dir_e;
    double dir_n;
    float half_width_m;
    bool prev_valid;
    double prev_signed;
    double prev_lat;
    double prev_lon;
    int64_t prev_us;
    int64_t prev_utc;
} lap_line_t;

typedef struct {
    uint32_t n;                  // 圈号，从 1 开始
    uint32_t ms;                 // 圈速（毫秒）
    int64_t utc_ms;              // 过线 UTC（Unix 毫秒，0=无）
    uint8_t sec_n;               // 分段用时个数（0=无分段）
    uint32_t sec_ms[LAP_SECTOR_MAX + 1];
} lap_record_t;

static lap_line_t s_lap_start;
static lap_line_t s_lap_sector[LAP_SECTOR_MAX];
static uint8_t s_lap_sector_n;
static uint32_t s_lap_min_ms = 30000;
static bool s_lap_timing;
static int64_t s_lap_start_us;
static bool s_lap_sector_crossed[LAP_SECTOR_MAX];
static int64_t s_lap_sector_us[LAP_SECTOR_MAX];
static lap_record_t s_laps[LAP_MAX];
static uint32_t s_lap_count;
static uint32_t s_lap_seq;
// GNSS 任务写圈速、BLE 任务读圈速，临界区只保护这组计数与记录。
static portMUX_TYPE s_lap_mux = portMUX_INITIALIZER_UNLOCKED;
// 本次 start 之前是否刚下发过起终点线；没有就清掉上一场残留的线，
// 避免旧 App 只发 start 时沿用旧赛道误判圈速。
static bool s_lap_line_fresh;

static bool s_active;
static uint32_t s_session_id;
static int64_t s_start_us;
static dt_session_summary_t s_summary;

static bool s_have_last_fix;
static int64_t s_last_fix_us;
static float s_speed_filtered;
static float s_prev_speed_kph;
static float s_long_g_ema;
// 全程可用的 GPS 纵向加速度（不依赖是否在录制），供 IMU 姿态滤波判断
// 当前是“真加速/刹车”还是“坡度”。
static float s_gps_acc_g;
static float s_gps_prev_speed_kph;
static int64_t s_gps_prev_us;
static int64_t s_gps_acc_us;
static int64_t s_last_hb_us;
// v0.7.12：横向 G 的角速度滤波状态。v×ω 对单帧尖峰极其敏感，
// 过坎/路面振动产生的 30~40 dps 毛刺在 60 km/h 下就是 1g 假峰值。
static float s_gz_hist[3];
static int s_gz_idx;
static bool s_gz_has_sample;
static float s_gz_filtered;

static void emit(const char *line)
{
    // SD 模式：全量独立记录，BLE 发不发都落盘，手机没电/没连也能跑完整场。
    // 片内 SPIFFS：只在 BLE 发不出去时缓存，避免把 Flash 写满。
    bool sent = dt_ble_send_line(line);
    if (s_active && (dt_store_is_sd() || !sent)) {
        dt_store_write_line(line, sent);
    }
}

// 圈速行必须无条件落进当前 session 文件，方便整场回传；
// 不能因为 BLE 已经发出去就跳过 SPIFFS 缓存。
static void emit_persist(const char *line)
{
    bool sent = dt_ble_send_line(line);
    if (s_active) {
        dt_store_write_line(line, sent);
    }
}

// ---------------------------------------------------------------- lap lines

static void lap_reset_sector_progress(void)
{
    for (uint8_t i = 0; i < LAP_SECTOR_MAX; i++) {
        s_lap_sector_crossed[i] = false;
        s_lap_sector_us[i] = 0;
        s_lap_sector[i].prev_valid = false;
    }
}

static void lap_reset_progress(void)
{
    s_lap_timing = false;
    s_lap_start_us = 0;
    s_lap_start.prev_valid = false;
    lap_reset_sector_progress();
}

// App 开始新一场时清空上一场圈速；计时线配置保留，避免重连后重复下发。
static void lap_session_reset(void)
{
    portENTER_CRITICAL(&s_lap_mux);
    s_lap_count = 0;
    s_lap_seq = 0;
    portEXIT_CRITICAL(&s_lap_mux);
    lap_reset_progress();
}

static void lap_clear_lines(void)
{
    s_lap_start.set = false;
    s_lap_start.prev_valid = false;
    for (uint8_t i = 0; i < LAP_SECTOR_MAX; i++) {
        s_lap_sector[i].set = false;
        s_lap_sector[i].prev_valid = false;
        s_lap_sector_crossed[i] = false;
        s_lap_sector_us[i] = 0;
    }
    s_lap_sector_n = 0;
    s_lap_timing = false;
    s_lap_start_us = 0;
}

static bool lap_apply_line(const cJSON *root)
{
    const cJSON *n = cJSON_GetObjectItemCaseSensitive(root, "n");
    const cJSON *lat = cJSON_GetObjectItemCaseSensitive(root, "lat");
    const cJSON *lon = cJSON_GetObjectItemCaseSensitive(root, "lon");
    const cJSON *hdg = cJSON_GetObjectItemCaseSensitive(root, "hdg");
    const cJSON *w = cJSON_GetObjectItemCaseSensitive(root, "w");
    if (!cJSON_IsNumber(lat) || !cJSON_IsNumber(lon) ||
        !cJSON_IsNumber(hdg) || !cJSON_IsNumber(w)) {
        return false;
    }
    int index = cJSON_IsNumber(n) ? n->valueint : 0;
    if (index < 0 || index > LAP_SECTOR_MAX) {
        return false;
    }
    if (lat->valuedouble < -90.0 || lat->valuedouble > 90.0 ||
        lon->valuedouble < -180.0 || lon->valuedouble > 180.0 ||
        (lat->valuedouble == 0.0 && lon->valuedouble == 0.0)) {
        return false;
    }
    if (!(w->valuedouble > 0.0) || w->valuedouble > 500.0) {
        return false;
    }

    double rad = hdg->valuedouble * DEG2RAD;
    lap_line_t *line =
        index == 0 ? &s_lap_start : &s_lap_sector[index - 1];
    line->lat = lat->valuedouble;
    line->lon = lon->valuedouble;
    line->dir_e = sin(rad);
    line->dir_n = cos(rad);
    line->half_width_m = (float)w->valuedouble;
    line->prev_valid = false;
    line->set = true;

    if (index == 0) {
        const cJSON *min_ms = cJSON_GetObjectItemCaseSensitive(root, "min");
        if (cJSON_IsNumber(min_ms) && min_ms->valueint >= 1000) {
            s_lap_min_ms = (uint32_t)min_ms->valueint;
        }
        // 新一轮计时先清掉上一场的分段线；App 随后按需重新下发。
        for (uint8_t i = 0; i < LAP_SECTOR_MAX; i++) {
            s_lap_sector[i].set = false;
        }
        s_lap_sector_n = 0;
        // 重新下发起终点线后，从下一次过线重新开始计时。
        s_lap_timing = false;
        s_lap_start_us = 0;
        s_lap_line_fresh = true;
    } else {
        s_lap_sector_n = (uint8_t)index;
        s_lap_sector_crossed[index - 1] = false;
        s_lap_sector_us[index - 1] = 0;
    }
    return true;
}

// 判断当前定位点是否正向穿过计时线（带符号距离由负变正，且横向偏移
// 在判定半宽内）。返回过线时刻（esp_timer 微秒）与 UTC 毫秒。
static bool lap_check_cross(lap_line_t *line, const dt_gps_sample_t *sample,
                            int64_t *cross_us, int64_t *cross_utc)
{
    if (!line->set) {
        return false;
    }
    int64_t now_us =
        sample->ts_us > 0 ? sample->ts_us : esp_timer_get_time();
    double coslat = cos(sample->lat * DEG2RAD);
    double east = (sample->lon - line->lon) * coslat * 111320.0;
    double north = (sample->lat - line->lat) * 110540.0;
    double signed_m = east * line->dir_e + north * line->dir_n;

    bool hit = false;
    if (line->prev_valid && line->prev_signed < 0.0 && signed_m >= 0.0) {
        double denom = line->prev_signed - signed_m;
        double f = denom != 0.0 ? line->prev_signed / denom : 1.0;
        if (f < 0.0) f = 0.0;
        if (f > 1.0) f = 1.0;
        // 过线点横向偏移按插值位置计算，避免高速时用当前点误判。
        double clat = line->prev_lat + (sample->lat - line->prev_lat) * f;
        double clon = line->prev_lon + (sample->lon - line->prev_lon) * f;
        double cosc = cos(clat * DEG2RAD);
        double ce = (clon - line->lon) * cosc * 111320.0;
        double cn = (clat - line->lat) * 110540.0;
        double lateral = ce * (-line->dir_n) + cn * line->dir_e;
        if (fabs(lateral) <= line->half_width_m) {
            int64_t prev_us = line->prev_us;
            *cross_us = prev_us + (int64_t)(f * (double)(now_us - prev_us));
            if (line->prev_utc > 0 && sample->utc_ms > 0) {
                *cross_utc =
                    line->prev_utc +
                    (int64_t)(f * (double)(sample->utc_ms - line->prev_utc));
            } else {
                *cross_utc =
                    sample->utc_ms > 0 ? sample->utc_ms : line->prev_utc;
            }
            hit = true;
        }
    }

    line->prev_signed = signed_m;
    line->prev_lat = sample->lat;
    line->prev_lon = sample->lon;
    line->prev_us = now_us;
    line->prev_utc = sample->utc_ms;
    line->prev_valid = true;
    return hit;
}

static void lap_emit_record(const lap_record_t *r)
{
    char line[SESSION_LINE_MAX];
    int off = snprintf(line, sizeof(line),
                       "{\"t\":\"lap\",\"sid\":%u,\"n\":%u,\"ms\":%u,"
                       "\"utc\":%lld,\"sec\":[",
                       (unsigned)s_session_id, (unsigned)r->n,
                       (unsigned)r->ms, (long long)r->utc_ms);
    if (off < 0) {
        return;
    }
    for (uint8_t i = 0; i < r->sec_n && off < (int)sizeof(line); i++) {
        off += snprintf(line + off, sizeof(line) - (size_t)off, "%s%u",
                        i == 0 ? "" : ",", (unsigned)r->sec_ms[i]);
    }
    snprintf(line + off, sizeof(line) - (size_t)off, "]}");
    emit_persist(line);
}

// 每个有效定位点调用一次。第一次过线只开始计时，之后每次过线结算一圈；
// 过线间隔小于 App 下发的最短圈时长的抖动直接忽略。
static void lap_on_fix(const dt_gps_sample_t *sample)
{
    if (!s_active || !sample->fix || !s_lap_start.set) {
        return;
    }

    int64_t cross_us = 0;
    int64_t cross_utc = 0;
    bool crossed =
        lap_check_cross(&s_lap_start, sample, &cross_us, &cross_utc);

    if (crossed) {
        if (!s_lap_timing) {
            s_lap_timing = true;
            s_lap_start_us = cross_us;
            lap_reset_sector_progress();
        } else {
            int64_t dur_us = cross_us - s_lap_start_us;
            if (dur_us >= (int64_t)s_lap_min_ms * 1000) {
                lap_record_t rec;
                memset(&rec, 0, sizeof(rec));
                rec.n = ++s_lap_seq;
                rec.ms = (uint32_t)(dur_us / 1000);
                rec.utc_ms = cross_utc;
                // 所有分段点都触发才输出分段，缺段不猜。
                bool all_sectors = s_lap_sector_n > 0;
                for (uint8_t i = 0; i < s_lap_sector_n; i++) {
                    if (!s_lap_sector[i].set ||
                        !s_lap_sector_crossed[i]) {
                        all_sectors = false;
                        break;
                    }
                }
                if (all_sectors) {
                    uint32_t prev_ms = 0;
                    for (uint8_t i = 0; i < s_lap_sector_n; i++) {
                        int64_t split_us =
                            s_lap_sector_us[i] - s_lap_start_us;
                        uint32_t at_ms = split_us > 0
                                             ? (uint32_t)(split_us / 1000)
                                             : 0;
                        if (at_ms < prev_ms) at_ms = prev_ms;
                        if (at_ms > rec.ms) at_ms = rec.ms;
                        rec.sec_ms[i] = at_ms - prev_ms;
                        prev_ms = at_ms;
                    }
                    rec.sec_ms[s_lap_sector_n] =
                        rec.ms > prev_ms ? rec.ms - prev_ms : 0;
                    rec.sec_n = (uint8_t)(s_lap_sector_n + 1);
                }

                portENTER_CRITICAL(&s_lap_mux);
                if (s_lap_count < LAP_MAX) {
                    s_laps[s_lap_count++] = rec;
                } else {
                    memmove(&s_laps[0], &s_laps[1],
                            sizeof(lap_record_t) * (LAP_MAX - 1));
                    s_laps[LAP_MAX - 1] = rec;
                }
                portEXIT_CRITICAL(&s_lap_mux);
                lap_emit_record(&rec);
                ESP_LOGI(TAG, "第 %u 圈 %.3f s（设备端过线）",
                         (unsigned)rec.n, rec.ms / 1000.0);
                s_lap_start_us = cross_us;
                lap_reset_sector_progress();
            }
        }
    }

    if (!s_lap_timing) {
        return;
    }
    for (uint8_t i = 0; i < s_lap_sector_n; i++) {
        if (!s_lap_sector[i].set || s_lap_sector_crossed[i]) {
            continue;
        }
        int64_t sec_us = 0;
        int64_t sec_utc = 0;
        if (lap_check_cross(&s_lap_sector[i], sample, &sec_us, &sec_utc)) {
            s_lap_sector_crossed[i] = true;
            s_lap_sector_us[i] = sec_us;
        }
    }
}

#define LAP_JSON_MAX 64
int dt_session_laps_json(char *buf, size_t cap)
{
    if (buf == NULL || cap == 0) {
        return 0;
    }
    // 快照最近 64 圈，避免长时间持锁影响 25 Hz 定位处理。
    static lap_record_t snap[LAP_JSON_MAX];
    uint32_t count = 0;
    portENTER_CRITICAL(&s_lap_mux);
    count = s_lap_count;
    uint32_t first = count > LAP_JSON_MAX ? count - LAP_JSON_MAX : 0;
    uint32_t n = count - first;
    if (n > 0) {
        memcpy(snap, &s_laps[first], sizeof(lap_record_t) * n);
    }
    portEXIT_CRITICAL(&s_lap_mux);

    size_t off = 0;
    int written = 0;
    off += (size_t)snprintf(buf, cap, "[");
    for (uint32_t i = 0; i < n; i++) {
        const lap_record_t *r = &snap[i];
        char item[192];
        int len = snprintf(item, sizeof(item),
                           "%s{\"n\":%u,\"ms\":%u,\"utc\":%lld,\"sec\":[",
                           written == 0 ? "" : ",", (unsigned)r->n,
                           (unsigned)r->ms, (long long)r->utc_ms);
        if (len < 0 || len >= (int)sizeof(item)) {
            break;
        }
        for (uint8_t k = 0; k < r->sec_n && len < (int)sizeof(item); k++) {
            len += snprintf(item + len, sizeof(item) - (size_t)len, "%s%u",
                            k == 0 ? "" : ",", (unsigned)r->sec_ms[k]);
        }
        if (len < 0 || len >= (int)sizeof(item)) {
            break;
        }
        len += snprintf(item + len, sizeof(item) - (size_t)len, "]}");
        if (len <= 0 || off + (size_t)len + 2 >= cap) {
            break;
        }
        memcpy(buf + off, item, (size_t)len);
        off += (size_t)len;
        written++;
    }
    snprintf(buf + off, cap - off, "]");
    return written;
}

void dt_session_init(void)
{
    s_start_us = esp_timer_get_time();
    dt_store_set_recording(false);
    dt_ble_set_cmd_callback(dt_session_handle_command);
}

void dt_session_on_gps(const dt_gps_sample_t *sample)
{
    if (sample == NULL) {
        return;
    }

    char line[SESSION_LINE_MAX];
    // v1.8.5 test25：GPS 帧带上 UBX-NAV-PVT 真值（若有）。App 端读取
    // hacc/vacc/sacc/fixq/carr 就能拿到 mm 级精度与 RTK 状态，不必自己解 UBX。
    // 没有真值时只输出 hdop，App 回退 HDOP×2.5 估算。
    if (sample->has_accuracy) {
        snprintf(line, sizeof(line),
                 "{\"t\":\"gps\",\"fix\":%d,\"sats\":%u,\"lat\":%.7f,\"lon\":%.7f,"
                 "\"alt\":%.1f,\"spd\":%.2f,\"cog\":%.1f,\"hdop\":%.1f,"
                 "\"hacc\":%.3f,\"vacc\":%.3f,\"sacc\":%.3f,\"fixq\":%u,"
                 "\"carr\":%u,\"ft\":%u,\"utc\":%lld,\"ts\":%lld}",
                 sample->fix ? 1 : 0, (unsigned)sample->sats, sample->lat,
                 sample->lon, sample->alt_m, sample->speed_kph,
                 sample->course_deg, sample->hdop, sample->hacc_m,
                 sample->vacc_m, sample->sacc_mps,
                 (unsigned)sample->fix_quality, (unsigned)sample->carr_soln,
                 (unsigned)sample->fix_type, (long long)sample->utc_ms,
                 (long long)(sample->ts_us > 0 ? sample->ts_us
                                               : esp_timer_get_time()));
    } else {
        snprintf(line, sizeof(line),
                 "{\"t\":\"gps\",\"fix\":%d,\"sats\":%u,\"lat\":%.7f,\"lon\":%.7f,"
                 "\"alt\":%.1f,\"spd\":%.2f,\"cog\":%.1f,\"hdop\":%.1f,"
                 "\"fixq\":%u,\"ft\":%u,\"utc\":%lld,\"ts\":%lld}",
                 sample->fix ? 1 : 0, (unsigned)sample->sats, sample->lat,
                 sample->lon, sample->alt_m, sample->speed_kph,
                 sample->course_deg, sample->hdop,
                 (unsigned)sample->fix_quality, (unsigned)sample->fix_type,
                 (long long)sample->utc_ms,
                 (long long)(sample->ts_us > 0 ? sample->ts_us
                                               : esp_timer_get_time()));
    }
    emit(line);

    if (!sample->fix) {
        return;
    }

    // GPS 纵向加速度：用样本时标算 dt，5 ms~1 s 之外视为无效帧。
    // 不受录制状态影响——实时 G 页在未开录时也要用到它。
    int64_t gps_us =
        sample->ts_us > 0 ? sample->ts_us : esp_timer_get_time();
    if (s_gps_prev_us > 0) {
        int64_t dt_us = gps_us - s_gps_prev_us;
        if (dt_us >= 5000 && dt_us <= 1000000) {
            float acc =
                ((sample->speed_kph - s_gps_prev_speed_kph) / 3.6f) /
                ((float)dt_us / 1e6f) / G;
            if (fabsf(acc) < 2.0f) {
                s_gps_acc_g = 0.7f * s_gps_acc_g + 0.3f * acc;
                s_gps_acc_us = gps_us;
            }
        }
    }
    s_gps_prev_us = gps_us;
    s_gps_prev_speed_kph = sample->speed_kph;

    s_speed_filtered = 0.7f * s_speed_filtered + 0.3f * sample->speed_kph;
    if (s_speed_filtered > s_summary.vmax_kph) {
        s_summary.vmax_kph = s_speed_filtered;
    }

    if (s_active) {
        // v0.7.18：设备端判圈。用固件自己的 GNSS 定位过线，不依赖手机
        // 是否在线；圈速同时落 session 文件，回传后仍可核对。
        lap_on_fix(sample);
        // 统一用样本自带的定时标，不能用收包时刻：BLE/串口排队抖动会
        // 让 dt 忽大忽小，速度和里程都跟着抖。
        int64_t now_us =
            sample->ts_us > 0 ? sample->ts_us : esp_timer_get_time();
        if (s_have_last_fix) {
            int64_t dt_us = now_us - s_last_fix_us;
            // 5 ms ~ 1 s：过小是重复帧，过大说明丢帧，都不参与积分。
            if (dt_us >= 5000 && dt_us <= 1000000) {
                float dt_s = (float)dt_us / 1e6f;
                // 里程用 Doppler 速度积分，比 25 Hz 下的相邻点距更稳。
                bool speed_ok = sample->speed_kph >= 1.5f &&
                                (!sample->has_accuracy ||
                                 sample->hacc_m <= 50.0f);
                if (speed_ok) {
                    s_summary.distance_m +=
                        (sample->speed_kph / 3.6f) * dt_s;
                }
                // 纵向加速度用平滑后的速度差分，再做一阶低通并限幅 ±2 g。
                float dv = (s_speed_filtered - s_prev_speed_kph) / 3.6f;
                float acc = dv / dt_s;
                if (fabsf(acc) < 2.0f * G) {
                    s_long_g_ema = 0.7f * s_long_g_ema + 0.3f * acc;
                    if (fabsf(s_long_g_ema) > fabsf(s_summary.max_long_g)) {
                        s_summary.max_long_g = s_long_g_ema;
                    }
                }
                s_prev_speed_kph = s_speed_filtered;
            }
        } else {
            s_have_last_fix = true;
        }
        s_last_fix_us = now_us;
        s_summary.samples++;
    }
}

void dt_session_on_imu(const dt_imu_sample_t *sample)
{
    if (sample == NULL) {
        return;
    }

    // 侧向加速度 g = 速度(m/s) × 横摆角速度(rad/s) / 9.80665
    // v0.7.12：先对 gz 做 3 点中值 + 一阶低通。陀螺装在车身上，过坎、
    // 路面接缝会产生几十 dps 的单帧尖峰，直接乘车速会伪造出 1g 以上的
    // 横向 G。超过车辆物理极限（120 dps）的样本按 0 处理。
    float gz = sample->gz;
    if (!isfinite(gz) || fabsf(gz) > 120.0f) {
        gz = 0;
    }
    if (!s_gz_has_sample) {
        s_gz_has_sample = true;
        s_gz_hist[0] = s_gz_hist[1] = s_gz_hist[2] = gz;
        s_gz_filtered = gz;
    } else {
        s_gz_hist[s_gz_idx] = gz;
        s_gz_idx = (s_gz_idx + 1) % 3;
    }
    float ga = s_gz_hist[0];
    float gb = s_gz_hist[1];
    float gc = s_gz_hist[2];
    float gmax = fmaxf(ga, fmaxf(gb, gc));
    float gmin = fminf(ga, fminf(gb, gc));
    float gz_med = ga + gb + gc - gmax - gmin;
    s_gz_filtered = 0.7f * s_gz_filtered + 0.3f * gz_med;

    float lat_g =
        (s_speed_filtered / 3.6f) * (s_gz_filtered * 0.0174533f) / G;
    if (s_active && fabsf(lat_g) < 3.0f &&
        fabsf(lat_g) > fabsf(s_summary.max_lat_g)) {
        s_summary.max_lat_g = lat_g;
        // 记录峰值现场，方便复盘时核对是真实过弯还是数据毛刺。
        ESP_LOGI(TAG, "横向 G 峰值 %.2fg（v=%.0f km/h, gz=%.0f dps）", lat_g,
                 s_speed_filtered, gz_med);
    }

    char line[SESSION_LINE_MAX];
    snprintf(line, sizeof(line),
             "{\"t\":\"imu\",\"ax\":%.2f,\"ay\":%.2f,\"az\":%.2f,"
             "\"gx\":%.1f,\"gy\":%.1f,\"gz\":%.1f,\"roll\":%.1f,"
             "\"pitch\":%.1f,\"latg\":%.2f,\"ts\":%lld}",
             sample->ax, sample->ay, sample->az, sample->gx, sample->gy,
             sample->gz, sample->roll_deg, sample->pitch_deg, lat_g,
             (long long)(sample->ts_us > 0 ? sample->ts_us
                                           : esp_timer_get_time()));
    emit(line);
}

void dt_session_on_baro(const dt_baro_sample_t *sample)
{
    if (sample == NULL) {
        return;
    }
    // 所有帧都带同一 esp_timer 时基，App 侧才能做多传感器对齐；
    // cal 表示自动零点是否完成，未完成时 App 不展示相对高差。
    char line[SESSION_LINE_MAX];
    snprintf(line, sizeof(line),
             "{\"t\":\"baro\",\"tc\":%.2f,\"pa\":%.1f,\"alt\":%.1f,"
             "\"rel\":%.2f,\"cal\":%d,\"ts\":%lld}",
             sample->temp_c, sample->press_pa, sample->alt_m,
             sample->rel_alt_m, dt_baro_calibrated() ? 1 : 0,
             (long long)(sample->ts_us > 0 ? sample->ts_us
                                           : esp_timer_get_time()));
    emit(line);
}

void dt_session_on_obd(const dt_obd_sample_t *sample)
{
    if (sample == NULL) {
        return;
    }
    char line[SESSION_LINE_MAX];
    snprintf(line, sizeof(line),
             "{\"t\":\"obd\",\"rpm\":%.0f,\"spd\":%.0f,\"thr\":%.1f,"
             "\"cool\":%.0f}",
             sample->has_rpm ? sample->rpm : -1.0f,
             sample->has_speed ? sample->speed_kph : -1.0f,
             sample->has_throttle ? sample->throttle_pct : -1.0f,
             sample->has_coolant ? sample->coolant_c : -999.0f);
    emit(line);
    // RaceChrono DIY CAN：无订阅时立即返回；V4.6 无 CAN 收发器故当前不触发。
    dt_racechrono_on_obd(sample);
}

bool dt_session_active(void)
{
    return s_active;
}

float dt_session_long_accel_g(void)
{
    // GPS 失锁超过 2 s 就当作“无纵向加速度”，让姿态滤波重新允许
    // 加速度计校正，避免旧值把门一直关着。
    if (s_gps_acc_us == 0 ||
        esp_timer_get_time() - s_gps_acc_us > 2000000) {
        return 0;
    }
    return s_gps_acc_g;
}

void dt_session_start(void)
{
    if (s_active) {
        return;
    }
    memset(&s_summary, 0, sizeof(s_summary));
    s_have_last_fix = false;
    s_speed_filtered = 0;
    s_prev_speed_kph = 0;
    s_long_g_ema = 0;
    s_start_us = esp_timer_get_time();
    s_session_id++;
    s_active = true;
    // 新一场圈速从 0 开始。只有本次 start 之前刚下发的计时线才保留；
    // 否则（旧 App 或换赛道后没下发）清掉，避免沿用上一场误判。
    if (!s_lap_line_fresh) {
        lap_clear_lines();
    }
    s_lap_line_fresh = false;
    lap_session_reset();

    // 每次录制独立文件：SD 上不会覆盖上一场，回到 pits 后可整场回传。
    dt_store_begin_session();

    char line[SESSION_LINE_MAX];
    // v1.8.5 test27：epoch = 当前 GPS UTC 毫秒（未定位时为 0）。
    // 脱机 SD 记录的时间戳只有 esp_timer 时基，App 回传后靠它
    // 还原真实发车时刻；0 时 App 按回传时刻倒推并如实标注。
    snprintf(line, sizeof(line),
             "{\"t\":\"sess\",\"ev\":\"start\",\"sid\":%u,\"ts\":%lld,"
             "\"epoch\":%lld}",
             (unsigned)s_session_id, (long long)(s_start_us / 1000),
             (long long)dt_gnss_epoch_ms());
    emit(line);
    ESP_LOGI(TAG, "记录开始 id=%u", (unsigned)s_session_id);
}

void dt_session_stop(void)
{
    if (!s_active) {
        return;
    }
    int64_t now = esp_timer_get_time();
    s_summary.duration_s = (uint32_t)((now - s_start_us) / 1000000);
    s_summary.vavg_kph =
        s_summary.duration_s > 0
            ? (s_summary.distance_m / (float)s_summary.duration_s) * 3.6f
            : 0;

    char line[SESSION_LINE_MAX];
    snprintf(line, sizeof(line),
             "{\"t\":\"sum\",\"sid\":%u,\"dur\":%u,\"dist\":%.1f,\"vmax\":%.1f,"
             "\"vavg\":%.1f,\"latg\":%.2f,\"longg\":%.2f,\"n\":%u,\"laps\":%u}",
             (unsigned)s_session_id, (unsigned)s_summary.duration_s,
             s_summary.distance_m, s_summary.vmax_kph, s_summary.vavg_kph,
             s_summary.max_lat_g, s_summary.max_long_g,
             (unsigned)s_summary.samples, (unsigned)s_lap_count);
    // 先发再停：手机此刻没连上时，汇总仍会落进本地缓存。
    emit(line);

    s_active = false;
    dt_store_set_recording(false);
    ESP_LOGI(TAG, "记录结束：%.0f m，%u s", s_summary.distance_m,
             (unsigned)s_summary.duration_s);
}

static int command_id(const cJSON *root)
{
    const cJSON *id = cJSON_GetObjectItemCaseSensitive(root, "id");
    return cJSON_IsNumber(id) ? id->valueint : 0;
}

// 命令回包必须回显 App 的请求 id：App 用 id 把回包和等待中的 Future 对上，
// 之前只回 {"t":"ack","cmd":"..."} 会让 start/stop/sync 这类命令一直等到超时。
static void ack(int id, const char *cmd)
{
    char line[128];
    snprintf(line, sizeof(line),
             "{\"t\":\"ack\",\"id\":%d,\"ok\":1,\"cmd\":\"%s\"}", id, cmd);
    dt_ble_send_line(line);
}

static void send_status(void)
{
    char line[224];
    snprintf(line, sizeof(line),
             "{\"t\":\"dev\",\"model\":\"%s\",\"board\":\"%s\",\"fw\":\"%s\","
             "\"build\":%d,\"rec\":%d,\"up\":%lld,\"heap\":%u,\"batt\":%d,"
             "\"cache\":%u}",
             DT_DEVICE_MODEL, DT_BOARD_NAME, DT_FW_VERSION, DT_FW_BUILD,
             s_active ? 1 : 0, (long long)(esp_timer_get_time() / 1000000),
             (unsigned)esp_get_free_heap_size(), dt_power_batt_mv(),
             (unsigned)dt_store_backlog());
    dt_ble_send_line(line);
}

void dt_session_handle_command(const char *json, size_t len)
{
    if (json == NULL || len == 0) {
        return;
    }
    char buf[192];
    if (len >= sizeof(buf)) {
        len = sizeof(buf) - 1;
    }
    memcpy(buf, json, len);
    buf[len] = '\0';

    cJSON *root = cJSON_Parse(buf);
    if (root == NULL) {
        return;
    }
    const cJSON *cmd = cJSON_GetObjectItemCaseSensitive(root, "cmd");
    if (!cJSON_IsString(cmd)) {
        cJSON_Delete(root);
        return;
    }
    const int id = command_id(root);

    if (strcmp(cmd->valuestring, "start") == 0) {
        // App 崩溃/被杀后设备可能还停留在上一场记录里；新一场必须重新建文件，
        // 否则这一趟的数据会追加进上一场，回传时整场边界就乱了。
        if (dt_session_active()) {
            dt_session_stop();
        }
        dt_session_start();
        ack(id, "start");
    } else if (strcmp(cmd->valuestring, "stop") == 0) {
        dt_session_stop();
        ack(id, "stop");
    } else if (strcmp(cmd->valuestring, "sync") == 0) {
        size_t moved = dt_store_sync_step(1500);
        if (moved == 0 && dt_store_backlog() == 0) {
            ack(id, "sync-done");
        }
    } else if (strcmp(cmd->valuestring, "clear-cache") == 0) {
        dt_store_clear();
        ack(id, "clear-cache");
    } else if (strcmp(cmd->valuestring, "lap-line") == 0) {
        // 开录前下发计时线：n=0 起终点，n=1/2 分段线。
        // 经纬度/方向/半宽任一非法时不接受，避免固件用坏线误判圈速。
        ack(id, lap_apply_line(root) ? "lap-line" : "unknown");
    } else if (!dt_api_handle_root(root)) {
        // 设备管理命令（info/status/laps/gnss/shutdown/files/file-read/ota）
        // 全部由 dt_api 处理；都不认识才回 unknown。
        ack(id, "unknown");
    }
    cJSON_Delete(root);
}

void dt_session_tick(void)
{
    int64_t now = esp_timer_get_time();

    // 连着手机时自动续传积压，1 KB/s 足够追上 10 Hz 采样。
    if (dt_ble_connected() && dt_store_backlog() > 0) {
        dt_store_sync_step(1024);
    }

    if (now - s_last_hb_us >= 10000000) {
        s_last_hb_us = now;
        if (dt_ble_connected()) {
            send_status();
        }
    }
}
