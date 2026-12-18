// BLE NUS 通道：App 的 nordicUartServiceUuid 等常量是标准 Nordic UART
// 的前 31 个字符（Android 侧用 contains 匹配），所以这里必须用完整的
// 128 位标准 UUID。
#include "dt_ble.h"

#include <stdint.h>
#include <string.h>

#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "host/ble_hs.h"
#include "host/ble_hs_mbuf.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "os/os_mbuf.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

static const char *TAG = "dt_ble";

// 6e400001-b5a3-f393-e0a9-e50e24dcca9e（NUS 服务）
static const ble_uuid128_t s_svc_uuid =
    BLE_UUID128_INIT(0x9e, 0xca, 0xdc, 0x24, 0x0e, 0xe5, 0xa9, 0xe0,
                     0x93, 0xf3, 0xa3, 0xb5, 0x01, 0x00, 0x40, 0x6e);
// 6e400002-...（RX：手机写入）
static const ble_uuid128_t s_rx_uuid =
    BLE_UUID128_INIT(0x9e, 0xca, 0xdc, 0x24, 0x0e, 0xe5, 0xa9, 0xe0,
                     0x93, 0xf3, 0xa3, 0xb5, 0x02, 0x00, 0x40, 0x6e);
// 6e400003-...（TX：设备通知）
static const ble_uuid128_t s_tx_uuid =
    BLE_UUID128_INIT(0x9e, 0xca, 0xdc, 0x24, 0x0e, 0xe5, 0xa9, 0xe0,
                     0x93, 0xf3, 0xa3, 0xb5, 0x03, 0x00, 0x40, 0x6e);

// ---- RaceChrono DIY 0x1FF8 ----
// 16 位 UUID：服务 0x1FF8，特征 0x0001/0x0002/0x0003/0x0004。
static const ble_uuid16_t s_rc_svc_uuid = BLE_UUID16_INIT(0x1FF8);
static const ble_uuid16_t s_rc_can_main_uuid = BLE_UUID16_INIT(0x0001);
static const ble_uuid16_t s_rc_can_filter_uuid = BLE_UUID16_INIT(0x0002);
static const ble_uuid16_t s_rc_gps_main_uuid = BLE_UUID16_INIT(0x0003);
static const ble_uuid16_t s_rc_gps_time_uuid = BLE_UUID16_INIT(0x0004);

enum {
    RC_CHR_CAN_MAIN = 1,
    RC_CHR_CAN_FILTER,
    RC_CHR_GPS_MAIN,
    RC_CHR_GPS_TIME,
};

static uint8_t s_own_addr_type;
static uint16_t s_conn_handle = BLE_HS_CONN_HANDLE_NONE;
static uint16_t s_tx_val_handle;
static bool s_subscribed;
static char s_name[24] = "DriveTrack";
static SemaphoreHandle_t s_tx_lock;
static dt_ble_cmd_cb_t s_cmd_cb;
static dt_ble_bin_cb_t s_bin_cb;

// RC 服务的只读缓存 + 各特征的 value handle / 订阅状态。
// 值本身由 dt_racechrono.c 在 notify 前写入，READ 时能把最新一帧交出去。
static uint8_t s_rc_gps_main_val[20];
static uint8_t s_rc_gps_time_val[3];
static uint8_t s_rc_can_val[20];  // 4 字节 PID(LE) + 最多 16 字节载荷
static size_t s_rc_can_val_len = 0;
static uint16_t s_rc_gps_main_handle;
static uint16_t s_rc_gps_time_handle;
static uint16_t s_rc_can_main_handle;
static bool s_rc_gps_main_sub;
static bool s_rc_gps_time_sub;
static bool s_rc_can_main_sub;

static int dt_ble_access(uint16_t conn_handle, uint16_t attr_handle,
                         struct ble_gatt_access_ctxt *ctxt, void *arg);
static int dt_ble_rc_access(uint16_t conn_handle, uint16_t attr_handle,
                            struct ble_gatt_access_ctxt *ctxt, void *arg);

static const struct ble_gatt_svc_def s_gatt_svcs[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &s_svc_uuid.u,
        .characteristics =
            (struct ble_gatt_chr_def[]){
                {
                    .uuid = &s_rx_uuid.u,
                    .access_cb = dt_ble_access,
                    .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP,
                },
                {
                    .uuid = &s_tx_uuid.u,
                    .access_cb = dt_ble_access,
                    .flags = BLE_GATT_CHR_F_NOTIFY,
                },
                {0},
            },
    },
    {
        // RaceChrono DIY：GPS 与 CAN 两类特征。0x0002 只接收 App 下发的
        // 过滤命令（这里接受但不限制自建帧），0x0001/0x0003/0x0004 上报。
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &s_rc_svc_uuid.u,
        .characteristics =
            (struct ble_gatt_chr_def[]){
                {
                    .uuid = &s_rc_can_main_uuid.u,
                    .access_cb = dt_ble_rc_access,
                    .arg = (void *)RC_CHR_CAN_MAIN,
                    .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_NOTIFY,
                },
                {
                    .uuid = &s_rc_can_filter_uuid.u,
                    .access_cb = dt_ble_rc_access,
                    .arg = (void *)RC_CHR_CAN_FILTER,
                    .flags = BLE_GATT_CHR_F_WRITE,
                },
                {
                    .uuid = &s_rc_gps_main_uuid.u,
                    .access_cb = dt_ble_rc_access,
                    .arg = (void *)RC_CHR_GPS_MAIN,
                    .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_NOTIFY,
                },
                {
                    .uuid = &s_rc_gps_time_uuid.u,
                    .access_cb = dt_ble_rc_access,
                    .arg = (void *)RC_CHR_GPS_TIME,
                    .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_NOTIFY,
                },
                {0},
            },
    },
    {0},
};

static int dt_ble_gap_event(struct ble_gap_event *event, void *arg);

static void dt_ble_advertise(void)
{
    struct ble_hs_adv_fields fields = {0};
    fields.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    // 同时声明 NUS 与 RaceChrono 0x1FF8，让两个 App 都能扫到。
    // 31 字节预算：flags 3 + 128 位 UUID 18 + 16 位 UUID 4 = 25，名称仍在扫描响应。
    static const ble_uuid16_t adv_uuids16[] = {BLE_UUID16_INIT(0x1FF8)};
    fields.uuids16 = adv_uuids16;
    fields.num_uuids16 = 1;
    fields.uuids16_is_complete = 1;
    fields.uuids128 = &s_svc_uuid;
    fields.num_uuids128 = 1;
    fields.uuids128_is_complete = 1;
    int rc = ble_gap_adv_set_fields(&fields);
    if (rc != 0) {
        ESP_LOGE(TAG, "广播数据设置失败 rc=%d", rc);
        return;
    }

    // 128 位服务 UUID 占了广播包大半，名称放进扫描响应。
    struct ble_hs_adv_fields rsp = {0};
    rsp.name = (const uint8_t *)s_name;
    rsp.name_len = (uint8_t)strlen(s_name);
    rsp.name_is_complete = 1;
    rc = ble_gap_adv_rsp_set_fields(&rsp);
    if (rc != 0) {
        ESP_LOGE(TAG, "扫描响应设置失败 rc=%d", rc);
        return;
    }

    struct ble_gap_adv_params params = {0};
    params.conn_mode = BLE_GAP_CONN_MODE_UND;
    params.disc_mode = BLE_GAP_DISC_MODE_GEN;
    rc = ble_gap_adv_start(s_own_addr_type, NULL, BLE_HS_FOREVER, &params,
                           dt_ble_gap_event, NULL);
    if (rc != 0 && rc != BLE_HS_EALREADY) {
        ESP_LOGE(TAG, "开始广播失败 rc=%d", rc);
    } else {
        ESP_LOGI(TAG, "广播中：%s", s_name);
    }
}

static int dt_ble_gap_event(struct ble_gap_event *event, void *arg)
{
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status == 0) {
            s_conn_handle = event->connect.conn_handle;
            s_subscribed = false;
            s_rc_gps_main_sub = false;
            s_rc_gps_time_sub = false;
            s_rc_can_main_sub = false;
            ESP_LOGI(TAG, "手机已连接 handle=%d", s_conn_handle);
        } else {
            s_conn_handle = BLE_HS_CONN_HANDLE_NONE;
            dt_ble_advertise();
        }
        return 0;

    case BLE_GAP_EVENT_DISCONNECT:
        ESP_LOGI(TAG, "连接断开 reason=%d", event->disconnect.reason);
        s_conn_handle = BLE_HS_CONN_HANDLE_NONE;
        s_subscribed = false;
        s_rc_gps_main_sub = false;
        s_rc_gps_time_sub = false;
        s_rc_can_main_sub = false;
        dt_ble_advertise();
        return 0;

    case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.attr_handle == s_tx_val_handle) {
            s_subscribed = event->subscribe.cur_notify;
            ESP_LOGI(TAG, "NUS 通知订阅=%d", s_subscribed);
        } else if (event->subscribe.attr_handle == s_rc_gps_main_handle) {
            s_rc_gps_main_sub = event->subscribe.cur_notify;
            ESP_LOGI(TAG, "RC GPS main 订阅=%d", s_rc_gps_main_sub);
        } else if (event->subscribe.attr_handle == s_rc_gps_time_handle) {
            s_rc_gps_time_sub = event->subscribe.cur_notify;
            ESP_LOGI(TAG, "RC GPS time 订阅=%d", s_rc_gps_time_sub);
        } else if (event->subscribe.attr_handle == s_rc_can_main_handle) {
            s_rc_can_main_sub = event->subscribe.cur_notify;
            ESP_LOGI(TAG, "RC CAN main 订阅=%d", s_rc_can_main_sub);
        }
        return 0;

    case BLE_GAP_EVENT_MTU:
        ESP_LOGI(TAG, "MTU=%d", event->mtu.value);
        return 0;

    case BLE_GAP_EVENT_ADV_COMPLETE:
        dt_ble_advertise();
        return 0;

    default:
        return 0;
    }
}

static int dt_ble_access(uint16_t conn_handle, uint16_t attr_handle,
                         struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    if (ctxt->op == BLE_GATT_ACCESS_OP_WRITE_CHR) {
        uint8_t raw[256];
        uint16_t len = OS_MBUF_PKTLEN(ctxt->om);
        if (len >= sizeof(raw)) {
            // 超长写入直接拒绝：命令与 OTA 分块都不该超过 255 字节。
            return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
        }
        if (ble_hs_mbuf_to_flat(ctxt->om, raw, len, NULL) != 0) {
            return BLE_ATT_ERR_UNLIKELY;
        }
        // 0x01 开头的帧是 OTA 固件块，原样交给升级模块；其余按 JSON 文本。
        if (len > 0 && raw[0] == 0x01) {
            if (s_bin_cb != NULL) {
                s_bin_cb(raw + 1, (size_t)len - 1);
            }
            return 0;
        }
        char buf[256];
        if (len >= sizeof(buf)) {
            len = sizeof(buf) - 1;
        }
        memcpy(buf, raw, len);
        buf[len] = '\0';
        if (s_cmd_cb != NULL) {
            s_cmd_cb(buf, len);
        }
        return 0;
    }
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        if (os_mbuf_append(ctxt->om, s_name, strlen(s_name)) != 0) {
            return BLE_ATT_ERR_INSUFFICIENT_RES;
        }
        return 0;
    }
    return BLE_ATT_ERR_UNLIKELY;
}

static int dt_ble_rc_access(uint16_t conn_handle, uint16_t attr_handle,
                            struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    (void)conn_handle;
    (void)attr_handle;
    int which = (int)(intptr_t)arg;

    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        const uint8_t *val = NULL;
        size_t len = 0;
        if (which == RC_CHR_CAN_MAIN) {
            val = s_rc_can_val;
            len = s_rc_can_val_len;
        } else if (which == RC_CHR_GPS_MAIN) {
            val = s_rc_gps_main_val;
            len = sizeof(s_rc_gps_main_val);
        } else if (which == RC_CHR_GPS_TIME) {
            val = s_rc_gps_time_val;
            len = sizeof(s_rc_gps_time_val);
        }
        if (val == NULL || len == 0) {
            // 还没收到第一帧：回一个全 0 的合法长度，避免 App 解析失败。
            uint8_t zero[20] = {0};
            len = (which == RC_CHR_GPS_TIME) ? 3 : 20;
            if (os_mbuf_append(ctxt->om, zero, len) != 0) {
                return BLE_ATT_ERR_INSUFFICIENT_RES;
            }
            return 0;
        }
        if (os_mbuf_append(ctxt->om, val, len) != 0) {
            return BLE_ATT_ERR_INSUFFICIENT_RES;
        }
        return 0;
    }

    if (ctxt->op == BLE_GATT_ACCESS_OP_WRITE_CHR &&
        which == RC_CHR_CAN_FILTER) {
        // App 下发的是 0=拒绝全部 / 1=允许全部 / 2=允许单个 PID。
        // 本固件发的 CAN 帧都是自己构造的，不依赖 App 过滤，收下即可，
        // 不限制也不应答额外数据，保持协议握手正确。
        return 0;
    }

    return BLE_ATT_ERR_UNLIKELY;
}

static void dt_ble_on_sync(void)
{
    int rc = ble_hs_util_ensure_addr(0);
    if (rc != 0) {
        ESP_LOGE(TAG, "地址初始化失败 rc=%d", rc);
        return;
    }
    rc = ble_hs_id_infer_auto(0, &s_own_addr_type);
    if (rc != 0) {
        ESP_LOGE(TAG, "own_addr_type 推断失败 rc=%d", rc);
        return;
    }
    uint16_t def_handle = 0;
    rc = ble_gatts_find_chr(&s_svc_uuid.u, &s_tx_uuid.u, &def_handle,
                            &s_tx_val_handle);
    if (rc != 0) {
        ESP_LOGE(TAG, "未找到 TX 特征 rc=%d", rc);
    }
    // RaceChrono 三个 notify 特征的 handle，订阅事件据此路由。
    if (ble_gatts_find_chr(&s_rc_svc_uuid.u, &s_rc_gps_main_uuid.u,
                           &def_handle, &s_rc_gps_main_handle) != 0 ||
        ble_gatts_find_chr(&s_rc_svc_uuid.u, &s_rc_gps_time_uuid.u,
                           &def_handle, &s_rc_gps_time_handle) != 0 ||
        ble_gatts_find_chr(&s_rc_svc_uuid.u, &s_rc_can_main_uuid.u,
                           &def_handle, &s_rc_can_main_handle) != 0) {
        ESP_LOGE(TAG, "未找到 RaceChrono 特征 handle");
    }
    dt_ble_advertise();
}

static void dt_ble_on_reset(int reason)
{
    ESP_LOGW(TAG, "协议栈复位 reason=%d", reason);
}

static void dt_ble_host_task(void *param)
{
    nimble_port_run();
    nimble_port_freertos_deinit();
}

void dt_ble_init(const char *device_name)
{
    if (device_name != NULL && device_name[0] != '\0') {
        strncpy(s_name, device_name, sizeof(s_name) - 1);
    }
    s_tx_lock = xSemaphoreCreateMutex();
    configASSERT(s_tx_lock != NULL);

    // NimBLE 在 INFO 级别会给每条 GATT 过程打两行日志。25 Hz 遥测下
    // 每秒上百条 notify 会把 115200 串口带宽吃光，自有日志被挤掉，
    // 排查时看不到关键信息。这里只保留告警及以上。
    esp_log_level_set("NimBLE", ESP_LOG_WARN);

    ESP_ERROR_CHECK(nimble_port_init());
    ble_hs_cfg.sync_cb = dt_ble_on_sync;
    ble_hs_cfg.reset_cb = dt_ble_on_reset;

    ble_svc_gap_init();
    ble_svc_gatt_init();
    ble_svc_gap_device_name_set(s_name);

    int rc = ble_gatts_count_cfg(s_gatt_svcs);
    if (rc != 0) {
        ESP_LOGE(TAG, "ble_gatts_count_cfg rc=%d", rc);
        return;
    }
    rc = ble_gatts_add_svcs(s_gatt_svcs);
    if (rc != 0) {
        ESP_LOGE(TAG, "ble_gatts_add_svcs rc=%d", rc);
        return;
    }

    nimble_port_freertos_init(dt_ble_host_task);
    ESP_LOGI(TAG, "BLE 已启动，名称 %s", s_name);
}

bool dt_ble_connected(void)
{
    return s_conn_handle != BLE_HS_CONN_HANDLE_NONE && s_subscribed;
}

void dt_ble_set_cmd_callback(dt_ble_cmd_cb_t cb)
{
    s_cmd_cb = cb;
}

bool dt_ble_send_line(const char *line)
{
    // 没连上或手机还没订阅 TX 时直接返回 false，
    // 让上层把这一行落到本地缓存，避免数据静默丢失。
    if (line == NULL || s_conn_handle == BLE_HS_CONN_HANDLE_NONE ||
        !s_subscribed) {
        return false;
    }
    if (s_tx_lock == NULL || xSemaphoreTake(s_tx_lock, pdMS_TO_TICKS(200)) != pdTRUE) {
        return false;
    }

    // 设备状态 / 文件块等响应可能接近 1 KB（base64）；files 列表最多
    // FILES_MAX=64 条、单条约 35 字节，整体可到 ~2.4 KB，缓冲必须能装下，
    // 否则会在这里静默截断，App 拿到半截 JSON 解析失败（表现为设备页
    // “记录列表加载失败”）。放静态缓冲而不是调用方栈上，避免在 NimBLE
    // 宿主任务里把 4 KB 栈压爆。
    static char buf[4096];
    size_t len = strlen(line);
    if (len + 1 > sizeof(buf)) {
        len = sizeof(buf) - 2;
    }
    memcpy(buf, line, len);
    buf[len++] = '\n';

    uint16_t mtu = ble_att_mtu(s_conn_handle);
    size_t chunk = (mtu > 23 ? (size_t)mtu : 23) - 3;
    // 单条通知最多 480 字节，兼顾吞吐与协议栈缓冲。
    if (chunk > 480) {
        chunk = 480;
    }

    bool ok = true;
    size_t off = 0;
    while (off < len) {
        size_t n = len - off;
        if (n > chunk) {
            n = chunk;
        }
        struct os_mbuf *om = ble_hs_mbuf_from_flat(buf + off, (uint16_t)n);
        if (om == NULL) {
            ok = false;
            break;
        }
        int rc = ble_gatts_notify_custom(s_conn_handle, s_tx_val_handle, om);
        if (rc != 0) {
            os_mbuf_free_chain(om);
            ok = false;
            break;
        }
        off += n;
        // 分片太密会打爆协议栈缓冲，留出一点发送间隔。
        if (off < len) {
            vTaskDelay(pdMS_TO_TICKS(2));
        }
    }

    xSemaphoreGive(s_tx_lock);
    return ok;
}

void dt_ble_set_bin_callback(dt_ble_bin_cb_t cb)
{
    s_bin_cb = cb;
}

bool dt_ble_rc_gps_subscribed(void)
{
    return s_conn_handle != BLE_HS_CONN_HANDLE_NONE &&
           (s_rc_gps_main_sub || s_rc_gps_time_sub);
}

bool dt_ble_rc_can_subscribed(void)
{
    return s_conn_handle != BLE_HS_CONN_HANDLE_NONE && s_rc_can_main_sub;
}

// RaceChrono 要求 0x0003 与 0x0004 成对更新且 sync bits 一致；两个 notify
// 在同一次调用里连续发出，避免 App 读到新旧混搭的一对。
void dt_ble_rc_notify_gps(const uint8_t *main20, const uint8_t *time3)
{
    if (main20 == NULL || time3 == NULL ||
        s_conn_handle == BLE_HS_CONN_HANDLE_NONE) {
        return;
    }
    memcpy(s_rc_gps_main_val, main20, sizeof(s_rc_gps_main_val));
    memcpy(s_rc_gps_time_val, time3, sizeof(s_rc_gps_time_val));

    // 先更新 READ 缓存，再按订阅情况 notify；没订阅就是纯内存写入，开销可忽略。
    if (s_rc_gps_main_sub) {
        struct os_mbuf *om = ble_hs_mbuf_from_flat(
            s_rc_gps_main_val, sizeof(s_rc_gps_main_val));
        if (om != NULL) {
            if (ble_gatts_notify_custom(s_conn_handle, s_rc_gps_main_handle,
                                        om) != 0) {
                os_mbuf_free_chain(om);
            }
        }
    }
    if (s_rc_gps_time_sub) {
        struct os_mbuf *om = ble_hs_mbuf_from_flat(
            s_rc_gps_time_val, sizeof(s_rc_gps_time_val));
        if (om != NULL) {
            if (ble_gatts_notify_custom(s_conn_handle, s_rc_gps_time_handle,
                                        om) != 0) {
                os_mbuf_free_chain(om);
            }
        }
    }
}

void dt_ble_rc_notify_can(uint32_t packet_id, const uint8_t *payload,
                          size_t len)
{
    if (payload == NULL || len == 0 || len > 16 ||
        s_conn_handle == BLE_HS_CONN_HANDLE_NONE) {
        return;
    }
    // 缓存格式：前 4 字节小端 PID，后跟载荷。
    s_rc_can_val_len = 4 + len;
    s_rc_can_val[0] = (uint8_t)(packet_id & 0xFF);
    s_rc_can_val[1] = (uint8_t)((packet_id >> 8) & 0xFF);
    s_rc_can_val[2] = (uint8_t)((packet_id >> 16) & 0xFF);
    s_rc_can_val[3] = (uint8_t)((packet_id >> 24) & 0xFF);
    memcpy(s_rc_can_val + 4, payload, len);

    if (!s_rc_can_main_sub) {
        return;
    }
    struct os_mbuf *om = ble_hs_mbuf_from_flat(s_rc_can_val, s_rc_can_val_len);
    if (om != NULL) {
        if (ble_gatts_notify_custom(s_conn_handle, s_rc_can_main_handle,
                                    om) != 0) {
            os_mbuf_free_chain(om);
        }
    }
}
