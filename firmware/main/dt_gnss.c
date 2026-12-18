// GNSS：u-blox NEO-M9N（UART1）收 NMEA 整句 -> 校验 -> 取 GGA/RMC -> 交给会话层。
//
// 接法（取自 V4.6 网表）：模块 TXD1 -> IO17（ESP32 RX），模块 RXD1 -> IO18（ESP32 TX）。
//
// 模块出厂波特率不一定是 9600，出货批次之间也不一致，所以启动时先探测
// 38400 / 115200 / 9600，命中后只发 UBX 配置（关掉 GSA/GSV、把导航频率提到
// 默认 25 Hz，App 可在 10/20/25 Hz 间切换），不改波特率——改波特率失败会把
// 模块留在“谁也不认识”的状态。
#include "dt_gnss.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "driver/gpio.h"
#include "driver/uart.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs.h"

#include "dt_ble.h"
#include "dt_config.h"
#include "dt_racechrono.h"
#include "dt_session.h"
#include "dt_types.h"

static const char *TAG = "dt_gnss";

static dt_gps_sample_t s_sample;
static int64_t s_last_emit_us;
static uint32_t s_baud;
static volatile int s_rate_hz = DT_GNSS_TARGET_HZ;
// v0.7.8：最近一次收到合法 NMEA 的时间，供 NMEA 看门狗判断链路是否存活。
static volatile int64_t s_last_nmea_us = 0;
static int64_t s_watchdog_next_us = 0;

// 频率诊断计数（只在 gnss_task 单任务内读写，无需加锁）：
//   s_nmea_frames：模块实际吐出的 GGA 帧；s_emit_frames：节流后真正上报的帧。
// 每秒由 gnss_task 打印并清零，插 USB 看串口即可定位瓶颈在模块/固件/BLE 哪一段。
#if DT_GNSS_RATE_LOG
static uint32_t s_nmea_frames;
static uint32_t s_emit_frames;
static int64_t s_rate_log_next_us;
#endif

// v1.8.5 test25：UBX-NAV-PVT 解析结果（gnss_task 写，handle_sentence 读）。
// 只保留最近一帧；NMEA GGA 触发上报时把这些真值一并塞进 sample。
static volatile bool s_ubx_has_acc;
static volatile uint32_t s_ubx_hacc_mm;
static volatile uint32_t s_ubx_vacc_mm;
static volatile uint32_t s_ubx_sacc_mmps;
static volatile uint8_t s_ubx_fix_type;
static volatile uint8_t s_ubx_carr_soln;
static volatile uint8_t s_ubx_sats;
static volatile int64_t s_ubx_last_us;   // 最近一帧 NAV-PVT 的时刻

// v0.7.14：PPS 上升沿的 esp_timer 时刻。GNSS 句子到达时刻受串口排队
// 影响，只有“PPS + 秒内毫秒”才是真正的采样时标。
static volatile int64_t s_pps_us;
static int s_gnss_ms_of_sec = -1;
static int64_t s_gnss_time_us;

// s_sample 由 gnss_task 写、其他任务经 dt_gnss_latest 读，用临界区防撕裂。
static portMUX_TYPE s_sample_mux = portMUX_INITIALIZER_UNLOCKED;
static dt_gps_sample_t s_published;

// v1.8.5 test27：GPS 绝对时间（RMC 日期 + 时间，UTC 毫秒）；0 = 尚未拿到。
// 脱机 SD 记录只有 esp_timer 时基，回传后 App 要靠这个换算发车时刻。
static volatile int64_t s_utc_epoch_ms;
// RMC 当日 0 点（UTC 毫秒）：配合秒内毫秒就能给每个 25 Hz 样本生成
// 逐样本 UTC，而不用每帧都去拆日期。
static volatile int64_t s_utc_day_ms;

int64_t dt_gnss_epoch_ms(void)
{
    return s_utc_epoch_ms;
}

static int64_t days_from_civil(int y, int m, int d)
{
    y -= m <= 2;
    int era = (y >= 0 ? y : y - 399) / 400;
    unsigned yoe = (unsigned)(y - era * 400);
    unsigned doy = (unsigned)((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1);
    unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return (int64_t)era * 146097 + (int64_t)doe - 719468;
}

// RMC: hhmmss.sss + ddmmyy（UTC）→ Unix 毫秒。字段不合法时保持旧值。
static void update_utc_epoch(const char *time_s, const char *date_s)
{
    if (time_s == NULL || date_s == NULL) {
        return;
    }
    size_t tl = strlen(time_s);
    size_t dl = strlen(date_s);
    if (tl < 6 || dl < 6) {
        return;
    }
    int hh = (time_s[0] - '0') * 10 + (time_s[1] - '0');
    int mm = (time_s[2] - '0') * 10 + (time_s[3] - '0');
    int ss = (time_s[4] - '0') * 10 + (time_s[5] - '0');
    int dd = (date_s[0] - '0') * 10 + (date_s[1] - '0');
    int mo = (date_s[2] - '0') * 10 + (date_s[3] - '0');
    int yy = (date_s[4] - '0') * 10 + (date_s[5] - '0') + 2000;
    if (hh > 23 || mm > 59 || ss > 60 || dd < 1 || dd > 31 || mo < 1 ||
        mo > 12 || yy < 2020) {
        return;
    }
    int ms = 0;
    if (tl >= 10 && time_s[6] == '.') {
        ms = (time_s[7] - '0') * 100 + (time_s[8] - '0') * 10 + (time_s[9] - '0');
        if (ms < 0 || ms > 999) {
            ms = 0;
        }
    }
    int64_t days = days_from_civil(yy, mo, dd);
    s_utc_day_ms = days * 86400000LL;
    s_utc_epoch_ms =
        (days * 86400 + hh * 3600 + mm * 60 + ss) * 1000 + ms;
}

// hhmmss.sss -> 当日秒内毫秒；非法返回 -1。
static int nmea_time_of_day_ms(const char *t)
{
    if (t == NULL || strlen(t) < 6) {
        return -1;
    }
    if (t[0] < '0' || t[0] > '9' || t[1] < '0' || t[1] > '9' ||
        t[2] < '0' || t[2] > '9' || t[3] < '0' || t[3] > '9' ||
        t[4] < '0' || t[4] > '9' || t[5] < '0' || t[5] > '9') {
        return -1;
    }
    int hh = (t[0] - '0') * 10 + (t[1] - '0');
    int mm = (t[2] - '0') * 10 + (t[3] - '0');
    int ss = (t[4] - '0') * 10 + (t[5] - '0');
    if (hh > 23 || mm > 59 || ss > 60) {
        return -1;
    }
    int ms = 0;
    if (t[6] == '.') {
        int v = 0;
        int n = 0;
        for (int i = 7; t[i] >= '0' && t[i] <= '9' && n < 3; i++, n++) {
            v = v * 10 + (t[i] - '0');
        }
        while (n < 3) {
            v *= 10;
            n++;
        }
        ms = v;
    }
    return ((hh * 60 + mm) * 60 + ss) * 1000 + ms;
}

static void IRAM_ATTR pps_isr(void *arg)
{
    (void)arg;
    s_pps_us = esp_timer_get_time();
}

static bool valid_rate(int hz)
{
    return hz == 10 || hz == 20 || hz == 25;
}

static void load_saved_rate(void)
{
    nvs_handle_t nvs;
    if (nvs_open(DT_STORE_NVS_NAMESPACE, NVS_READONLY, &nvs) != ESP_OK) {
        return;
    }
    uint8_t saved = 0;
    if (nvs_get_u8(nvs, "gnss_hz", &saved) == ESP_OK && valid_rate(saved)) {
        s_rate_hz = saved;
    }
    nvs_close(nvs);
}

static void save_rate(void)
{
    nvs_handle_t nvs;
    if (nvs_open(DT_STORE_NVS_NAMESPACE, NVS_READWRITE, &nvs) != ESP_OK) {
        ESP_LOGW(TAG, "GNSS 频率无法持久化：NVS 打开失败");
        return;
    }
    esp_err_t err = nvs_set_u8(nvs, "gnss_hz", (uint8_t)s_rate_hz);
    if (err == ESP_OK) {
        err = nvs_commit(nvs);
    }
    if (err != ESP_OK) {
        ESP_LOGW(TAG, "GNSS 频率保存失败 %s", esp_err_to_name(err));
    }
    nvs_close(nvs);
}

// 把 ddmm.mmmm / dddmm.mmmm 转成十进制度。
static bool nmea_coord(const char *field, const char *hemi, double *out)
{
    if (field == NULL || field[0] == '\0' || hemi == NULL || hemi[0] == '\0') {
        return false;
    }
    double raw = strtod(field, NULL);
    if (raw <= 0) {
        return false;
    }
    int deg = (int)(raw / 100.0);
    double min = raw - deg * 100.0;
    double value = deg + min / 60.0;
    if (hemi[0] == 'S' || hemi[0] == 'W') {
        value = -value;
    }
    *out = value;
    return true;
}

static bool sentence_checksum_ok(const char *line)
{
    const char *star = strchr(line, '*');
    if (star == NULL || strlen(star) < 3) {
        // 有些模块不输出校验位，放行。
        return star == NULL;
    }
    uint8_t sum = 0;
    for (const char *p = line + 1; p < star; p++) {
        sum ^= (uint8_t)*p;
    }
    char hex[3] = {star[1], star[2], '\0'};
    unsigned long want = strtoul(hex, NULL, 16);
    return sum == (uint8_t)want;
}

static void parse_fields(char *line, char *fields[], int max_fields, int *count)
{
    int n = 0;
    char *p = line;
    while (p != NULL && n < max_fields) {
        fields[n++] = p;
        char *comma = strchr(p, ',');
        if (comma == NULL) {
            break;
        }
        *comma = '\0';
        p = comma + 1;
    }
    *count = n;
}

static bool field_ends_with(const char *id, const char *suffix)
{
    size_t id_len = strlen(id);
    size_t suffix_len = strlen(suffix);
    return id_len >= suffix_len &&
           strcmp(id + id_len - suffix_len, suffix) == 0;
}

// ---- 天线诊断：解析 GSV 里的 C/N0（参数见 DT_GNSS_DIAG_*）----
#if DT_GNSS_DIAG_ENABLE
typedef struct {
    char sys;      // talker 第 2 个字符：P=GPS L=GLONASS A=Galileo B=BeiDou Q=QZSS
    uint8_t prn;
    uint8_t cn0;   // dB-Hz
} diag_sat_t;

static diag_sat_t s_diag_sats[DT_GNSS_DIAG_MAX_SATS];
static int s_diag_sat_count;
static bool s_diag_active;
static int64_t s_diag_end_us;
static int64_t s_diag_next_us;

// 同一颗星会被多轮 GSV 重复上报，按 (星座, PRN) 去重并保留最新值。
static void diag_add(char sys, int prn, int cn0)
{
    if (prn <= 0 || prn > 255 || cn0 <= 0) {
        return;
    }
    for (int i = 0; i < s_diag_sat_count; i++) {
        if (s_diag_sats[i].sys == sys && s_diag_sats[i].prn == (uint8_t)prn) {
            s_diag_sats[i].cn0 = (uint8_t)cn0;
            return;
        }
    }
    if (s_diag_sat_count >= DT_GNSS_DIAG_MAX_SATS) {
        return;
    }
    s_diag_sats[s_diag_sat_count].sys = sys;
    s_diag_sats[s_diag_sat_count].prn = (uint8_t)prn;
    s_diag_sats[s_diag_sat_count].cn0 = (uint8_t)cn0;
    s_diag_sat_count++;
}
#endif

// 用最近一次 RMC 日期 + 当前 NMEA 秒内毫秒还原该样本的 UTC。
// 纯秒内毫秒无法跨日，这里用与最近 RMC 时刻相差 12 h 判断跨零点并做 ±1 天修正。
static int64_t sample_utc_ms(void)
{
    int64_t day = s_utc_day_ms;
    if (day <= 0 || s_gnss_ms_of_sec < 0) {
        return 0;
    }
    int64_t utc = day + (int64_t)s_gnss_ms_of_sec;
    const int64_t diff = utc - s_utc_epoch_ms;
    if (diff > 43200000LL) {
        utc -= 86400000LL;
    } else if (diff < -43200000LL) {
        utc += 86400000LL;
    }
    return utc;
}

static void maybe_emit(void)
{
    int64_t now = esp_timer_get_time();
    // v0.7.22：模块已由 UBX CFG-RATE 锁在 App 选定的目标频率，固件这一层
    // 只做"模块异常快于目标"的兜底限速，不再是精确整形。给 20% 抖动容差：
    // 旧代码用严格 period（20 Hz = 50 ms），模块帧到达抖动到 49.x ms 就被
    // 丢弃，丢一帧后又要等下一个 50 ms 倍数才放行，实测 nmea 19-20 Hz 时
    // emit 只剩 13-14 Hz。放宽到 40 ms 后，正常帧全部通过，emit≈nmea。
    // 因为 emit 只在 GGA 到达时触发，放行上限仍等于模块输出频率，不会超频。
    int64_t period_us = 1000000 / s_rate_hz;
    if (now - s_last_emit_us < period_us - period_us / 5) {
        return;
    }
    s_last_emit_us = now;
#if DT_GNSS_RATE_LOG
    s_emit_frames++;
#endif
    // v0.7.11：输出频率完全由用户在 App 里选择（10/20/25 Hz），固件不再
    // 自动降频。高频率下可见星数会少一些，这是模块处理余量的取舍，属于
    // 预期行为；赛道上用 25 Hz、日常想多看星可手动切 10 Hz。
    // v0.7.14：有 PPS 时用“最近 PPS + NMEA 秒内毫秒”还原真正采样时刻，
    // 消掉串口排队抖动；PPS 候选与收包时刻相差超过 300 ms 时回退收包时刻。
    int64_t ts = now;
    int64_t pps = s_pps_us;
    if (pps > 0 && s_gnss_ms_of_sec >= 0 &&
        now - s_gnss_time_us < 3000000) {
        int64_t cand = pps + (int64_t)s_gnss_ms_of_sec * 1000;
        int64_t best = cand;
        int64_t best_diff = llabs(cand - now);
        for (int k = -1; k <= 1; k++) {
            int64_t c = cand + (int64_t)k * 1000000;
            int64_t d = llabs(c - now);
            if (d < best_diff) {
                best = c;
                best_diff = d;
            }
        }
        if (best_diff <= 300000) {
            ts = best;
        }
    }
    s_sample.ts_us = ts;
    s_sample.utc_ms = sample_utc_ms();
    taskENTER_CRITICAL(&s_sample_mux);
    s_published = s_sample;
    taskEXIT_CRITICAL(&s_sample_mux);
#if DT_SERIAL_TELEMETRY
    // 首板联调：把定位关键值打到串口，tools/verify_board.ps1 据此判断是否出数。
    static int64_t s_last_log_us;
    if (now - s_last_log_us >= (int64_t)DT_SERIAL_TELEMETRY_MS * 1000) {
        s_last_log_us = now;
        ESP_LOGI(TAG, "fix=%d sats=%u lat=%.6f lon=%.6f spd=%.1f",
                 s_sample.fix ? 1 : 0, (unsigned)s_sample.sats, s_sample.lat,
                 s_sample.lon, s_sample.speed_kph);
    }
#endif
    dt_session_on_gps(&s_sample);
    // RaceChrono DIY：同一帧复用，内部无订阅时立即返回，不改采样与 SD。
    dt_racechrono_on_gps(&s_sample);
}

static void handle_sentence(char *line)
{
    if (!sentence_checksum_ok(line)) {
        return;
    }
    s_last_nmea_us = esp_timer_get_time();

#if DT_BLE_NMEA_PASSTHROUGH
    // App 的蓝牙 GPS 只认标准 NMEA 文本，所以 GGA / RMC 原样转发一份。
    // 必须赶在 parse_fields 把逗号改成 '\0' 之前发出去。
    if (strlen(line) >= 6 &&
        ((strncmp(line + 3, "GGA", 3) == 0) ||
         (strncmp(line + 3, "RMC", 3) == 0))) {
        dt_ble_send_line(line);
    }
#endif

    char *star = strchr(line, '*');
    if (star != NULL) {
        *star = '\0';
    }

    char *fields[20] = {0};
    int count = 0;
    parse_fields(line, fields, 20, &count);
    if (count < 1) {
        return;
    }

#if DT_GNSS_DIAG_ENABLE
    // GSV：每句最多 4 颗星，每组字段为 PRN,仰角,方位,CN0；
    // 末尾不足 4 颗时后面几组没有 CN0，跳过即可。
    if (s_diag_active && field_ends_with(fields[0], "GSV") && count >= 4) {
        char sys = fields[0][2];  // "$GPGSV" -> 'P'
        for (int i = 4; i + 3 < count; i += 4) {
            if (fields[i + 3][0] == '\0') {
                continue;
            }
            diag_add(sys, atoi(fields[i]), atoi(fields[i + 3]));
        }
        return;
    }
#endif

    if (field_ends_with(fields[0], "GGA") && count >= 10) {
#if DT_GNSS_RATE_LOG
        // 每个定位周期模块吐一条 GGA，这里计的就是模块真实输出帧数。
        s_nmea_frames++;
#endif
        int fix_quality = atoi(fields[6]);
        s_sample.fix = fix_quality > 0;
        // 卫星数优先用 UBX 的 numSV：GGA 的 sats 字段会被模块按输出
        // 周期截断，NAV-PVT 的统计更完整。
        int sats = atoi(fields[7]);
        if (s_ubx_sats > 0 &&
            (esp_timer_get_time() - s_ubx_last_us) < 2000000) {
            sats = s_ubx_sats;
        }
        s_sample.sats = (uint8_t)sats;
        s_sample.hdop = (float)atof(fields[8]);
        s_sample.alt_m = (float)atof(fields[9]);
        double lat = 0;
        double lon = 0;
        if (nmea_coord(fields[2], fields[3], &lat) &&
            nmea_coord(fields[4], fields[5], &lon)) {
            s_sample.lat = lat;
            s_sample.lon = lon;
        }
        // v1.8.5 test25：把最近一帧 UBX-NAV-PVT 的真值并进来。
        // 有真值时 hacc/vacc/sacc 用 mm 级精度；没有则 has_accuracy=false，
        // App 回退 HDOP×2.5 估算。NAV-PVT 超过 2 s 未刷新视为失效，
        // 避免链路中断后仍把旧精度当真值用。
        bool ubx_fresh =
            s_ubx_has_acc &&
            (esp_timer_get_time() - s_ubx_last_us) < 2000000;
        s_sample.has_accuracy = ubx_fresh;
        if (ubx_fresh) {
            s_sample.hacc_m = (float)s_ubx_hacc_mm / 1000.0f;
            s_sample.vacc_m = (float)s_ubx_vacc_mm / 1000.0f;
            s_sample.sacc_mps = (float)s_ubx_sacc_mmps / 1000.0f;
        } else {
            s_sample.hacc_m = 0;
            s_sample.vacc_m = 0;
            s_sample.sacc_mps = 0;
        }
        // fixQuality 保持 NMEA 语义（GGA 第 6 字段），RTK 载波解再提升为
        // 4/5；解算维度单独放在 fix_type，App 用 ft 判断 2D/3D。
        uint8_t carr = ubx_fresh ? s_ubx_carr_soln : 0;
        uint8_t quality = (uint8_t)fix_quality;
        if (carr == 2) {
            quality = 4;
        } else if (carr == 1) {
            quality = 5;
        }
        s_sample.fix_quality = quality;
        s_sample.fix_type = ubx_fresh ? s_ubx_fix_type : 0;
        s_sample.carr_soln = carr;
        int tod_ms = nmea_time_of_day_ms(fields[1]);
        if (tod_ms >= 0) {
            s_gnss_ms_of_sec = tod_ms;
            s_gnss_time_us = esp_timer_get_time();
        }
        maybe_emit();
        return;
    }

    if (field_ends_with(fields[0], "RMC") && count >= 9) {
        s_sample.fix = fields[2][0] == 'A';
        // v1.8.5 test27：RMC 带 UTC 日期时间，作为 SD 记录的绝对时基。
        if (s_sample.fix && count >= 10) {
            update_utc_epoch(fields[1], fields[9]);
        }
        float knots = (float)atof(fields[7]);
        s_sample.speed_kph = knots * 1.852f;
        s_sample.course_deg = (float)atof(fields[8]);
        double lat = 0;
        double lon = 0;
        if (nmea_coord(fields[3], fields[4], &lat) &&
            nmea_coord(fields[5], fields[6], &lon)) {
            s_sample.lat = lat;
            s_sample.lon = lon;
        }
        int tod_ms = nmea_time_of_day_ms(fields[1]);
        if (tod_ms >= 0) {
            s_gnss_ms_of_sec = tod_ms;
            s_gnss_time_us = esp_timer_get_time();
        }
        maybe_emit();
    }
}

// ---- UBX 下发（只用于配置，不做应答解析）----
// 最大 payload 48 字节足够覆盖 CFG-GNSS (36B)、CFG-PRT (20B)、CFG-RATE (6B)。
#define UBX_MAX_PAYLOAD 48
static void ubx_send(uint8_t cls, uint8_t id, const uint8_t *payload,
                     uint16_t len)
{
    uint8_t pkt[UBX_MAX_PAYLOAD + 8];  // 6B 头 + payload + 2B 校验
    size_t n = 0;
    if (len > UBX_MAX_PAYLOAD) {
        ESP_LOGE(TAG, "ubx_send: payload %u 超过最大 %u", (unsigned)len,
                 UBX_MAX_PAYLOAD);
        return;
    }
    pkt[n++] = 0xB5;
    pkt[n++] = 0x62;
    pkt[n++] = cls;
    pkt[n++] = id;
    pkt[n++] = (uint8_t)(len & 0xFF);
    pkt[n++] = (uint8_t)(len >> 8);
    for (uint16_t i = 0; i < len; i++) {
        pkt[n++] = payload[i];
    }
    // 校验从 class 开始，到 payload 结束。
    uint8_t ck_a = 0;
    uint8_t ck_b = 0;
    for (size_t i = 2; i < n; i++) {
        ck_a += pkt[i];
        ck_b += ck_a;
    }
    pkt[n++] = ck_a;
    pkt[n++] = ck_b;
    uart_write_bytes(DT_GNSS_UART_PORT, (const char *)pkt, n);
    uart_wait_tx_done(DT_GNSS_UART_PORT, pdMS_TO_TICKS(200));
}

static void configure_rate_hz(int hz)
{
    // CFG-RATE：测量周期(ms)、每周期导航次数、时间基准(1=GPS)。
    uint16_t period = (uint16_t)(1000 / hz);
    uint8_t rate[6] = {(uint8_t)(period & 0xFF), (uint8_t)(period >> 8),
                       0x01, 0x00, 0x01, 0x00};
    ubx_send(0x06, 0x08, rate, sizeof(rate));
}

// ---------------- UBX 应答/轮询解析（配置阶段用） ----------------
// 读一帧 UBX（不校验 checksum，仅诊断用），成功返回 true 并回填
// class/id/payload。
static bool ubx_read_frame(uint8_t *out_cls, uint8_t *out_id, uint8_t *out,
                           int max, int *out_len, int timeout_ms)
{
    int64_t deadline = esp_timer_get_time() + (int64_t)timeout_ms * 1000;
    int state = 0;
    uint8_t cls = 0;
    uint8_t id = 0;
    uint16_t len = 0;
    uint16_t got = 0;
    int stored = 0;
    uint8_t b[32];

    while (esp_timer_get_time() < deadline) {
        int n = uart_read_bytes(DT_GNSS_UART_PORT, b, sizeof(b),
                                pdMS_TO_TICKS(20));
        for (int i = 0; i < n; i++) {
            uint8_t c = b[i];
            switch (state) {
            case 0:
                if (c == 0xB5) state = 1;
                break;
            case 1:
                state = (c == 0x62) ? 2 : 0;
                break;
            case 2:
                cls = c;
                state = 3;
                break;
            case 3:
                id = c;
                state = 4;
                break;
            case 4:
                len = c;
                state = 5;
                break;
            case 5:
                len |= (uint16_t)c << 8;
                if (len > 512) {
                    state = 0;
                    break;
                }
                got = 0;
                stored = 0;
                state = 6;
                break;
            case 6:
                if (got < len) {
                    if (stored < max) out[stored++] = c;
                    got++;
                } else if (got == len) {
                    got++;  // ck_a
                } else {
                    state = 0;
                    if (out_cls) *out_cls = cls;
                    if (out_id) *out_id = id;
                    if (out_len) *out_len = stored;
                    return true;
                }
                break;
            }
        }
    }
    return false;
}

// 等 UBX-ACK(0x05,0x01) / NAK(0x05,0x00)。返回 1=ACK，0=NAK，-1=超时。
static int ubx_wait_ack(uint8_t cls, uint8_t id, int timeout_ms)
{
    int64_t deadline = esp_timer_get_time() + (int64_t)timeout_ms * 1000;
    while (esp_timer_get_time() < deadline) {
        int64_t left_ms = (deadline - esp_timer_get_time()) / 1000;
        if (left_ms <= 0) {
            break;
        }
        uint8_t rc = 0;
        uint8_t ri = 0;
        uint8_t p[8];
        int plen = 0;
        if (!ubx_read_frame(&rc, &ri, p, sizeof(p), &plen, (int)left_ms)) {
            break;
        }
        if (rc == 0x05 && (ri == 0x01 || ri == 0x00) && plen >= 2 &&
            p[0] == cls && p[1] == id) {
            return ri == 0x01 ? 1 : 0;
        }
    }
    return -1;
}

// 发配置命令并等待应答，把结果打进日志——配置是否生效不再靠猜。
// 返回 1=ACK、0=NAK、-1=超时。
static int ubx_send_checked(uint8_t cls, uint8_t id, const uint8_t *payload,
                            uint16_t len, const char *name)
{
    ubx_send(cls, id, payload, len);
    int r = ubx_wait_ack(cls, id, 400);
    if (r == 1) {
        ESP_LOGI(TAG, "%s 已被模块接受 (ACK)", name);
    } else if (r == 0) {
        ESP_LOGW(TAG, "%s 被模块拒绝 (NAK)，保持原配置", name);
    } else {
        ESP_LOGW(TAG, "%s 无应答，模块可能未就绪", name);
    }
    return r;
}

// v0.7.10：把 CFG-GNSS 读回来，确认多模配置是否真的生效。
// ACK 只代表模块“收到”，读回才能确认“生效”。
static void log_gnss_cfg(void)
{
    ubx_send(0x06, 0x3E, NULL, 0);
    uint8_t cls = 0;
    uint8_t id = 0;
    uint8_t p[64];
    int len = 0;
    if (!ubx_read_frame(&cls, &id, p, sizeof(p), &len, 800) || cls != 0x06 ||
        id != 0x3E || len < 8) {
        ESP_LOGW(TAG, "CFG-GNSS 读回失败");
        return;
    }
    int blocks = p[3];
    ESP_LOGI(TAG, "CFG-GNSS 读回：%d 组", blocks);
    for (int i = 0; i < blocks && 4 + (i + 1) * 8 <= len; i++) {
        const uint8_t *b = p + 4 + i * 8;
        uint32_t flags = (uint32_t)b[4] | ((uint32_t)b[5] << 8) |
                         ((uint32_t)b[6] << 16) | ((uint32_t)b[7] << 24);
        ESP_LOGI(TAG, "  gnssId=%u %s maxTrkCh=%u sigMask=0x%02X",
                 (unsigned)b[0], (flags & 1) ? "启用" : "关闭",
                 (unsigned)b[2], (unsigned)((flags >> 16) & 0xFF));
    }
}

// v0.7.9：轮询 UBX-MON-VER，打印模块型号/固件版本，用来确认芯片是否
// 真的 u-blox（克隆模块常见于“接受配置但性能异常”的情况）。
static void log_mon_ver(void)
{
    ubx_send(0x0A, 0x04, NULL, 0);
    uint8_t cls = 0;
    uint8_t id = 0;
    uint8_t p[96];
    int len = 0;
    if (!ubx_read_frame(&cls, &id, p, sizeof(p), &len, 800) || cls != 0x0A ||
        id != 0x04 || len < 40) {
        ESP_LOGW(TAG, "MON-VER 无应答");
        return;
    }
    char sw[31] = {0};
    char hw[11] = {0};
    memcpy(sw, p, 30);
    memcpy(hw, p + 30, 10);
    ESP_LOGI(TAG, "MON-VER 软件=%s 硬件=%s", sw, hw);
}

// 轮询 UBX-MON-HW，打印天线状态 / 馈电 / 噪声 / 干扰度。
static void log_mon_hw(void)
{
    ubx_send(0x0A, 0x09, NULL, 0);
    uint8_t cls = 0;
    uint8_t id = 0;
    uint8_t p[80];
    int len = 0;
    if (!ubx_read_frame(&cls, &id, p, sizeof(p), &len, 900) || cls != 0x0A ||
        id != 0x09 || len < 24) {
        ESP_LOGW(TAG, "MON-HW 无应答（模块或固件不支持）");
        return;
    }
    static const char *kAnt[] = {"INIT", "DONTKNOW", "OK", "SHORT", "OPEN"};
    uint8_t a = p[20];
    uint8_t pw = p[21];
    uint16_t noise = (uint16_t)p[16] | ((uint16_t)p[17] << 8);
    uint8_t jam = len > 45 ? p[45] : 0;
    ESP_LOGI(TAG, "MON-HW 天线=%s 馈电=%s 噪声=%u 干扰=%u%%",
             a < 5 ? kAnt[a] : "?", pw == 1 ? "ON" : (pw == 0 ? "OFF" : "DONTKNOW"),
             (unsigned)noise, (unsigned)jam);
}

// UBX Fletcher 校验：覆盖 class/id/length/payload。
static bool ubx_checksum_ok(uint8_t cls, uint8_t id, uint16_t len,
                            const uint8_t *payload, const uint8_t *ck)
{
    uint8_t a = 0;
    uint8_t b = 0;
    const uint8_t hdr[4] = {cls, id, (uint8_t)(len & 0xFF),
                            (uint8_t)(len >> 8)};
    for (int i = 0; i < 4; i++) {
        a += hdr[i];
        b += a;
    }
    for (uint16_t i = 0; i < len; i++) {
        a += payload[i];
        b += a;
    }
    return a == ck[0] && b == ck[1];
}

// 指定时间内是否收到过 GGA（不看是否定位，只验证链路与输出频率）。
static bool wait_for_gga(int timeout_ms)
{
    int64_t deadline = esp_timer_get_time() + (int64_t)timeout_ms * 1000;
    char line[128];
    size_t len = 0;
    while (esp_timer_get_time() < deadline) {
        uint8_t c = 0;
        int got = uart_read_bytes(DT_GNSS_UART_PORT, &c, 1, pdMS_TO_TICKS(50));
        if (got <= 0) {
            continue;
        }
        if (c == '\n' || c == '\r') {
            if (len > 6 && line[0] == '$' && strstr(line, "GGA,") != NULL) {
                return true;
            }
            len = 0;
            continue;
        }
        if (len < sizeof(line) - 1) {
            line[len++] = (char)c;
            line[len] = '\0';
        } else {
            len = 0;
        }
    }
    return false;
}

static void configure_rate(void)
{
    configure_rate_hz(s_rate_hz);
}

static void configure_module(void)
{
    // v1.8.5 test23：性能调优，顺序很重要——先升波特率，再发后续配置，
    // 否则后续 UBX 帧会按旧波特率发出而丢失。
    //
    // 1) 波特率 38400 → 115200：25Hz + NMEA(GGA/RMC/VTG) + UBX-NAV-PVT
    //    一帧约 300 字节，25Hz = 7500 字节/秒 = 60000 bps，38400 塞不下。
    //    只在当前不是 115200 时切换，避免重复配置。
    if (s_baud != 115200) {
        // CFG-PRT (0x06 0x00)：UART1、115200、8N1、NMEA+UBX 双向。
        uint8_t prt[20] = {0};
        prt[0] = 0x01;                    // portID = UART1
        prt[1] = 0x00;                    // reserved
        prt[2] = 0x00; prt[3] = 0x00;     // txReady = 0
        prt[4] = 0xD0; prt[5] = 0x08; prt[6] = 0x00; prt[7] = 0x00; // mode = 8N1 (0x08D0)
        prt[8] = 0x00; prt[9] = 0xC2; prt[10] = 0x01; prt[11] = 0x00; // 115200
        prt[12] = 0x03; prt[13] = 0x00;   // inProtoMask = UBX+NMEA（对齐 _fw068work）
        prt[14] = 0x03; prt[15] = 0x00;   // outProtoMask = UBX+NMEA（开 UBX 输出让 NAV-PVT 能出来）
        prt[16] = 0x00; prt[17] = 0x00;   // flags = 0
        prt[18] = 0x00; prt[19] = 0x00;   // reserved
        ubx_send(0x06, 0x00, prt, sizeof(prt));
        // 等模块应用新波特率（其 UART 在 100ms 内切完）。
        vTaskDelay(pdMS_TO_TICKS(80));
        // ESP32 侧同步切到 115200，否则后续通信全废。
        uart_set_baudrate(DT_GNSS_UART_PORT, 115200);
        s_baud = 115200;
        ESP_LOGI(TAG, "GNSS 波特率已切换到 115200");
        vTaskDelay(pdMS_TO_TICKS(50));  // 等模块稳定后再发下一条命令
    }

    // 2) CFG-MSG：把 NMEA GSA(0x02)、GSV(0x03) 的发送间隔设为 0。
    //    卫星数从 GGA 的第 7 字段取，足够用，关掉这两句能省一半串口带宽。
    //    v0.7.8：每条都等 ACK——GSV/GSA 没关掉会在 25 Hz 上把 115200 灌满，
    //    导致 GGA 被截断、App 端表现就是“0 颗星 / 未定位”。
    const uint8_t msg_off_gsa[3] = {0xF0, 0x02, 0x00};
    const uint8_t msg_off_gsv[3] = {0xF0, 0x03, 0x00};
    ubx_send_checked(0x06, 0x01, msg_off_gsa, sizeof(msg_off_gsa),
                     "CFG-MSG 关闭 GSA");
    ubx_send_checked(0x06, 0x01, msg_off_gsv, sizeof(msg_off_gsv),
                     "CFG-MSG 关闭 GSV");

    // 3) 开启 UBX-NAV-PVT (class=0x01, id=0x07)。
    const uint8_t msg_on_navpvt[3] = {0x01, 0x07, 0x01};
    ubx_send_checked(0x06, 0x01, msg_on_navpvt, sizeof(msg_on_navpvt),
                     "CFG-MSG 开启 NAV-PVT");

    // 4) 设动态模型为 automotive (dynModel=4)。
    uint8_t nav5[36] = {0};
    nav5[0] = 0x05; nav5[1] = 0x00;   // mask: dyn(0x01) + fixMode(0x04)
    nav5[2] = 4;                       // dynModel = 4 (automotive)
    nav5[3] = 3;                       // fixMode = 3 (auto 2D/3D)
    ubx_send_checked(0x06, 0x24, nav5, sizeof(nav5), "CFG-NAV5 automotive");

    // 5) CFG-GNSS 启用 GPS+北斗+Galileo 多模。
    //    v0.7.8：flags 第 4 字节（保留位）必须为 0；0.7.7 写成 0x01，
    //    模块可能整帧 NAK 或按错误信号掩码配置 —— 这就是升级后“0 颗星”的
    //    最主要嫌疑。
    const uint8_t gnss_cfg[] = {
        0x00,       // msgVer = 0
        0x00,       // numTrkChHw = 0 (只读字段，让模块自己填)
        0x00,       // numTrkChUse = 0 (同上，让模块分配)
        0x04,       // numConfigBlocks = 4
        // GPS (gnssId=0)，启用，8 保留通道 + 8 最大通道，L1C/A
        0x00, 0x08, 0x08, 0x00, 0x01, 0x00, 0x01, 0x00,
        // SBAS (gnssId=1)，关闭（中国用不上）
        0x01, 0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00,
        // Galileo (gnssId=2)，启用，E1
        0x02, 0x04, 0x08, 0x00, 0x01, 0x00, 0x01, 0x00,
        // BeiDou (gnssId=3)，启用，B1I
        0x03, 0x08, 0x08, 0x00, 0x01, 0x00, 0x01, 0x00,
    };
    ubx_send_checked(0x06, 0x3E, gnss_cfg, sizeof(gnss_cfg),
                     "CFG-GNSS 多模");

    // 6) 输出频率：带应答日志，方便判断 25 Hz 是否被模块接受。
    {
        char name[24];
        snprintf(name, sizeof(name), "CFG-RATE %d Hz", s_rate_hz);
        uint16_t period = (uint16_t)(1000 / s_rate_hz);
        uint8_t rate[6] = {(uint8_t)(period & 0xFF), (uint8_t)(period >> 8),
                           0x01, 0x00, 0x01, 0x00};
        ubx_send_checked(0x06, 0x08, rate, sizeof(rate), name);
    }
}

#if DT_GNSS_DIAG_ENABLE
static void nmea_msg_rate(uint8_t msg_id, uint8_t rate)
{
    const uint8_t payload[3] = {0xF0, msg_id, rate};
    ubx_send(0x06, 0x01, payload, sizeof(payload));
}

// 进入诊断：先降频再开 GSV。顺序反了模块会在 25 Hz 上灌出一大串 GSV，
// 38400 bps 的串口直接溢出，连 GGA/RMC 都会丢。
static void diag_begin(void)
{
    s_diag_sat_count = 0;
    configure_rate_hz(1);
    vTaskDelay(pdMS_TO_TICKS(120));
    nmea_msg_rate(0x03, 1);
    s_diag_active = true;
    s_diag_end_us =
        esp_timer_get_time() + (int64_t)DT_GNSS_DIAG_WINDOW_MS * 1000;
}

static void diag_finish(void)
{
    nmea_msg_rate(0x03, 0);
    configure_rate();
    s_diag_active = false;
    s_diag_next_us =
        esp_timer_get_time() + (int64_t)DT_GNSS_DIAG_PERIOD_S * 1000000;
    // v0.7.8：顺带打印天线硬件状态（OPEN/SHORT/馈电），
    // 与 CN0 一起看能分清“天线故障”还是“环境遮挡”。
    log_mon_hw();

    if (s_diag_sat_count == 0) {
        ESP_LOGW(TAG, "天线CN0 无卫星数据（检查天线、馈线、接头与供电）");
        return;
    }

    int n = s_diag_sat_count;
    uint8_t cn0[DT_GNSS_DIAG_MAX_SATS];
    int sum = 0;
    for (int i = 0; i < n; i++) {
        cn0[i] = s_diag_sats[i].cn0;
        sum += cn0[i];
    }
    // 插入排序（降序）：最多几十颗星，够用且不额外占栈。
    for (int i = 1; i < n; i++) {
        uint8_t v = cn0[i];
        int j = i - 1;
        while (j >= 0 && cn0[j] < v) {
            cn0[j + 1] = cn0[j];
            j--;
        }
        cn0[j + 1] = v;
    }

    char strong[80];
    size_t off = 0;
    int show = n < DT_GNSS_DIAG_STRONG ? n : DT_GNSS_DIAG_STRONG;
    for (int i = 0; i < show; i++) {
        int wrote = snprintf(strong + off, sizeof(strong) - off, "%s%u",
                             i == 0 ? "" : " ", (unsigned)cn0[i]);
        if (wrote <= 0 || (size_t)wrote >= sizeof(strong) - off) {
            break;
        }
        off += (size_t)wrote;
    }
    // v0.7.10：按星座分开计数。注意 NMEA 的 sys 取的是 talker 第二个字母：
    // GPGSV→'P'(GPS)、GLGSV→'L'、GAGSV→'A'、GBGSV/BDGSV→'B'/'D'。
    int c_gps = 0, c_glo = 0, c_gal = 0, c_bds = 0, c_other = 0;
    for (int i = 0; i < n; i++) {
        switch (s_diag_sats[i].sys) {
        case 'P': c_gps++; break;
        case 'L': c_glo++; break;
        case 'A': c_gal++; break;
        case 'B':
        case 'D': c_bds++; break;
        default: c_other++; break;
        }
    }
    ESP_LOGI(TAG,
             "天线CN0 强星=%s 平均=%.1f 星数=%d (GPS=%d GLO=%d GAL=%d BDS=%d 其他=%d)",
             strong, (double)sum / (double)n, n, c_gps, c_glo, c_gal, c_bds,
             c_other);
}

static void diag_tick(void)
{
    int64_t now = esp_timer_get_time();
    if (s_diag_active) {
        if (now >= s_diag_end_us) {
            diag_finish();
        }
        return;
    }
    if (now < s_diag_next_us) {
        return;
    }
    // 录制中保持全速率，顺延到下一轮；天线检查通常在安装/静置时做。
    s_diag_next_us = now + (int64_t)DT_GNSS_DIAG_PERIOD_S * 1000000;
    if (dt_session_active()) {
        return;
    }
    diag_begin();
}
#endif

// 按给定波特率听 600ms，收到 2 句校验通过的 NMEA 就算命中。
// 600ms 足够：115200 bps 下 25Hz 能收到 15 句以上，38400/9600 保守也能收 1-2 句。
static bool probe_baud(uint32_t baud)
{
    uart_set_baudrate(DT_GNSS_UART_PORT, baud);
    uart_flush_input(DT_GNSS_UART_PORT);
    vTaskDelay(pdMS_TO_TICKS(30));

    char line[96];
    size_t len = 0;
    int valid = 0;
    int64_t deadline = esp_timer_get_time() + 600000;

    while (esp_timer_get_time() < deadline) {
        uint8_t c = 0;
        int got = uart_read_bytes(DT_GNSS_UART_PORT, &c, 1, pdMS_TO_TICKS(100));
        if (got <= 0) {
            continue;
        }
        if (c == '\n' || c == '\r') {
            if (len > 6) {
                line[len] = '\0';
                if (line[0] == '$' && sentence_checksum_ok(line)) {
                    if (++valid >= 2) {
                        return true;
                    }
                }
            }
            len = 0;
            continue;
        }
        if (len < sizeof(line) - 1) {
            line[len++] = (char)c;
        } else {
            len = 0;  // 超长，多半是波特率不对，丢弃重来
        }
    }
    return false;
}

// v0.7.8：NMEA 看门狗。8 秒收不到任何合法 NMEA 就重新探测波特率并重发
// 配置——覆盖“开机时模块还没就绪、探测落在错误波特率上”导致的整段 0 颗星。
static void nmea_watchdog(void)
{
    int64_t now = esp_timer_get_time();
    if (s_last_nmea_us != 0 && now - s_last_nmea_us < 8000000) {
        return;
    }
    if (now < s_watchdog_next_us) {
        return;
    }
    s_watchdog_next_us = now + 10000000;

    ESP_LOGW(TAG, "8 秒无 NMEA：重新探测波特率并重发配置");
    static const uint32_t cand[] = {115200, 38400, 9600};
    uint32_t found = 0;
    for (size_t i = 0; i < sizeof(cand) / sizeof(cand[0]); i++) {
        if (probe_baud(cand[i])) {
            found = cand[i];
            break;
        }
    }
    if (found == 0) {
        ESP_LOGE(TAG, "重新探测失败：模块无输出（检查供电、接线、模块是否启动）");
        return;
    }
    s_baud = (int)found;
    uart_set_baudrate(DT_GNSS_UART_PORT, found);
    uart_flush_input(DT_GNSS_UART_PORT);
    ESP_LOGI(TAG, "链路恢复：%u bps", (unsigned)found);
    configure_module();
    log_mon_hw();
    s_last_nmea_us = esp_timer_get_time();
}

static void gnss_task(void *arg)
{
    uint8_t chunk[256];
    char line[128];
    size_t len = 0;
    // v1.8.5 test23：UBX 帧跳过状态机。开了 UBX-NAV-PVT 后串口字节流里
    // 会混入 B5 62 开头的二进制帧，payload 是任意字节（可能含 0x0A/0x0D），
    // 不能按 \n 分行。识别 UBX 头后按 length 字段跳过整帧，避免污染 NMEA。
    // 状态：0=NMEA 模式，1=看到 0xB5 等 0x62，2=读 class，3=读 id，
    //       4=读 len_lo，5=读 len_hi，6=收 payload+checksum。
    // v1.8.5 test25：NAV-PVT（class 0x01 id 0x07，92 字节）不再只是跳过，
    // 会把 payload 存进 ubx_buf 并解析 hAcc/vAcc/sAcc/fixType/numSV/carrSoln，
    // 供 GPS 帧透传给 App（App 端不再需要解 UBX 二进制）。
    int ubx_state = 0;
    uint8_t ubx_class = 0;
    uint8_t ubx_id = 0;
    uint16_t ubx_len = 0;
    uint16_t ubx_got = 0;
    uint8_t ubx_buf[96];
    uint8_t ubx_ck[2] = {0};
    bool ubx_capture = false;

    while (true) {
#if DT_GNSS_DIAG_ENABLE
        diag_tick();
#endif
        nmea_watchdog();
#if DT_GNSS_RATE_LOG
        // 每秒打印一次真实频率。放在读串口之前，模块完全无输出时也会打印 0，
        // 便于区分「模块没吐」与「吐了但 BLE/App 没收到」。
        {
            int64_t now_us = esp_timer_get_time();
            if (s_rate_log_next_us == 0) {
                s_rate_log_next_us = now_us + 1000000;
            } else if (now_us >= s_rate_log_next_us) {
                // 用实际经过时长归一，防止任务偶发阻塞导致 Hz 虚高。
                int64_t span_us = now_us - s_rate_log_next_us + 1000000;
                uint32_t nmea_hz =
                    (uint32_t)((uint64_t)s_nmea_frames * 1000000 / span_us);
                uint32_t emit_hz =
                    (uint32_t)((uint64_t)s_emit_frames * 1000000 / span_us);
                ESP_LOGI(TAG,
                         "GPS_HZ nmea=%u emit=%u target=%d fix=%d sats=%u",
                         (unsigned)nmea_hz, (unsigned)emit_hz, s_rate_hz,
                         s_sample.fix ? 1 : 0, (unsigned)s_sample.sats);
                s_nmea_frames = 0;
                s_emit_frames = 0;
                s_rate_log_next_us = now_us + 1000000;
            }
        }
#endif
        int got = uart_read_bytes(DT_GNSS_UART_PORT, chunk, sizeof(chunk),
                                 pdMS_TO_TICKS(200));
        for (int i = 0; i < got; i++) {
            uint8_t byte = chunk[i];
            char c = (char)byte;

            // UBX 帧识别状态机：优先于 NMEA 处理。
            if (ubx_state == 0 && byte == 0xB5) {
                ubx_state = 1;
                continue;
            }
            if (ubx_state == 1) {
                ubx_state = (byte == 0x62) ? 2 : 0;
                if (ubx_state == 0) {
                    // 不是 UBX，0xB5 是误触发——但 0xB5 不是合法 NMEA 字符，
                    // 直接丢弃即可，不影响后续 NMEA 解析。
                }
                continue;
            }
            if (ubx_state == 2) {
                ubx_class = byte;
                ubx_state = 3;
                continue;
            }
            if (ubx_state == 3) {
                ubx_id = byte;
                ubx_state = 4;
                continue;
            }
            if (ubx_state == 4) {
                ubx_len = byte;
                ubx_state = 5;
                continue;
            }
            if (ubx_state == 5) {
                ubx_len |= ((uint16_t)byte << 8);
                // 防呆：UBX-NAV-PVT 是 92 字节，最大 UBX 帧 ~512 字节。
                // 如果 length 超过 1024，说明状态机错乱，重置回 NMEA 模式。
                if (ubx_len > 1024) {
                    ubx_state = 0;
                    len = 0;
                    continue;
                }
                ubx_got = 0;
                // 只缓存 NAV-PVT（class 0x01 id 0x07）且长度不溢出缓冲区的帧，
                // 其他 UBX 帧直接丢弃，避免白占 RAM。
                ubx_capture = (ubx_class == 0x01 && ubx_id == 0x07 &&
                               ubx_len >= 92 && ubx_len <= sizeof(ubx_buf));
                ubx_state = 6;
                continue;
            }
            if (ubx_state == 6) {
                if (ubx_capture) {
                    if (ubx_got < ubx_len) {
                        ubx_buf[ubx_got] = byte;
                    } else if (ubx_got == ubx_len) {
                        ubx_ck[0] = byte;
                    } else if (ubx_got == (uint16_t)(ubx_len + 1)) {
                        ubx_ck[1] = byte;
                    }
                }
                ubx_got++;
                // 收满 payload + 2 字节 Fletcher 校验即整帧结束。
                if (ubx_got == (uint16_t)(ubx_len + 2)) {
                    ubx_state = 0;
                    if (ubx_capture &&
                        ubx_checksum_ok(ubx_class, ubx_id, ubx_len, ubx_buf,
                                        ubx_ck)) {
                        const uint8_t *p = ubx_buf;
                        uint32_t hacc = (uint32_t)p[40] | ((uint32_t)p[41] << 8) |
                                        ((uint32_t)p[42] << 16) |
                                        ((uint32_t)p[43] << 24);
                        uint32_t vacc = (uint32_t)p[44] | ((uint32_t)p[45] << 8) |
                                        ((uint32_t)p[46] << 16) |
                                        ((uint32_t)p[47] << 24);
                        uint32_t sacc = (uint32_t)p[68] | ((uint32_t)p[69] << 8) |
                                        ((uint32_t)p[70] << 16) |
                                        ((uint32_t)p[71] << 24);
                        s_ubx_fix_type = p[20];                 // fixType
                        s_ubx_carr_soln = (uint8_t)(p[21] >> 6); // flags.carrSoln
                        s_ubx_sats = p[23];                     // numSV
                        // 0xFFFFFFFF = 无效值，别当 4294967 米用。
                        s_ubx_has_acc = (hacc != 0xFFFFFFFFu && hacc < 1000000u);
                        s_ubx_hacc_mm = hacc;
                        s_ubx_vacc_mm = vacc;
                        s_ubx_sacc_mmps = sacc;
                        s_ubx_last_us = esp_timer_get_time();
                    }
                }
                continue;
            }

            // NMEA 处理（原有逻辑）。
            if (c == '\n' || c == '\r') {
                if (len > 0) {
                    line[len] = '\0';
                    if (line[0] == '$') {
                        handle_sentence(line);
                    }
                    len = 0;
                }
                continue;
            }
            if (len < sizeof(line) - 1) {
                line[len++] = c;
            } else {
                len = 0;  // 超长，丢弃重来
            }
        }
    }
}

// PPS 秒脉冲只用上升沿记时：不参与授时校正，只给每一帧 GPS 提供
// “秒边界 + 秒内毫秒”的采样时标。
static void pps_init(void)
{
    const gpio_config_t io = {
        .pin_bit_mask = 1ULL << DT_GNSS_PPS_GPIO,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_POSEDGE,
    };
    if (gpio_config(&io) != ESP_OK) {
        ESP_LOGW(TAG, "PPS 引脚配置失败，GPS 时标回退收包时刻");
        return;
    }
    esp_err_t err = gpio_install_isr_service(0);
    if (err != ESP_OK && err != ESP_ERR_INVALID_STATE) {
        ESP_LOGW(TAG, "GPIO ISR 服务安装失败 %s", esp_err_to_name(err));
        return;
    }
    err = gpio_isr_handler_add(DT_GNSS_PPS_GPIO, pps_isr, NULL);
    if (err != ESP_OK) {
        ESP_LOGW(TAG, "PPS 中断注册失败 %s", esp_err_to_name(err));
        return;
    }
    ESP_LOGI(TAG, "PPS 已启用 IO%d", DT_GNSS_PPS_GPIO);
}

void dt_gnss_start(void)
{
    load_saved_rate();
    pps_init();
    const uart_config_t cfg = {
        .baud_rate = 38400,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };

    esp_err_t err = uart_param_config(DT_GNSS_UART_PORT, &cfg);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "串口参数失败 %s", esp_err_to_name(err));
        return;
    }
    err = uart_set_pin(DT_GNSS_UART_PORT, DT_GNSS_TX_GPIO, DT_GNSS_RX_GPIO,
                       UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "串口引脚失败 %s", esp_err_to_name(err));
        return;
    }
    err = uart_driver_install(DT_GNSS_UART_PORT, DT_GNSS_BUF_SIZE, 512, 0, NULL,
                              0);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "串口驱动安装失败 %s", esp_err_to_name(err));
        return;
    }

    static const uint32_t candidates[] = {115200, 38400, 9600};
    s_baud = 0;
    for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
        if (probe_baud(candidates[i])) {
            s_baud = candidates[i];
            break;
        }
    }

    if (s_baud == 0) {
        // 一句都没收到也不能直接退出：可能模块还没定位/没接天线，
        // 先用 9600 跑着，能看到原始日志便于排查。
        s_baud = 9600;
        uart_set_baudrate(DT_GNSS_UART_PORT, s_baud);
        ESP_LOGW(TAG, "未探测到 NMEA，暂按 %u bps 运行", (unsigned)s_baud);
    } else {
        ESP_LOGI(TAG, "GNSS 波特率探测命中 %u bps", (unsigned)s_baud);
#if DT_GNSS_TARGET_HZ > 0
        configure_module();
        // v0.7.11：不再自动改频率（用户需要手动切 10/20/25 Hz）。
        // 只在完全收不到 GGA 时告警，提示链路异常。
        if (!wait_for_gga(2500)) {
            ESP_LOGW(TAG,
                     "2.5s 内未收到 GGA（当前 %d Hz）：检查模块链路，"
                     "必要时在 App 里切到 10 Hz 再试",
                     s_rate_hz);
        }
        log_mon_ver();
        log_gnss_cfg();
        log_mon_hw();
#endif
    }

    uart_flush_input(DT_GNSS_UART_PORT);
#if DT_GNSS_DIAG_ENABLE
    // 第一次诊断等模块完成定位后再做，否则只会打印“无卫星数据”。
    s_diag_next_us =
        esp_timer_get_time() + (int64_t)DT_GNSS_DIAG_FIRST_S * 1000000;
    ESP_LOGI(TAG, "天线诊断已启用：每 %d s 一次（窗口 %d ms），录制中跳过",
             DT_GNSS_DIAG_PERIOD_S, DT_GNSS_DIAG_WINDOW_MS);
#endif
    // 看门狗基准：从启动时刻起 8 秒内没有任何 NMEA 才触发重新探测。
    s_last_nmea_us = esp_timer_get_time();
    s_watchdog_next_us = s_last_nmea_us + 8000000;
    xTaskCreate(gnss_task, "dt_gnss", 4096, NULL, 5, NULL);
    ESP_LOGI(TAG, "GNSS 已启动 uart%d tx=IO%d rx=IO%d %u bps", DT_GNSS_UART_PORT,
             DT_GNSS_TX_GPIO, DT_GNSS_RX_GPIO, (unsigned)s_baud);
}

bool dt_gnss_last_fix(void)
{
    return s_sample.fix;
}

int dt_gnss_last_sats(void)
{
    return (int)s_sample.sats;
}

bool dt_gnss_latest(dt_gps_sample_t *out)
{
    if (out == NULL) {
        return false;
    }
    taskENTER_CRITICAL(&s_sample_mux);
    *out = s_published;
    taskEXIT_CRITICAL(&s_sample_mux);
    return true;
}

int dt_gnss_rate_hz(void)
{
    return s_rate_hz;
}

bool dt_gnss_set_rate(int hz)
{
    if (!valid_rate(hz)) {
        return false;
    }
    if (s_rate_hz == hz) {
        return true;
    }
    // 模块 ACK 之后才改本地档位：否则模块仍是旧频率，App 却以为切换成功。
    if (s_baud != 0) {
        uint16_t period = (uint16_t)(1000 / hz);
        uint8_t rate[6] = {(uint8_t)(period & 0xFF), (uint8_t)(period >> 8),
                           0x01, 0x00, 0x01, 0x00};
        char name[24];
        snprintf(name, sizeof(name), "CFG-RATE %d Hz", hz);
        if (ubx_send_checked(0x06, 0x08, rate, sizeof(rate), name) != 1) {
            ESP_LOGW(TAG, "GNSS 输出频率切换失败，保持 %d Hz", s_rate_hz);
            return false;
        }
    }
    s_rate_hz = hz;
    s_last_emit_us = 0;
    save_rate();
    ESP_LOGI(TAG, "GNSS 输出频率已切换为 %d Hz", hz);
    return true;
}
