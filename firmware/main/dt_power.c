// 电源与指示灯。
//
// V4.6 的实际连接：
//   VBAT 经 R30/R31 各 100k 分压 -> VBAT_DIV -> IO1（ADC1_CH0），所以读数要 ×2
//   5mm 状态灯：IO7 -> R25 -> Q2 低边驱动，IO7 高电平亮
//   第 4 颗电量灯：IO2 高电平亮（前三颗由 IP5306 自己驱动）
//
// 状态灯含义：待机时每 2 秒短闪一次；记录中改成快速双闪；低电时第 4 颗灯常亮。
#include "dt_power.h"

#include "driver/gpio.h"
#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_adc/adc_oneshot.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs.h"

#include <string.h>

#include "dt_config.h"
#include "dt_session.h"

static const char *TAG = "dt_power";

// 电量估算说明：
//   板上没有 fuel gauge（IP5306 只驱动前三颗电量灯，没有数据接口），
//   只能用 VBAT 分压做电压估算。负载（GNSS 25 Hz + BLE 通知 + 写 SD）
//   会让电压瞬时下陷几十到几百 mV，单次 ADC 采样直接换算成百分比就会出现
//   50% → 5% → 0% 的跳变。这里做两级滤波：
//     1) 每次采样读 9 次取中位数，剔除尖峰；
//     2) 3 秒滑动窗口再取中位数，作为等效开路电压；
//   最后对显示百分比做限速，避免负载突变时数字来回跳。
#define BAT_ADC_OVERSAMPLE 9
#define BAT_WINDOW_SAMPLES 30   // 100 ms × 30 = 3 s
// 显示百分比变化限速：下降可以快一点（低电要及时提示），上升必须慢，
// 避免刚拔充电器 / 负载变化时表面电压被当成容量突增。
#define BAT_PCT_UP_STEP_MS 3000
#define BAT_PCT_DOWN_STEP_MS 500
#define BAT_PCT_STEP_UP 1
#define BAT_PCT_STEP_DOWN 1

// 显示百分比持久化（NVS）：重启后先恢复上次显示值再缓慢收敛，
// 不再一开机就把 BLE + GNSS 负载下陷后的电压直接换算成 30% 吓人。
#define BAT_NVS_NAMESPACE "dt_power"
#define BAT_NVS_KEY "pct"
#define BAT_NVS_SAVE_MS 20000

// 充电检测：插上充电器时电池端电压会被抬高 150~400 mV，而容量并不会
// 瞬间增加。检测到持续抬升后进入充电状态，冻结显示百分比（App 显示
// “充电中”），避免出现“插上充电宝从 30% 秒变 83%”的假读数。
#define BAT_CHG_RISE_MV 150
#define BAT_CHG_DROP_MV 120
#define BAT_CHG_HOLD_MS 3000

static adc_oneshot_unit_handle_t s_adc;
static adc_cali_handle_t s_cali;
static adc_channel_t s_chan = ADC_CHANNEL_0;
static bool s_cali_ok;
static int s_batt_mv = -1;
static int s_batt_hist[BAT_WINDOW_SAMPLES];
static int s_hist_count;
static int s_hist_pos;
static int s_disp_pct = -1;
static TickType_t s_pct_tick;
static nvs_handle_t s_nvs;
static int s_saved_pct = -1;
static TickType_t s_nvs_tick;
static bool s_charging;
static int s_mv_baseline = -1;
static int s_chg_peak_mv;
static TickType_t s_chg_since_tick;

static bool adc_setup(void)
{
    adc_oneshot_unit_init_cfg_t unit = {
        .unit_id = ADC_UNIT_1,
        .ulp_mode = ADC_ULP_MODE_DISABLE,
    };
    if (adc_oneshot_new_unit(&unit, &s_adc) != ESP_OK) {
        return false;
    }

    adc_oneshot_chan_cfg_t chan = {
        .atten = ADC_ATTEN_DB_12,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    if (adc_oneshot_config_channel(s_adc, s_chan, &chan) != ESP_OK) {
        return false;
    }

#if ADC_CALI_SCHEME_CURVE_FITTING_SUPPORTED
    adc_cali_curve_fitting_config_t cali = {
        .unit_id = ADC_UNIT_1,
        .chan = s_chan,
        .atten = ADC_ATTEN_DB_12,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    s_cali_ok = adc_cali_create_scheme_curve_fitting(&cali, &s_cali) == ESP_OK;
#endif
    if (!s_cali_ok) {
        ESP_LOGW(TAG, "ADC 未校准，电压按线性估算");
    }
    return true;
}

static void sort_int(int *v, int n)
{
    for (int i = 1; i < n; i++) {
        int x = v[i];
        int j = i - 1;
        while (j >= 0 && v[j] > x) {
            v[j + 1] = v[j];
            j--;
        }
        v[j + 1] = x;
    }
}

// 单轮采样：读 9 次取中位数，剔除 BLE 发射、写 SD 造成的瞬时尖峰。
static int read_batt_mv_once(void)
{
    // ADC 没初始化成功时不能碰句柄，否则 adc_oneshot_read 会断言重启。
    if (s_adc == NULL) {
        return -1;
    }
    int vals[BAT_ADC_OVERSAMPLE];
    int n = 0;
    for (int i = 0; i < BAT_ADC_OVERSAMPLE; i++) {
        int raw = 0;
        if (adc_oneshot_read(s_adc, s_chan, &raw) != ESP_OK) {
            continue;
        }
        int mv = 0;
        if (s_cali_ok) {
            if (adc_cali_raw_to_voltage(s_cali, raw, &mv) != ESP_OK) {
                continue;
            }
        } else {
            // 12 dB 衰减满量程约 3.1 V，4095 对应 3100 mV。
            mv = raw * 3100 / 4095;
        }
        // 分压后的合理区间约 1.4~2.2 V；落在轨底/轨顶的坏点直接丢弃。
        if (mv < 800 || mv > 3000) {
            continue;
        }
        vals[n++] = mv;
    }
    if (n < 3) {
        return -1;
    }
    sort_int(vals, n);
    // 分压比 2:1，还原到电池端。
    return (int)((float)vals[n / 2] * DT_BAT_DIVIDER);
}

// 3 秒滑动窗口中位数：负载造成的短时下陷不会直接变成电量跳变。
static int batt_window_median(int mv)
{
    s_batt_hist[s_hist_pos] = mv;
    s_hist_pos = (s_hist_pos + 1) % BAT_WINDOW_SAMPLES;
    if (s_hist_count < BAT_WINDOW_SAMPLES) {
        s_hist_count++;
    }

    int tmp[BAT_WINDOW_SAMPLES];
    memcpy(tmp, s_batt_hist, (size_t)s_hist_count * sizeof(int));
    sort_int(tmp, s_hist_count);
    return tmp[s_hist_count / 2];
}

static int batt_percent_from_mv(int mv)
{
    // 单节锂电的近似放电曲线：空载电压 4.20 V 满、3.30 V 空。
    // 只做展示用途，不参与保护逻辑（低电保护仍看 mV 回差）。
    static const struct {
        int mv;
        int pct;
    } curve[] = {
        {4200, 100}, {4100, 90}, {4000, 78}, {3900, 64}, {3800, 50},
        {3700, 36},  {3600, 24}, {3500, 14}, {3400, 7},  {3300, 0},
    };
    if (mv <= 0) {
        return -1;
    }
    const int n = (int)(sizeof(curve) / sizeof(curve[0]));
    if (mv >= curve[0].mv) {
        return 100;
    }
    if (mv <= curve[n - 1].mv) {
        return 0;
    }
    for (int i = 1; i < n; i++) {
        if (mv >= curve[i].mv) {
            const int hi_mv = curve[i - 1].mv;
            const int lo_mv = curve[i].mv;
            const int hi_pct = curve[i - 1].pct;
            const int lo_pct = curve[i].pct;
            const int span = hi_mv - lo_mv;
            if (span <= 0) {
                return lo_pct;
            }
            return lo_pct + (mv - lo_mv) * (hi_pct - lo_pct) / span;
        }
    }
    return 0;
}

static void power_nvs_open(void)
{
    if (nvs_open(BAT_NVS_NAMESPACE, NVS_READWRITE, &s_nvs) != ESP_OK) {
        s_nvs = 0;
        return;
    }
    uint8_t v = 0;
    if (nvs_get_u8(s_nvs, BAT_NVS_KEY, &v) == ESP_OK && v <= 100) {
        s_disp_pct = (int)v;
        s_saved_pct = (int)v;
        ESP_LOGI(TAG, "恢复上次显示电量 %d%%", s_disp_pct);
    }
}

static void power_nvs_save(bool force)
{
    if (s_nvs == 0 || s_disp_pct < 0 || s_disp_pct == s_saved_pct) {
        return;
    }
    TickType_t now = xTaskGetTickCount();
    if (!force && s_nvs_tick != 0 &&
        now - s_nvs_tick < pdMS_TO_TICKS(BAT_NVS_SAVE_MS)) {
        return;
    }
    uint8_t v = (uint8_t)s_disp_pct;
    if (nvs_set_u8(s_nvs, BAT_NVS_KEY, v) == ESP_OK &&
        nvs_commit(s_nvs) == ESP_OK) {
        s_saved_pct = s_disp_pct;
        s_nvs_tick = now;
    }
}

// 充电检测：维护一个缓慢跟随的“非充电基线电压”，当 3 秒窗口中值
// 持续高于基线 BAT_CHG_RISE_MV 时判为充电；充电期间记录峰值，
// 电压从峰值回落 BAT_CHG_DROP_MV 以上判为拔出充电器。
static void batt_update_charging(int mv)
{
    if (mv <= 0) {
        return;
    }
    TickType_t now = xTaskGetTickCount();
    if (!s_charging) {
        if (s_mv_baseline < 0) {
            s_mv_baseline = mv;
            return;
        }
        if (mv - s_mv_baseline >= BAT_CHG_RISE_MV) {
            if (s_chg_since_tick == 0) {
                s_chg_since_tick = now;
            }
            if (now - s_chg_since_tick >= pdMS_TO_TICKS(BAT_CHG_HOLD_MS)) {
                s_charging = true;
                s_chg_peak_mv = mv;
                s_pct_tick = now;
                ESP_LOGI(TAG, "检测到充电（%d mV，基线 %d mV）", mv,
                         s_mv_baseline);
            }
            return;
        }
        s_chg_since_tick = 0;
        // 约 25 秒时间常数的慢跟随，避免正常负载波动被当成基线。
        s_mv_baseline += (mv - s_mv_baseline) / 256;
        return;
    }
    if (mv > s_chg_peak_mv) {
        s_chg_peak_mv = mv;
    }
    if (mv <= s_chg_peak_mv - BAT_CHG_DROP_MV) {
        s_charging = false;
        s_mv_baseline = mv;
        s_chg_since_tick = 0;
        s_pct_tick = now;
        ESP_LOGI(TAG, "充电结束（%d mV，峰值 %d mV）", mv, s_chg_peak_mv);
    }
}

// 显示百分比限速：测量值本身已经被两级中位数稳住，这里只防止负载突变时
// App 每次轮询都看到大幅跳动。下降 1%/500ms，上升 1%/3s；充电期间冻结，
// 并把显示值持久化到 NVS，重启后从上次显示值缓慢收敛。
static void batt_update_display_percent(void)
{
    // 窗口填满（3 秒）后再给出第一个显示值，避免开机瞬间正好赶上
    // BLE 建链的负载下陷，先显示一个很低的电量再往上爬。
    if (s_hist_count < BAT_WINDOW_SAMPLES) {
        return;
    }
    batt_update_charging(s_batt_mv);
    if (s_charging) {
        return;
    }
    int raw = batt_percent_from_mv(s_batt_mv);
    if (raw < 0) {
        return;
    }
    TickType_t now = xTaskGetTickCount();
    if (s_disp_pct < 0) {
        s_disp_pct = raw;
        s_pct_tick = now;
        power_nvs_save(true);
        return;
    }
    if (raw > s_disp_pct) {
        if (now - s_pct_tick < pdMS_TO_TICKS(BAT_PCT_UP_STEP_MS)) {
            return;
        }
        s_disp_pct += (raw - s_disp_pct > BAT_PCT_STEP_UP) ? BAT_PCT_STEP_UP
                                                            : raw - s_disp_pct;
    } else if (raw < s_disp_pct) {
        if (now - s_pct_tick < pdMS_TO_TICKS(BAT_PCT_DOWN_STEP_MS)) {
            return;
        }
        s_disp_pct -= (s_disp_pct - raw > BAT_PCT_STEP_DOWN)
                          ? BAT_PCT_STEP_DOWN
                          : s_disp_pct - raw;
    } else {
        return;
    }
    s_pct_tick = now;
    power_nvs_save(false);
}

static void power_task(void *arg)
{
    bool low = false;
    uint32_t tick = 0;

    while (true) {
        int mv = read_batt_mv_once();
        if (mv > 0) {
            s_batt_mv = batt_window_median(mv);
            batt_update_display_percent();
        }

        bool recording = dt_session_active();
        if (recording) {
            // 双闪：400 ms 一个周期，两短亮。
            int phase = (int)(tick % 5);
            gpio_set_level(DT_LED_STAT_GPIO, (phase == 0 || phase == 2) ? 1 : 0);
        } else {
            // 心跳：每 2 秒亮 100 ms。
            gpio_set_level(DT_LED_STAT_GPIO, (tick % 20 == 0) ? 1 : 0);
        }

        // 低电点亮第 4 颗灯；回差 100 mV，避免电压抖动时闪烁。
        if (!low && s_batt_mv > 0 && s_batt_mv < DT_BAT_LOW_MV) {
            low = true;
            ESP_LOGW(TAG, "电量偏低 %d mV", s_batt_mv);
        } else if (low && s_batt_mv > DT_BAT_LOW_MV + 100) {
            low = false;
        }
        gpio_set_level(DT_LED_BATT4_GPIO, low ? 1 : 0);

        tick++;
        vTaskDelay(pdMS_TO_TICKS(100));
    }
}

bool dt_power_start(void)
{
    gpio_config_t out = {
        .pin_bit_mask = (1ULL << DT_LED_STAT_GPIO) | (1ULL << DT_LED_BATT4_GPIO),
        .mode = GPIO_MODE_OUTPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    esp_err_t err = gpio_config(&out);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "指示灯 GPIO 配置失败 %s", esp_err_to_name(err));
        return false;
    }
    gpio_set_level(DT_LED_STAT_GPIO, 0);
    gpio_set_level(DT_LED_BATT4_GPIO, 0);

    // 先恢复上次显示电量，再启动采样；即使取下电池/重启也不跳变。
    power_nvs_open();
    s_pct_tick = xTaskGetTickCount();

    if (!adc_setup()) {
        // 指示灯和电源监控任务不能陪着 ADC 一起死：灯照常闪，电量显示"—"。
        ESP_LOGW(TAG, "ADC 初始化失败，电量不可用（指示灯照常）");
        s_batt_mv = -1;
    }

    xTaskCreate(power_task, "dt_power", 3072, NULL, 3, NULL);
    ESP_LOGI(TAG, "电源监控已启动（VBAT=IO%d，状态灯=IO%d）", DT_BAT_ADC_GPIO,
             DT_LED_STAT_GPIO);
    return true;
}

int dt_power_batt_mv(void)
{
    return s_batt_mv;
}

int dt_power_batt_percent(void)
{
    // 返回限速后的显示值，保证 App 轮询时不会看到 50% → 5% 的突跳。
    return s_disp_pct;
}

bool dt_power_is_charging(void)
{
    return s_charging;
}
