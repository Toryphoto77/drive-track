// RaceChrono DIY 0x1FF8 服务的数据编码层。参考官方 aollin/racechrono-ble-diy-device：
//   GPS main 0x0003：20 字节，大端，含 3 bit sync + 21 bit 秒内时间；
//   GPS time 0x0004：3 字节，大端，含同一 sync + 21 bit 日期小时；
//   CAN main 0x0001：前 4 字节小端 PID，后 1-16 字节载荷。
// 只在有 App 订阅对应特征时才编码 + notify；无订阅时一行布尔判断即返回。
#include "dt_racechrono.h"

#include <math.h>
#include <string.h>
#include <time.h>

#include "esp_log.h"

#include "dt_ble.h"
#include "dt_config.h"

static const char *TAG = "dt_racechrono";

// sync bits 每次 0x0004（日期+小时）变化时 +1，两个特征共用同一个值。
static uint8_t s_sync;
static uint32_t s_last_date_hour = 0xFFFFFFFFu;
static bool s_has_date_hour;

void dt_racechrono_init(void)
{
    s_sync = 0;
    s_last_date_hour = 0xFFFFFFFFu;
    s_has_date_hour = false;
    ESP_LOGI(TAG, "RaceChrono DIY 0x1FF8 已就绪（GPS 0x0003/0004 + CAN 0x0001/0002）");
}

static void put_u16be(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v >> 8);
    p[1] = (uint8_t)v;
}

static void put_u32be(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

// RaceChrono 的 fix quality 是 2 bit：0=无定位 1=2D/3D 2=DGPS 3=RTK。
static uint8_t map_fix_quality(const dt_gps_sample_t *s)
{
    if (!s->fix) {
        return 0;
    }
    if (s->carr_soln >= 1) {
        return 3;  // RTK float / fixed 都算 RTK
    }
    if (s->fix_quality >= 2 && s->fix_quality <= 3) {
        return 2;  // DGPS / SBAS
    }
    return 1;
}

void dt_racechrono_on_gps(const dt_gps_sample_t *sample)
{
    if (sample == NULL || !dt_ble_rc_gps_subscribed()) {
        return;
    }

    // ---- 0x0004：日期 + 小时（21 bit），同时推进 sync ----
    struct tm utc;
    memset(&utc, 0, sizeof(utc));
    if (sample->utc_ms > 0) {
        time_t sec = (time_t)(sample->utc_ms / 1000);
        gmtime_r(&sec, &utc);
    }
    // (year-2000)*8928 + (month-1)*744 + (day-1)*24 + hour
    uint32_t year = (uint32_t)(utc.tm_year + 1900);
    if (year < 2000) {
        year = 2000;
    }
    uint32_t date_hour =
        (year - 2000) * 8928u +
        (uint32_t)utc.tm_mon * 744u +
        (uint32_t)(utc.tm_mday - 1) * 24u +
        (uint32_t)utc.tm_hour;

    if (!s_has_date_hour || date_hour != s_last_date_hour) {
        s_sync = (uint8_t)((s_sync + 1) & 0x07);
        s_last_date_hour = date_hour;
        s_has_date_hour = true;
    }

    uint8_t time3[3];
    uint32_t tv = ((uint32_t)s_sync << 21) | (date_hour & 0x1FFFFFu);
    time3[0] = (uint8_t)(tv >> 16);
    time3[1] = (uint8_t)(tv >> 8);
    time3[2] = (uint8_t)tv;

    // ---- 0x0003：GPS main 20 字节 ----
    uint8_t main20[20];
    memset(main20, 0, sizeof(main20));

    // byte 0-2：sync(3) + 小时内时间(21) = min*30000 + sec*500 + ms/2
    long ms = sample->utc_ms > 0 ? (sample->utc_ms % 1000) : 0;
    uint32_t in_hour = (uint32_t)utc.tm_min * 30000u +
                       (uint32_t)utc.tm_sec * 500u +
                       (uint32_t)(ms / 2);
    uint32_t fv = ((uint32_t)s_sync << 21) | (in_hour & 0x1FFFFFu);
    main20[0] = (uint8_t)(fv >> 16);
    main20[1] = (uint8_t)(fv >> 8);
    main20[2] = (uint8_t)fv;

    // byte 3：fix quality(2) + 锁定星数(6)，0x3F 表示无效
    uint8_t sats = sample->sats;
    if (sats > 62) {
        sats = 62;
    }
    main20[3] = (uint8_t)((map_fix_quality(sample) << 6) | (sats & 0x3Fu));

    // byte 4-7 / 8-11：纬度 / 经度，度 * 1e7，有符号补码
    if (sample->fix) {
        int32_t lat = (int32_t)lround(sample->lat * 10000000.0);
        int32_t lon = (int32_t)lround(sample->lon * 10000000.0);
        put_u32be(main20 + 4, (uint32_t)lat);
        put_u32be(main20 + 8, (uint32_t)lon);
    } else {
        put_u32be(main20 + 4, 0x7FFFFFFFu);
        put_u32be(main20 + 8, 0x7FFFFFFFu);
    }

    // byte 12-13：高度。细档 0.1m 覆盖 -500..2776.7m，超出切粗档 1m。
    if (!sample->fix) {
        put_u16be(main20 + 12, 0xFFFF);
    } else {
        double alt = (double)sample->alt_m + 500.0;
        int32_t fine = (int32_t)lround(alt * 10.0);
        uint16_t av;
        if (fine >= 0 && fine <= 0x7FFF) {
            av = (uint16_t)fine;
        } else {
            int32_t coarse = (int32_t)lround(alt);
            if (coarse > 32767) {
                coarse = 32767;
            } else if (coarse < -32768) {
                coarse = -32768;
            }
            av = (uint16_t)((uint16_t)coarse & 0x7FFFu) | 0x8000u;
        }
        put_u16be(main20 + 12, av);
    }

    // byte 14-15：速度。细档 0.01km/h 覆盖 0..327.67，超出切粗档 0.1km/h。
    if (!sample->fix) {
        put_u16be(main20 + 14, 0xFFFF);
    } else {
        double kph = sample->speed_kph < 0 ? 0 : (double)sample->speed_kph;
        int32_t fine = (int32_t)lround(kph * 100.0);
        uint16_t sv;
        if (fine <= 0x7FFF) {
            sv = (uint16_t)(fine < 0 ? 0 : fine);
        } else {
            int32_t coarse = (int32_t)lround(kph * 10.0);
            if (coarse > 32767) {
                coarse = 32767;
            }
            sv = (uint16_t)((uint16_t)coarse & 0x7FFFu) | 0x8000u;
        }
        put_u16be(main20 + 14, sv);
    }

    // byte 16-17：航向 度*100；0xFFFF 无效
    if (sample->fix && sample->course_deg >= 0 && sample->course_deg < 360) {
        uint16_t bearing = (uint16_t)lround(sample->course_deg * 100.0);
        if (bearing == 0xFFFF) {
            bearing = 0xFFFE;
        }
        put_u16be(main20 + 16, bearing);
    } else {
        put_u16be(main20 + 16, 0xFFFF);
    }

    // byte 18：HDOP*10；byte 19：VDOP*10（固件没有 VDOP 源，标无效）
    if (sample->hdop > 0 && sample->hdop < 25.5f) {
        main20[18] = (uint8_t)lround(sample->hdop * 10.0f);
    } else {
        main20[18] = 0xFF;
    }
    main20[19] = 0xFF;

    dt_ble_rc_notify_gps(main20, time3);
}

// 把已解析的 OBD 值按标准 Mode 01 应答帧发到 0x0001：PID 用小端 0x7E8，
// 载荷 [0x41, pid, A, B]，App 里用现成的 OBD equation 就能解。
// V4.6 无 CAN 收发器，本函数当前不会被调用；换板打开 DT_ENABLE_CAN 即生效。
static void send_obd_frame(uint8_t pid, uint8_t a, uint8_t b)
{
    uint8_t payload[4] = {0x41, pid, a, b};
    dt_ble_rc_notify_can(0x000007E8u, payload, sizeof(payload));
}

void dt_racechrono_on_obd(const dt_obd_sample_t *sample)
{
    if (sample == NULL || !dt_ble_rc_can_subscribed()) {
        return;
    }

    if (sample->has_rpm) {
        uint16_t rpm4 = (uint16_t)lroundf(sample->rpm * 4.0f);
        send_obd_frame(0x0C, (uint8_t)(rpm4 >> 8), (uint8_t)rpm4);
    }
    if (sample->has_speed) {
        uint8_t spd = (uint8_t)lroundf(sample->speed_kph);
        send_obd_frame(0x0D, spd, 0);
    }
    if (sample->has_coolant) {
        int16_t cool = (int16_t)lroundf(sample->coolant_c) + 40;
        if (cool < 0) {
            cool = 0;
        } else if (cool > 255) {
            cool = 255;
        }
        send_obd_frame(0x05, (uint8_t)cool, 0);
    }
    if (sample->has_throttle) {
        uint8_t thr = (uint8_t)lroundf(sample->throttle_pct * 255.0f / 100.0f);
        send_obd_frame(0x11, thr, 0);
    }
}
