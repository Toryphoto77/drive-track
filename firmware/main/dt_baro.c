#include "dt_baro.h"

#include "dt_config.h"
#include "dt_gnss.h"
#include "dt_session.h"

#include "driver/i2c_master.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#if DT_ENABLE_BARO

static const char *TAG = "dt_baro";

// BMP390 寄存器（BST-BMP390-DS002）
#define BMP3_REG_CHIP_ID 0x00
#define BMP3_REG_DATA 0x04        // press_xlsb/lsb/msb, temp_xlsb/lsb/msb
#define BMP3_REG_PWR_CTRL 0x1B
#define BMP3_REG_OSR 0x1C
#define BMP3_REG_ODR 0x1D
#define BMP3_REG_IIR 0x1F
#define BMP3_REG_CALIB 0x31       // 21 字节校准参数
#define BMP3_REG_CMD 0x7E
#define BMP3_CMD_SOFTRESET 0xB6
#define BMP3_CHIP_ID_388 0x50
#define BMP3_CHIP_ID_390 0x60

typedef struct {
    double t1, t2, t3;
    double p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11;
} bmp3_calib_t;

static i2c_master_bus_handle_t s_bus;
static i2c_master_dev_handle_t s_dev;
static bmp3_calib_t s_cal;
static dt_baro_sample_t s_last;
static bool s_ready;

// 自动零点标定：开机后先丢弃 2 秒热机数据，再取 5 秒窗口的中位数作为
// 相对高度 0 点。窗口内气压波动超过 40 Pa（约 3 m）说明设备在动或气流
// 不稳，重新采集；连续 6 次仍不稳就退回中位数，保证仍能给出参考。
// 不做手动“校准”按钮——用户只需开机静置几秒，避免现场操作负担。
#define BARO_WARMUP_SAMPLES 20
#define BARO_CAL_SAMPLES 50
#define BARO_CAL_MAX_SPAN_PA 40.0f
#define BARO_CAL_MAX_TRIES 6
static float s_cal_buf[BARO_CAL_SAMPLES];
static int s_cal_count;
static int s_cal_tries;
static int s_warmup_count;
static float s_ref_pa;
static bool s_calibrated;

// GPS 高度校准：标准气压高度以 1013.25 hPa 为 0 点，冷高压天气下会算出
// 负几十甚至负百米。用 GPS 的 MSL 高度当真值，把「标准气压高度」整体
// 平移到真实海拔。这里有两个关键约束，避免每次开机数字都不一样：
//   1) 偏移写入 NVS，下次开机先用上次的值，GPS 再慢慢修正；
//   2) 冷启动 GPS 高度误差大，必须连续 5 个周期（25 秒）都满足精度
//      要求、再取中值才动基准；之后每步限幅 2 m，不允许单点跳变。
#define BARO_ALT_NVS_KEY "baro_off"
#define BARO_ALT_SET_MIN_VACC_M 20.0f
#define BARO_ALT_SET_STEPS 5
#define BARO_ALT_STEP_CLAMP_M 2.0f
#define BARO_ALT_SAVE_MIN_M 1.0f
#define BARO_ALT_SAVE_MIN_US (5 * 60 * 1000000LL)
static float s_alt_offset_m;
static bool s_alt_offset_valid;
static int s_alt_cal_ticks;
static float s_alt_target_buf[BARO_ALT_SET_STEPS];
static int s_alt_target_count;
static bool s_alt_refreshed;
static int32_t s_alt_off_saved_dm;
static int64_t s_alt_off_saved_us;

// 实测锁定的 PWR_CTRL 值。这块芯片的 mode 位位置与手册版式对不上：
// 写 0x0F（bits3:2=11）会被硬件清零回 0x03，数据寄存器恒为 0x800000；
// 写 0x23 才有数据。所以不再写死，开机时逐个候选实测，选真的会更新数据的。
static uint8_t s_pwr_val;
static float s_prev_press;
static int s_same_press_cnt;

static void baro_offset_load(void)
{
    nvs_handle_t nvs;
    if (nvs_open(DT_STORE_NVS_NAMESPACE, NVS_READONLY, &nvs) != ESP_OK) {
        return;
    }
    int32_t dm = 0;
    if (nvs_get_i32(nvs, BARO_ALT_NVS_KEY, &dm) == ESP_OK && dm > -100000 &&
        dm < 100000) {
        s_alt_offset_m = (float)dm / 10.0f;
        s_alt_offset_valid = true;
        s_alt_off_saved_dm = dm;
        // 允许本次开机第一次 GPS 对齐后立即落盘，后续再按 5 分钟限频。
        s_alt_off_saved_us = esp_timer_get_time() - BARO_ALT_SAVE_MIN_US;
        ESP_LOGI(TAG, "沿用上次气压高度偏移 %+.1f m", s_alt_offset_m);
    }
    nvs_close(nvs);
}

static void baro_offset_save(void)
{
    if (!s_alt_offset_valid) {
        return;
    }
    int32_t dm = (int32_t)lroundf(s_alt_offset_m * 10.0f);
    int64_t now = esp_timer_get_time();
    if (s_alt_off_saved_dm != INT32_MIN) {
        int32_t diff = dm - s_alt_off_saved_dm;
        if (diff < 0) {
            diff = -diff;
        }
        // 变化不到 1 m 不写；即使有变化也最多 5 分钟写一次，保护 Flash。
        if (diff < (int32_t)(BARO_ALT_SAVE_MIN_M * 10.0f)) {
            return;
        }
        if (now - s_alt_off_saved_us < BARO_ALT_SAVE_MIN_US) {
            return;
        }
    }

    nvs_handle_t nvs;
    if (nvs_open(DT_STORE_NVS_NAMESPACE, NVS_READWRITE, &nvs) != ESP_OK) {
        return;
    }
    if (nvs_set_i32(nvs, BARO_ALT_NVS_KEY, dm) == ESP_OK &&
        nvs_commit(nvs) == ESP_OK) {
        s_alt_off_saved_dm = dm;
        s_alt_off_saved_us = now;
        ESP_LOGI(TAG, "气压高度偏移已保存 %+.1f m", s_alt_offset_m);
    }
    nvs_close(nvs);
}

static void baro_alt_calibrate_step(const dt_baro_sample_t *cur)
{
    dt_gps_sample_t g;
    if (!dt_gnss_latest(&g) || !g.fix) {
        s_alt_target_count = 0;
        return;
    }
    if (g.sats < 6 || !(g.alt_m > -500.0f && g.alt_m < 9000.0f)) {
        s_alt_target_count = 0;
        return;
    }
    // 气压读数无效时绝不能参与校准，否则会算出几十公里的偏移
    if (!(cur->press_pa >= 30000.0f && cur->press_pa <= 125000.0f)) {
        return;
    }
    // 垂直精度：优先 NAV-PVT 的 vAcc，没有就用 HDOP 粗估
    float verr = g.has_accuracy ? g.vacc_m : g.hdop * 5.0f;
    if (verr > BARO_ALT_SET_MIN_VACC_M) {
        s_alt_target_count = 0;
        return;
    }
    float baro_std_alt =
        44330.0f * (1.0f - powf(cur->press_pa / 101325.0f, 0.190295f));
    float target = g.alt_m - baro_std_alt;

    // 冷启动单点 GPS 高度误差大，攒 5 个周期（25 秒）取中值再动基准。
    s_alt_target_buf[s_alt_target_count++] = target;
    if (s_alt_target_count < BARO_ALT_SET_STEPS) {
        return;
    }
    for (int i = 1; i < s_alt_target_count; i++) {
        float x = s_alt_target_buf[i];
        int j = i - 1;
        while (j >= 0 && s_alt_target_buf[j] > x) {
            s_alt_target_buf[j + 1] = s_alt_target_buf[j];
            j--;
        }
        s_alt_target_buf[j + 1] = x;
    }
    float median = s_alt_target_buf[s_alt_target_count / 2];
    s_alt_target_count = 0;

    if (!s_alt_offset_valid) {
        s_alt_offset_m = median;
        s_alt_offset_valid = true;
        s_alt_refreshed = true;
        ESP_LOGI(TAG,
                 "气压高度已按 GPS 校准：偏移 %+.1f m（GPS %.1f m，气压 %.1f m）",
                 s_alt_offset_m, g.alt_m, baro_std_alt);
    } else if (!s_alt_refreshed) {
        // 本次开机的第一次可信定位：允许一次性对齐天气/换地点造成的偏差，
        // 之后进入慢跟随，避免绝对高度随 GPS 单点误差来回跳。
        s_alt_offset_m = median;
        s_alt_refreshed = true;
        ESP_LOGI(TAG, "开机后按 GPS 重新对齐气压高度偏移：%+.1f m",
                 s_alt_offset_m);
    } else {
        float delta = median - s_alt_offset_m;
        if (delta > BARO_ALT_STEP_CLAMP_M) {
            delta = BARO_ALT_STEP_CLAMP_M;
        } else if (delta < -BARO_ALT_STEP_CLAMP_M) {
            delta = -BARO_ALT_STEP_CLAMP_M;
        }
        s_alt_offset_m += 0.25f * delta;
    }
    baro_offset_save();
}

static esp_err_t baro_read_regs(uint8_t reg, uint8_t *buf, size_t len)
{
    return i2c_master_transmit_receive(s_dev, &reg, 1, buf, len,
                                       pdMS_TO_TICKS(50));
}

static esp_err_t baro_write_reg(uint8_t reg, uint8_t value)
{
    uint8_t b[2] = {reg, value};
    return i2c_master_transmit(s_dev, b, sizeof(b), pdMS_TO_TICKS(50));
}

static bool baro_compensate(uint32_t adc_p, uint32_t adc_t,
                            dt_baro_sample_t *out);

// 寄存器快照，用于定位“芯片应答但不转换”的情况
static void baro_dump(const char *why)
{
    uint8_t err = 0, st = 0, pwr = 0, osr = 0, odr = 0, iir = 0;
    uint8_t d[6] = {0};
    baro_read_regs(0x02, &err, 1);
    baro_read_regs(0x03, &st, 1);
    baro_read_regs(BMP3_REG_PWR_CTRL, &pwr, 1);
    baro_read_regs(BMP3_REG_OSR, &osr, 1);
    baro_read_regs(BMP3_REG_ODR, &odr, 1);
    baro_read_regs(BMP3_REG_IIR, &iir, 1);
    bool ok = baro_read_regs(BMP3_REG_DATA, d, 6) == ESP_OK;
    ESP_LOGW(TAG,
             "%s err=0x%02X sta=0x%02X pwr=0x%02X osr=0x%02X odr=0x%02X "
             "iir=0x%02X data=%02X%02X%02X %02X%02X%02X%s",
             why, err, st, pwr, osr, odr, iir, d[0], d[1], d[2], d[3], d[4],
             d[5], ok ? "" : "(读失败)");

    uint32_t adc_p = ((uint32_t)d[2] << 16) | ((uint32_t)d[1] << 8) | d[0];
    uint32_t adc_t = ((uint32_t)d[5] << 16) | ((uint32_t)d[4] << 8) | d[3];
    dt_baro_sample_t tmp = {0};
    bool valid = baro_compensate(adc_p, adc_t, &tmp);
    ESP_LOGW(TAG, "  adcP=%lu adcT=%lu -> T=%.2fC P=%.1fPa valid=%d",
             (unsigned long)adc_p, (unsigned long)adc_t, tmp.temp_c,
             tmp.press_pa, (int)valid);
}

static bool baro_load_calib(void)
{
    uint8_t c[21];
    if (baro_read_regs(BMP3_REG_CALIB, c, sizeof(c)) != ESP_OK) {
        return false;
    }

    // 寄存器里是原始整数，必须先按各自的 2 的幂缩放，补偿公式才成立。
    // 缩放系数与 Bosch BMP3_SensorAPI 的 quantized_calib_data 完全一致。
    uint16_t t1r = (uint16_t)(c[0] | (c[1] << 8));
    uint16_t t2r = (uint16_t)(c[2] | (c[3] << 8));
    int8_t t3r = (int8_t)c[4];
    int16_t p1r = (int16_t)(c[5] | (c[6] << 8));
    int16_t p2r = (int16_t)(c[7] | (c[8] << 8));
    int8_t p3r = (int8_t)c[9];
    int8_t p4r = (int8_t)c[10];
    uint16_t p5r = (uint16_t)(c[11] | (c[12] << 8));
    uint16_t p6r = (uint16_t)(c[13] | (c[14] << 8));
    int8_t p7r = (int8_t)c[15];
    int8_t p8r = (int8_t)c[16];
    uint16_t p9r = (uint16_t)(c[17] | (c[18] << 8));
    int8_t p10r = (int8_t)c[19];
    int8_t p11r = (int8_t)c[20];

    s_cal.t1 = (double)t1r * 256.0;                    // 1/(1/2^8)
    s_cal.t2 = (double)t2r / 1073741824.0;             // 2^30
    s_cal.t3 = (double)t3r / 281474976710656.0;        // 2^48
    s_cal.p1 = (double)(p1r - 16384) / 1048576.0;      // 2^20
    s_cal.p2 = (double)(p2r - 16384) / 536870912.0;    // 2^29
    s_cal.p3 = (double)p3r / 4294967296.0;             // 2^32
    s_cal.p4 = (double)p4r / 137438953472.0;           // 2^37
    s_cal.p5 = (double)p5r * 8.0;                      // 1/(1/2^3)
    s_cal.p6 = (double)p6r / 64.0;
    s_cal.p7 = (double)p7r / 256.0;
    s_cal.p8 = (double)p8r / 32768.0;
    s_cal.p9 = (double)p9r / 281474976710656.0;        // 2^48
    s_cal.p10 = (double)p10r / 281474976710656.0;      // 2^48
    s_cal.p11 = (double)p11r / 36893488147419103232.0; // 2^65

    ESP_LOGI(TAG, "校准原始 T1=%u T2=%u T3=%d P1=%d P2=%d P5=%u P6=%u P9=%u",
             t1r, t2r, t3r, p1r, p2r, p5r, p6r, p9r);
    return true;
}

// Bosch BMP3 官方补偿算法（浮点版）
static bool baro_compensate(uint32_t adc_p, uint32_t adc_t,
                            dt_baro_sample_t *out)
{
    if (adc_t == 0x800000 || adc_p == 0x800000) {
        return false;
    }

    double pd1 = (double)adc_t - s_cal.t1;
    double pd2 = pd1 * s_cal.t2;
    double t_lin = pd2 + (pd1 * pd1) * s_cal.t3;
    if (t_lin < -40.0) {
        t_lin = -40.0;
    } else if (t_lin > 85.0) {
        t_lin = 85.0;
    }

    pd1 = s_cal.p6 * t_lin;
    pd2 = s_cal.p7 * t_lin * t_lin;
    double pd3 = s_cal.p8 * t_lin * t_lin * t_lin;
    double po1 = s_cal.p5 + pd1 + pd2 + pd3;

    pd1 = s_cal.p2 * t_lin;
    pd2 = s_cal.p3 * t_lin * t_lin;
    pd3 = s_cal.p4 * t_lin * t_lin * t_lin;
    double po2 = (double)adc_p * (s_cal.p1 + pd1 + pd2 + pd3);

    pd1 = (double)adc_p * (double)adc_p;
    pd2 = s_cal.p9 + s_cal.p10 * t_lin;
    pd3 = pd1 * pd2;
    double pd4 = pd3 + s_cal.p11 * t_lin * t_lin * t_lin;

    float press_pa = (float)(po1 + po2 + pd4);
    out->temp_c = (float)t_lin;
    out->press_pa = press_pa;
    // 国际标准大气：1013.25 hPa 对应 0 m
    out->alt_m = 44330.0f * (1.0f - powf(press_pa / 101325.0f, 0.190295f));
    return press_pa >= 30000.0f && press_pa <= 125000.0f;
}

static bool baro_sample_once(dt_baro_sample_t *out)
{
    uint8_t d[6];
    if (baro_read_regs(BMP3_REG_DATA, d, sizeof(d)) != ESP_OK) {
        return false;
    }
    uint32_t adc_p = ((uint32_t)d[2] << 16) | ((uint32_t)d[1] << 8) | d[0];
    uint32_t adc_t = ((uint32_t)d[5] << 16) | ((uint32_t)d[4] << 8) | d[3];
    return baro_compensate(adc_p, adc_t, out);
}

// 逐个候选值实测 PWR_CTRL：写入后连读两次数据寄存器，
// 两次不同说明芯片真的在持续转换；仅仅"有数据"可能是 forced 模式下的残留。
static bool baro_probe_power(void)
{
    static const uint8_t cand[] = {0x23, 0x33, 0x13, 0x0F, 0x0B, 0x07, 0x03};
    uint8_t fallback = 0;

    for (size_t i = 0; i < sizeof(cand); i++) {
        baro_write_reg(BMP3_REG_PWR_CTRL, cand[i]);
        vTaskDelay(pdMS_TO_TICKS(120));

        dt_baro_sample_t s;
        if (!baro_sample_once(&s)) {
            continue;
        }
        uint8_t d1[6] = {0}, d2[6] = {0}, rb = 0;
        baro_read_regs(BMP3_REG_DATA, d1, sizeof(d1));
        vTaskDelay(pdMS_TO_TICKS(150));
        baro_read_regs(BMP3_REG_DATA, d2, sizeof(d2));
        baro_read_regs(BMP3_REG_PWR_CTRL, &rb, 1);
        bool moving = memcmp(d1, d2, sizeof(d1)) != 0;
        ESP_LOGI(TAG, "PWR_CTRL 试写 0x%02X → 读回 0x%02X，数据%s",
                 cand[i], rb, moving ? "持续更新" : "不更新");
        if (moving) {
            s_pwr_val = cand[i];
            return true;
        }
        if (fallback == 0) {
            fallback = cand[i];
        }
    }

    if (fallback != 0) {
        s_pwr_val = fallback;
        ESP_LOGW(TAG, "无候选能持续更新，锁定 0x%02X 并在运行中补写触发",
                 fallback);
        return true;
    }
    return false;
}

static void baro_task(void *arg)
{
    (void)arg;

    while (true) {
        dt_baro_sample_t s;
        if (baro_sample_once(&s)) {
            s.ts_us = esp_timer_get_time();
            // 个别批次的 PWR_CTRL 只在写入瞬间触发一次转换（forced 行为），
            // 之后数据冻结。连续 20 帧气压完全一样就补写一次，重新触发转换。
            if (memcmp(&s.press_pa, &s_prev_press, sizeof(float)) == 0) {
                if (++s_same_press_cnt >= 20 && s_pwr_val != 0) {
                    baro_write_reg(BMP3_REG_PWR_CTRL, s_pwr_val);
                    s_same_press_cnt = 0;
                }
            } else {
                s_same_press_cnt = 0;
                s_prev_press = s.press_pa;
            }
            // 先丢弃热机数据，再用中位数做基准；窗口内气压波动过大就重来。
            // 芯片内部已按温度做压力补偿，这里再以基准气压消除天气漂移。
            if (!s_calibrated) {
                if (s_warmup_count < BARO_WARMUP_SAMPLES) {
                    s_warmup_count++;
                } else {
                    s_cal_buf[s_cal_count++] = s.press_pa;
                    if (s_cal_count >= BARO_CAL_SAMPLES) {
                        float min_pa = s_cal_buf[0];
                        float max_pa = s_cal_buf[0];
                        for (int i = 1; i < s_cal_count; i++) {
                            if (s_cal_buf[i] < min_pa) min_pa = s_cal_buf[i];
                            if (s_cal_buf[i] > max_pa) max_pa = s_cal_buf[i];
                        }
                        const float span = max_pa - min_pa;
                        const bool stable = span <= BARO_CAL_MAX_SPAN_PA;
                        s_cal_tries++;
                        if (stable || s_cal_tries >= BARO_CAL_MAX_TRIES) {
                            // 插入排序后取中位数，避免单帧尖峰把零点带偏。
                            for (int i = 1; i < s_cal_count; i++) {
                                float x = s_cal_buf[i];
                                int j = i - 1;
                                while (j >= 0 && s_cal_buf[j] > x) {
                                    s_cal_buf[j + 1] = s_cal_buf[j];
                                    j--;
                                }
                                s_cal_buf[j + 1] = x;
                            }
                            s_ref_pa = s_cal_buf[s_cal_count / 2];
                            s_calibrated = true;
                            ESP_LOGI(TAG,
                                     "自动零点标定完成：%.1f Pa（窗口波动 %.1f Pa，"
                                     "第 %d 次）",
                                     s_ref_pa, span, s_cal_tries);
                            if (!stable) {
                                ESP_LOGW(TAG,
                                         "标定窗口内气压仍在变化，相对高差仅供参考");
                            }
                        } else {
                            ESP_LOGW(TAG,
                                     "气压波动 %.1f Pa 超过阈值，重新采集零点",
                                     span);
                            s_cal_count = 0;
                        }
                    }
                }
            }
            s.rel_alt_m = s_calibrated
                              ? 44330.0f *
                                    (1.0f - powf(s.press_pa / s_ref_pa, 0.190295f))
                              : 0.0f;
            // 每 5 秒（10 Hz × 50）尝试用 GPS 高度修正一次绝对高度基准
            if (++s_alt_cal_ticks >= 50) {
                s_alt_cal_ticks = 0;
                baro_alt_calibrate_step(&s);
            }
            s.alt_m += s_alt_offset_m;
            s_last = s;
            // 统一走 session：所有传感器帧带同一时基，并落 SD/上报。
            dt_session_on_baro(&s);
        } else {
            baro_dump("读数无效");
        }
        vTaskDelay(pdMS_TO_TICKS(1000 / DT_BARO_HZ));
    }
}

bool dt_baro_start(void)
{
    i2c_master_bus_config_t bus_cfg = {
        .i2c_port = I2C_NUM_0,
        .sda_io_num = DT_BARO_SDA_GPIO,
        .scl_io_num = DT_BARO_SCL_GPIO,
        .clk_source = I2C_CLK_SRC_DEFAULT,
        .glitch_ignore_cnt = 7,
        .flags.enable_internal_pullup = true,
    };
    if (i2c_new_master_bus(&bus_cfg, &s_bus) != ESP_OK) {
        ESP_LOGW(TAG, "I2C 总线初始化失败");
        return false;
    }

    i2c_device_config_t dev_cfg = {
        .dev_addr_length = I2C_ADDR_BIT_LEN_7,
        .device_address = DT_BARO_ADDR,
        .scl_speed_hz = DT_BARO_SCL_HZ,
    };
    if (i2c_master_bus_add_device(s_bus, &dev_cfg, &s_dev) != ESP_OK) {
        ESP_LOGW(TAG, "I2C 设备挂载失败");
        return false;
    }

    uint8_t id = 0;
    if (baro_read_regs(BMP3_REG_CHIP_ID, &id, 1) != ESP_OK) {
        ESP_LOGW(TAG, "读不到 CHIP_ID（0x%02X），气压计未焊接或地址不对",
                 DT_BARO_ADDR);
        return false;
    }
    if (id != BMP3_CHIP_ID_390 && id != BMP3_CHIP_ID_388) {
        ESP_LOGW(TAG, "CHIP_ID=0x%02X，不是 BMP388/390", id);
        return false;
    }
    ESP_LOGI(TAG, "CHIP_ID=0x%02X（%s）", id,
             id == BMP3_CHIP_ID_390 ? "BMP390" : "BMP388/BMP581?");

    baro_write_reg(BMP3_REG_CMD, BMP3_CMD_SOFTRESET);
    vTaskDelay(pdMS_TO_TICKS(10));

    if (!baro_load_calib()) {
        ESP_LOGW(TAG, "校准参数读取失败");
        return false;
    }

    // 过采样 ×4（温度/气压），ODR 25 Hz，IIR 系数 3
    baro_write_reg(BMP3_REG_OSR, 0x12);
    baro_write_reg(BMP3_REG_ODR, 0x03);
    baro_write_reg(BMP3_REG_IIR, 0x02);
    if (!baro_probe_power()) {
        ESP_LOGW(TAG, "PWR_CTRL 无可用候选，气压数据可能无效");
    } else {
        ESP_LOGI(TAG, "PWR_CTRL 锁定 0x%02X", s_pwr_val);
    }

    // 绝对高度基准（GPS 偏移）跨开机沿用，保证同一地点每次开机读数一致；
    // 定位后由 GPS 慢慢修正。必须在首帧之前加载，避免刚上电先闪一个原始值。
    s_alt_offset_m = 0.0f;
    s_alt_offset_valid = false;
    s_alt_target_count = 0;
    s_alt_refreshed = false;
    s_alt_off_saved_dm = INT32_MIN;
    s_alt_off_saved_us = 0;
    baro_offset_load();

    // 首帧要等第一次转换完成（×4 过采样约 20 ms），轮询最多 300 ms
    bool got = false;
    for (int i = 0; i < 30; i++) {
        vTaskDelay(pdMS_TO_TICKS(10));
        if (baro_sample_once(&s_last)) {
            got = true;
            break;
        }
    }
    if (!got) {
        baro_dump("首帧读数无效");
        ESP_LOGW(TAG, "继续运行，每秒打印寄存器快照便于定位");
    } else {
        s_last.alt_m += s_alt_offset_m;
    }
    s_ready = true;

    // 每次启动重新做自动零点标定，避免沿用上一次开机的旧基准。
    s_cal_count = 0;
    s_cal_tries = 0;
    s_warmup_count = 0;
    s_calibrated = false;

    BaseType_t ok = xTaskCreate(baro_task, "dt_baro", 4096, NULL, 4, NULL);
    if (ok != pdPASS) {
        s_ready = false;
        return false;
    }

    ESP_LOGI(TAG, "BMP3%c 已启动 %d Hz（I2C %d/%d，0x%02X）",
             id == BMP3_CHIP_ID_390 ? '9' : '8', DT_BARO_HZ,
             DT_BARO_SDA_GPIO, DT_BARO_SCL_GPIO, DT_BARO_ADDR);
    return true;
}

bool dt_baro_read(dt_baro_sample_t *out)
{
    if (!s_ready || out == NULL) {
        return false;
    }
    *out = s_last;
    return true;
}

bool dt_baro_ready(void)
{
    return s_ready;
}

bool dt_baro_calibrated(void)
{
    return s_calibrated;
}

const char *dt_baro_alt_source_name(void)
{
    if (!s_ready) {
        return "none";
    }
    if (!s_calibrated) {
        return "calibrating";
    }
    if (s_alt_refreshed) {
        return "gps";
    }
    if (s_alt_offset_valid) {
        return "nvs";
    }
    return "none";
}

#else

bool dt_baro_start(void)
{
    return false;
}

bool dt_baro_read(dt_baro_sample_t *out)
{
    (void)out;
    return false;
}

bool dt_baro_ready(void)
{
    return false;
}

bool dt_baro_calibrated(void)
{
    return false;
}

const char *dt_baro_alt_source_name(void)
{
    return "none";
}

#endif
