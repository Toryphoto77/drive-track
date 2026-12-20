// DriveTrack 自研硬件配置文件。
//
// 硬件：DriveTrack PCB V4.6
//   主控 ESP32-S3-WROOM-1U-N16R8（16 MB Flash + 8 MB 八线 PSRAM）
//   GNSS u-blox NEO-M9N、IMU Bosch BMI088（SPI）、气压计 BMP388/390（I2C）
//   电源 IP5306 + TPS563201、microSD、USB-C（原生 USB-Serial-JTAG）
//
// 下面所有引脚号都取自 V4.6 的 PCB 网表（U1 焊盘号 → 网络名），
// 已与 ASSEMBLY-v4.6.txt 的 IO7/IO2/IO1 描述交叉核对，不要凭印象改。
#pragma once

// ---------------- 固件身份 ----------------
// 改功能就同时抬高版本号；App 按 build 判断是否需要升级。
// 0.7.0 / build 15：彻底移除 WiFi 热点与 HTTP 服务，设备管理（状态 / 圈速 /
// 定位频率 / 关机 / SD 回传）与固件升级全部改走 BLE 私有协议，手机全程
// 保持 4G/5G，密集人群里也不会因为热点互相干扰，随 1.8.5 App 发布。
// 0.7.1 / build 16：修复 BMI088 加速度计软复位后回落 I2C 接口、采样
// 恒为 0（陀螺有数、G 值恒 0）的问题。
// 0.7.2 / build 17：加速度计 SPI 相位改为 Mode 3 / Mode 0 实测择优。
// 0.7.1 在 Mode 0 下回读错位一个寄存器（写 0x40 读到 0x41），G 值
// 模长会明显偏离 1 g。
// 0.7.3 / build 18：本板 BMI088 的读结果滞后一笔事务，所有寄存器读
// 改为"连读两帧取第二帧"，修复回读校验失败与 G 值不可用。
// 0.7.4 / build 19：0.7.3 回读已通过，但静止时 |a| 约 5.27 g（陀螺与
// GPS 都证明设备没动）。本版只在启动时转储加速度计 0x00-0x7F 全寄存器
// 并读出温度，遥测行附加原始 int16 与 6 字节 hex，用于定位数据被放大
// 还是寻址/字节序错误。
// 0.7.5 / build 20：保留 0.7.4 的寄存器转储与 raw/hex 遥测；关闭 NMEA
// 透传（NDJSON 已含完整定位，双发会让 BLE 通知翻倍并导致 App 定位
// 重复计数）；NimBLE 日志降到 WARNING，避免每条 notify 刷 2 行日志把
// 115200 串口带宽打满。
// 0.7.6 / build 21：修复加速度计读取。BMI088 的 accel 端在地址字节后
// 固定需要一个 dummy 字节（陀螺不需要），之前两者共用只丢 1 字节的
// bus_read，导致 6 字节数据整体后移一格：|a| 5~6 g、温度 247 ℃、
// 寄存器 dump 错位。实测把字节流左移一格后 |a| 恰为 1.000 g。
// 0.7.7 / build 22：关键修复——ubx_send payload 限制从 20 扩到 50，让
// CFG-GNSS (36B) 真正发出去。之前一直被静默 drop，模块停留在单 GPS
// 模式，搜星上限约 12 颗；现在 GPS+BeiDou+Galileo 三模并发，城市开阔地
// 能收 25+ 颗。同时优化波特率探测顺序（115200 优先）、超时 1.2s→600ms、
// configure_module UBX 命令间 delay 减半。冷启动初始化从最坏 4.5s→~900ms。
// 0.7.8 / build 23：修复 0.7.7 升级后"室外 0 颗星"的回归——
//   1) CFG-GNSS 的 flags 第 4 字节误写成 0x01（保留位必须为 0），模块可能
//      拒绝整帧或按错误信号掩码配置，改为 0x00；
//   2) 每条配置命令都等 UBX-ACK/NAK 并打日志，配置是否生效不再靠猜；
//   3) 配置后 2.5s 内收不到 GGA 自动降速到 10 Hz 重试（25 Hz 多星座是
//      NEO-M9N 的极限，失败时先保可用）；
//   4) 轮询 UBX-MON-HW，打印天线状态（OK/SHORT/OPEN）、馈电与干扰度；
//   5) 加 NMEA 看门狗：8 秒收不到任何合法 NMEA 就重新探测波特率并重发
//      配置，避免开机时模块未就绪导致整段旅程"0 颗星"。
// 0.7.9 / build 24：把诊断日志做细，用来区分“配置没生效”和“天线/射频问题”：
//   - 轮询 UBX-MON-VER 打印模块型号与固件版本（辨别克隆模块）；
//   - 天线 CN0 统计按星座拆分（GPS/GLO/GAL/BDS），多模是否生效一目了然；
//   - MON-HW 超时放宽到 900ms。
// 0.7.10 / build 25：诊断收尾。
//   - 修正上一版 CN0 星座统计取字母的错误（NMEA 的 sys 是 talker 第二个
//     字母：GP→'P'、GL→'L'、GA→'A'、GB→'B'），上一版全落进“其他”；
//   - 开机把 CFG-GNSS 读回来打印每组 gnssId/启用/信号掩码，直接确认多模
//     配置是否真的生效（ACK 只代表收到，不代表生效）。
// 0.7.11 / build 26：去掉固件里的两处“自动降频”，输出频率完全交给用户
// 在 App 里切换（10/20/25 Hz）。25 Hz 下可见星少一些属于 M9N 处理余量
// 的取舍，赛道计时用 25 Hz、日常想多看几颗星手动切 10 Hz。只在完全收不
// 到 GGA 时告警，不再擅自改用户设置。
// 0.7.12 / build 27：横向 G 误报修复。
//   陀螺角速度存在单帧尖峰（过坎/路面接缝），而 latG = v×ω 会把 30~40 dps
//   的毛刺放大成 60 km/h 下的 1g 假峰值。现在 gz 先做 3 点中值 + 一阶低通，
//   超过 120 dps 视为非法样本，并在刷新横向峰值时打印对应的车速/角速度。
// 0.7.13 / build 28：电量与气压高度稳定性修复。
//   电量：板上无 fuel gauge，仍为 VBAT 电压估算；增加单轮 9 次中值 +
//   3 秒窗口三级中值 + 显示百分比限速，消除负载下陷导致的 50%→5%→0% 跳变。
//   气压：相对零点改为热机 2 秒后取 5 秒中值，窗口波动过大自动重采；
//   绝对高度基准（GPS 偏移）写入 NVS 跨开机沿用，GPS 冷启动需连续 3 次
//   满足精度才锁定，之后单步限幅 2 m，避免每次开机高度不同。
// 0.7.14 / build 29：时序与数据语义修复。
//   GPS：fixq 保持 NMEA GGA 语义（载波解提升为 4/5），解算维度新增 ft
//   （UBX fixType，2D/3D 不再混写）；卫星数优先用 NAV-PVT numSV；
//   NAV-PVT 增加 Fletcher 校验与 2 s 失效判定；PPS 上升沿 + NMEA 秒内
//   毫秒还原采样时标（无 PPS 回退收包时刻）；CFG-RATE 等 ACK 后再改档；
//   CFG-GNSS 通道按 M9N 24 通道分配 8/8/8；MON-HW 干扰度取正确偏移。
//   里程改用 Doppler 速度积分（按样本时标 dt），纵向 G 用平滑速度差分
//   再做 EMA；IMU 提到 50 Hz，动态时只积分陀螺，停车静止后补做零偏标定。
// 0.7.15 / build 30：纵向 G 被姿态滤波抵消的修复。
//   0.7.14 的 |a|-1g 门限是 0.15 g，重刹车（0.3~0.5 g）只会让模长偏离
//   0.04~0.12 g，门限不会关闭；加速度计把刹车误判成坡度，互补滤波再把
//   重力投影从 ax 扣掉，表现为“重刹车纵向 G 几乎不动”。现在增加 GPS
//   纵向加速度门控（>0.05 g 完全不做加速度计校正），模长门限收紧到
//   0.10 g 并做 1 s 平滑，校正权重降到 0.005（约 4 s 时间常数），
//   1~2 s 的刹车期间 pitch 基本不变，纵向 G 能完整保留。
// 0.7.16 / build 31：硬件 IMU 安装标定。
//   盒子在车里任意水平摆放时，纵向/横向 G 会随安装角度错位。新增
//   BLE 命令 imu-cal：先静止 2 s 求竖直轴，再直线加速 2 s，用 GPS
//   纵向加速度判断前进方向并求车头轴，得到 device→vehicle 旋转矩阵
//   并写入 NVS（跨开机沿用）。未标定时保持原来的编译期 yaw 行为。
// 0.7.17 / build 32：App 联调一致性与时间基准修复。
//   1) ack 回显请求 id（之前 start/stop/sync 回包没有 id，App 只能等超时）；
//   2) sess/sum 的会话序号字段由 id 改为 sid，避免和命令请求 id 撞号；
//   3) files 列表响应可能超过 1 KB，发送缓冲从 1 KB 扩到 4 KB，不再截断 JSON；
//   4) gps 帧新增逐样本 utc（RMC 日期 + 当前秒内毫秒），App 不再只能用
//      收包墙钟倒推采样时刻；
//   5) start 时若设备仍在上一场记录中，先结束旧场再新建文件，保证回传边界。
// 0.7.18 / build 33：设备端真实圈速。
//   App 开录前经 BLE `lap-line` 下发起终点 / 分段线（中心经纬度、行车
//   方向、判定半宽、最短圈时长），固件用自己的 GNSS 判过线并记圈；
//   `cmd laps` 返回圈号、圈速、过线 UTC 与分段用时，并在每圈完成时
//   写入当前 session 文件；caps 同步声明 lap-line。
// 0.7.20 / build 100：恢复 0.7.19 漏掉的 IMU 安装标定（imu-cal caps /
//   命令 / NVS 矩阵存取），同时保留 0.7.19 的 BMI088 5 Hz 源头低通与
//   颠簸自适应 gz 抑制；BLE OTA 空闲超时与 abort 一并保留。
// 0.7.21 / build 101：新增每秒 GPS 频率串口日志（GPS_HZ nmea/emit/target），
//   用于区分「模块输出不足 / 固件节流 / BLE 丢帧」三种瓶颈。仅诊断日志，
//   不改采样、SD 记录与 BLE 传输；出货可用 DT_GNSS_RATE_LOG=0 关掉。
// 0.7.22 / build 102：修复 GNSS 固件节流门限——旧代码用严格 50ms 周期，
//   模块帧抖动到 49.x ms 就被丢弃，20 Hz 档实测 emit 只有 13-14 Hz；
//   改为 20% 抖动容差后 emit≈nmea≈20 Hz。新增 RaceChrono DIY BLE 兼容
//   （0x1FF8 服务，GPS 0x0003/0x0004 + CAN 0x0001/0x0002），与 NUS 并存，
//   无订阅时零开销；GPS 数据复用同一帧，OBD 走标准 Mode01 应答帧。
#define DT_FW_VERSION "0.7.23"
#define DT_FW_BUILD 103
#define DT_DEVICE_MODEL "DT-BOX-1"
#define DT_BOARD_NAME "DriveTrack V4.6"

// ---------------- 设备名 ----------------
// BLE 广播名形如 DriveTrack-A1B2，后缀取 MAC 末两字节。
// 宏名沿用历史命名，避免影响其他编译单元。
#define DT_AP_SSID_PREFIX "DriveTrack"

// ---------------- 功能开关 ----------------
#define DT_ENABLE_GNSS 1
#define DT_ENABLE_IMU 1
// V4.6 板没有 CAN 收发器，也没有引出 TWAI 引脚，OBD/CAN 必须等下一版硬件。
// 代码保留在 dt_can.c，换板后把该项置 1 并填好下面的引脚即可。
#define DT_ENABLE_CAN 0
#define DT_ENABLE_BLE 1
#define DT_ENABLE_BARO 1
// NDJSON 已包含 fix/sats/lat/lon/alt/spd/cog/hdop/ts 全量字段，App 走私有
// 协议解析即可。NMEA 透传会让同一份定位在 BLE 上发两遍（GGA+RMC 各一条），
// 25 Hz 下通知量直接翻倍，还会造成 App 端定位重复计数，因此默认关闭。
#define DT_BLE_NMEA_PASSTHROUGH 0

// ---------------- GNSS（u-blox NEO-M9N，UART1） ----------------
// U2 pin20 TXD1（模块输出） → 网络 GPS_RX → U1 pad11(IO18)：ESP32 的接收脚；
// U2 pin21 RXD1（模块输入） → 网络 GPS_TX → U1 pad10(IO17)：ESP32 的发送脚。
// 注意：网络名 GPS_TX 指的是模块侧信号，不要按名字直接当 ESP32 的 TX。
#define DT_GNSS_UART_PORT 1
#define DT_GNSS_TX_GPIO 17
#define DT_GNSS_RX_GPIO 18
// PPS 秒脉冲，U1 pad4(IO4)。只记录上升沿时刻，用来重建 GPS 采样时标，
// 不做系统授时。
#define DT_GNSS_PPS_GPIO 4
#define DT_GNSS_BUF_SIZE 4096
// 默认输出间隔（毫秒）。运行时支持 10 / 20 / 25 Hz，最高 25 Hz 对应 40 ms。
#define DT_GNSS_EMIT_MS 40
// NEO-M9N 硬件最高 25 Hz，启动与掉电恢复均默认使用最高档。
#define DT_GNSS_TARGET_HZ 25

// ---------------- 天线诊断（GSV / C/N0） ----------------
// 周期性打开 NMEA GSV，解析每颗星的载噪比并打到串口，用来判断天线、
// 馈线、接头和供电是否正常。GSV 只在导航解算周期输出，25 Hz 下打开会
// 瞬间灌满 38400 bps 的串口（GGA/RMC 也会跟着丢），所以诊断窗口内临时
// 把导航频率降到 1 Hz，采完立刻恢复 App 设置的档位。
// 录制期间不做诊断，避免打断 25 Hz 记录的连续性。
#define DT_GNSS_DIAG_ENABLE 1
#define DT_GNSS_DIAG_PERIOD_S 30   // 两次诊断的间隔
#define DT_GNSS_DIAG_FIRST_S 10    // 开机后第一次诊断前的等待
#define DT_GNSS_DIAG_WINDOW_MS 2500  // 单次采集窗口（1 Hz 下覆盖两轮 GSV）
#define DT_GNSS_DIAG_MAX_SATS 64     // 去重后的卫星上限
#define DT_GNSS_DIAG_STRONG 8        // 串口打印最强的几颗

// ---------------- IMU（Bosch BMI088，SPI2） ----------------
// 加速度计与陀螺仪共用一组 SPI，各自一个片选：
//   IMU_SCK  U1 pad22(IO14) / IMU_MOSI pad8(IO15) / IMU_MISO pad9(IO16)
//   IMU_CS1  pad18(IO10) 加速度计 / IMU_CS2 pad19(IO11) 陀螺仪
//   IMU_INT1 pad5(IO5) / IMU_INT3 pad6(IO6)，当前用轮询，不用中断
// ESP32-S3 上 SPI2_HOST=1、SPI3_HOST=2（见 hal/spi_types.h）。
// microSD 走 SPI3，IMU 必须走 SPI2，否则两条外设抢同一条 SPI 总线，
// 后初始化的一方 spi_bus_initialize 会返回 ESP_ERR_INVALID_STATE。
#define DT_IMU_SPI_HOST 1
#define DT_IMU_SPI_SCK 14
#define DT_IMU_SPI_MOSI 15
#define DT_IMU_SPI_MISO 16
#define DT_IMU_CS_ACCEL 10
#define DT_IMU_CS_GYRO 11
#define DT_IMU_INT_ACCEL 5
#define DT_IMU_INT_GYRO 6
#define DT_IMU_HZ 50
// 板子装进外壳后若有 90°/180° 旋转，用这个角度把坐标系转正。
// 仅在没有做 App 安装标定（imu-cal）时生效；标定后旋转矩阵优先。
// 安装标识规范（PCB 丝印 + 外壳都要标，防呆装配）：
//   TOP   = 传感器 +Z 面（BMI088 的 Z 轴朝向的盖面），装车时朝上；
//   FRONT = 传感器 +X 端，装车时朝车头。
// 装反/侧装时纵向 G 与横滚方向都会错，靠 imu-cal 虽然能纠正，但标识
// 仍应做对，避免装配与售后判断混乱。
#define DT_IMU_MOUNT_YAW_DEG 0

// ---------------- 气压计（BMP390，I2C） ----------------
// U4 pin5 SDO 接 +3V3，所以 I2C 地址是 0x77。
#define DT_BARO_SDA_GPIO 8
#define DT_BARO_SCL_GPIO 9
#define DT_BARO_SCL_HZ 400000
#define DT_BARO_ADDR 0x77
// 采样与上报频率。10 Hz 才能给 ESKF 的垂直通道提供足够的高差/坡度分辨率；
// BMP390 本身可到 50 Hz，10 Hz 不会刷爆串口和蓝牙。
#define DT_BARO_HZ 10

// ---------------- microSD（SPI3 + FATFS） ----------------
// 0.4.0 起：开机先挂 SD，挂上就用 SD 存会话缓存，挂不上自动回落片内 SPIFFS。
#define DT_SD_CS_GPIO 12
#define DT_SD_CD_GPIO 13
#define DT_SD_SCK_GPIO 38
#define DT_SD_MOSI_GPIO 39
#define DT_SD_MISO_GPIO 40
#define DT_SD_MOUNT_POINT "/sdcard"
#define DT_SD_FILE DT_SD_MOUNT_POINT "/session.ndjson"

// ---------------- 电源与指示灯 ----------------
// VBAT 经 R30/R31 各 100k 分压为 VBAT_DIV，接 U1 pad39(IO1)=ADC1_CH0。
#define DT_BAT_ADC_GPIO 1
#define DT_BAT_DIVIDER 2.0f
// 5mm 状态灯：IO7 高电平 → R25 → Q2 → 灯亮。
#define DT_LED_STAT_GPIO 7
// 第 4 颗电量灯由 IO2 高电平点亮（前三颗由 IP5306 驱动）。
#define DT_LED_BATT4_GPIO 2
// 低于这个电压点亮第 4 颗灯，作为"该充电了"的提示。
#define DT_BAT_LOW_MV 3500

// ---------------- CAN / OBD（V4.6 无收发器，占位） ----------------
// 注意：V4.6 上 IO21 是 DUMMY_EN 网络、IO47 是 NC（Pad24 空脚）。
// 下面两个值只是占位，换板时必须按新板网表重新核对，不要直接沿用。
#define DT_CAN_TX_GPIO 21
#define DT_CAN_RX_GPIO 47
#define DT_CAN_BITRATE_KBPS 500
#define DT_OBD_REQUEST_ID 0x7DF
#define DT_OBD_POLL_MS 200

// ---------------- 首板联调串口输出 ----------------
// 每隔一段时间把 GNSS/IMU 的关键值打到串口，tools/verify_board.ps1 靠它判断
// 传感器是否真的在出数。出货固件可以置 0 关掉。
#define DT_SERIAL_TELEMETRY 1
#define DT_SERIAL_TELEMETRY_MS 5000

// 每秒打印一次真实 GPS 频率到串口，用于区分三种瓶颈：
//   nmea = 模块吐给 ESP32 的 GGA 帧数/秒（判断 NEO-M9N 是否跑满）
//   emit = 固件节流后真正上报会话的帧数/秒（判断固件是否丢帧）
//   App 侧 hz 若明显低于 emit，则是 BLE 链路丢帧。
// 只在插 USB 看串口排查时用；出货固件可置 0 关掉，不影响记录与传输。
#define DT_GNSS_RATE_LOG 1

// ---------------- 本地缓存 ----------------
#define DT_STORE_MOUNT_POINT "/store"
#define DT_STORE_FILE DT_STORE_MOUNT_POINT "/session.ndjson"
#define DT_STORE_NVS_NAMESPACE "dtbox"
