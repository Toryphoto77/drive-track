// IMU：Bosch BMI088，SPI 双片选（加速度计 CS1 / 陀螺仪 CS2）。
//
// V4.6 上的实际连接（取自 PCB 网表）：
//   SCK=IO14  MOSI=IO15  MISO=IO16  CS_ACC=IO10  CS_GYRO=IO11
//   两片共用一条 SPI 总线，靠片选区分；SPI 模式 0。
//
// 两个器件都有“读之前先来一个 dummy 字节”的 SPI 特性，
// 而且加速度计上电默认是 I2C 模式，需要一次片选动作（读一次寄存器）
// 才会切到 SPI。下面把这三点都封装掉了。
#include "dt_imu.h"

#include <math.h>
#include <string.h>

#include "driver/gpio.h"
#include "driver/spi_master.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "dt_config.h"
#include "dt_session.h"
#include "dt_store.h"
#include "dt_types.h"

static const char *TAG = "dt_imu";

// ---- 加速度计寄存器（BMI088 SensorAPI 定义）----
#define ACC_CHIP_ID 0x00
#define ACC_ERR_REG 0x02
#define ACC_STATUS 0x03
// 加速度数据从 0x12 起（X_LSB/Y_LSB/Z_LSB 连续 6 字节）。早期写成 0x04
// 读到的是别的寄存器，恒为 0，表现为陀螺正常、G 值恒 0。
#define ACC_X_LSB 0x12
#define ACC_TEMP_MSB 0x22
#define ACC_TEMP_LSB 0x23
#define ACC_CONF 0x40
#define ACC_RANGE 0x41
#define ACC_PWR_CONF 0x7C
#define ACC_PWR_CTRL 0x7D
#define ACC_SOFTRESET 0x7E

// ---- 陀螺仪寄存器 ----
#define GYRO_CHIP_ID 0x00
#define GYRO_RATE_X_LSB 0x02
#define GYRO_RANGE 0x0F
#define GYRO_BANDWIDTH 0x10
#define GYRO_LPM1 0x11
#define GYRO_SOFTRESET 0x14

#define ACC_CHIP_ID_VALUE 0x1E
#define GYRO_CHIP_ID_VALUE 0x0F

// ACC_CONF: bit7 必须置 1；0x20=normal 带宽；0x09=200 Hz 输出率
#define ACC_CONF_200HZ_NORMAL 0xA9
// ACC_RANGE: 0x01 = ±6 g -> 5460 LSB/g
#define ACC_RANGE_6G 0x01
// GYRO_RANGE: 0x00 = ±2000 dps -> 16.384 LSB/dps
#define GYRO_RANGE_2000DPS 0x00
// GYRO_BANDWIDTH: 0x02 = 400 Hz ODR / 47 Hz 低通
#define GYRO_BW_400HZ_47HZ 0x02

#define ACC_LSB_PER_G 5460.0f
#define GYRO_LSB_PER_DPS 16.384f
#define RAD_TO_DEG 57.29578f

// ---- G-G 摩擦圆低通滤波（0.7.20 保留） ----
// BMI088 在 20 Hz 下直接输出 ax/gz，路面颠簸的高频振动会穿透到 latg
// （latg = 平滑车速 × gz），让摩擦圆乱跳。这里只对上报/汇总用的
// ax/ay/az/gz 做一阶低通；姿态积分仍用原始 gx/gy，转向响应不变迟钝。
#define IMU_LP_CUTOFF_HZ 5.0f
#define IMU_BUMP_SLOW_CUTOFF_HZ 0.5f
#define IMU_BUMP_ENERGY_TRIG 0.06f
#define IMU_BUMP_ENERGY_FULL 0.25f

static float lp_alpha(float dt, float cutoff_hz)
{
    float rc = 1.0f / (6.2831853f * cutoff_hz);
    return dt / (dt + rc);
}

static float s_lp_ax, s_lp_ay, s_lp_az;
static float s_lp_gx, s_lp_gy, s_lp_gz;
static float s_az_slow;
static float s_bump_energy;
static bool s_lp_init;

// 陀螺缺席时的后台重试间隔。硬件虚焊/网表走错时，补焊或飞线后
// 不用重启设备，最多等这么久就能自动接上。
#define GYRO_RETRY_MS 5000

// 陀螺仪静态零偏（启动时若静止就估出来，运动时保持 0）。
static float s_bias_gx;
static float s_bias_gy;
static float s_bias_gz;

static spi_device_handle_t s_accel;
static spi_device_handle_t s_gyro;
static bool s_ready;
// 陀螺是否已应答。加速度计正常但陀螺没接上时，采样任务继续跑，
// 只输出加速度与姿态，后台每 GYRO_RETRY_MS 重试一次陀螺。
static bool s_gyro_ok;

// 最近一次采样与自动标定状态，供 /api/status 实时读数使用。
static dt_imu_sample_t s_last_sample;
static bool s_have_sample;
static bool s_calibrated;
// 采样结构体跨任务读写，临界区防撕裂。
static portMUX_TYPE s_sample_mux = portMUX_INITIALIZER_UNLOCKED;

// ---------------- 安装标定（设备坐标 → 车辆坐标） ----------------
// 行向量即车辆三轴在设备坐标系下的方向：
//   x_v = 车头，z_v = 竖直向上（由静止重力求得），y_v = z_v × x_v（车身右）。
// 盒子可以任意水平摆放（甚至带一点倾斜），标定后所有 G/姿态都在车辆
// 坐标系里计算，纵向 G 不再随安装角度跑偏。
#define MOUNT_FLAG_LEVEL 0x1u
#define MOUNT_FLAG_FULL 0x2u

static float s_mount_x[3];
static float s_mount_z[3];
static uint32_t s_mount_flags;
static float s_rot[3][3];  // 设备 → 车辆 旋转矩阵（行 = 车辆轴）
static bool s_rot_ready;
static volatile dt_imu_mount_state_t s_mount_state;
static volatile int s_mount_phase;    // 0 idle 1 level 2 dynamic 3 done
static volatile int s_mount_request;  // 0 none 1 start 2 reset

// 标定过程中的累加器，只在 imu_task 里读写。
typedef struct {
    int64_t phase_us;
    float sum[3];
    int count;
    float dir_sum[3];
    float dir_time;
    int dir_count;
} mount_cal_t;

static mount_cal_t s_cal;

static float vec_dot(const float a[3], const float b[3])
{
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

static void vec_normalize(float v[3])
{
    float n = sqrtf(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (n > 1e-6f) {
        v[0] /= n;
        v[1] /= n;
        v[2] /= n;
    }
}

static void vec_cross(const float a[3], const float b[3], float out[3])
{
    out[0] = a[1] * b[2] - a[2] * b[1];
    out[1] = a[2] * b[0] - a[0] * b[2];
    out[2] = a[0] * b[1] - a[1] * b[0];
}

// 用 x_v / z_v 重建完整旋转矩阵。只有水平标定（z 已知、x 未测）时，
// 前向先按编译期 yaw 估计，再投影到垂直于 z_v 的平面，保证三轴正交。
static void mount_rebuild_rotation(void)
{
    if ((s_mount_flags & MOUNT_FLAG_LEVEL) == 0) {
        // 未标定：保留移植前的绕竖直轴 yaw 补偿。
        const float yaw = (float)DT_IMU_MOUNT_YAW_DEG / RAD_TO_DEG;
        const float cy = cosf(yaw);
        const float sy = sinf(yaw);
        s_rot[0][0] = cy;
        s_rot[0][1] = sy;
        s_rot[0][2] = 0;
        s_rot[1][0] = -sy;
        s_rot[1][1] = cy;
        s_rot[1][2] = 0;
        s_rot[2][0] = 0;
        s_rot[2][1] = 0;
        s_rot[2][2] = 1;
        s_rot_ready = true;
        s_mount_state = DT_IMU_MOUNT_NONE;
        return;
    }

    float x[3];
    float z[3];
    float y[3];
    memcpy(z, s_mount_z, sizeof(z));
    vec_normalize(z);
    if (s_mount_flags & MOUNT_FLAG_FULL) {
        memcpy(x, s_mount_x, sizeof(x));
    } else {
        const float yaw = (float)DT_IMU_MOUNT_YAW_DEG / RAD_TO_DEG;
        x[0] = cosf(yaw);
        x[1] = -sinf(yaw);
        x[2] = 0;
    }
    const float d = vec_dot(x, z);
    x[0] -= d * z[0];
    x[1] -= d * z[1];
    x[2] -= d * z[2];
    vec_normalize(x);
    vec_cross(z, x, y);  // 右手系：y = z × x（车身右）
    memcpy(s_rot[0], x, sizeof(x));
    memcpy(s_rot[1], y, sizeof(y));
    memcpy(s_rot[2], z, sizeof(z));
    s_rot_ready = true;
    s_mount_state = (s_mount_flags & MOUNT_FLAG_FULL) ? DT_IMU_MOUNT_FULL
                                                     : DT_IMU_MOUNT_LEVEL;
}

static void mount_apply(const float a_dev[3], const float g_dev[3],
                        float a_veh[3], float g_veh[3])
{
    if (!s_rot_ready) {
        memcpy(a_veh, a_dev, 3 * sizeof(float));
        memcpy(g_veh, g_dev, 3 * sizeof(float));
        return;
    }
    for (int i = 0; i < 3; i++) {
        a_veh[i] = s_rot[i][0] * a_dev[0] + s_rot[i][1] * a_dev[1] +
                   s_rot[i][2] * a_dev[2];
        g_veh[i] = s_rot[i][0] * g_dev[0] + s_rot[i][1] * g_dev[1] +
                   s_rot[i][2] * g_dev[2];
    }
}

// 每帧调用一次：静止 2 s 求竖直轴，再等直线加速 2 s 求车头方向。
// 只用原始设备坐标数据；GPS 纵向加速度只用来判断“这是前进还是倒车”。
static void mount_cal_step(const float a_dev[3], const float g_dev[3],
                           float gps_acc_g, float dt, int64_t now_us)
{
    if (s_mount_phase == 1) {
        const float an =
            sqrtf(a_dev[0] * a_dev[0] + a_dev[1] * a_dev[1] +
                  a_dev[2] * a_dev[2]);
        const float gn =
            sqrtf(g_dev[0] * g_dev[0] + g_dev[1] * g_dev[1] +
                  g_dev[2] * g_dev[2]);
        // 发动机怠速/路面共振会让单帧抖动，但均值仍接近 1 g；
        // 这里只要求模长接近 1 g、角速度小，连续攒满 2 s。
        if (fabsf(an - 1.0f) > 0.10f || gn > 5.0f) {
            s_cal.count = 0;
            s_cal.sum[0] = s_cal.sum[1] = s_cal.sum[2] = 0;
            s_cal.phase_us = now_us;
            return;
        }
        s_cal.sum[0] += a_dev[0];
        s_cal.sum[1] += a_dev[1];
        s_cal.sum[2] += a_dev[2];
        s_cal.count++;
        if (now_us - s_cal.phase_us < 2000000 || s_cal.count < 20) {
            return;
        }

        float z[3] = {
            s_cal.sum[0] / (float)s_cal.count,
            s_cal.sum[1] / (float)s_cal.count,
            s_cal.sum[2] / (float)s_cal.count,
        };
        const float mean = sqrtf(vec_dot(z, z));
        if (mean < 0.8f || mean > 1.2f) {
            // 明显不是 1 g：可能还在动，重新计时。
            s_cal.count = 0;
            s_cal.phase_us = now_us;
            return;
        }
        vec_normalize(z);
        memcpy(s_mount_z, z, sizeof(z));
        memset(s_mount_x, 0, sizeof(s_mount_x));
        s_mount_flags = MOUNT_FLAG_LEVEL;
        dt_store_save_mount(s_mount_x, s_mount_z, s_mount_flags);
        mount_rebuild_rotation();
        s_mount_phase = 2;
        memset(&s_cal, 0, sizeof(s_cal));
        s_cal.phase_us = now_us;
        ESP_LOGI(TAG,
                 "安装标定：水平面完成 z=(%.3f,%.3f,%.3f)，请沿直线加速约 2 s",
                 s_mount_z[0], s_mount_z[1], s_mount_z[2]);
        return;
    }

    if (s_mount_phase != 2) {
        return;
    }

    // 只有在明显加速/刹车时才取方向；转向时偏航角速度会明显偏离竖直轴。
    if (fabsf(gps_acc_g) < 0.06f) {
        return;
    }
    if (fabsf(vec_dot(g_dev, s_mount_z)) > 20.0f) {
        return;
    }
    const float vz = vec_dot(a_dev, s_mount_z);
    float dyn[3] = {
        a_dev[0] - vz * s_mount_z[0],
        a_dev[1] - vz * s_mount_z[1],
        a_dev[2] - vz * s_mount_z[2],
    };
    const float ad = sqrtf(vec_dot(dyn, dyn));
    if (ad < 0.04f || ad > 1.2f) {
        return;
    }
    // 加速度计的水平分量与车辆加速度同向；刹车时 GPS 为负，方向取反。
    const float sign = gps_acc_g >= 0 ? 1.0f : -1.0f;
    const float u[3] = {sign * dyn[0] / ad, sign * dyn[1] / ad,
                        sign * dyn[2] / ad};
    s_cal.dir_sum[0] += u[0];
    s_cal.dir_sum[1] += u[1];
    s_cal.dir_sum[2] += u[2];
    s_cal.dir_time += dt;
    s_cal.dir_count++;

    // 方向一致性：转弯时单位向量会互相抵消，结果长度明显变短。
    if (s_cal.dir_count >= 10) {
        const float coh = sqrtf(vec_dot(s_cal.dir_sum, s_cal.dir_sum)) /
                          (float)s_cal.dir_count;
        if (coh < 0.75f) {
            s_cal.dir_sum[0] = s_cal.dir_sum[1] = s_cal.dir_sum[2] = 0;
            s_cal.dir_time = 0;
            s_cal.dir_count = 0;
            s_cal.phase_us = now_us;
            return;
        }
    }

    if (s_cal.dir_time < 2.0f || s_cal.dir_count < 30) {
        return;
    }

    float x[3] = {s_cal.dir_sum[0], s_cal.dir_sum[1], s_cal.dir_sum[2]};
    vec_normalize(x);
    // 去掉与竖直轴的分量后再次归一化，保证 x ⊥ z。
    const float d = vec_dot(x, s_mount_z);
    x[0] -= d * s_mount_z[0];
    x[1] -= d * s_mount_z[1];
    x[2] -= d * s_mount_z[2];
    if (sqrtf(vec_dot(x, x)) < 0.5f) {
        // 前向几乎与竖直重合，数据不可信，重新开始动态阶段。
        s_cal.dir_sum[0] = s_cal.dir_sum[1] = s_cal.dir_sum[2] = 0;
        s_cal.dir_time = 0;
        s_cal.dir_count = 0;
        s_cal.phase_us = now_us;
        return;
    }
    vec_normalize(x);
    memcpy(s_mount_x, x, sizeof(x));
    s_mount_flags |= MOUNT_FLAG_FULL;
    dt_store_save_mount(s_mount_x, s_mount_z, s_mount_flags);
    mount_rebuild_rotation();
    s_mount_phase = 3;
    ESP_LOGI(TAG,
             "安装标定完成：前向=(%.3f,%.3f,%.3f) 竖直=(%.3f,%.3f,%.3f)",
             s_mount_x[0], s_mount_x[1], s_mount_x[2], s_mount_z[0],
             s_mount_z[1], s_mount_z[2]);
}

// 读：地址最高位置 1，随后丢弃 1 个 dummy 字节。
static esp_err_t bus_read(spi_device_handle_t dev, uint8_t reg, uint8_t *out,
                          size_t len)
{
    uint8_t tx[16] = {0};
    uint8_t rx[16] = {0};
    if (len + 1 > sizeof(tx)) {
        return ESP_ERR_INVALID_SIZE;
    }
    tx[0] = (uint8_t)(reg | 0x80);
    spi_transaction_t t = {
        .length = (len + 1) * 8,
        .tx_buffer = tx,
        .rx_buffer = rx,
    };
    esp_err_t err = spi_device_polling_transmit(dev, &t);
    if (err == ESP_OK) {
        memcpy(out, rx + 1, len);
    }
    return err;
}

// 写：地址最高位清 0，无 dummy。
static esp_err_t bus_write(spi_device_handle_t dev, uint8_t reg, uint8_t value)
{
    uint8_t buf[2] = {(uint8_t)(reg & 0x7F), value};
    spi_transaction_t t = {
        .length = 16,
        .tx_buffer = buf,
    };
    return spi_device_polling_transmit(dev, &t);
}

// 本板实测：BMI088 的读结果滞后一笔事务——第一帧读拿到的仍是上一笔事务
// 留在 MISO 上的数据（典型表现是“回读拿到上一笔刚写进去的值”，
// CONF 读 0x00、RANGE 读 0xA9）。因此每次读都连发两帧，丢弃第一帧、
// 取第二帧。该滞后与 SPI 相位无关，Mode 0 / Mode 3 表现一致。
// 注意：该补丁只对陀螺有效；加速度计见 accel_read 的说明。
static esp_err_t bus_read2(spi_device_handle_t dev, uint8_t reg, uint8_t *out,
                           size_t len)
{
    uint8_t dummy[16];
    if (len > sizeof(dummy)) {
        return ESP_ERR_INVALID_SIZE;
    }
    esp_err_t err = bus_read(dev, reg, dummy, len);
    if (err != ESP_OK) {
        return err;
    }
    return bus_read(dev, reg, out, len);
}

// 加速度计与陀螺的 SPI 时序不同：BMI088 的 accel 端在地址字节之后、数据
// 之前固定要多一个 dummy 字节，数据从第 3 个字节开始；陀螺端没有这个
// dummy。之前两者共用 bus_read（只丢 1 字节），导致加速度整段数据后移
// 一格：|a| 偏到 5~6 g、温度算成 247 ℃、寄存器 dump 全部错位一格。
// 实测把字节流左移一格后 |a| 恰好为 1.000 g，据此确认。
static esp_err_t accel_read(uint8_t reg, uint8_t *out, size_t len)
{
    if (s_accel == NULL) {
        return ESP_ERR_INVALID_STATE;
    }
    uint8_t tx[18] = {0};
    uint8_t rx[18] = {0};
    if (len + 2 > sizeof(tx)) {
        return ESP_ERR_INVALID_SIZE;
    }
    tx[0] = (uint8_t)(reg | 0x80);
    spi_transaction_t t = {
        .length = (len + 2) * 8,
        .tx_buffer = tx,
        .rx_buffer = rx,
    };
    esp_err_t err = spi_device_polling_transmit(s_accel, &t);
    if (err == ESP_OK) {
        memcpy(out, rx + 2, len);
    }
    return err;
}

static esp_err_t accel_write(uint8_t reg, uint8_t value)
{
    return bus_write(s_accel, reg, value);
}

static esp_err_t gyro_read(uint8_t reg, uint8_t *out, size_t len)
{
    if (s_gyro == NULL) {
        return ESP_ERR_INVALID_STATE;
    }
    return bus_read2(s_gyro, reg, out, len);
}

static esp_err_t gyro_write(uint8_t reg, uint8_t value)
{
    if (s_gyro == NULL) {
        return ESP_ERR_INVALID_STATE;
    }
    return bus_write(s_gyro, reg, value);
}

static bool accel_probe(void)
{
    uint8_t id = 0;
    // 第一次读会触发“I2C -> SPI”切换，返回值不可信，读两次。
    accel_read(ACC_CHIP_ID, &id, 1);
    vTaskDelay(pdMS_TO_TICKS(2));
    for (int i = 0; i < 3; i++) {
        if (accel_read(ACC_CHIP_ID, &id, 1) == ESP_OK &&
            id == ACC_CHIP_ID_VALUE) {
            return true;
        }
        vTaskDelay(pdMS_TO_TICKS(5));
    }
    ESP_LOGE(TAG, "加速度计 ID=0x%02X（期望 0x%02X），检查 CS=IO%d",
             id, ACC_CHIP_ID_VALUE, DT_IMU_CS_ACCEL);
    return false;
}

// 以指定时钟重新挂上陀螺设备。5MHz 不应答时降到 1MHz 再试一次，
// 用来区分“走线/上拉导致高速采样失败”和“芯片根本没被选中”。
static bool gyro_reopen(uint32_t hz)
{
    if (s_gyro != NULL) {
        spi_bus_remove_device(s_gyro);
        s_gyro = NULL;
    }
    spi_device_interface_config_t cfg = {
        .clock_speed_hz = (int)hz,
        .mode = 0,
        .spics_io_num = DT_IMU_CS_GYRO,
        .queue_size = 1,
    };
    return spi_bus_add_device((spi_host_device_t)DT_IMU_SPI_HOST, &cfg,
                              &s_gyro) == ESP_OK;
}

// 加速度计（重新）挂载：SPI 相位由调用方指定。BMI088 加速度计对相位
// 的容忍度差，这批板卡在 Mode 0 下写入/回读会整体错位一个寄存器
// （例如把 0xA9 写进 0x40，回读 0x41 却是 0xA9），必须逐相位实测。
static bool accel_reopen(int mode)
{
    if (s_accel != NULL) {
        spi_bus_remove_device(s_accel);
        s_accel = NULL;
    }
    spi_device_interface_config_t cfg = {
        .clock_speed_hz = 5 * 1000 * 1000,
        .mode = mode,
        .spics_io_num = DT_IMU_CS_ACCEL,
        .queue_size = 1,
    };
    return spi_bus_add_device((spi_host_device_t)DT_IMU_SPI_HOST, &cfg,
                              &s_accel) == ESP_OK;
}

// 单轮探测：连续读 5 次 CHIP_ID，中间留 20ms，避免上电/复位窗口。
static bool gyro_probe_burst(uint8_t *last_id, int tries)
{
    uint8_t id = 0;
    for (int i = 0; i < tries; i++) {
        if (gyro_read(GYRO_CHIP_ID, &id, 1) == ESP_OK &&
            id == GYRO_CHIP_ID_VALUE) {
            if (last_id != NULL) *last_id = id;
            return true;
        }
        vTaskDelay(pdMS_TO_TICKS(20));
    }
    if (last_id != NULL) *last_id = id;
    return false;
}

static bool gyro_probe(void)
{
    uint8_t id = 0;
    if (s_gyro == NULL && !gyro_reopen(5 * 1000 * 1000)) {
        return false;
    }
    if (gyro_probe_burst(&id, 5)) {
        return true;
    }
    ESP_LOGW(TAG, "陀螺 ID=0x%02X（期望 0x%02X，5MHz×5）", id,
             GYRO_CHIP_ID_VALUE);

    if (gyro_reopen(1000 * 1000)) {
        if (gyro_probe_burst(&id, 3)) {
            ESP_LOGI(TAG, "陀螺在 1MHz 下应答（ID=0x0F），保持低速使用");
            return true;
        }
        ESP_LOGW(TAG, "陀螺 1MHz 仍无应答（ID=0x%02X）", id);
        // 回到 5MHz，后续采样不因探测失败降速。
        gyro_reopen(5 * 1000 * 1000);
    }
    return false;
}

// 陀螺不应答时扫一遍最可能被走反的片选脚（INT 线）。
// 命中就明确告诉产线/硬件：配置里的 CS 脚与实物不一致。
static void gyro_scan_cs_candidates(void)
{
    const int cand[] = {DT_IMU_INT_GYRO, DT_IMU_INT_ACCEL};
    for (size_t k = 0; k < sizeof(cand) / sizeof(cand[0]); k++) {
        int pin = cand[k];
        if (pin < 0 || pin == DT_IMU_CS_GYRO) continue;
        spi_device_interface_config_t cfg = {
            .clock_speed_hz = 1000 * 1000,
            .mode = 0,
            .spics_io_num = pin,
            .queue_size = 1,
        };
        spi_device_handle_t h = NULL;
        if (spi_bus_add_device((spi_host_device_t)DT_IMU_SPI_HOST, &cfg, &h) !=
            ESP_OK) {
            continue;
        }
        uint8_t id = 0;
        bus_read(h, GYRO_CHIP_ID, &id, 1);
        if (id == GYRO_CHIP_ID_VALUE) {
            ESP_LOGE(TAG,
                     "陀螺在候选片选 IO%d 上应答（ID=0x0F）：配置 CS=IO%d "
                     "与实物不符，请改 dt_config.h 的 DT_IMU_CS_GYRO",
                     pin, DT_IMU_CS_GYRO);
        } else {
            ESP_LOGI(TAG, "候选片选 IO%d：ID=0x%02X（无应答）", pin, id);
        }
        spi_bus_remove_device(h);
    }
}

// SPI 初始化前先看 MISO 空闲电平：正常总线上两个器件都未选中时 MISO
// 为高阻，上拉读到 1、下拉读到 0；一直为 0 说明线被拉死/短路。
static void log_miso_idle(void)
{
    gpio_config_t io = {
        .pin_bit_mask = 1ULL << DT_IMU_SPI_MISO,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    gpio_config(&io);
    vTaskDelay(pdMS_TO_TICKS(2));
    int up = gpio_get_level(DT_IMU_SPI_MISO);
    gpio_set_pull_mode(DT_IMU_SPI_MISO, GPIO_PULLDOWN_ONLY);
    vTaskDelay(pdMS_TO_TICKS(2));
    int down = gpio_get_level(DT_IMU_SPI_MISO);
    ESP_LOGI(TAG, "MISO(IO%d) 空闲电平 上拉=%d 下拉=%d", DT_IMU_SPI_MISO, up,
             down);
    if (up == 0) {
        ESP_LOGW(TAG, "MISO 上拉仍为低：线被拉死或与 GND 短路");
    } else if (down == 1) {
        ESP_LOGW(TAG, "MISO 下拉仍为高：线被强上拉或与 3V3 短路");
    }
}

static esp_err_t accel_configure(void)
{
    esp_err_t err = accel_write(ACC_SOFTRESET, 0xB6);
    if (err != ESP_OK) {
        return err;
    }
    // 软复位后约 1 ms 才接受下一条命令，给足 50 ms。
    vTaskDelay(pdMS_TO_TICKS(50));

    // BMI088 加速度计软复位后会退回 I2C 接口：必须再来一次片选读（dummy
    // read）才会切回 SPI，否则后面所有写入都被忽略、数据寄存器恒为 0，
    // 表现为陀螺有数、加速度 (0,0,0)。第一次读用于切接口，返回值不可信。
    uint8_t id = 0;
    accel_read(ACC_CHIP_ID, &id, 1);
    vTaskDelay(pdMS_TO_TICKS(2));
    bool spi_ok = false;
    for (int i = 0; i < 5; i++) {
        if (accel_read(ACC_CHIP_ID, &id, 1) == ESP_OK &&
            id == ACC_CHIP_ID_VALUE) {
            spi_ok = true;
            break;
        }
        vTaskDelay(pdMS_TO_TICKS(5));
    }
    if (!spi_ok) {
        ESP_LOGE(TAG, "软复位后加速度计未切回 SPI，CHIP_ID=0x%02X（期望 0x%02X）",
                 id, ACC_CHIP_ID_VALUE);
    }

    err = accel_write(ACC_PWR_CTRL, 0x04);  // 加速度计上电
    if (err != ESP_OK) {
        return err;
    }
    vTaskDelay(pdMS_TO_TICKS(5));  // 上电后 5 ms 才接受后续配置
    err = accel_write(ACC_PWR_CONF, 0x00);  // 退出挂起
    if (err != ESP_OK) {
        return err;
    }
    vTaskDelay(pdMS_TO_TICKS(5));

    err = accel_write(ACC_CONF, ACC_CONF_200HZ_NORMAL);
    if (err != ESP_OK) {
        return err;
    }
    err = accel_write(ACC_RANGE, ACC_RANGE_6G);
    if (err != ESP_OK) {
        return err;
    }

    // 回读校验：配置没写进去就是上一类“读全 0”的根源，直接打出来。
    uint8_t conf = 0, range = 0, pwr_ctrl = 0;
    accel_read(ACC_CONF, &conf, 1);
    accel_read(ACC_RANGE, &range, 1);
    accel_read(ACC_PWR_CTRL, &pwr_ctrl, 1);
    if (conf != ACC_CONF_200HZ_NORMAL || range != ACC_RANGE_6G ||
        (pwr_ctrl & 0x04) == 0) {
        ESP_LOGE(TAG,
                 "加速度计回读校验失败：CONF=0x%02X(期望0x%02X) "
                 "RANGE=0x%02X(期望0x%02X) PWR_CTRL=0x%02X",
                 conf, ACC_CONF_200HZ_NORMAL, range, ACC_RANGE_6G, pwr_ctrl);
        return ESP_ERR_INVALID_RESPONSE;
    }
    return ESP_OK;
}

// 一次性转储加速度计整张寄存器表（0x00-0x7F）。用于确认 0x12 起的
// 数据到底是"数值被放大"还是"读错了地址/字节序"：配置类寄存器
// 0x40/0x41 与真值对得上，就说明寻址没问题，问题在数据本身。
static void dump_accel_regs(void)
{
    ESP_LOGI(TAG, "加速度计寄存器转储 0x00-0x7F：");
    for (int base = 0; base < 0x80; base += 8) {
        uint8_t b[8] = {0};
        if (accel_read((uint8_t)base, b, sizeof(b)) != ESP_OK) {
            ESP_LOGW(TAG, "  %02X: 读取失败", base);
            continue;
        }
        ESP_LOGI(TAG, "  %02X: %02X %02X %02X %02X %02X %02X %02X %02X", base,
                 b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]);
    }
    // 温度 11 位【有符号】数：先按 int16 组合 0x22/0x23，再算术右移 5 位，
    // T = raw * 0.125 + 23。必须保留符号——按无符号拼接会把零下温度
    // 算成天文数字（0xFB40 无符号右移得 2010 → 274 ℃；有符号为 -38 → 18.25 ℃）。
    uint8_t t[2] = {0};
    if (accel_read(ACC_TEMP_MSB, t, sizeof(t)) == ESP_OK) {
        int16_t raw = (int16_t)(((uint16_t)t[0] << 8) | (uint16_t)t[1]);
        raw >>= 5;  // 算术右移，保留符号位
        ESP_LOGI(TAG, "加速度计温度 %.2f C（原始 0x%02X%02X）",
                 raw * 0.125f + 23.0f, t[0], t[1]);
    }
}

static esp_err_t gyro_configure(void)
{
    esp_err_t err = gyro_write(GYRO_SOFTRESET, 0xB6);
    if (err != ESP_OK) {
        return err;
    }
    // 陀螺仪复位后需要 30 ms。
    vTaskDelay(pdMS_TO_TICKS(30));

    err = gyro_write(GYRO_RANGE, GYRO_RANGE_2000DPS);
    if (err != ESP_OK) {
        return err;
    }
    err = gyro_write(GYRO_BANDWIDTH, GYRO_BW_400HZ_47HZ);
    if (err != ESP_OK) {
        return err;
    }
    return gyro_write(GYRO_LPM1, 0x00);  // 正常模式
}

static bool read_gyro_dps(float *gx, float *gy, float *gz)
{
    uint8_t raw[6];
    if (gyro_read(GYRO_RATE_X_LSB, raw, sizeof(raw)) != ESP_OK) {
        return false;
    }
    *gx = (float)(int16_t)((raw[1] << 8) | raw[0]) / GYRO_LSB_PER_DPS;
    *gy = (float)(int16_t)((raw[3] << 8) | raw[2]) / GYRO_LSB_PER_DPS;
    *gz = (float)(int16_t)((raw[5] << 8) | raw[4]) / GYRO_LSB_PER_DPS;
    return true;
}

// 启动时估陀螺零偏：只在数据抖动很小时采纳，装着车在动就当没估到。
// 开机用 40 点 × 50ms；后台恢复陀螺时用短窗口，避免长时间阻塞采样。
static void calibrate_gyro(int n, int delay_ms)
{
    float sx = 0, sy = 0, sz = 0;
    float min_v[3] = {1e9f, 1e9f, 1e9f};
    float max_v[3] = {-1e9f, -1e9f, -1e9f};
    int got = 0;

    for (int i = 0; i < n; i++) {
        float gx, gy, gz;
        if (read_gyro_dps(&gx, &gy, &gz)) {
            sx += gx;
            sy += gy;
            sz += gz;
            float v[3] = {gx, gy, gz};
            for (int k = 0; k < 3; k++) {
                if (v[k] < min_v[k]) min_v[k] = v[k];
                if (v[k] > max_v[k]) max_v[k] = v[k];
            }
            got++;
        }
        vTaskDelay(pdMS_TO_TICKS(delay_ms));
    }

    if (got < n / 2) {
        return;
    }
    float spread = 0;
    for (int k = 0; k < 3; k++) {
        float span = max_v[k] - min_v[k];
        if (span > spread) spread = span;
    }
    if (spread > 5.0f) {
        ESP_LOGW(TAG, "启动时设备在动（抖动 %.1f dps），跳过零偏标定", spread);
        return;
    }

    s_bias_gx = sx / (float)got;
    s_bias_gy = sy / (float)got;
    s_bias_gz = sz / (float)got;
    s_calibrated = true;
    ESP_LOGI(TAG, "陀螺零偏 gx=%.2f gy=%.2f gz=%.2f dps", s_bias_gx, s_bias_gy,
             s_bias_gz);
}

static void imu_task(void *arg)
{
    float roll = 0;
    float pitch = 0;
    bool have_attitude = false;
    int64_t last_us = 0;
    int64_t last_log_us = 0;
    int64_t last_gyro_retry_us = 0;
    uint32_t errors = 0;
    // 平滑后的加速度模长，用于判断“准静态”。用单帧模长会被路面振动
    // 反复拉出阈值，导致姿态长期得不到校正；用约 1 s 的 EMA 消除振动。
    float acc_norm_lp = 1.0f;

    while (true) {
        uint8_t raw[6];
        if (accel_read(ACC_X_LSB, raw, sizeof(raw)) != ESP_OK) {
            if (++errors % 20 == 1) {
                ESP_LOGW(TAG, "加速度读取失败（已连续 %u 次）",
                         (unsigned)errors);
            }
            vTaskDelay(pdMS_TO_TICKS(1000 / DT_IMU_HZ));
            continue;
        }
        errors = 0;

        // 陀螺缺席（虚焊/网表不符）时：加速度计继续出数，后台定期重试，
        // 补焊或飞线后无需重启设备。
        if (!s_gyro_ok) {
            int64_t now_retry = esp_timer_get_time();
            if (now_retry - last_gyro_retry_us >=
                (int64_t)GYRO_RETRY_MS * 1000) {
                last_gyro_retry_us = now_retry;
                // 静默重试：失败不刷日志，只有真正接上才打印。
                uint8_t gid = 0;
                if (gyro_probe_burst(&gid, 2)) {
                    if (gyro_configure() == ESP_OK) {
                        calibrate_gyro(20, 20);
                        s_gyro_ok = true;
                        ESP_LOGW(TAG, "陀螺已恢复（ID=0x0F），开始输出角速度");
                    } else {
                        ESP_LOGW(TAG, "陀螺应答但配置失败，下次再试");
                    }
                }
            }
        }

        int16_t ax_raw = (int16_t)((raw[1] << 8) | raw[0]);
        int16_t ay_raw = (int16_t)((raw[3] << 8) | raw[2]);
        int16_t az_raw = (int16_t)((raw[5] << 8) | raw[4]);

        float ax_d = (float)ax_raw / ACC_LSB_PER_G;
        float ay_d = (float)ay_raw / ACC_LSB_PER_G;
        float az_d = (float)az_raw / ACC_LSB_PER_G;

        // 三轴同时为 0 只可能是芯片仍挂起或 SPI 没切回来，告警一次即可。
        static bool zero_warned;
        if (!zero_warned && ax_raw == 0 && ay_raw == 0 && az_raw == 0) {
            zero_warned = true;
            ESP_LOGW(TAG, "加速度原始值恒为 0：检查 ACC_PWR_CTRL 与 SPI 接口");
        }

        float gx = 0, gy = 0, gz = 0;
        if (!s_gyro_ok || !read_gyro_dps(&gx, &gy, &gz)) {
            gx = gy = gz = 0;
        }
        // 保留未减零偏的原始角速度：停车后的零偏重标定需要它。
        const float raw_gx = gx;
        const float raw_gy = gy;
        const float raw_gz = gz;

        int64_t now_us = esp_timer_get_time();
        // 实际间隔，首次调用按标称周期算，避免上电第一帧爆掉。
        float dt = last_us > 0 ? (float)(now_us - last_us) / 1e6f
                               : 1.0f / (float)DT_IMU_HZ;
        last_us = now_us;
        if (dt < 0.001f || dt > 0.5f) {
            dt = 1.0f / (float)DT_IMU_HZ;
        }

        // App 下发的安装标定请求（开始 / 清除）在这里消费。
        if (s_mount_request != 0) {
            const int req = s_mount_request;
            s_mount_request = 0;
            if (req == 1) {
                s_mount_phase = 1;
                memset(&s_cal, 0, sizeof(s_cal));
                s_cal.phase_us = now_us;
                ESP_LOGI(TAG, "安装标定开始：请保持静止约 2 s");
            } else {
                s_mount_flags = 0;
                memset(s_mount_x, 0, sizeof(s_mount_x));
                memset(s_mount_z, 0, sizeof(s_mount_z));
                dt_store_clear_mount();
                mount_rebuild_rotation();
                s_mount_phase = 0;
                ESP_LOGI(TAG, "安装标定已清除");
            }
        }

        // 开机时车在动会导致启动零偏标定被跳过，零偏会一直按 0 用。
        // 停车后若 |a|≈1 g 且三轴角速度稳定 2 s，再标一次零偏。
        static int64_t static_since_us;
        static float static_sum[3];
        static int static_cnt;
        if (s_gyro_ok && !s_calibrated) {
            float an = sqrtf(ax_d * ax_d + ay_d * ay_d + az_d * az_d);
            bool still = fabsf(an - 1.0f) <= 0.08f &&
                         fabsf(raw_gx) < 5.0f && fabsf(raw_gy) < 5.0f &&
                         fabsf(raw_gz) < 5.0f;
            if (still) {
                if (static_cnt == 0) {
                    static_since_us = now_us;
                }
                static_sum[0] += raw_gx;
                static_sum[1] += raw_gy;
                static_sum[2] += raw_gz;
                static_cnt++;
                if (now_us - static_since_us >= 2000000 && static_cnt >= 20) {
                    s_bias_gx = static_sum[0] / (float)static_cnt;
                    s_bias_gy = static_sum[1] / (float)static_cnt;
                    s_bias_gz = static_sum[2] / (float)static_cnt;
                    s_calibrated = true;
                    ESP_LOGI(TAG,
                             "停车静止零偏标定 gx=%.2f gy=%.2f gz=%.2f dps",
                             s_bias_gx, s_bias_gy, s_bias_gz);
                }
            } else {
                static_cnt = 0;
                static_sum[0] = static_sum[1] = static_sum[2] = 0;
            }
        }
        gx = raw_gx - s_bias_gx;
        gy = raw_gy - s_bias_gy;
        gz = raw_gz - s_bias_gz;

        // 安装标定状态机用原始设备坐标；GPS 纵向加速度只用于判断前进/倒车。
        const float a_dev[3] = {ax_d, ay_d, az_d};
        const float g_dev[3] = {gx, gy, gz};
        mount_cal_step(a_dev, g_dev, dt_session_long_accel_g(), dt, now_us);

        // 设备坐标 → 车辆坐标（未标定时等价于原来的 yaw 补偿）。
        float a_veh[3];
        float g_veh[3];
        mount_apply(a_dev, g_dev, a_veh, g_veh);
        const float ax_r = a_veh[0];
        const float ay_r = a_veh[1];
        const float az_r = a_veh[2];
        gx = g_veh[0];
        gy = g_veh[1];
        gz = g_veh[2];

        float roll_acc = atan2f(ay_r, az_r) * RAD_TO_DEG;
        float pitch_acc =
            atan2f(-ax_r, sqrtf(ay_r * ay_r + az_r * az_r)) * RAD_TO_DEG;
        // 只有加速度模长接近 1 g 时才相信加速度计姿态；急加速/刹车/
        // 过坎时 |a| 偏离 1 g，此时仅用陀螺积分，避免姿态被带偏。
        //
        // 关键：0.3~0.5 g 的重刹车只会让 |a| 偏离 1 g 约 0.04~0.12 g，
        // 之前 0.15 g 的门限根本不会关闭，加速度计把“刹车”误当成“上坡”，
        // 互补滤波再把这段重力投影从 ax 里扣掉，纵向 G 就几乎不动了。
        // 现在同时看 GPS 纵向加速度：只要在明显加速/刹车（>0.05 g），
        // 就完全不信加速度计姿态，避免运动加速度被当成坡度；只有匀速/
        // 准静态时才做慢速校正（权重 0.005，约 4 s 时间常数）。
        float acc_norm = sqrtf(ax_r * ax_r + ay_r * ay_r + az_r * az_r);
        acc_norm_lp += 0.02f * (acc_norm - acc_norm_lp);
        bool gps_quasi_static = fabsf(dt_session_long_accel_g()) <= 0.05f;
        bool accel_trusted =
            gps_quasi_static && fabsf(acc_norm_lp - 1.0f) <= 0.10f;
        if (!have_attitude) {
            roll = roll_acc;
            pitch = pitch_acc;
            have_attitude = true;
        } else if (!s_gyro_ok) {
            // 没有陀螺：姿态直接取加速度计，不拿零角速度做积分。
            roll = roll_acc;
            pitch = pitch_acc;
        } else if (accel_trusted) {
            // 准静态：陀螺积分为主，加速度计慢速校正。
            roll = 0.995f * (roll + gx * dt) + 0.005f * roll_acc;
            pitch = 0.995f * (pitch + gy * dt) + 0.005f * pitch_acc;
        } else {
            // 动态工况：加速度计含运动加速度，只保留陀螺积分。
            roll += gx * dt;
            pitch += gy * dt;
        }

        // ---- 面向 G-G 摩擦圆与 latg 的源头滤波 ----
        // 注意：姿态积分上面已用原始值；这里只滤上报/汇总用的 ax/ay/az/gz。
        float a_lp = lp_alpha(dt, IMU_LP_CUTOFF_HZ);
        if (!s_lp_init) {
            s_lp_ax = ax_r;
            s_lp_ay = ay_r;
            s_lp_az = az_r;
            s_lp_gx = gx;
            s_lp_gy = gy;
            s_lp_gz = gz;
            s_az_slow = az_r;
            s_bump_energy = 0;
            s_lp_init = true;
        } else {
            s_lp_ax += a_lp * (ax_r - s_lp_ax);
            s_lp_ay += a_lp * (ay_r - s_lp_ay);
            s_lp_az += a_lp * (az_r - s_lp_az);
            s_lp_gx += a_lp * (gx - s_lp_gx);
            s_lp_gy += a_lp * (gy - s_lp_gy);

            // 慢速基准近似“纯重力”，当前 az 与它的偏差即路面高频振动。
            float a_slow = lp_alpha(dt, IMU_BUMP_SLOW_CUTOFF_HZ);
            s_az_slow += a_slow * (az_r - s_az_slow);
            float hf = fabsf(az_r - s_az_slow);
            // 快升慢降：颠簸一来立刻识别，路面平顺后缓慢恢复。
            float k = hf > s_bump_energy ? 0.5f : 0.05f;
            s_bump_energy += k * (hf - s_bump_energy);

            // 颠簸越强，gz 的有效 alpha 越小（0.12~1 倍），
            // 让 latg 在烂路上更钝，摩擦圆不被单个冲击点拉飞。
            float bump = (s_bump_energy - IMU_BUMP_ENERGY_TRIG) /
                         (IMU_BUMP_ENERGY_FULL - IMU_BUMP_ENERGY_TRIG);
            if (bump < 0) bump = 0;
            if (bump > 1) bump = 1;
            float gz_alpha = a_lp * (1.0f - 0.88f * bump);
            s_lp_gz += gz_alpha * (gz - s_lp_gz);
        }

        dt_imu_sample_t sample = {
            .ax = s_lp_ax,
            .ay = s_lp_ay,
            .az = s_lp_az,
            .gx = s_lp_gx,
            .gy = s_lp_gy,
            .gz = s_lp_gz,
            .roll_deg = roll,
            .pitch_deg = pitch,
            .ts_us = now_us,
        };
        taskENTER_CRITICAL(&s_sample_mux);
        s_last_sample = sample;
        s_have_sample = true;
        taskEXIT_CRITICAL(&s_sample_mux);
        dt_session_on_imu(&sample);

#if DT_SERIAL_TELEMETRY
        // 首板联调：输出原始重力分量与角速度，静态时 |a| 应接近 1 g。
        if (now_us - last_log_us >= (int64_t)DT_SERIAL_TELEMETRY_MS * 1000) {
            last_log_us = now_us;
            ESP_LOGI(TAG,
                     "a=(%.2f,%.2f,%.2f)g |a|=%.2f gz=%.1fdps roll=%.1f "
                     "pitch=%.1f raw=(%d,%d,%d) h=%02X%02X%02X%02X%02X%02X",
                     ax_r, ay_r, az_r,
                     sqrtf(ax_r * ax_r + ay_r * ay_r + az_r * az_r), gz, roll,
                     pitch, ax_raw, ay_raw, az_raw, raw[0], raw[1], raw[2],
                     raw[3], raw[4], raw[5]);
        }
#endif

        vTaskDelay(pdMS_TO_TICKS(1000 / DT_IMU_HZ));
    }
}

bool dt_imu_start(void)
{
    log_miso_idle();

    // 恢复上次保存的安装标定；没有就按编译期 yaw 建立默认旋转。
    s_mount_flags = 0;
    uint32_t mount_flags = 0;
    if (dt_store_load_mount(s_mount_x, s_mount_z, &mount_flags) &&
        (mount_flags & MOUNT_FLAG_LEVEL) != 0) {
        s_mount_flags = mount_flags;
        ESP_LOGI(TAG, "已载入安装标定：%s",
                 (mount_flags & MOUNT_FLAG_FULL) ? "完整" : "仅水平面");
    }
    mount_rebuild_rotation();

    spi_bus_config_t bus = {
        .mosi_io_num = DT_IMU_SPI_MOSI,
        .miso_io_num = DT_IMU_SPI_MISO,
        .sclk_io_num = DT_IMU_SPI_SCK,
        .quadwp_io_num = -1,
        .quadhd_io_num = -1,
        .max_transfer_sz = 32,
    };

    esp_err_t err =
        spi_bus_initialize((spi_host_device_t)DT_IMU_SPI_HOST, &bus,
                           SPI_DMA_DISABLED);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "SPI 总线初始化失败 %s", esp_err_to_name(err));
        return false;
    }

    if (!gyro_reopen(5 * 1000 * 1000)) {
        ESP_LOGE(TAG, "陀螺仪设备注册失败");
        return false;
    }

    // 加速度计 SPI 相位不写死：Mode 3 与 Mode 0 各试一次，以 CHIP_ID +
    // 配置回读校验同时通过为准。0.7.1 之前的板卡在 Mode 0 下回读错位，
    // 采样值不可用（|a| 明显不是 1 g）。
    bool accel_ok = false;
    for (int attempt = 0; attempt < 2 && !accel_ok; attempt++) {
        int mode = attempt == 0 ? 3 : 0;
        if (!accel_reopen(mode)) {
            continue;
        }
        if (!accel_probe()) {
            continue;
        }
        if (accel_configure() == ESP_OK) {
            accel_ok = true;
            ESP_LOGI(TAG, "加速度计 SPI Mode %d 生效", mode);
        } else {
            ESP_LOGW(TAG, "加速度计 Mode %d 配置回读校验失败，换相位重试",
                     mode);
        }
    }
    if (!accel_ok) {
        ESP_LOGE(TAG, "加速度计两种 SPI 相位均失败，IMU 不可用");
        return false;
    }

    dump_accel_regs();

    if (gyro_probe()) {
        err = gyro_configure();
        if (err == ESP_OK) {
            calibrate_gyro(40, 50);
            s_gyro_ok = true;
        } else {
            ESP_LOGE(TAG, "陀螺仪配置失败 %s", esp_err_to_name(err));
        }
    }
    if (!s_gyro_ok) {
        // 只丢陀螺，不丢整个 IMU：G 值与姿态仍由加速度计提供。
        ESP_LOGW(TAG,
                 "陀螺暂不可用：继续用加速度计输出 G/姿态，每 %d s 后台重试",
                 GYRO_RETRY_MS / 1000);
        gyro_scan_cs_candidates();
    }

    s_ready = xTaskCreate(imu_task, "dt_imu", 4096, NULL, 4, NULL) == pdPASS;
    if (!s_ready) {
        ESP_LOGE(TAG, "IMU 采样任务创建失败");
        return false;
    }
    ESP_LOGI(TAG, "BMI088 采样已启动 %d Hz（加速度计 ±6 g%s）", DT_IMU_HZ,
             s_gyro_ok ? " + 陀螺 ±2000 dps" : "，陀螺等待恢复");
    return true;
}

bool dt_imu_ready(void)
{
    return s_ready;
}

bool dt_imu_gyro_ready(void)
{
    return s_gyro_ok;
}

bool dt_imu_read(dt_imu_sample_t *out)
{
    if (out == NULL) {
        return false;
    }
    bool have = false;
    taskENTER_CRITICAL(&s_sample_mux);
    if (s_have_sample) {
        *out = s_last_sample;
        have = true;
    }
    taskEXIT_CRITICAL(&s_sample_mux);
    return have;
}

bool dt_imu_calibrated(void)
{
    return s_calibrated;
}

dt_imu_mount_state_t dt_imu_mount_state(void)
{
    return s_mount_state;
}

const char *dt_imu_mount_state_name(void)
{
    switch (s_mount_state) {
    case DT_IMU_MOUNT_FULL:
        return "full";
    case DT_IMU_MOUNT_LEVEL:
        return "level";
    default:
        return "none";
    }
}

const char *dt_imu_mount_phase_name(void)
{
    switch (s_mount_phase) {
    case 1:
        return "level";
    case 2:
        return "dynamic";
    case 3:
        return "done";
    default:
        return "idle";
    }
}

void dt_imu_mount_cal_start(void)
{
    s_mount_request = 1;
}

void dt_imu_mount_cal_reset(void)
{
    s_mount_request = 2;
}
