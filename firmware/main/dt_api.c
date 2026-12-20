// BLE 设备管理命令实现：状态、圈速、GNSS 频率、关机、SD 记录回传、OTA。
// 所有响应都是单行 JSON，经 NUS TX 通知回给 App；全程不启动 WiFi。
#include "dt_api.h"

#include <dirent.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_sleep.h"
#include "esp_system.h"
#include "esp_timer.h"

#include "dt_baro.h"
#include "dt_ble.h"
#include "dt_config.h"
#include "dt_gnss.h"
#include "dt_imu.h"
#include "dt_ota.h"
#include "dt_power.h"
#include "dt_sd.h"
#include "dt_session.h"
#include "dt_store.h"
#include "dt_types.h"

static const char *TAG = "dt_api";

// 单条文件块最多 512 字节：base64 后约 684 字符，配合 4 KB 响应缓冲足够，
// 也不会把 NimBLE 宿主任务的栈（4 KB）压爆。
#define FILE_CHUNK_MAX 512
#define FILES_MAX 64

static char s_body[1024];
static size_t s_len;
static bool s_shutdown_at_set;
static int64_t s_shutdown_at_us;

static void body_reset(void)
{
    s_len = 0;
    s_body[0] = '\0';
}

static void body_add(const char *fmt, ...)
{
    if (s_len >= sizeof(s_body) - 1) {
        return;
    }
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(s_body + s_len, sizeof(s_body) - s_len, fmt, ap);
    va_end(ap);
    if (n > 0) {
        s_len += (size_t)n;
        if (s_len >= sizeof(s_body)) {
            s_len = sizeof(s_body) - 1;
            s_body[s_len] = '\0';
        }
    }
}

static int reply_id(const cJSON *root)
{
    const cJSON *id = cJSON_GetObjectItemCaseSensitive(root, "id");
    return cJSON_IsNumber(id) ? id->valueint : 0;
}

static void send_body(void)
{
    // 诊断用：蓝牙命令回包长度。status 比 info 长，跨 MTU 时会分多段发；
    // 若 App 那边只显示“—”，先看这里有没有对应回包、长度是否被截断。
    ESP_LOGI(TAG, "回包 %u 字节", (unsigned)strlen(s_body));
    dt_ble_send_line(s_body);
}

static const char *caps_json(void)
{
    // 能力清单：App 用它点亮按钮；旧固件没有这项，按钮会置灰。
    // 0.7.20 恢复 0.7.16~0.7.18 已有的运行时 IMU 安装标定。
    return "\"caps\":[\"info\",\"status\",\"laps\",\"lap-line\",\"gnss-rate\","
           "\"shutdown\",\"files\",\"file-read\",\"file-backhaul\",\"ota\","
           "\"imu-cal\"]";
}

// ---------------------------------------------------------------- info

static void cmd_info(const cJSON *root)
{
    body_reset();
    body_add("{\"t\":\"info\",\"id\":%d,\"model\":\"%s\",\"board\":\"%s\","
             "\"fw\":\"%s\",\"build\":%d,\"battery\":%d,\"battMv\":%d,"
             "\"charging\":%d,\"freeHeap\":%u,\"uptimeMs\":%lld,%s}",
             reply_id(root), DT_DEVICE_MODEL, DT_BOARD_NAME, DT_FW_VERSION,
             DT_FW_BUILD, dt_power_batt_percent(), dt_power_batt_mv(),
             dt_power_is_charging() ? 1 : 0,
             (unsigned)esp_get_free_heap_size(),
             (long long)(esp_timer_get_time() / 1000), caps_json());
    send_body();
}

// ---------------------------------------------------------------- status

static void cmd_status(const cJSON *root)
{
    body_reset();
    body_add("{\"t\":\"status\",\"id\":%d,\"model\":\"%s\",\"board\":\"%s\","
             "\"fw\":\"%s\",\"build\":%d,\"battery\":%d,\"battMv\":%d,"
             "\"charging\":%d,\"rec\":%d,\"fix\":%d,\"sats\":%d,\"gnssHz\":%d,"
             "\"imuReady\":%d,\"mount\":\"%s\",\"mountPhase\":\"%s\","
             "\"baroReady\":%d,"
             "\"sd\":%d,\"sdState\":\"%s\",\"sdTotalKb\":%llu,"
             "\"sdFreeKb\":%llu,\"uptimeMs\":%lld,\"freeHeap\":%u,",
             reply_id(root), DT_DEVICE_MODEL, DT_BOARD_NAME, DT_FW_VERSION,
             DT_FW_BUILD, dt_power_batt_percent(), dt_power_batt_mv(),
             dt_power_is_charging() ? 1 : 0,
             dt_session_active() ? 1 : 0, dt_gnss_last_fix() ? 1 : 0,
             dt_gnss_last_sats(), dt_gnss_rate_hz(), dt_imu_ready() ? 1 : 0,
             dt_imu_mount_state_name(), dt_imu_mount_phase_name(),
             dt_baro_ready() ? 1 : 0, dt_sd_ready() ? 1 : 0,
             dt_sd_state_text(), (unsigned long long)dt_sd_total_kb(),
             (unsigned long long)dt_sd_free_kb(),
             (long long)(esp_timer_get_time() / 1000),
             (unsigned)esp_get_free_heap_size());
    body_add("%s", caps_json());

    dt_imu_sample_t imu;
    if (dt_imu_read(&imu)) {
        body_add(",\"imuData\":{\"ax\":%.3f,\"ay\":%.3f,\"az\":%.3f,"
                 "\"gx\":%.2f,\"gy\":%.2f,\"gz\":%.2f,"
                 "\"roll\":%.2f,\"pitch\":%.2f,\"cal\":%d}",
                 imu.ax, imu.ay, imu.az, imu.gx, imu.gy, imu.gz,
                 imu.roll_deg, imu.pitch_deg, dt_imu_calibrated() ? 1 : 0);
    }
    dt_baro_sample_t baro;
    if (dt_baro_read(&baro)) {
        body_add(",\"baroData\":{\"temp\":%.2f,\"press\":%.2f,"
                 "\"alt\":%.2f,\"rel\":%.2f,\"cal\":%d,\"src\":\"%s\"}",
                 baro.temp_c, baro.press_pa, baro.alt_m, baro.rel_alt_m,
                 dt_baro_calibrated() ? 1 : 0, dt_baro_alt_source_name());
    }
    body_add("}");
    send_body();
}

// ---------------------------------------------------------------- laps

static void cmd_laps(const cJSON *root)
{
    // 圈速由 dt_session 用设备自身 GNSS 判定；这里只负责包一层响应。
    // 列表可能接近 4 KB（含 UTC 与分段），不能用 1 KB 的 s_body。
    static char body[4096];
    static char laps[3600];
    int count = dt_session_laps_json(laps, sizeof(laps));
    snprintf(body, sizeof(body),
             "{\"t\":\"laps\",\"id\":%d,\"laps\":%s,\"count\":%d}",
             reply_id(root), laps, count);
    dt_ble_send_line(body);
    ESP_LOGI(TAG, "圈速列表：%d 圈", count);
}

// ---------------------------------------------------------------- gnss rate

static void cmd_gnss(const cJSON *root)
{
    const cJSON *hz = cJSON_GetObjectItemCaseSensitive(root, "hz");
    int value = cJSON_IsNumber(hz) ? hz->valueint : 0;
    body_reset();
    if (!dt_gnss_set_rate(value)) {
        body_add("{\"t\":\"gnss\",\"id\":%d,\"ok\":0,\"error\":\"hz\"}",
                 reply_id(root));
    } else {
        body_add("{\"t\":\"gnss\",\"id\":%d,\"ok\":1,\"hz\":%d}",
                 reply_id(root), dt_gnss_rate_hz());
    }
    send_body();
}

// ---------------------------------------------------------------- shutdown

static void cmd_shutdown(const cJSON *root)
{
    body_reset();
    body_add("{\"t\":\"shutdown\",\"id\":%d,\"ok\":1}", reply_id(root));
    send_body();
    // 先让通知发出去，再由主循环执行深度睡眠；BLE 会在睡眠时一并断开。
    s_shutdown_at_us = esp_timer_get_time() + 800000LL;
    s_shutdown_at_set = true;
}

// ---------------------------------------------------------------- files

static bool name_is_safe(const char *name)
{
    if (name == NULL) return false;
    size_t len = strlen(name);
    if (len < 8 || len > 64) return false;
    if (strncmp(name, "session", 7) != 0) return false;
    for (size_t i = 0; i < len; i++) {
        char c = name[i];
        bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                  (c >= '0' && c <= '9') || c == '_' || c == '-' ||
                  c == '.';
        if (!ok) return false;
    }
    if (strstr(name, "..") != NULL) return false;
    return true;
}

static const char *store_dir(void)
{
    return dt_store_is_sd() ? DT_SD_MOUNT_POINT : DT_STORE_MOUNT_POINT;
}

static void cmd_files(const cJSON *root)
{
    // 64 条 × 单条约 50 字节 ≈ 3.2 KB；必须与 dt_ble 的发送缓冲同量级，
    // 否则列表会被截断成半截 JSON（App 侧表现为“记录列表加载失败”）。
    static char body[4096];
    size_t len = 0;
    int count = 0;

    int n = snprintf(body + len, sizeof(body) - len,
                     "{\"t\":\"files\",\"id\":%d,\"ok\":1,\"files\":[",
                     reply_id(root));
    if (n < 0) return;
    len += (size_t)n;

    if (!dt_store_is_sd()) {
        // SPIFFS 只有当前缓存文件一个，名字固定 session.ndjson。
        struct stat st;
        if (stat(DT_STORE_FILE, &st) == 0 && st.st_size > 0) {
            n = snprintf(body + len, sizeof(body) - len,
                         "{\"name\":\"session.ndjson\",\"size\":%lld}",
                         (long long)st.st_size);
            if (n > 0) {
                len += (size_t)n;
                count = 1;
            }
        }
    } else {
        DIR *dir = opendir(DT_SD_MOUNT_POINT);
        if (dir == NULL) {
            body_reset();
            body_add("{\"t\":\"files\",\"id\":%d,\"ok\":0,\"error\":\"sd\"}",
                     reply_id(root));
            send_body();
            return;
        }
        struct dirent *entry;
        while ((entry = readdir(dir)) != NULL && count < FILES_MAX) {
            if (!name_is_safe(entry->d_name)) continue;
            char path[320];
            snprintf(path, sizeof(path), "%s/%s", DT_SD_MOUNT_POINT,
                     entry->d_name);
            struct stat st;
            if (stat(path, &st) != 0 || st.st_size <= 0) continue;
            n = snprintf(body + len, sizeof(body) - len,
                         "%s{\"name\":\"%s\",\"size\":%lld}",
                         count == 0 ? "" : ",", entry->d_name,
                         (long long)st.st_size);
            if (n <= 0 || (size_t)n >= sizeof(body) - len) break;
            len += (size_t)n;
            count++;
        }
        closedir(dir);
    }

    snprintf(body + len, sizeof(body) - len, "],\"count\":%d}", count);
    dt_ble_send_line(body);
    ESP_LOGI(TAG, "记录列表：%d 个文件", count);
}

// ---------------------------------------------------------------- file read

static const char B64[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static size_t b64_encode(const uint8_t *src, size_t len, char *dst, size_t cap)
{
    size_t out = 0;
    size_t i = 0;
    while (i + 3 <= len && out + 4 < cap) {
        uint32_t v = ((uint32_t)src[i] << 16) | ((uint32_t)src[i + 1] << 8) |
                     src[i + 2];
        dst[out++] = B64[(v >> 18) & 0x3F];
        dst[out++] = B64[(v >> 12) & 0x3F];
        dst[out++] = B64[(v >> 6) & 0x3F];
        dst[out++] = B64[v & 0x3F];
        i += 3;
    }
    size_t rest = len - i;
    if (rest == 1 && out + 4 < cap) {
        uint32_t v = (uint32_t)src[i] << 16;
        dst[out++] = B64[(v >> 18) & 0x3F];
        dst[out++] = B64[(v >> 12) & 0x3F];
        dst[out++] = '=';
        dst[out++] = '=';
    } else if (rest == 2 && out + 4 < cap) {
        uint32_t v = ((uint32_t)src[i] << 16) | ((uint32_t)src[i + 1] << 8);
        dst[out++] = B64[(v >> 18) & 0x3F];
        dst[out++] = B64[(v >> 12) & 0x3F];
        dst[out++] = B64[(v >> 6) & 0x3F];
        dst[out++] = '=';
    }
    dst[out] = '\0';
    return out;
}

static void cmd_file_read(const cJSON *root)
{
    const cJSON *name = cJSON_GetObjectItemCaseSensitive(root, "name");
    const cJSON *off = cJSON_GetObjectItemCaseSensitive(root, "off");
    const cJSON *len = cJSON_GetObjectItemCaseSensitive(root, "len");

    const char *fname = cJSON_IsString(name) ? name->valuestring : NULL;
    if (!name_is_safe(fname)) {
        body_reset();
        body_add("{\"t\":\"file\",\"id\":%d,\"ok\":0,\"error\":\"name\"}",
                 reply_id(root));
        send_body();
        return;
    }
    unsigned long long offset =
        cJSON_IsNumber(off) ? (unsigned long long)off->valuedouble : 0;
    size_t want = cJSON_IsNumber(len) ? (size_t)len->valueint : FILE_CHUNK_MAX;
    if (want == 0 || want > FILE_CHUNK_MAX) want = FILE_CHUNK_MAX;

    char path[320];
    snprintf(path, sizeof(path), "%s/%s", store_dir(), fname);
    FILE *fp = fopen(path, "rb");
    if (fp == NULL) {
        body_reset();
        body_add("{\"t\":\"file\",\"id\":%d,\"ok\":0,\"error\":\"open\"}",
                 reply_id(root));
        send_body();
        return;
    }

    fseek(fp, 0, SEEK_END);
    long size = ftell(fp);
    if (size < 0) size = 0;
    bool eof = true;
    size_t got = 0;
    static uint8_t raw[FILE_CHUNK_MAX];
    if (offset < (unsigned long long)size) {
        fseek(fp, (long)offset, SEEK_SET);
        got = fread(raw, 1, want, fp);
        eof = offset + got >= (unsigned long long)size;
    }
    fclose(fp);

    static char b64[FILE_CHUNK_MAX * 4 / 3 + 8];
    b64_encode(raw, got, b64, sizeof(b64));
    body_reset();
    body_add("{\"t\":\"file\",\"id\":%d,\"name\":\"%s\",\"off\":%llu,"
             "\"size\":%ld,\"len\":%u,\"eof\":%d,\"data\":\"%s\"}",
             reply_id(root), fname, offset, size, (unsigned)got, eof ? 1 : 0,
             b64);
    send_body();
}

// ---------------------------------------------------------------- OTA

static void cmd_ota_begin(const cJSON *root)
{
    const cJSON *size = cJSON_GetObjectItemCaseSensitive(root, "size");
    const cJSON *sha = cJSON_GetObjectItemCaseSensitive(root, "sha256");
    size_t total = cJSON_IsNumber(size) ? (size_t)size->valuedouble : 0;
    char err[96] = "";
    bool ok = cJSON_IsString(sha) &&
              dt_ota_begin(total, sha->valuestring, err, sizeof(err));
    body_reset();
    if (ok) {
        body_add("{\"t\":\"ota\",\"id\":%d,\"ev\":\"begin\",\"ok\":1,"
                 "\"total\":%u}",
                 reply_id(root), (unsigned)dt_ota_total());
    } else {
        body_add("{\"t\":\"ota\",\"id\":%d,\"ev\":\"begin\",\"ok\":0,"
                 "\"msg\":\"%s\"}",
                 reply_id(root), err[0] != '\0' ? err : "begin");
    }
    send_body();
}

static void cmd_ota_end(const cJSON *root)
{
    char err[96] = "";
    bool ok = dt_ota_finish(err, sizeof(err));
    body_reset();
    if (ok) {
        body_add("{\"t\":\"ota\",\"id\":%d,\"ev\":\"done\",\"ok\":1}",
                 reply_id(root));
    } else {
        body_add("{\"t\":\"ota\",\"id\":%d,\"ev\":\"error\",\"ok\":0,"
                 "\"msg\":\"%s\"}",
                 reply_id(root), err[0] != '\0' ? err : "end");
    }
    send_body();
}

static void cmd_ota_abort(const cJSON *root)
{
    dt_ota_abort();
    body_reset();
    body_add("{\"t\":\"ota\",\"id\":%d,\"ev\":\"abort\",\"ok\":1}",
             reply_id(root));
    send_body();
}

// ---------------------------------------------------------------- imu-cal

// 硬件 IMU 安装标定：action=start 开始（静止 → 直线加速），
// action=reset 清除已保存的旋转矩阵。实际采样与计算在 dt_imu 任务里，
// 这里只登记请求并立即回包，真实进度从 status 的 state/phase 读取。
static void cmd_imu_cal(const cJSON *root)
{
    const cJSON *action = cJSON_GetObjectItemCaseSensitive(root, "action");
    const char *act = cJSON_IsString(action) ? action->valuestring : "start";
    if (strcmp(act, "reset") == 0 || strcmp(act, "clear") == 0) {
        dt_imu_mount_cal_reset();
    } else {
        dt_imu_mount_cal_start();
    }
    body_reset();
    body_add("{\"t\":\"imu-cal\",\"id\":%d,\"ok\":1,\"action\":\"%s\","
             "\"state\":\"%s\",\"phase\":\"%s\"}",
             reply_id(root), act, dt_imu_mount_state_name(),
             dt_imu_mount_phase_name());
    send_body();
}

// ---------------------------------------------------------------- dispatch

bool dt_api_handle_root(const cJSON *root)
{
    const cJSON *cmd = cJSON_GetObjectItemCaseSensitive(root, "cmd");
    if (!cJSON_IsString(cmd)) {
        return false;
    }
    const char *name = cmd->valuestring;
    ESP_LOGI(TAG, "收到命令 %s", name);

    if (strcmp(name, "info") == 0) {
        cmd_info(root);
    } else if (strcmp(name, "status") == 0) {
        cmd_status(root);
    } else if (strcmp(name, "laps") == 0) {
        cmd_laps(root);
    } else if (strcmp(name, "gnss") == 0 || strcmp(name, "gnss-rate") == 0) {
        cmd_gnss(root);
    } else if (strcmp(name, "shutdown") == 0) {
        cmd_shutdown(root);
    } else if (strcmp(name, "files") == 0) {
        cmd_files(root);
    } else if (strcmp(name, "file-read") == 0) {
        cmd_file_read(root);
    } else if (strcmp(name, "ota-begin") == 0) {
        cmd_ota_begin(root);
    } else if (strcmp(name, "ota-end") == 0) {
        cmd_ota_end(root);
    } else if (strcmp(name, "ota-abort") == 0) {
        cmd_ota_abort(root);
    } else if (strcmp(name, "imu-cal") == 0) {
        cmd_imu_cal(root);
    } else {
        return false;
    }
    return true;
}

void dt_api_tick(void)
{
    if (s_shutdown_at_set && esp_timer_get_time() >= s_shutdown_at_us) {
        s_shutdown_at_set = false;
        ESP_LOGW(TAG, "App 关机指令：结束记录并进入深度睡眠");
        dt_session_stop();
        esp_deep_sleep_start();
    }
}
