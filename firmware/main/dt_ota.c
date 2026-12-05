// BLE 固件升级：把 App 经 NUS 写入的二进制帧烧进备用 OTA 分区，
// 校验 SHA-256 后才切换启动分区。整个过程中 WiFi 完全不启动，
// 手机可以继续用 4G/5G，也避免热点在密集人群里互相干扰。
#include "dt_ota.h"

#include <stdio.h>
#include <string.h>

#include "esp_err.h"
#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "mbedtls/sha256.h"

#include "dt_ble.h"

static const char *TAG = "dt_ota";

// 进度节流：每写满 8 KB 回一帧，避免 BLE 通知把带宽全吃掉。
#define OTA_PROGRESS_BYTES 8192

static bool s_updating;
static esp_ota_handle_t s_handle;
static const esp_partition_t *s_target;
static size_t s_total;
static size_t s_written;
static size_t s_last_progress;
static char s_sha_expected[65];
static mbedtls_sha256_context s_sha;
static bool s_sha_inited;
static int64_t s_reboot_at_us;

static void to_hex(const unsigned char *in, size_t len, char *out)
{
    static const char *digits = "0123456789abcdef";
    for (size_t i = 0; i < len; i++) {
        out[i * 2] = digits[in[i] >> 4];
        out[i * 2 + 1] = digits[in[i] & 0x0F];
    }
    out[len * 2] = '\0';
}

static bool hex_equal(const char *a, const char *b)
{
    if (a == NULL || b == NULL || strlen(a) != strlen(b)) {
        return false;
    }
    for (size_t i = 0; a[i] != '\0'; i++) {
        char ca = a[i];
        char cb = b[i];
        if (ca >= 'A' && ca <= 'F') ca = (char)(ca - 'A' + 'a');
        if (cb >= 'A' && cb <= 'F') cb = (char)(cb - 'A' + 'a');
        if (ca != cb) return false;
    }
    return true;
}

/// 收尾：释放句柄与摘要上下文，恢复正常运行。
static void ota_reset(void)
{
    if (s_sha_inited) {
        mbedtls_sha256_free(&s_sha);
        s_sha_inited = false;
    }
    s_updating = false;
    s_handle = 0;
    s_target = NULL;
    s_total = 0;
    s_written = 0;
    s_last_progress = 0;
    s_sha_expected[0] = '\0';
}

static void send_progress(void)
{
    char line[96];
    int n = snprintf(line, sizeof(line),
                     "{\"t\":\"ota\",\"ev\":\"progress\",\"got\":%u,"
                     "\"total\":%u}",
                     (unsigned)s_written, (unsigned)s_total);
    if (n > 0) dt_ble_send_line(line);
}

/// BLE RX 二进制帧回调：首字节 0x01 由 dt_ble 剥掉，这里收到的是原始固件字节。
static void dt_ota_on_bin(const uint8_t *data, size_t len)
{
    if (!s_updating || data == NULL || len == 0) {
        return;
    }
    char err[96];
    if (!dt_ota_write(data, len, err, sizeof(err))) {
        ESP_LOGE(TAG, "写入失败：%s", err);
        ota_reset();
        char line[160];
        int n = snprintf(line, sizeof(line),
                         "{\"t\":\"ota\",\"ev\":\"error\",\"msg\":\"%s\"}", err);
        if (n > 0) dt_ble_send_line(line);
    }
}

void dt_ota_start(void)
{
    dt_ble_set_bin_callback(dt_ota_on_bin);
    ESP_LOGI(TAG, "BLE OTA 已就绪（无 WiFi / 无 HTTP）");
}

void dt_ota_tick(void)
{
    if (s_reboot_at_us <= 0) {
        return;
    }
    if (esp_timer_get_time() >= s_reboot_at_us) {
        s_reboot_at_us = 0;
        ESP_LOGW(TAG, "固件升级完成，重启进入新版本");
        esp_restart();
    }
}

bool dt_ota_busy(void)
{
    return s_updating;
}

size_t dt_ota_written(void)
{
    return s_written;
}

size_t dt_ota_total(void)
{
    return s_total;
}

bool dt_ota_begin(size_t total, const char *sha256_hex, char *err, size_t errlen)
{
    if (s_updating) {
        snprintf(err, errlen, "busy");
        return false;
    }
    if (sha256_hex == NULL || strlen(sha256_hex) != 64) {
        snprintf(err, errlen, "bad sha256");
        return false;
    }
    s_target = esp_ota_get_next_update_partition(NULL);
    if (s_target == NULL) {
        snprintf(err, errlen, "no ota partition");
        return false;
    }
    if (total == 0 || total > s_target->size) {
        snprintf(err, errlen, "bad size");
        return false;
    }

    esp_err_t rc = esp_ota_begin(s_target, total, &s_handle);
    if (rc != ESP_OK) {
        ESP_LOGE(TAG, "esp_ota_begin 失败 %s", esp_err_to_name(rc));
        snprintf(err, errlen, "begin");
        return false;
    }

    mbedtls_sha256_init(&s_sha);
    mbedtls_sha256_starts(&s_sha, 0);
    s_sha_inited = true;
    strncpy(s_sha_expected, sha256_hex, sizeof(s_sha_expected) - 1);
    s_sha_expected[sizeof(s_sha_expected) - 1] = '\0';
    s_total = total;
    s_written = 0;
    s_last_progress = 0;
    s_updating = true;
    ESP_LOGI(TAG, "开始接收固件 %u 字节 -> %s", (unsigned)total, s_target->label);
    return true;
}

bool dt_ota_write(const uint8_t *data, size_t len, char *err, size_t errlen)
{
    if (!s_updating) {
        snprintf(err, errlen, "not started");
        return false;
    }
    if (s_written + len > s_total) {
        snprintf(err, errlen, "overflow");
        return false;
    }
    mbedtls_sha256_update(&s_sha, data, len);
    esp_err_t rc = esp_ota_write(s_handle, data, len);
    if (rc != ESP_OK) {
        ESP_LOGE(TAG, "esp_ota_write 失败 %s", esp_err_to_name(rc));
        snprintf(err, errlen, "write");
        return false;
    }
    s_written += len;
    if (s_written - s_last_progress >= OTA_PROGRESS_BYTES) {
        s_last_progress = s_written;
        send_progress();
    }
    return true;
}

bool dt_ota_finish(char *err, size_t errlen)
{
    if (!s_updating) {
        snprintf(err, errlen, "not started");
        return false;
    }

    unsigned char digest[32];
    char digest_hex[65];
    mbedtls_sha256_finish(&s_sha, digest);
    mbedtls_sha256_free(&s_sha);
    s_sha_inited = false;
    to_hex(digest, sizeof(digest), digest_hex);

    if (s_written != s_total) {
        snprintf(err, errlen, "incomplete");
        esp_ota_abort(s_handle);
        ota_reset();
        return false;
    }
    if (!hex_equal(digest_hex, s_sha_expected)) {
        ESP_LOGE(TAG, "摘要不一致：收到 %s", digest_hex);
        snprintf(err, errlen, "sha256 mismatch");
        esp_ota_abort(s_handle);
        ota_reset();
        return false;
    }

    esp_err_t rc = esp_ota_end(s_handle);
    if (rc != ESP_OK) {
        ESP_LOGE(TAG, "esp_ota_end 失败 %s", esp_err_to_name(rc));
        snprintf(err, errlen, "end");
        ota_reset();
        return false;
    }
    rc = esp_ota_set_boot_partition(s_target);
    if (rc != ESP_OK) {
        ESP_LOGE(TAG, "切换启动分区失败 %s", esp_err_to_name(rc));
        snprintf(err, errlen, "boot");
        ota_reset();
        return false;
    }

    const char *label = s_target->label;
    ESP_LOGI(TAG, "固件已写入 %s，1.5 秒后重启", label);
    ota_reset();
    // 留出时间把最后的响应通知发回手机，再重启。
    s_reboot_at_us = esp_timer_get_time() + 1500000LL;
    return true;
}

void dt_ota_abort(void)
{
    if (!s_updating) {
        return;
    }
    esp_ota_abort(s_handle);
    ota_reset();
    ESP_LOGW(TAG, "固件升级已中止");
}
