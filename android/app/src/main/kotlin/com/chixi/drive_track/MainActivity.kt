package com.chixi.drive_track

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.pm.ServiceInfo
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.location.GnssStatus
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.media.AudioManager
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Bundle
import android.os.PatternMatcher
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.WindowManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.View
import android.widget.VideoView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject
import java.util.UUID

// 记录中的前台服务：
// - 用户主动结束记录时由 Dart 调 stopForeground → stopSelf，通知消失。
// - Activity 被划掉 / 配置外销毁时：不要停本服务；本服务自己持有
//   LocationListener，把 GPS 追加写入 filesDir/recording_native_points.ndjson，
//   下次启动由 Dart 草稿逻辑与 Flutter 草稿合并恢复。
// - START_STICKY：系统因内存杀掉进程后会重建本服务并继续采点
//  （没有 Dart 引擎时只能采手机 GPS，G/OBD/外接蓝牙点无法延续——
//   真机仍须验证；强制停止 App 时系统不会重建，只能靠已落盘草稿）。
// - 强制停止 / 用户从系统设置强停：服务与草稿都停，下次启动提示恢复。
class TrackService : Service(), LocationListener {
    companion object {
        @Volatile var recordingActive: Boolean = false
        @Volatile var videoRecordingActive: Boolean = false
        @Volatile var videoStartedAtMs: Long = 0L
        @Volatile private var runningInstance: TrackService? = null
        const val NATIVE_POINTS_FILE = "recording_native_points.ndjson"
        private const val CHANNEL_ID = "drivetrack_recording"
        private const val PREF = "track_service"
        private const val PREF_RECORDING = "recording_active"
        // 原生采点文件上限：1Hz 约 200B/点，8MB 足够 10 小时以上；
        // 超出后只保留最近 2MB，防止长期不结束把存储写满。
        private const val MAX_POINTS_BYTES = 8L * 1024 * 1024
        private const val KEEP_POINTS_BYTES = 2L * 1024 * 1024

        /** 相机链路只在真实开始/停止时调用，通知不跟随开关预先亮起。 */
        fun updateVideoRecordingState(context: Context, active: Boolean) {
            if (active && !videoRecordingActive) {
                videoStartedAtMs = System.currentTimeMillis()
            }
            if (!active) videoStartedAtMs = 0L
            videoRecordingActive = active
            runningInstance?.refreshNotification()
        }
    }

    private var locationManager: LocationManager? = null
    // 定位写盘放单线程队列：onLocationChanged 跑在主线程，每秒同步
    // appendText 会在磁盘慢 / 存储紧张时卡 UI（甚至 ANR）。
    private val ioExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()

    private fun setRecordingFlag(active: Boolean) {
        try {
            getSharedPreferences(PREF, Context.MODE_PRIVATE).edit()
                .putBoolean(PREF_RECORDING, active).apply()
        } catch (_: Exception) {}
    }

    private fun isRecordingFlag(): Boolean = try {
        getSharedPreferences(PREF, Context.MODE_PRIVATE).getBoolean(PREF_RECORDING, false)
    } catch (_: Exception) {
        false
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val ch = NotificationChannel(
            CHANNEL_ID, "驰迹记录", NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            setShowBadge(false)
            enableVibration(false)
            enableLights(false)
            setSound(null, null)
        }
        nm.createNotificationChannel(ch)
    }

    private fun buildNotification(): Notification {
        ensureNotificationChannel()
        val pi = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(
                if (videoRecordingActive) "● REC · 驰迹视频记录中" else "驰迹记录中"
            )
            .setContentText(
                if (videoRecordingActive) "轨迹与视频正在记录 · 强停可能中断，未完成行程可恢复"
                else "轨迹正在记录 · 强停可能中断，未完成行程可恢复"
            )
            .setSmallIcon(
                if (videoRecordingActive) android.R.drawable.ic_media_play
                else android.R.drawable.ic_dialog_info
            )
            .setContentIntent(pi)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setWhen(if (videoRecordingActive) videoStartedAtMs else 0L)
            .setShowWhen(videoRecordingActive)
            .setUsesChronometer(videoRecordingActive)
            .build()
    }

    private fun refreshNotification() {
        if (!recordingActive) return
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(1, buildNotification())
        } catch (e: Exception) {
            CrashLogger.log("TrackService.refreshNotification", e)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // START_STICKY 被系统重建（intent == null）且录制标志已清掉时，
        // 说明上一次记录已结束（或 Dart 启动失败后清理过），不应再撑
        // 一个「通知栏记录中但没有任何数据」的幽灵前台服务。
        if (intent == null && !isRecordingFlag()) {
            stopSelf()
            return START_NOT_STICKY
        }
        val n: Notification
        try {
            n = buildNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                var serviceType = ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && videoRecordingActive) {
                    serviceType = serviceType or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
                }
                startForeground(1, n, serviceType)
            } else {
                startForeground(1, n)
            }
        } catch (e: Exception) {
            // Android 12+ 后台启动 / Android 14+ 缺定位型 FGS 权限都会
            // 在这里抛异常；服务内抛出的异常若不管同样是 FATAL。
            CrashLogger.log("TrackService.startForeground", e)
            // Android 16(targetSdk 36)：app 处于后台或无豁免时，带 location
            // type 的 startForeground 会抛 SecurityException。降级为不带 type
            // 的普通前台服务再试一次——通知仍在、录制不中断，定位靠已授予的
            // 普通权限照常采集，只是放弃"声明为定位型 FGS"这一层优先级。
            val fallbackOk = try {
                startForeground(1, buildNotification())
                true
            } catch (e2: Exception) {
                CrashLogger.log("TrackService.startForeground.fallback", e2)
                false
            }
            if (!fallbackOk) {
                recordingActive = false
                setRecordingFlag(false)
                stopSelf()
                return START_NOT_STICKY
            }
        }
        recordingActive = true
        runningInstance = this
        setRecordingFlag(true)
        if (!startServiceLocation()) {
            // 没有定位权限时服务活着也采不到点，直接自停并清标志，
            // 由 Dart 侧给用户「权限缺失」的明确提示。
            CrashLogger.append("TrackService: location permission missing, stopSelf")
            recordingActive = false
            setRecordingFlag(false)
            stopSelf()
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    override fun onDestroy() {
        recordingActive = false
        videoRecordingActive = false
        videoStartedAtMs = 0L
        if (runningInstance === this) runningInstance = null
        setRecordingFlag(false)
        stopServiceLocation()
        try {
            ioExecutor.shutdown()
        } catch (_: Exception) {}
        super.onDestroy()
    }

    /** @return 是否成功登记定位监听（无权限 / 无 provider 时为 false）。 */
    private fun startServiceLocation(): Boolean {
        if (locationManager != null) return true
        val fine = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION)
        if (fine != PackageManager.PERMISSION_GRANTED) return false
        val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        locationManager = lm
        try {
            lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, this, Looper.getMainLooper())
        } catch (_: Exception) {}
        try {
            lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 2000L, 0f, this, Looper.getMainLooper())
        } catch (_: Exception) {}
        return true
    }

    private fun stopServiceLocation() {
        try { locationManager?.removeUpdates(this) } catch (_: Exception) {}
        locationManager = null
    }

    override fun onLocationChanged(location: Location) {
        // 精简 NDJSON：够恢复轨迹即可；G/姿态仍依赖 Flutter 草稿。
        // 用 JSONObject 拼行，避免手写转义在脚本改写时被吃掉。
        val line = try {
            val o = JSONObject()
            o.put("t", location.time)
            o.put("lat", location.latitude)
            o.put("lon", location.longitude)
            o.put("alt", if (location.hasAltitude()) location.altitude else 0.0)
            o.put("v", if (location.hasSpeed()) location.speed.toDouble() else 0.0)
            o.put("brg", if (location.hasBearing()) location.bearing.toDouble() else 0.0)
            o.put("hAcc", if (location.hasAccuracy()) location.accuracy.toDouble() else 999.0)
            o.put("vAcc", 0)
            o.put("sAcc", 0)
            o.put("prov", location.provider ?: "gps")
            o.put("lg", 0); o.put("tg", 0); o.put("vg", 0)
            o.put("pitch", 0); o.put("roll", 0); o.put("hdg", 0); o.put("hpa", 0)
            o.put("cal", false)
            o.put("altOk", location.hasAltitude())
            o.put("locSrc", "native_service")
            o.toString()
        } catch (e: Exception) {
            CrashLogger.log("TrackService.buildPoint", e)
            return
        }
        try {
            ioExecutor.execute { appendPoint(line) }
        } catch (e: Exception) {
            // executor 已 shutdown（服务正在销毁），丢掉这一条即可。
            CrashLogger.log("TrackService.ioExecutor", e)
        }
    }

    private fun appendPoint(line: String) {
        try {
            val f = File(filesDir, NATIVE_POINTS_FILE)
            if (f.length() >= MAX_POINTS_BYTES) {
                val bytes = f.readBytes()
                val from = (bytes.size - KEEP_POINTS_BYTES).coerceAtLeast(0L).toInt()
                var start = from
                // 从裁剪点找到下一个换行，避免留下半行 JSON。
                while (start < bytes.size && bytes[start].toInt() != '\n'.code) start++
                if (start < bytes.size) start++
                f.writeBytes(bytes.copyOfRange(start, bytes.size))
            }
            f.appendText(line + "\n")
        } catch (e: Exception) {
            CrashLogger.log("TrackService.appendPoint", e)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    override fun onProviderEnabled(provider: String) {}
    override fun onProviderDisabled(provider: String) {}
}

class MainActivity : FlutterActivity(), SensorEventListener, LocationListener {
    private var locSink: EventChannel.EventSink? = null
    private var senSink: EventChannel.EventSink? = null
    private var bleDevSink: EventChannel.EventSink? = null
    private var bleDataSink: EventChannel.EventSink? = null
    private var btGpsDevSink: EventChannel.EventSink? = null
    // 外置蓝牙 GPS 原生管理（SPP + 经典发现 + 无过滤 BLE 扫描），
    // 惰性创建：stopBleScan 里只停已有实例，绝不因此新建。
    private var btGpsManager: BtGpsManager? = null
    // Flutter 的 EventSink / MethodChannel.Result 只能在主线程调用
    // （FlutterJNI.ensureRunningOnMainThread 会抛 RuntimeException）。
    // SPP / OBD 读线程与 GATT binder 回调都不在主线程，统一经此转发。
    private val mainHandler = Handler(Looper.getMainLooper())
    private fun emitOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else mainHandler.post(block)
    }
    private fun btGps(): BtGpsManager {
        if (btGpsManager == null) {
            btGpsManager = BtGpsManager(
                this,
                { map -> emitOnMain { bleDataSink?.success(map) } },
                { map -> emitOnMain { btGpsDevSink?.success(map) } },
            )
            // 让扫描知道是否已有 BLE 链路在跑：有则降级扫描模式，
            // 避免 LOW_LATENCY 抢时隙把已连接的相机/硬件挤掉。
            btGpsManager!!.hostBusy = { gatt != null || cameraGatt != null }
        }
        return btGpsManager!!
    }
    // OBD（ELM327）原生管理（SPP，独立 socket，可与 GPS SPP 共存），
    // 惰性创建，模式与 btGps() 相同。
    private var obdSink: EventChannel.EventSink? = null
    private var obdManager: ObdManager? = null
    private fun obd(): ObdManager {
        if (obdManager == null) {
            obdManager = ObdManager(
                this,
                { map -> emitOnMain { obdSink?.success(map) } },
            )
        }
        return obdManager!!
    }
    // 分步授权：每个 step 一个 requestCode，结果按 code 存 map 分发，杜绝单一
    // pendingPermResult 被后一次请求覆盖丢结果。旧 1001 保留给 foreground 一步。
    private val pendingPermResults = mutableMapOf<Int, MethodChannel.Result>()
    private val permStepByCode = mapOf(1001 to "foreground", 1002 to "extras", 1003 to "background", 1004 to "camera", 1005 to "microphone", 1006 to "media")
    // v0.1.3 通用 BLE：带服务过滤的扫描 + 通用读写订阅（单 GATT，一次一台）。
    private var scanServiceFilter: List<String>? = null
    private var pendingReadResult: MethodChannel.Result? = null
    private var pendingReadUuid: String? = null
    private var pendingRssiResult: MethodChannel.Result? = null
    // GATT 写必须等 onCharacteristicWrite 回调再回 MethodChannel：Android 同一
    // 连接同时只允许一笔 writeCharacteristic，提前返回会让 OTA 下一帧拿到
    // false（App 侧表现为 “Bad state: 固件数据写入失败”）。
    private var pendingWriteResult: MethodChannel.Result? = null
    private var pendingWriteUuid: String? = null

    companion object {
        private const val SECURE_KEY_ALIAS = "drivetrack_secure_v1"

        // 签名白名单：release（DriveTrack 专属密钥）与本机 debug。
        // release SHA-256 = 5ba8fb8fdb0cd7bfe9058c550e5d1f80f1fe7bb17b6a82079a5021e7b7cd6114
        // debug  SHA-256 = 44fa2ac13c3c1a5b8c7e312571c235e456bdc8cc2712730b228ce4bf316
        // 换签名密钥时必须同步更新这里，否则 integrity 校验会判定为不可信。
        private val TRUSTED_SIGNATURES = setOf(
            "5ba8fb8fdb0cd7bfe9058c550e5d1f80f1fe7bb17b6a82079a5021e7b7cd6114",
            "44fa2ac13c3c1a5b8c7e312571c235e456bdc8cc2712730b228ce4bf316",
        )
    }

    // 云端会话等敏感小数据的安全存储：AES/GCM 密钥由 Android Keystore
    // 保管，密文与 IV 写私有 SharedPreferences。Dart 侧只走 MethodChannel，
    // 不落明文文件；原生缺实现会导致 session 每次启动都丢失。
    private val securePrefs by lazy {
        getSharedPreferences("drivetrack_secure", Context.MODE_PRIVATE)
    }

    private fun secureKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore")
        ks.load(null as java.security.KeyStore.LoadStoreParameter?)
        (ks.getKey(SECURE_KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(
            SECURE_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore",
        )
        generator.init(spec)
        return generator.generateKey()
    }

    private fun secureWriteValue(key: String, value: String): Boolean {
        if (key.isEmpty()) return false
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, secureKey())
            val iv = cipher.iv
            val cipherText = cipher.doFinal(value.toByteArray(StandardCharsets.UTF_8))
            val packed = Base64.encodeToString(iv, Base64.NO_WRAP) + "." +
                Base64.encodeToString(cipherText, Base64.NO_WRAP)
            securePrefs.edit().putString(key, packed).apply()
            true
        } catch (e: Exception) {
            CrashLogger.log("secureWrite", e)
            false
        }
    }

    private fun secureReadValue(key: String): String? {
        if (key.isEmpty()) return null
        val packed = securePrefs.getString(key, null) ?: return null
        val sep = packed.indexOf('.')
        if (sep <= 0) return null
        return try {
            val iv = Base64.decode(packed.substring(0, sep), Base64.NO_WRAP)
            val cipherText = Base64.decode(packed.substring(sep + 1), Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                secureKey(),
                GCMParameterSpec(128, iv),
            )
            String(cipher.doFinal(cipherText), StandardCharsets.UTF_8)
        } catch (e: Exception) {
            CrashLogger.log("secureRead", e)
            null
        }
    }

    private fun secureDeleteValue(key: String) {
        if (key.isEmpty()) return
        try {
            securePrefs.edit().remove(key).apply()
        } catch (e: Exception) {
            CrashLogger.log("secureDelete", e)
        }
    }

    // ---- 应用完整性 / 运行环境检测（v1.9.0 安全加固）----
    // 设计原则：检测只上报、不私自杀进程。是否阻断由 Dart 侧决定，
    // 避免误判（如部分定制 ROM 自带 su 路径）导致用户完全打不开 App。

    /** 当前签名证书 SHA-256，小写十六进制。 */
    private fun currentSignatureSha256(): String? {
        return try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.GET_SIGNING_CERTIFICATES,
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
            }
            val signs: Array<out Signature> =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    info.signingInfo?.apkContentsSigners ?: emptyArray()
                } else {
                    @Suppress("DEPRECATION")
                    info.signatures ?: emptyArray()
                }
            if (signs.isEmpty()) return null
            val md = MessageDigest.getInstance("SHA-256")
            signs.joinToString("") { sig ->
                md.digest(sig.toByteArray()).joinToString("") { b ->
                    "%02x".format(b.toInt() and 0xff)
                }
            }
        } catch (e: Exception) {
            CrashLogger.log("signature", e)
            null
        }
    }

    /** 签名是否被信任：release 与 debug 两个指纹都在白名单内。 */
    private fun isSignatureTrusted(): Boolean {
        val digest = currentSignatureSha256()?.lowercase() ?: return false
        return digest in TRUSTED_SIGNATURES
    }

    /** Root 检测：多重信号，任一命中即视为已 root。 */
    private fun isDeviceRooted(): Boolean {
        val suPaths = arrayOf(
            "/system/app/Superuser.apk", "/system/bin/su", "/system/xbin/su",
            "/sbin/su", "/su/bin/su", "/data/local/bin/su", "/data/local/xbin/su",
            "/data/su", "/vendor/bin/su", "/magisk/.core/bin/su",
        )
        if (suPaths.any { File(it).exists() }) return true
        val rootApps = arrayOf(
            "com.noshufou.android.su", "com.thirdparty.superuser",
            "eu.chainfire.supersu", "com.topjohnwu.magisk", "io.tarun.root",
        )
        if (rootApps.any { hasPackage(it) }) return true
        return try {
            val tags = android.os.Build.TAGS ?: ""
            tags.contains("test-keys")
        } catch (e: Exception) {
            false
        }
    }

    private fun hasPackage(pkg: String): Boolean = try {
        @Suppress("DEPRECATION")
        packageManager.getPackageInfo(pkg, 0)
        true
    } catch (e: Exception) {
        false
    }

    /** 调试器 / 可调试标志 / Frida 常见特征。 */
    private fun detectDebugAndHooks(): Map<String, Boolean> {
        val debuggable = try {
            (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0
        } catch (e: Exception) {
            false
        }
        val debuggerConnected = android.os.Debug.isDebuggerConnected() ||
            android.os.Debug.waitingForDebugger()
        val frida = arrayOf(
            "/data/local/tmp/frida-server", "/data/local/tmp/frida-server64",
            "/data/local/tmp/re.frida.server", "/data/local/tmp/frida-gadget",
        ).any { File(it).exists() } || hasPackage("re.frida.server")
        return mapOf(
            "debuggable" to debuggable,
            "debuggerConnected" to debuggerConnected,
            "fridaDetected" to frida,
        )
    }

    /**
     * 证书锁定（TOFU：Trust On First Use）。
     * 首次连接云端网关时记下 SPKI SHA-256，之后如变化则判定为可疑，
     * 只上报不阻断赛道更新。用 Keystore 加密的 securePrefs 存指纹，
     * 不落明文。
     */
    private fun checkCloudCertPin(host: String): Map<String, Any?> {
        if (!host.endsWith(".api.tcloudbasegateway.com")) {
            return mapOf("skipped" to true, "reason" to "host not cloud gateway")
        }
        return try {
            val url = java.net.URL("https://$host/")
            val conn = url.openConnection() as javax.net.ssl.HttpsURLConnection
            conn.connectTimeout = 8000
            conn.readTimeout = 8000
            conn.connect()
            val cert = conn.serverCertificates[0] as java.security.cert.X509Certificate
            val spkiSha256 = MessageDigest.getInstance("SHA-256")
                .digest(cert.publicKey.encoded)
                .joinToString("") { b -> "%02x".format(b.toInt() and 0xff) }
            val key = "certpin.$host"
            val saved = securePrefs.getString(key, null)
            if (saved == null) {
                securePrefs.edit().putString(key, spkiSha256).apply()
                mapOf("status" to "new", "host" to host, "pin" to spkiSha256)
            } else if (saved.equals(spkiSha256, ignoreCase = true)) {
                mapOf("status" to "ok", "host" to host)
            } else {
                mapOf(
                    "status" to "changed", "host" to host,
                    "expected" to saved, "actual" to spkiSha256,
                )
            }
        } catch (e: Exception) {
            CrashLogger.log("certpin", e)
            mapOf("status" to "error", "host" to host, "error" to (e.message ?: "unknown"))
        }
    }

    private lateinit var sensorManager: SensorManager
    private lateinit var locationManager: LocationManager
    private var latestRv: FloatArray? = null
    private var latestPressure: Float = 0f
    // 原始陀螺仪（rad/s，机体系）：startSensors 本就注册了
    // TYPE_GYROSCOPE，但 onSensorChanged 原先没有分支接它，
    // 事件一直被丢弃；此处起存下来并随加速度事件一起发给 Dart
    // （供 Recorder.curGyroX/Y/Z 诊断与后续融合精修；姿态仍走
    // rotation vector，不改现有 G 值计算）。
    private var latestGyro: FloatArray? = null
    // v1.5.3 原始加速度计（含重力，设备系）：供 Dart 侧 LeanEstimator
    // 做重力参考；线加速度已扣重力，不适用。随加速度事件一起发给 Dart。
    private var latestAccel: FloatArray? = null

    private var bluetoothAdapter: BluetoothAdapter? = null
    private var gatt: BluetoothGatt? = null
    private var lastBleAddress: String? = null
    private var autoReconnect = true

    // v1.9.0：当前协商到的 ATT MTU（默认 23）。写特征时据此决定单包载荷
    // （MTU-3）以及是否需要分片——DJI 的 DUML 配对帧 51 字节，MTU 23 下
    // 一次写必然失败/被截断，这是「能扫到但连不上」的直接原因之一。
    private var currentMtu: Int = 23

    // v1.8.9：独立相机 GATT 通道。GoPro 的连接验证与快门控制走这条专用连接，
    // 与遥测硬件占用的主 gatt 并存、互不挤占（竞品 GATT 池的精简版）。
    // 关键约束：本通道绝不动 lastBleAddress、绝不触发 autoReconnect，
    // 否则断线重连会把硬件从主 gatt 上挤掉。
    private var cameraGatt: BluetoothGatt? = null
    // v1.9.0-test18：相机通道自己的 ATT MTU（默认 23）。DJI 的 DUML 帧常
    // 超过 20 字节，必须按本通道协商到的 MTU 分片；绝不能借用主 gatt 的
    // currentMtu——两个连接各自协商，数值不同。
    private var cameraMtu: Int = 23
    // 相机通道期望的 MTU：0 = 不协商（GoPro 现状，保持默认 23）。
    private var cameraWantedMtu: Int = 0
    private var cameraPendingConnect: MethodChannel.Result? = null
    private var cameraPendingWrite: MethodChannel.Result? = null
    private var cameraPendingWriteUuid: String? = null
    private var reconnectAttempts = 0
    // v1.7.9：BLE 连接前若未系统配对，先 createBond；此 receiver 监听配对完成。
    private var bondReceiver: BroadcastReceiver? = null
    private val handler = Handler(Looper.getMainLooper())
    private var prevCrankRevs: Int? = null
    private var prevCrankTime: Int? = null
    // v0.1.2 同步视频：Camera2 无预览录制 + MediaRecorder，10 分钟一段。
    private var pickResult: MethodChannel.Result? = null
    private var pickKind: String = ""
    // v1.7.x 导入运动相机视频：独立 result，避免与 pickFile 并发互相覆盖。
    private var videoPickResult: MethodChannel.Result? = null
    // v0.1.7 拍照打点：与 pickFile 分开的 result/file，避免两者并发互相覆盖。
    private var photoResult: MethodChannel.Result? = null
    private var photoFile: File? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var mediaRecorder: MediaRecorder? = null
    private var videoSegments = mutableListOf<String>()
    private var videoRecording = false
    // v0.1.4 TTS（语音播报）+ 直连卫星。队列由 Dart 侧管理，原生只做单条播报
    // 与完成回调；已有通道名与分步权限逻辑一律不动，只新增方法。
    private var ttsSink: EventChannel.EventSink? = null
    private var gnssSink: EventChannel.EventSink? = null
    private var tts: TextToSpeech? = null
    private var ttsInitDone = false
    private var ttsReady = false
    private var ttsLanguage = "none"
    private var ttsRate = 1.0f
    private var ttsPitch = 1.0f
    private var ttsVolume = 1.0f
    private val ttsPendingActions = mutableListOf<() -> Unit>()
    private var nativeChannel: MethodChannel? = null
    // v0.1.9：用户在引擎选择器里选中的 TTS 引擎包名；null = 系统默认引擎。
    private var ttsEngineOverride: String? = null
    private var customAudioPlayer: MediaPlayer? = null

    // 实车反馈：赛道播报常被音乐盖住。TTS / 云 TTS 回放都走
    // STREAM_MUSIC，申请短暂音频焦点（MAY_DUCK）让音乐侧自动降低音量，
    // 播完即归还；不暂停音乐、不改系统音量设置。焦点申请失败时照常播报。
    private var voiceFocusHeld = false
    private val voiceFocusListener = AudioManager.OnAudioFocusChangeListener { _ -> }
    private fun requestVoiceFocus() {
        if (voiceFocusHeld) return
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val r = am.requestAudioFocus(
                voiceFocusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK,
            )
            voiceFocusHeld = r == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } catch (_: Exception) {
            voiceFocusHeld = false
        }
    }
    private fun abandonVoiceFocus() {
        if (!voiceFocusHeld) return
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            am.abandonAudioFocus(voiceFocusListener)
        } catch (_: Exception) {
        }
        voiceFocusHeld = false
    }

    private var locationActive = false
    private var directSatelliteMode = false
    private var lastGnssUsed = -1
    private var lastGnssSnapshot: Map<String, Any>? = null
    // Any 类型存回调，避免在 API < 24 设备上加载 GnssStatus 类；
    // 仅在 SDK >= N 时创建与注册（见 registerGnssCallback）。
    private var gnssCallback: Any? = null

    private val bleScanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val dev = result.device
            val uuids = result.scanRecord?.serviceUuids?.map { it.uuid.toString() } ?: emptyList()
            // 与无过滤扫描一致：把广播里的厂商数据和完整设备名回传，
            // DJI 遥控器模式靠 0x08AA / 0xAAF7 厂商 ID 识别，不能只看名字。
            val mfg = mutableListOf<Map<String, Any>>()
            result.scanRecord?.manufacturerSpecificData?.let { sparse ->
                for (i in 0 until sparse.size()) {
                    val id = sparse.keyAt(i)
                    val bytes = sparse.valueAt(i)
                    if (bytes != null && bytes.isNotEmpty()) {
                        mfg.add(mapOf(
                            "companyId" to (id and 0xFFFF),
                            "data" to bytes.map { it.toInt() and 0xFF },
                        ))
                    }
                }
            }
            val advName = result.scanRecord?.deviceName?.takeIf { it.isNotBlank() }
                ?: dev.name
                ?: dev.address
            val type = when {
                uuids.any { it.contains("1818") } -> "功率计"
                uuids.any { it.contains("1816") } -> "踏频/速度传感器"
                uuids.any { it.contains("180d") } -> "心率带"
                else -> "未知传感器"
            }
            bleDevSink?.success(mapOf(
                "address" to dev.address,
                "name" to advName,
                "rssi" to result.rssi,
                "type" to type,
                "serviceUuids" to uuids,
                "manufacturerData" to mfg,
            ))
        }
    }

    // v1.7.9：需要配对的 BLE 设备先 createBond，系统配对完成（BOND_BONDED）
    // 后再 connectGatt；8s 内未完成也兜底直连，避免不要求配对的设备被阻塞。
    private fun connectGattForDevice(dev: BluetoothDevice) {
        gatt = dev.connectGatt(this, false, gattCallback)
    }

    /// 停掉本进程发起的两种 BLE 扫描（过滤 + 无过滤）。
    /// 连接建立后必须停：扫描与连接争抢同一控制器的收发时隙。
    private fun stopAllScans() {
        try { bluetoothAdapter?.bluetoothLeScanner?.stopScan(bleScanCallback) } catch (_: Exception) {}
        try { btGpsManager?.stopUnfilteredScan() } catch (_: Exception) {}
    }

    private fun clearBondReceiver() {
        bondReceiver?.let {
            try { unregisterReceiver(it) } catch (_: Exception) {}
        }
        bondReceiver = null
    }

    private fun bondThenConnect(dev: BluetoothDevice, addr: String) {
        clearBondReceiver()
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != BluetoothDevice.ACTION_BOND_STATE_CHANGED) return
                @Suppress("DEPRECATION")
                val device = intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE) as? BluetoothDevice
                if (device?.address != addr) return
                if (intent.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, BluetoothDevice.BOND_NONE)
                    == BluetoothDevice.BOND_BONDED) {
                    clearBondReceiver()
                    connectGattForDevice(dev)
                }
            }
        }
        bondReceiver = receiver
        registerReceiver(receiver, IntentFilter(BluetoothDevice.ACTION_BOND_STATE_CHANGED))
        handler.postDelayed({
            if (bondReceiver === receiver) {
                clearBondReceiver()
                connectGattForDevice(dev)
            }
        }, 8000)
    }

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                reconnectAttempts = 0
                // v1.9.0-test18：链路一建立就停扫。LOW_LATENCY 扫描会持续
                // 占满控制器时隙，让并行连接（相机）因 supervision timeout
                // 掉线；后续再扫描会按「已有连接」自动降级为 BALANCED。
                stopAllScans()
                val addr = gatt.device.address
                val name = gatt.device.name ?: ""
                emitOnMain {
                    bleDataSink?.success(
                        mapOf("type" to "connected", "address" to addr, "name" to name)
                    )
                }
                gatt.discoverServices()
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                // 断连后 MTU 归位：新链路要重新协商，沿用旧值会让写特征
                // 按过大的单包载荷发出去而被截断。
                currentMtu = 23
                emitOnMain {
                    failPendingWrite("disconnected")
                    bleDataSink?.success(mapOf("type" to "disconnected"))
                }
                if (autoReconnect && lastBleAddress != null && reconnectAttempts < 6) {
                    reconnectAttempts++
                    handler.postDelayed({
                        val dev = bluetoothAdapter?.getRemoteDevice(lastBleAddress)
                        if (dev != null) {
                            this@MainActivity.gatt = dev.connectGatt(this@MainActivity, false, this)
                        }
                    }, 5000)
                }
            }
        }

        override fun onReadRemoteRssi(gatt: BluetoothGatt, rssi: Int, status: Int) {
            pendingRssiResult?.success(if (status == BluetoothGatt.GATT_SUCCESS) rssi else null)
            pendingRssiResult = null
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            for (svc in gatt.services) {
                val su = svc.uuid.toString()
                for (ch in svc.characteristics) {
                    val cu = ch.uuid.toString()
                    when {
                        su.contains("1818") && cu.contains("2a63") -> enableNotify(gatt, ch)
                        su.contains("1816") && cu.contains("2a5b") -> enableNotify(gatt, ch)
                        su.contains("180d") && cu.contains("2a37") -> enableNotify(gatt, ch)
                        su.contains("180f") && cu.contains("2a19") -> gatt.readCharacteristic(ch)
                    }
                }
            }
            // v1.7.11：服务发现是异步的，Dart 侧在 connected 事件里立即订阅
            // 会拿到 characteristic_not_found。这里补发发现完成事件，供 Dart 重试。
            val uuids = gatt.services.map { it.uuid.toString() }
            emitOnMain {
                bleDataSink?.success(mapOf("type" to "servicesDiscovered", "uuids" to uuids))
            }
            // 私有协议写命令必须走大 MTU：默认 ATT MTU=23 时单次写有效载荷只有
            // 20 字节，而 {"cmd":"info","id":1} 已 21 字节、{"cmd":"status","id":1}
            // 23 字节，会被截断成非法 JSON；固件 cJSON_Parse 失败直接 return 不应答，
            // App 侧表现为 readStatus / probeDevice 一直 timeout。
            // 服务发现与订阅描述符写入完成后再协商，延时避开 GATT 操作并发窗口。
            // v1.8.8-test98：DJI Osmo 的 DUML 通知帧可达 ~256B，247 会截断；
            // 517 是osmosis 实测值，Android 会协商到设备支持的上限（向下兼容）。
            handler.postDelayed({ gatt.requestMtu(517) }, 300)
        }

        override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
            // 只回传事实，不影响现有连接流程；Dart 侧可按需展示诊断。
            // v1.9.0：同时记下 MTU，写特征据此分片。
            if (status == BluetoothGatt.GATT_SUCCESS) currentMtu = mtu.coerceAtLeast(23)
            emitOnMain {
                bleDataSink?.success(mapOf("type" to "mtu", "value" to mtu, "status" to status))
            }
        }

        override fun onCharacteristicChanged(gatt: BluetoothGatt, ch: BluetoothGattCharacteristic, value: ByteArray) {
            val uuid = ch.uuid.toString()
            val bytes = value.copyOf()
            emitOnMain { parseBle(uuid, bytes) }
        }

        @Deprecated("Deprecated in Java")
        override fun onCharacteristicChanged(gatt: BluetoothGatt, ch: BluetoothGattCharacteristic) {
            val uuid = ch.uuid.toString()
            val bytes = (ch.value ?: return).copyOf()
            emitOnMain { parseBle(uuid, bytes) }
        }

        @Deprecated("Deprecated in Java")
        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            ch: BluetoothGattCharacteristic,
            status: Int
        ) {
            emitOnMain { handleCharacteristicWrite(ch.uuid.toString(), status) }
        }

        override fun onCharacteristicRead(gatt: BluetoothGatt, ch: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
            val bytes = value.copyOf()
            emitOnMain { handleCharacteristicRead(ch.uuid.toString(), bytes, status) }
        }

        @Deprecated("Deprecated in Java")
        override fun onCharacteristicRead(gatt: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) {
            // API < 33 走本回调；值在回调线程里取快照，再到主线程处理。
            val bytes = (ch.value ?: ByteArray(0)).copyOf()
            emitOnMain { handleCharacteristicRead(ch.uuid.toString(), bytes, status) }
        }
    }

    // v1.8.9 独立相机 GATT 回调：仅服务相机快门/验证，与主 gatt 完全隔离。
    // 断开后绝不 autoReconnect、绝不改 lastBleAddress——这是与硬件共存的核心。
    private val cameraGattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                stopAllScans()
                emitOnMain { bleDataSink?.success(mapOf("type" to "cameraConnected")) }
                g.discoverServices()
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                emitOnMain {
                    cameraPendingConnect?.success(mapOf("ok" to false, "error" to "disconnected"))
                    cameraPendingConnect = null
                    cameraPendingWrite?.success(mapOf("ok" to false, "error" to "disconnected"))
                    cameraPendingWrite = null
                    cameraPendingWriteUuid = null
                    bleDataSink?.success(mapOf("type" to "cameraDisconnected"))
                }
                cameraMtu = 23
                g.close()
                if (cameraGatt === g) cameraGatt = null
            }
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            emitOnMain {
                if (cameraPendingConnect != null) {
                    val ok = status == BluetoothGatt.GATT_SUCCESS
                    cameraPendingConnect!!.success(mapOf("ok" to ok))
                    cameraPendingConnect = null
                }
            }
            // 相机通道同样要协商大 MTU：DJI DUML 帧 51 字节、GoPro Get Version
            // 也是多字节帧，默认 23 会让单包只剩 20 字节。延时避开描述符写入。
            if (cameraWantedMtu > 0) {
                val want = cameraWantedMtu
                handler.postDelayed({
                    try { g.requestMtu(want) } catch (_: Exception) {}
                }, 200)
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) cameraMtu = mtu.coerceAtLeast(23)
            emitOnMain {
                bleDataSink?.success(mapOf(
                    "type" to "cameraMtu",
                    "value" to mtu,
                    "status" to status,
                ))
            }
        }

        private fun forwardNotification(ch: BluetoothGattCharacteristic, value: ByteArray) {
            val uuid = ch.uuid.toString()
            val bytes = value.copyOf()
            emitOnMain {
                bleDataSink?.success(mapOf(
                    "type" to "bleNotification",
                    "source" to "camera",
                    "characteristicUuid" to uuid,
                    "bytes" to bytes.map { it.toInt() and 0xFF },
                ))
            }
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, ch: BluetoothGattCharacteristic, value: ByteArray) {
            forwardNotification(ch, value)
        }

        @Deprecated("Deprecated in Java")
        override fun onCharacteristicChanged(g: BluetoothGatt, ch: BluetoothGattCharacteristic) {
            forwardNotification(ch, (ch.value ?: return).copyOf())
        }

        @Deprecated("Deprecated in Java")
        override fun onCharacteristicWrite(g: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) {
            emitOnMain {
                val pending = cameraPendingWrite
                if (pending != null && cameraPendingWriteUuid == ch.uuid.toString()) {
                    cameraPendingWrite = null
                    cameraPendingWriteUuid = null
                    if (status == BluetoothGatt.GATT_SUCCESS) {
                        pending.success(mapOf("ok" to true))
                    } else {
                        pending.success(mapOf("ok" to false, "error" to "gatt_status_$status"))
                    }
                }
            }
        }
    }

    // 写完回调才完成 MethodChannel 结果，保证 Dart 侧串行写入真正排队等 GATT。
    private fun handleCharacteristicWrite(uuid: String, status: Int) {
        val pending = pendingWriteResult ?: return
        if (pendingWriteUuid != uuid) return
        pendingWriteResult = null
        pendingWriteUuid = null
        if (status == BluetoothGatt.GATT_SUCCESS) {
            pending.success(mapOf("ok" to true))
        } else {
            pending.success(mapOf("ok" to false, "error" to "gatt_status_$status"))
        }
    }

    private fun failPendingWrite(error: String) {
        val pending = pendingWriteResult ?: return
        pendingWriteResult = null
        pendingWriteUuid = null
        pending.success(mapOf("ok" to false, "error" to error))
    }

    // v1.9.0：无回执长帧分片写。首片立即发，其余按 24ms 节奏排队——BLE
    // 无回执写之间必须有间隔，连续写会丢包。返回是否成功发出首片。
    private fun writeChunked(
        g: BluetoothGatt,
        ch: BluetoothGattCharacteristic,
        value: ByteArray,
        chunk: Int,
    ): Boolean {
        if (value.isEmpty()) return true
        var offset = 0
        fun writeNext(): Boolean {
            if (offset >= value.size) return true
            val end = (offset + chunk).coerceAtMost(value.size)
            ch.writeType = BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
            ch.value = value.copyOfRange(offset, end)
            val ok = g.writeCharacteristic(ch)
            offset = end
            return ok
        }
        if (!writeNext()) return false
        fun scheduleRest() {
            if (offset >= value.size) return
            handler.postDelayed({
                writeNext()
                scheduleRest()
            }, 24)
        }
        scheduleRest()
        return true
    }

    // 主线程上统一处理特征读结果（新旧两个回调共用）：电量上报 +
    // readBleCharacteristic 的挂起 result。旧版 API < 33 回调此前不回
    // pending result，读请求会一直挂起，这里一并修正。
    private fun handleCharacteristicRead(uuid: String, value: ByteArray, status: Int) {
        if (uuid.contains("2a19") && value.isNotEmpty() && status == BluetoothGatt.GATT_SUCCESS) {
            bleDataSink?.success(mapOf("type" to "battery", "value" to (value[0].toInt() and 0xFF)))
        }
        val pr = pendingReadResult
        if (pr != null && pendingReadUuid == uuid) {
            pendingReadResult = null
            pendingReadUuid = null
            if (status == BluetoothGatt.GATT_SUCCESS) {
                pr.success(value.map { it.toInt() and 0xFF })
            } else {
                pr.error("READ_FAILED", "status=$status", null)
            }
        }
    }

    private fun enableNotify(gatt: BluetoothGatt, ch: BluetoothGattCharacteristic) {
        gatt.setCharacteristicNotification(ch, true)
        val desc = ch.getDescriptor(UUID.fromString("00002902-0000-1000-8000-00805f9b34fb"))
        if (desc != null) {
            desc.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            gatt.writeDescriptor(desc)
        }
    }

    private fun u16(v: ByteArray, off: Int): Int =
        (v[off].toInt() and 0xFF) or ((v[off + 1].toInt() and 0xFF) shl 8)

    private fun parseBle(uuid: String, value: ByteArray) {
        when {
            uuid.contains("2a63") -> {
                if (value.size >= 3) {
                    val power = (value[1].toInt() and 0xFF) or ((value[2].toInt() shl 8))
                    bleDataSink?.success(mapOf("type" to "power", "value" to power.toDouble()))
                }
            }
            uuid.contains("2a5b") -> {
                if (value.isEmpty()) return
                val flags = value[0].toInt()
                var off = 1
                if (flags and 0x01 != 0) off += 6
                if (flags and 0x02 != 0 && value.size >= off + 4) {
                    val revs = u16(value, off)
                    val time = u16(value, off + 2)
                    if (prevCrankRevs != null && prevCrankTime != null) {
                        var dRevs = revs - prevCrankRevs!!
                        var dTime = time - prevCrankTime!!
                        if (dRevs < 0) dRevs += 65536
                        if (dTime < 0) dTime += 65536
                        if (dTime > 0 && dRevs >= 0) {
                            val cad = dRevs / (dTime / 1024.0) * 60.0
                            if (cad in 0.0..300.0) {
                                bleDataSink?.success(mapOf("type" to "cadence", "value" to cad))
                            }
                        }
                    }
                    prevCrankRevs = revs
                    prevCrankTime = time
                }
            }
            uuid.contains("2a37") -> {
                if (value.isEmpty()) return
                val flags = value[0].toInt()
                val hr = if (flags and 0x01 == 0) {
                    if (value.size >= 2) value[1].toInt() and 0xFF else return
                } else {
                    if (value.size >= 3) u16(value, 1) else return
                }
                bleDataSink?.success(mapOf("type" to "hr", "value" to hr))
            }
            // v0.1.3 通用通知（GoPro 响应、BleDIY UART 等未知特征）：原样转发字节，
            // Dart 侧按特征 UUID 分发解析，绝不在原生层猜协议。
            else -> {
                bleDataSink?.success(mapOf(
                    "type" to "bleNotification",
                    "characteristicUuid" to uuid,
                    "bytes" to value.map { it.toInt() and 0xFF }
                ))
            }
        }
    }

    // v0.1.3 通用 BLE 辅助：按 UUID 在已连接 GATT 里找特征（主 gatt）。
    private fun findCharacteristic(serviceUuid: String, characteristicUuid: String): BluetoothGattCharacteristic? {
        val g = gatt ?: return null
        return findCharacteristicIn(g, serviceUuid, characteristicUuid)
    }

    // v1.8.9：在指定 GATT 里找特征，供独立相机通道使用（不碰主 gatt）。
    private fun findCharacteristicIn(
        g: BluetoothGatt,
        serviceUuid: String,
        characteristicUuid: String,
    ): BluetoothGattCharacteristic? {
        for (svc in g.services) {
            if (!svc.uuid.toString().contains(serviceUuid, ignoreCase = true) &&
                svc.uuid.toString() != serviceUuid) continue
            for (ch in svc.characteristics) {
                if (ch.uuid.toString().contains(characteristicUuid, ignoreCase = true) ||
                    ch.uuid.toString() == characteristicUuid) return ch
            }
        }
        return null
    }

    // ---- 设备热点自动连接 ----
    // 用 WifiNetworkSpecifier 只锁定 DriveTrack 前缀的热点，并把它绑定为
    // 本进程默认网络，这样 192.168.4.1 的 /api/status 才能访问。
    // Android 10+ 首次会弹出系统确认框（系统强制，无法绕过），用户点一次
    // 即可；低于 Android 10 回落到系统 Wi-Fi 设置页手动连接。
    private var hotspotCallback: ConnectivityManager.NetworkCallback? = null
    private var hotspotNetwork: Network? = null
    private var hotspotResult: MethodChannel.Result? = null
    // 回调里维护的“设备热点是否可用”，供 Flutter 轮询补判：
    // 系统确认框晚点被点、或热点中途掉线时，状态都能同步过去。
    private var hotspotAvailable = false

    private fun connectivity(): ConnectivityManager =
        getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    private fun clearHotspotBinding() {
        hotspotCallback?.let {
            try { connectivity().unregisterNetworkCallback(it) } catch (_: Exception) {}
        }
        hotspotCallback = null
        hotspotNetwork = null
        hotspotAvailable = false
        try { connectivity().bindProcessToNetwork(null) } catch (_: Exception) {}
    }

    private fun connectDeviceHotspot(prefix: String, password: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            try {
                startActivity(Intent(Settings.ACTION_WIFI_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch (_: Exception) {}
            result.success(mapOf("ok" to false, "reason" to "unsupported"))
            return
        }
        hotspotResult?.success(mapOf("ok" to false, "reason" to "superseded"))
        hotspotResult = result
        clearHotspotBinding()
        // Wi-Fi 关着时系统不会做任何匹配，直接给出可辨认的原因，
        // 而不是让用户看到笼统的“没搜到”。
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as android.net.wifi.WifiManager
            if (!wm.isWifiEnabled) {
                hotspotResult = null
                result.success(mapOf("ok" to false, "reason" to "wifi_off"))
                return
            }
        } catch (_: Exception) {}
        try {
            val cm = connectivity()
            val specifier = WifiNetworkSpecifier.Builder()
                .setSsidPattern(PatternMatcher(prefix, PatternMatcher.PATTERN_PREFIX))
                .setWpa2Passphrase(password)
                .build()
            val request = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(specifier)
                .build()
            val cb = object : ConnectivityManager.NetworkCallback() {
                private var replied = false
                private fun reply(payload: Map<String, Any?>) {
                    if (replied) return
                    replied = true
                    mainHandler.post {
                        hotspotResult?.success(payload)
                        hotspotResult = null
                    }
                }
                override fun onAvailable(network: Network) {
                    hotspotNetwork = network
                    hotspotAvailable = true
                    try { cm.bindProcessToNetwork(network) } catch (_: Exception) {}
                    reply(mapOf("ok" to true))
                }
                override fun onUnavailable() {
                    hotspotAvailable = false
                    reply(mapOf("ok" to false, "reason" to "unavailable"))
                }
                override fun onLost(network: Network) {
                    if (hotspotNetwork == network) {
                        hotspotNetwork = null
                        hotspotAvailable = false
                        try { cm.bindProcessToNetwork(null) } catch (_: Exception) {}
                    }
                }
            }
            hotspotCallback = cb
            cm.requestNetwork(request, cb)
            // 系统弹框一直不选时兜底，避免 Flutter 侧永远等。
            // 注意不回滚请求：用户晚点点“连接”时 onAvailable 仍会触发，
            // 页面轮询 getDeviceHotspotStatus 能补判成已连接。
            mainHandler.postDelayed({
                if (hotspotResult === result) {
                    hotspotResult = null
                    result.success(mapOf("ok" to false, "reason" to "timeout"))
                }
            }, 35000)
        } catch (e: Exception) {
            hotspotResult = null
            result.success(mapOf("ok" to false, "reason" to (e.message ?: "error")))
        }
    }

    /// 附近赛道导航：按优先级显式拉起已安装的地图 App（高德/百度/腾讯/Google），
    /// 多个都装了就交给系统选择器；都没装再用通用 geo: URI 兜底并把结果回给 Dart。
    /// 坐标统一是 WGS-84：高德 dev=0、百度 coord_type=wgs84、Google 直接接受。
    /// Android 11+ 必须在 Manifest <queries> 声明这些包名，否则 resolveActivity
    /// 会误判"未安装"，按钮表现为点了没反应。
    private fun startMapNavigation(lat: Double, lon: Double, name: String): Boolean {
        val latS = lat.toString()
        val lonS = lon.toString()
        val label = Uri.encode(name.ifBlank { "赛道" })
        val candidates = LinkedHashMap<String, Intent>()

        fun addCandidate(pkg: String, uri: String) {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(uri)).apply {
                setPackage(pkg)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (packageManager.resolveActivity(intent, 0) != null) candidates[pkg] = intent
        }

        addCandidate(
            "com.autonavi.minimap",
            "amapuri://route/plan/?sourceApplication=drivetrack&dlat=$latS&dlon=$lonS&dname=$label&dev=0&t=0"
        )
        addCandidate(
            "com.baidu.BaiduMap",
            "baidumap://map/direction?destination=lat:$latS,lon:$lonS&coord_type=wgs84&mode=driving&src=drivetrack"
        )
        addCandidate(
            "com.tencent.map",
            "qqmap://map/routeplan?type=drive&to=$label&tocoord=$latS,$lonS&coord_type=wgs84&referer=drivetrack"
        )
        addCandidate(
            "com.google.android.apps.maps",
            "https://www.google.com/maps/dir/?api=1&destination=$latS,$lonS&travelmode=driving"
        )

        // 兜底：其他能处理 geo: 的地图 App（含系统地图），同样进选择器。
        val generic = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("geo:$latS,$lonS?q=$latS,$lonS($label)")
        ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        if (packageManager.resolveActivity(generic, 0) != null) candidates["geo"] = generic

        if (candidates.isEmpty()) return false
        val intents = candidates.values.toList()
        val launch = if (intents.size == 1) {
            intents.first()
        } else {
            Intent.createChooser(intents.first(), "选择地图导航").apply {
                putExtra(Intent.EXTRA_INITIAL_INTENTS, intents.drop(1).toTypedArray())
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        }
        startActivity(launch)
        return true
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 原生崩溃落盘：后台闪退后至少能在设置页导出堆栈。
        CrashLogger.init(applicationContext)
        // v0.1.7 视频回顾：Flutter 内置 AndroidView + 原生 VideoView 应用内播放。
        // 零第三方插件、无 ffmpeg、无烧录重编码；HUD 由 Dart 层叠加在画面上。
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "drivetrack/video_view",
            DriveTrackVideoViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
        // v1.9.0：原生 GPU 真 3D 赛道回放（GLES2，零第三方 SDK）。
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "drivetrack/replay3d_view",
            Replay3dViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        bluetoothAdapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter

        nativeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/native")
        nativeChannel?.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getFilesDir" -> result.success(filesDir.absolutePath)
                    // v1.0.3：切换桌面启动图标 alias。Manifest 里主 Activity
                    // 不带 LAUNCHER 过滤器，alias 各带 LAUNCHER 过滤器
                    // 与对应图标；此处启用选中 alias、禁用其余 alias，
                    // 一次只启用一个。
                    // v1.2.2：alias 扩展到五个（红/RB17/女武神/方向盘/方格旗）；
                    // 已删除的旧蓝仪表键收到时当红赛车处理，绝不抛错、
                    // 不指向不存在的组件。
                    // v1.2.3：LauncherBlue 已作为启动兼容垫片恢复进 Manifest，
                    // 但它不是可选项；此处禁用清单必须含它（见下面的
                    // allComponents），否则旧蓝用户迁移后垫片关不掉。
                    // DONT_KILL_APP：切换瞬间不杀 App、不丢数据，桌面
                    // 图标由启动器在刷新后变化（部分厂商 ROM 有延迟，
                    // 见主题页回落说明）。
                    "setAppIcon" -> {
                        val icon = call.argument<String>("icon") ?: "red"
                        try {
                            val pm = packageManager
                            val aliases = mapOf(
                                "red" to ComponentName(this, "com.chixi.drive_track.LauncherRed"),
                                "blue" to ComponentName(this, "com.chixi.drive_track.LauncherRed"),
                                "rb17" to ComponentName(this, "com.chixi.drive_track.LauncherRb17"),
                                "valkyrie" to ComponentName(this, "com.chixi.drive_track.LauncherValkyrie"),
                                "steering" to ComponentName(this, "com.chixi.drive_track.LauncherSteering"),
                                "checkered" to ComponentName(this, "com.chixi.drive_track.LauncherCheckered")
                            )
                            val enable = aliases[icon] ?: aliases["red"]!!
                            // v1.2.3：禁用循环必须走独立的全部件列表（含恢复的
                            // LauncherBlue 垫片）。选择映射里 "blue" 指向
                            // LauncherRed，去重后清单里根本没有 LauncherBlue，
                            // 旧蓝用户启动迁移时垫片就关不掉、出现双图标。
                            val allComponents = (aliases.values +
                                ComponentName(this, "com.chixi.drive_track.LauncherBlue")).toSet()
                            for (alias in allComponents) {
                                val state = if (alias == enable) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                                pm.setComponentEnabledSetting(alias, state, PackageManager.DONT_KILL_APP)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "getCacheDir" -> result.success(cacheDir.absolutePath)
                    // 在线更新按设备架构挑安装包（不再一律下 arm64 包）。
                    "getSupportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                    "startForeground" -> {
                        // Android 12+ 后台启动前台服务会抛
                        // ForegroundServiceStartNotAllowedException；Android 14+
                        // 缺 FOREGROUND_SERVICE_LOCATION / 定位权限会抛
                        // SecurityException。两者都会直接 FATAL 掉主线程，
                        // 必须在这里兜住并回传给 Dart 走降级提示。
                        try {
                            val intent = Intent(this, TrackService::class.java)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(null)
                        } catch (e: Exception) {
                            CrashLogger.log("startForegroundService", e)
                            result.error(
                                "FOREGROUND_FAILED",
                                e.message ?: e.javaClass.simpleName,
                                null
                            )
                        }
                    }
                    "stopForeground" -> {
                        stopService(Intent(this, TrackService::class.java))
                        result.success(null)
                    }
                    // v0.1.8 记录时保持屏幕常亮：根因是系统锁屏超时自动熄屏，
                    // 不是定位权限问题。FLAG_KEEP_SCREEN_ON 只属于当前窗口，
                    // Activity 销毁即失效，绝不会在 App 退出后残留。返回
                    // {ok, enabled}，失败时 Dart 侧必须按“未开启”显示。
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        try {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                            result.success(mapOf("ok" to true, "enabled" to enabled))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "enabled" to false, "error" to (e.message ?: "unknown")))
                        }
                    }
                    // v0.1.8 电池优化检测 + 跳设置页：只读检测，不自动申请白名单；
                    // 跳转走 ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS，
                    // 让用户在系统页手动选本应用（厂商后台管理各家不同，
                    // 仍需在厂商管家/后台管理里允许后台运行）。
                    "checkBatteryOptimization" -> {
                        try {
                            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                            result.success(mapOf("ignored" to pm.isIgnoringBatteryOptimizations(packageName)))
                        } catch (_: Exception) {
                            result.success(mapOf("ignored" to false))
                        }
                    }
                    "openBatteryOptimizationSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("NO_SETTINGS", e.message, null)
                        }
                    }
                    // v1.0.2 跳系统 TTS 设置页：用 android.settings.TTS_SETTINGS
                    // （系统“文字转语音输出”页）。注意：Settings.ACTION_TEXT_TO_SPEECH_SETTINGS
                    // 在本 SDK 里不存在、编译不过，工人原写法已修正为字面动作名。
                    // 刻意不用 TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA /
                    // ACTION_CHECK_TTS_DATA：无 Google TTS 的设备上没有处理
                    // 它们的 Activity，直接 startActivity 会抛
                    // ActivityNotFoundException 导致崩溃；也不用
                    // ACTION_VOICE_INPUT_SETTINGS（语音输入，不是 TTS）。
                    // try/catch 兜底：个别 OEM 无此设置页时报 NO_TTS_SETTINGS，
                    // Dart 侧改显示文字引导，不再起第二个 Intent 猜路径。
                    "openTtsSettings" -> {
                        try {
                            startActivity(Intent("android.settings.TTS_SETTINGS"))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("NO_TTS_SETTINGS", e.message, null)
                        }
                    }
                    "startLocation" -> {
                        startLocation()
                        result.success(null)
                    }
                    "stopLocation" -> {
                        locationActive = false
                        unregisterGnssCallback()
                        try { locationManager.removeUpdates(this) } catch (_: Exception) {}
                        result.success(null)
                    }
                    // v0.1.4 语音播报：语言优先中文，不可用时回退默认语言；
                    // 无引擎时返回 ok=false + error，不静默假装播了。
                    // 完成回调经 drivetrack/tts 事件流回 Dart，队列由 Dart 侧管理。
                    "ttsIsAvailable" -> whenTtsReady {
                        result.success(ttsStatusMap())
                    }
                    "ttsSpeak" -> {
                        val text = call.argument<String>("text") ?: ""
                        val uid = call.argument<String>("utteranceId")
                            ?: "dt_${System.currentTimeMillis()}"
                        ttsSpeak(text, uid, result)
                    }
                    "ttsStop" -> {
                        try { tts?.stop() } catch (_: Exception) {}
                        result.success(null)
                    }
                    "ttsSetRate" -> {
                        ttsRate = (call.argument<Number>("rate")?.toFloat() ?: 1.0f)
                            .coerceIn(0.25f, 4.0f)
                        try { tts?.setSpeechRate(ttsRate) } catch (_: Exception) {}
                        result.success(null)
                    }
                    "ttsSetPitch" -> {
                        ttsPitch = (call.argument<Number>("pitch")?.toFloat() ?: 1.0f)
                            .coerceIn(0.25f, 4.0f)
                        try { tts?.setPitch(ttsPitch) } catch (_: Exception) {}
                        result.success(null)
                    }
                    "ttsSetVolume" -> {
                        ttsVolume = (call.argument<Number>("volume")?.toFloat() ?: 1.0f)
                            .coerceIn(0.0f, 1.0f)
                        result.success(null)
                    }
                    // v0.1.9 TTS 引擎选择器：列出系统已装引擎 + 当前默认引擎；
                    // 切换引擎时重建 TextToSpeech 实例，语言仍优先中文。
                    "ttsEngines" -> whenTtsReady {
                        val engines = try {
                            tts?.engines?.map { it.name } ?: emptyList()
                        } catch (_: Exception) { emptyList<String>() }
                        val current = try { tts?.defaultEngine ?: "" } catch (_: Exception) { "" }
                        result.success(mapOf("engines" to engines, "current" to current))
                    }
                    "ttsSetEngine" -> {
                        val engine = call.argument<String>("engine") ?: ""
                        try { tts?.shutdown() } catch (_: Exception) {}
                        tts = null
                        ttsInitDone = false
                        ttsReady = false
                        ttsLanguage = "none"
                        ttsEngineOverride = engine.ifEmpty { null }
                        whenTtsReady {
                            result.success(mapOf("ok" to ttsReady))
                        }
                    }
                    // v1.2.1 持久化首选引擎：在首次 TTS 初始化前把
                    // Dart 侧 voice_settings.json 里存的首选引擎传给原生。
                    // TTS 尚未创建时只记下 override，等 whenTtsReady 建
                    // 实例时用它（不提前触发一次默认引擎初始化再重建）；
                    // TTS 已创建时走与 ttsSetEngine 相同的重建路径。
                    "ttsApplyPreferredEngine" -> {
                        val engine = call.argument<String>("engine") ?: ""
                        if (tts == null) {
                            ttsEngineOverride = engine.ifEmpty { null }
                            result.success(mapOf("ok" to true))
                        } else {
                            try { tts?.shutdown() } catch (_: Exception) {}
                            tts = null
                            ttsInitDone = false
                            ttsReady = false
                            ttsLanguage = "none"
                            ttsEngineOverride = engine.ifEmpty { null }
                            whenTtsReady {
                                result.success(mapOf("ok" to ttsReady))
                            }
                        }
                    }
                    // v0.1.9 自定义语音服务回放：播放 Dart 侧保存的音频文件。
                    "playAudioFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            customAudioPlayer?.release()
                            val mp = MediaPlayer()
                            customAudioPlayer = mp
                            mp.setDataSource(path)
                            mp.setOnCompletionListener {
                                abandonVoiceFocus()
                                it.release()
                                customAudioPlayer = null
                            }
                            mp.setOnErrorListener { player, _, _ ->
                                abandonVoiceFocus()
                                player.release()
                                customAudioPlayer = null
                                true
                            }
                            mp.prepare()
                            requestVoiceFocus()
                            mp.start()
                            result.success(mapOf("ok" to true))
                        } catch (_: Exception) {
                            result.success(mapOf("ok" to false, "error" to "play_failed"))
                        }
                    }
                    // v1.2.1 设备静音判断：只看媒体音量是否为 0。TTS 走
                    // STREAM_MUSIC 媒体流，振动/静音响铃模式本不该禁掉
                    // 媒体播报；旧逻辑（非正常响铃模式即 muted）会让用户
                    // 一开振动就悄悄丢掉行程播报。响铃模式仍随结果回传，
                    // 供诊断页展示，不再参与 muted 判断。
                    "audioMuted" -> {
                        try {
                            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                            val ringerStr = when (am.ringerMode) {
                                AudioManager.RINGER_MODE_NORMAL -> "normal"
                                AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
                                AudioManager.RINGER_MODE_SILENT -> "silent"
                                else -> "unknown"
                            }
                            val vol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                            result.success(mapOf(
                                "muted" to (vol == 0),
                                "ringerMode" to ringerStr,
                                "musicVolume" to vol
                            ))
                        } catch (_: Exception) {
                            result.success(mapOf("muted" to false, "ringerMode" to "unknown", "musicVolume" to -1))
                        }
                    }
                    // v1.5.1 可控时长震动：倒计时 3-2-1 与 GO 用。HapticFeedback
                    // 没有时长参数（heavyImpact 约 20ms），用户反馈 321 强震感
                    // 不够、GO 要一次长震，改走原生 Vibrator 一次性震动。
                    // ms clamp 到 50~2000；无马达 / 异常返回 false，Dart 侧
                    // 回落 heavyImpact。VIBRATE 是普通权限，无需运行时申请。
                    "vibrate" -> {
                        try {
                            val ms = (call.argument<Int>("ms") ?: 200).coerceIn(50, 2000).toLong()
                            val vib = getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                            if (vib == null || !vib.hasVibrator()) {
                                result.success(false)
                            } else {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                    vib.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE))
                                } else {
                                    @Suppress("DEPRECATION")
                                    vib.vibrate(ms)
                                }
                                result.success(true)
                            }
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    // v0.1.4 直连卫星：只用 GPS_PROVIDER 出位置，网络仅辅星历；
                    // 关闭恢复 GPS + NETWORK。定位权限未授予时不假装切换。
                    // 注意：本方法不改分步权限逻辑，仍要求前台定位已授予。
                    "setDirectSatelliteMode" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        if (!foregroundGranted()) {
                            result.success(mapOf(
                                "ok" to false,
                                "directMode" to directSatelliteMode,
                                "error" to "location_not_granted"
                            ))
                        } else {
                            directSatelliteMode = enabled
                            if (locationActive) {
                                try { locationManager.removeUpdates(this) } catch (_: Exception) {}
                                registerLocationProviders()
                            }
                            result.success(mapOf("ok" to true, "directMode" to directSatelliteMode))
                        }
                    }
                    "getGnssStatus" -> {
                        val snap = lastGnssSnapshot
                        if (snap == null) {
                            result.success(mapOf("available" to false))
                        } else {
                            result.success(mapOf("available" to true) + snap)
                        }
                    }
                    "startSensors" -> {
                        startSensors()
                        result.success(null)
                    }
                    "stopSensors" -> {
                        try { sensorManager.unregisterListener(this) } catch (_: Exception) {}
                        result.success(null)
                    }
                    "checkPermissions" -> result.success(checkPermissionsMap())
                    "requestStep" -> {
                        val step = call.argument<String>("step") ?: ""
                        requestStep(step, result)
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        try {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "openAppSettings" -> {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(null)
                    }
                    // v1.8.5 test24 附近赛道：之前只有 Dart 调用、原生没有分支，
                    // 点击必然 MissingPluginException（表现为"点了没反应"）。
                    "startNavigation" -> {
                        try {
                            val lat = call.argument<Double>("lat") ?: 0.0
                            val lon = call.argument<Double>("lon") ?: 0.0
                            val name = call.argument<String>("name") ?: ""
                            result.success(startMapNavigation(lat, lon, name))
                        } catch (e: Exception) {
                            CrashLogger.log("startNavigation", e)
                            result.success(false)
                        }
                    }
                    // 残留调用兼容：旧名只走 foreground 一步，不再打包后台/通知/蓝牙。
                    // 打包是 v0.1.0 的 bug 根因（见 requestStep 注释），切勿恢复打包逻辑。
                    "requestPermissions" -> requestStep("foreground", result)
                    "startBleScan" -> {
                        // 默认骑行三类扫描：清掉上一次 scanBleWithServices 留下的过滤，
                        // 否则会一直沿用旧过滤（如 GoPro FEA6）扫不到心率/功率/踏频。
                        scanServiceFilter = null
                        startBleScan()
                        result.success(null)
                    }
                    // v0.1.3 通用 BLE：带服务过滤的扫描（GoPro FEA6、NUS 等）。
                    "scanBleWithServices" -> {
                        val uuids = call.argument<List<String>>("serviceUuids") ?: emptyList()
                        scanServiceFilter = uuids
                        startBleScan()
                        result.success(null)
                    }
                    "writeBleCharacteristic" -> {
                        val addr = call.argument<String>("address")
                        val svc = call.argument<String>("serviceUuid") ?: ""
                        val chr = call.argument<String>("characteristicUuid") ?: ""
                        // Dart 侧 List<int> 实际是 Uint8List（utf8.encode 的返回），
                        // StandardMessageCodec 会编成 byte[]；普通 List 则编成
                        // java.util.List。两种都要接，否则 ClassCastException 会让
                        // info / status / OTA 所有写命令一条都发不出去。
                        val bytes = when (val raw = call.argument<Any>("bytes")) {
                            is ByteArray -> raw
                            is List<*> -> raw.map { (it as Number).toByte() }.toByteArray()
                            else -> ByteArray(0)
                        }
                        val withResp = call.argument<Boolean>("withResponse") ?: true
                        val g = gatt
                        if (g == null || addr == null || g.device.address != addr) {
                            result.success(mapOf("ok" to false, "error" to "not_connected"))
                        } else {
                            val ch = findCharacteristic(svc, chr)
                            if (ch == null) {
                                result.success(mapOf("ok" to false, "error" to "characteristic_not_found"))
                            } else {
                                // v1.9.0：按特征**真实属性**选写类型。
                                // DJI 的 fff4（arm pairing）只有 WRITE_NO_RESPONSE
                                // 属性，旧代码按调用方要求强制 WRITE_TYPE_DEFAULT，
                                // gatt.writeCharacteristic() 直接返回 false →
                                // Dart 侧只看到 write_call_failed（用户实测
                                // 「能扫到但连不上」的根因）。这里改成：
                                //   要回执但特征不支持回执 → 降级为无回执；
                                //   要无回执但特征只支持回执 → 升级为回执；
                                //   两者都没有 → 明确报 characteristic_not_writable。
                                val props = ch.properties
                                val canWrite = (props and BluetoothGattCharacteristic.PROPERTY_WRITE) != 0
                                val canWriteNoResp =
                                    (props and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0
                                if (!canWrite && !canWriteNoResp) {
                                    result.success(
                                        mapOf("ok" to false, "error" to "characteristic_not_writable")
                                    )
                                } else {
                                    val useResp = when {
                                        withResp && canWrite -> true
                                        canWriteNoResp -> false
                                        else -> true
                                    }
                                    if (useResp && pendingWriteResult != null) {
                                        // 上一笔带回执的写还没收到回调；Android 会拒绝并发写。
                                        result.success(mapOf("ok" to false, "error" to "write_busy"))
                                    } else {
                                        ch.writeType = if (useResp)
                                            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                                        else BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
                                        val maxPayload = (currentMtu - 3).coerceAtLeast(20)
                                        if (useResp && bytes.size > maxPayload) {
                                            result.success(
                                                mapOf("ok" to false, "error" to "write_too_long")
                                            )
                                        } else if (!useResp && bytes.size > maxPayload) {
                                            // 无回执长帧（DUML 配对帧 51B）按 MTU 分片，
                                            // 否则会被协议栈截断，相机收不到完整命令。
                                            result.success(
                                                mapOf("ok" to writeChunked(g, ch, bytes, maxPayload))
                                            )
                                        } else {
                                            ch.value = bytes
                                            val ok = g.writeCharacteristic(ch)
                                            if (!useResp) {
                                                result.success(mapOf("ok" to ok))
                                            } else if (!ok) {
                                                result.success(
                                                    mapOf("ok" to false, "error" to "write_call_failed")
                                                )
                                            } else {
                                                pendingWriteResult = result
                                                pendingWriteUuid = ch.uuid.toString()
                                                // 设备断连/协议栈卡死时回调可能永远不来，超时放掉结果。
                                                handler.postDelayed({
                                                    if (pendingWriteResult === result) {
                                                        failPendingWrite("write_timeout")
                                                    }
                                                }, 3000)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    "subscribeBleCharacteristic" -> {
                        val addr = call.argument<String>("address")
                        val svc = call.argument<String>("serviceUuid") ?: ""
                        val chr = call.argument<String>("characteristicUuid") ?: ""
                        val g = gatt
                        if (g == null || addr == null || g.device.address != addr) {
                            result.success(mapOf("ok" to false, "error" to "not_connected"))
                        } else {
                            val ch = findCharacteristic(svc, chr)
                            if (ch == null) {
                                result.success(mapOf("ok" to false, "error" to "characteristic_not_found"))
                            } else {
                                enableNotify(g, ch)
                                result.success(mapOf("ok" to true))
                            }
                        }
                    }
                    "unsubscribeBleCharacteristic" -> {
                        val svc = call.argument<String>("serviceUuid") ?: ""
                        val chr = call.argument<String>("characteristicUuid") ?: ""
                        val g = gatt
                        if (g != null) {
                            val ch = findCharacteristic(svc, chr)
                            if (ch != null) g.setCharacteristicNotification(ch, false)
                        }
                        result.success(null)
                    }
                    "readBleCharacteristic" -> {
                        val addr = call.argument<String>("address")
                        val svc = call.argument<String>("serviceUuid") ?: ""
                        val chr = call.argument<String>("characteristicUuid") ?: ""
                        val g = gatt
                        if (g == null || addr == null || g.device.address != addr) {
                            result.error("NOT_CONNECTED", "not_connected", null)
                        } else {
                            val ch = findCharacteristic(svc, chr)
                            if (ch == null) {
                                result.error("NOT_FOUND", "characteristic_not_found", null)
                            } else {
                                pendingReadResult = result
                                pendingReadUuid = ch.uuid.toString()
                                if (!g.readCharacteristic(ch)) {
                                    pendingReadResult = null
                                    pendingReadUuid = null
                                    result.error("READ_FAILED", "read_call_failed", null)
                                }
                            }
                        }
                    }
                    "getConnectedWifiSsid" -> {
                        try {
                            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as android.net.wifi.WifiManager
                            var ssid = wm.connectionInfo?.ssid?.trim('"')
                            if (ssid == null || ssid == "<unknown ssid>" || ssid.isEmpty()) ssid = null
                            result.success(ssid)
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    // 设备中心：自动连接 DriveTrack-* 热点（Android 10+）。
                    "connectDeviceHotspot" -> {
                        val prefix = call.argument<String>("prefix") ?: "DriveTrack-"
                        val password = call.argument<String>("password") ?: ""
                        connectDeviceHotspot(prefix, password, result)
                    }
                    // 页面轮询补判：热点是否已真正就绪（含系统确认框晚点确认）。
                    "getDeviceHotspotStatus" -> {
                        result.success(mapOf("connected" to hotspotAvailable))
                    }
                    "disconnectDeviceHotspot" -> {
                        clearHotspotBinding()
                        result.success(true)
                    }
                    "stopBleScan" -> {
                        try { bluetoothAdapter?.bluetoothLeScanner?.stopScan(bleScanCallback) } catch (_: Exception) {}
                        try { btGpsManager?.stopUnfilteredScan() } catch (_: Exception) {}
                        result.success(null)
                    }
                    "connectBle" -> {
                        val addr = call.argument<String>("address")
                        // 开机自动重连传 false：直接 connectGatt，绝不主动 createBond
                        // 拉系统 PIN 配对框；用户手动连接仍保持原配对流程。
                        val requestBond = call.argument<Boolean>("requestBond") ?: true
                        if (addr != null) {
                            lastBleAddress = addr
                            reconnectAttempts = 0
                            val dev = bluetoothAdapter?.getRemoteDevice(addr)
                            gatt?.close()
                            if (dev != null) {
                                if (!requestBond || dev.bondState == BluetoothDevice.BOND_BONDED) {
                                    connectGattForDevice(dev)
                                } else {
                                    bondThenConnect(dev, addr)
                                    dev.createBond()
                                }
                            }
                        }
                        result.success(null)
                    }
                    // v1.8.9 独立相机 GATT 通道：与遥测硬件主 gatt 并存。
                    // connectCameraBle 只连 cameraGatt，不 close 主 gatt、不动
                    // lastBleAddress、不触发 autoReconnect。服务发现完成后回 ok。
                    "connectCameraBle" -> {
                        val addr = call.argument<String>("address")
                        if (addr.isNullOrEmpty()) {
                            result.success(mapOf("ok" to false, "error" to "no_address"))
                        } else {
                            val dev = bluetoothAdapter?.getRemoteDevice(addr)
                            if (dev == null) {
                                result.success(mapOf("ok" to false, "error" to "no_device"))
                            } else {
                                try { cameraGatt?.close() } catch (_: Exception) {}
                                cameraGatt = null
                                cameraMtu = 23
                                cameraWantedMtu = call.argument<Int>("mtu") ?: 0
                                cameraPendingWrite?.success(mapOf("ok" to false, "error" to "replaced"))
                                cameraPendingWrite = null
                                cameraPendingWriteUuid = null
                                cameraPendingConnect = result
                                cameraGatt = dev.connectGatt(this@MainActivity, false, cameraGattCallback)
                            }
                        }
                    }
                    "subscribeCameraBleCharacteristic" -> {
                        val svc = call.argument<String>("serviceUuid") ?: ""
                        val chr = call.argument<String>("characteristicUuid") ?: ""
                        val g = cameraGatt
                        if (g == null) {
                            result.success(mapOf("ok" to false, "error" to "not_connected"))
                        } else {
                            val ch = findCharacteristicIn(g, svc, chr)
                            if (ch == null) {
                                result.success(mapOf("ok" to false, "error" to "characteristic_not_found"))
                            } else {
                                enableNotify(g, ch)
                                result.success(mapOf("ok" to true))
                            }
                        }
                    }
                    "writeCameraBleCharacteristic" -> {
                        val svc = call.argument<String>("serviceUuid") ?: ""
                        val chr = call.argument<String>("characteristicUuid") ?: ""
                        val bytes = when (val raw = call.argument<Any>("bytes")) {
                            is ByteArray -> raw
                            is List<*> -> raw.map { (it as Number).toByte() }.toByteArray()
                            else -> ByteArray(0)
                        }
                        // v1.9.0-test18：withResponse=false 走无回执写并按本通道
                        // MTU 分片（DJI 的 DUML 帧要 51 字节，fff4 只有
                        // WRITE_NO_RESPONSE 属性，按 DEFAULT 写会直接失败），
                        // 分片发完即返回 ok，ACK 由通知帧确认。
                        val withResponse = call.argument<Boolean>("withResponse") ?: true
                        val g = cameraGatt
                        if (g == null) {
                            result.success(mapOf("ok" to false, "error" to "not_connected"))
                        } else {
                            val ch = findCharacteristicIn(g, svc, chr)
                            if (ch == null) {
                                result.success(mapOf("ok" to false, "error" to "characteristic_not_found"))
                            } else if (!withResponse) {
                                val chunk = (cameraMtu - 3).coerceAtLeast(20)
                                val ok = writeChunked(g, ch, bytes, chunk)
                                result.success(
                                    if (ok) mapOf("ok" to true)
                                    else mapOf("ok" to false, "error" to "write_call_failed")
                                )
                            } else if (cameraPendingWrite != null) {
                                result.success(mapOf("ok" to false, "error" to "write_busy"))
                            } else {
                                ch.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                                ch.value = bytes
                                val ok = g.writeCharacteristic(ch)
                                if (!ok) {
                                    result.success(mapOf("ok" to false, "error" to "write_call_failed"))
                                } else {
                                    cameraPendingWrite = result
                                    cameraPendingWriteUuid = ch.uuid.toString()
                                    handler.postDelayed({
                                        if (cameraPendingWrite === result) {
                                            cameraPendingWrite = null
                                            cameraPendingWriteUuid = null
                                            result.success(mapOf("ok" to false, "error" to "write_timeout"))
                                        }
                                    }, 3000)
                                }
                            }
                        }
                    }
                    "disconnectCameraBle" -> {
                        try { cameraGatt?.disconnect() } catch (_: Exception) {}
                        try { cameraGatt?.close() } catch (_: Exception) {}
                        cameraGatt = null
                        cameraPendingConnect?.success(mapOf("ok" to false, "error" to "disconnected"))
                        cameraPendingConnect = null
                        cameraPendingWrite?.success(mapOf("ok" to false, "error" to "disconnected"))
                        cameraPendingWrite = null
                        cameraPendingWriteUuid = null
                        result.success(null)
                    }
                    "readBleRssi" -> {
                        val current = gatt
                        if (current == null) {
                            result.success(null)
                        } else {
                            pendingRssiResult?.success(null)
                            pendingRssiResult = result
                            try {
                                if (!current.readRemoteRssi()) {
                                    pendingRssiResult = null
                                    result.success(null)
                                }
                            } catch (_: Exception) {
                                pendingRssiResult = null
                                result.success(null)
                            }
                        }
                    }
                    "disconnectBle" -> {
                        lastBleAddress = null
                        clearBondReceiver()
                        try { gatt?.disconnect() } catch (_: Exception) {}
                        try { gatt?.close() } catch (_: Exception) {}
                        gatt = null
                        result.success(null)
                    }
                    // 外置蓝牙 GPS（BtGpsManager）：SPP + 经典发现 + 无过滤扫描。
                    "listBondedSppDevices" -> {
                        result.success(btGps().bondedDevices())
                    }
                    "connectSpp" -> {
                        val addr = call.argument<String>("address")
                        if (addr != null) btGps().connectSpp(addr)
                        result.success(null)
                    }
                    "disconnectSpp" -> {
                        btGps().disconnectSpp()
                        result.success(null)
                    }
                    "startClassicDiscovery" -> {
                        result.success(btGps().startClassicDiscovery())
                    }
                    "stopClassicDiscovery" -> {
                        btGps().stopClassicDiscovery()
                        result.success(null)
                    }
                    "scanBleUnfiltered" -> {
                        result.success(btGps().startUnfilteredBleScan())
                    }
                    // OBD（ELM327）：列已配对设备、SPP 连接/断开、发命令。
                    // 权限复用现有分步流程（Dart 侧 requestStep('extras')），
                    // 本侧不另起权限流程；连接结果与响应行走 drivetrack/obd 事件流。
                    "listBondedObdDevices" -> {
                        result.success(obd().bondedDevices())
                    }
                    "connectObd" -> {
                        val addr = call.argument<String>("address")
                        if (addr != null) obd().connect(addr)
                        result.success(null)
                    }
                    "disconnectObd" -> {
                        obd().disconnect()
                        result.success(null)
                    }
                    "sendObdCommand" -> {
                        val cmd = call.argument<String>("command") ?: ""
                        result.success(mapOf("ok" to obd().sendCommand(cmd)))
                    }
                    "setBleAutoReconnect" -> {
                        autoReconnect = call.argument<Boolean>("value") ?: true
                        result.success(null)
                    }
                    "zeroCalibrate" -> {
                        var done = false
                        val g = gatt
                        if (g != null) {
                            for (svc in g.services) {
                                if (!svc.uuid.toString().contains("1818")) continue
                                for (ch in svc.characteristics) {
                                    if (ch.uuid.toString().contains("2a66")) {
                                        ch.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                                        ch.value = byteArrayOf(0x0C)
                                        done = g.writeCharacteristic(ch)
                                    }
                                }
                            }
                        }
                        bleDataSink?.success(mapOf("type" to "calibration", "value" to if (done) 1 else 0))
                        result.success(null)
                    }
                    "startVideoRecording" -> startVideoRecording(result)
                    "stopVideoRecording" -> stopVideoRecording(result)
                    "playVideo" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            val file = File(path)
                            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "video/mp4")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivity(Intent.createChooser(intent, "播放视频"))
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("PLAY_FAILED", e.message, null)
                        }
                    }
                    "pickFile" -> {
                        val kind = call.argument<String>("kind") ?: "font"
                        pickKind = kind
                        pickResult = result
                        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                            type = if (kind == "image") "image/*" else "*/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                        }
                        try {
                            startActivityForResult(
                                Intent.createChooser(intent, "选择文件"),
                                if (kind == "image") 2002 else 2001
                            )
                        } catch (e: Exception) {
                            pickResult = null
                            result.error("PICK_FAILED", e.message, null)
                        }
                    }
                    "pickVideo" -> {
                        // 选一段系统里的视频（运动相机素材等），拷贝到
                        // filesDir/videos/imported_<ts>.mp4，返回真实路径 +
                        // 拍摄时间（DATE_TAKEN，回落文件 lastModified）。
                        // 走 ACTION_GET_CONTENT，Android 13+ 无需新存储权限。
                        videoPickResult = result
                        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                            type = "video/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                        }
                        try {
                            startActivityForResult(
                                Intent.createChooser(intent, "选择运动相机视频"),
                                2004
                            )
                        } catch (e: Exception) {
                            videoPickResult = null
                            result.error("PICK_FAILED", e.message, null)
                        }
                    }
                    // v1.7.x 本 App 视频相册页：MediaStore 查最近视频 + 缩略图
                    // （最多 60 段，避免首次进入一次性生成过多缩略图）。
                    // 无权限时返回空列表（Dart 侧退回系统选择器），绝不伪造数据。
                    "listVideos" -> {
                        Thread {
                            val out = ArrayList<Map<String, Any>>()
                            try {
                                val proj = arrayOf(
                                    MediaStore.Video.Media._ID,
                                    MediaStore.Video.Media.DISPLAY_NAME,
                                    MediaStore.Video.Media.DURATION,
                                    MediaStore.Video.Media.SIZE,
                                    MediaStore.Video.Media.DATE_TAKEN,
                                    MediaStore.Video.Media.DATE_ADDED
                                )
                                val thumbDir = File(cacheDir, "video_thumbs")
                                if (!thumbDir.exists()) thumbDir.mkdirs()
                                contentResolver.query(
                                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                                    proj,
                                    "${MediaStore.Video.Media.DURATION} > 0",
                                    null,
                                    "${MediaStore.Video.Media.DATE_ADDED} DESC"
                                )?.use { c ->
                                    val idCol = c.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
                                    val nameCol =
                                        c.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
                                    val durCol =
                                        c.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
                                    val sizeCol =
                                        c.getColumnIndexOrThrow(MediaStore.Video.Media.SIZE)
                                    val takenCol =
                                        c.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_TAKEN)
                                    val addedCol =
                                        c.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_ADDED)
                                    while (c.moveToNext() && out.size < 60) {
                                        val id = c.getLong(idCol)
                                        val uri = android.content.ContentUris.withAppendedId(
                                            MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id
                                        )
                                        val thumb = File(thumbDir, "$id.jpg")
                                        if (!thumb.exists() || thumb.length() <= 0) {
                                            try {
                                                val bmp = MediaStore.Video.Thumbnails
                                                    .getThumbnail(
                                                        contentResolver, id,
                                                        MediaStore.Video.Thumbnails.MINI_KIND,
                                                        null
                                                    )
                                                if (bmp != null) {
                                                    thumb.outputStream().use {
                                                        bmp.compress(
                                                            android.graphics.Bitmap.CompressFormat.JPEG,
                                                            80, it
                                                        )
                                                    }
                                                    bmp.recycle()
                                                }
                                            } catch (_: Exception) {
                                            }
                                        }
                                        val taken = if (!c.isNull(takenCol)) c.getLong(takenCol)
                                        else c.getLong(addedCol) * 1000L
                                        out.add(
                                            mapOf(
                                                "id" to id,
                                                "name" to (c.getString(nameCol) ?: "video_$id.mp4"),
                                                "durationMs" to c.getLong(durCol),
                                                "sizeBytes" to c.getLong(sizeCol),
                                                "dateTakenMs" to taken,
                                                "uri" to uri.toString(),
                                                "thumbPath" to
                                                    if (thumb.exists() && thumb.length() > 0)
                                                        thumb.absolutePath else ""
                                            )
                                        )
                                    }
                                }
                            } catch (_: Exception) {
                            }
                            runOnUiThread { result.success(out) }
                        }.start()
                    }
                    // v1.7.x 相册选中视频 → 拷到 App 私有目录，返回路径+拍摄时间。
                    "importVideoUri" -> {
                        Thread {
                            try {
                                val uriStr = call.argument<String>("uri") ?: ""
                                val uri = Uri.parse(uriStr)
                                val dir = File(filesDir, "videos")
                                if (!dir.exists()) dir.mkdirs()
                                val out =
                                    File(dir, "imported_${System.currentTimeMillis()}.mp4")
                                contentResolver.openInputStream(uri)?.use { input ->
                                    out.outputStream().use { output -> input.copyTo(output) }
                                }
                                if (!out.exists() || out.length() <= 0) {
                                    try { out.delete() } catch (_: Exception) {}
                                    runOnUiThread { result.success(null) }
                                    return@Thread
                                }
                                var createdMs: Long = out.lastModified()
                                try {
                                    val proj =
                                        arrayOf(MediaStore.Video.Media.DATE_TAKEN)
                                    contentResolver.query(uri, proj, null, null, null)
                                        ?.use { c ->
                                            if (c.moveToFirst()) {
                                                val idx = c.getColumnIndex(
                                                    MediaStore.Video.Media.DATE_TAKEN
                                                )
                                                if (idx >= 0 && !c.isNull(idx)) {
                                                    createdMs = c.getLong(idx)
                                                }
                                            }
                                        }
                                } catch (_: Exception) {
                                }
                                runOnUiThread {
                                    result.success(
                                        mapOf(
                                            "path" to out.absolutePath,
                                            "createdMs" to createdMs
                                        )
                                    )
                                }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("COPY_FAILED", e.message, null)
                                }
                            }
                        }.start()
                    }
                    // v1.7.x 时间轴胶片条：按 count 段抽帧写缓存，回传 jpg 路径。
                    "videoThumbnails" -> {
                        Thread {
                            val out = ArrayList<String>()
                            val path = call.argument<String>("path") ?: ""
                            val count = (call.argument<Int>("count") ?: 7).coerceIn(1, 20)
                            var retriever: MediaMetadataRetriever? = null
                            try {
                                if (path.isNotEmpty() && File(path).exists()) {
                                    val dir = File(cacheDir, "video_frames")
                                    if (!dir.exists()) dir.mkdirs()
                                    val key = Math.abs(path.hashCode())
                                    retriever = MediaMetadataRetriever()
                                    retriever.setDataSource(path)
                                    val dur = (retriever.extractMetadata(
                                        MediaMetadataRetriever.METADATA_KEY_DURATION
                                    )?.toLongOrNull() ?: 0L)
                                    if (dur > 0) {
                                        for (i in 0 until count) {
                                            val f = File(dir, "f_${key}_${i}_$count.jpg")
                                            if (!f.exists() || f.length() <= 0) {
                                                val us = dur * 1000L * i / count
                                                val bmp = retriever.getFrameAtTime(
                                                    us,
                                                    MediaMetadataRetriever
                                                        .OPTION_CLOSEST_SYNC
                                                ) ?: retriever.frameAtTime
                                                if (bmp != null) {
                                                    f.outputStream().use {
                                                        bmp.compress(
                                                            android.graphics.Bitmap.CompressFormat.JPEG,
                                                            75, it
                                                        )
                                                    }
                                                    bmp.recycle()
                                                }
                                            }
                                            if (f.exists() && f.length() > 0) {
                                                out.add(f.absolutePath)
                                            }
                                        }
                                    }
                                }
                            } catch (_: Exception) {
                            } finally {
                                try { retriever?.release() } catch (_: Exception) {}
                            }
                            runOnUiThread { result.success(out) }
                        }.start()
                    }
                    // v0.1.7 拍照打点（新增，原先只有 Camera2 视频录制，
                    // 没有静态照片通道）：系统相机 ACTION_IMAGE_CAPTURE，
                    // FileProvider 输出到 filesDir/photo_points/ 唯一文件；
                    // 取消返回 null。相机权限由 Dart 侧 requestStep('camera')
                    // 先申请；同步视频录制占用相机时部分机型可能拍不了，
                    // 失败走 error，由 Dart 侧提示、不写成照片点。
                    "takePhoto" -> {
                        try {
                            val dir = File(filesDir, "photo_points")
                            if (!dir.exists()) dir.mkdirs()
                            val file = File(dir, "photo_${System.currentTimeMillis()}.jpg")
                            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                            }
                            photoResult = result
                            photoFile = file
                            startActivityForResult(intent, 2003)
                        } catch (e: Exception) {
                            photoResult = null
                            photoFile = null
                            result.error("PHOTO_FAILED", e.message, null)
                        }
                    }
                    "shareFiles" -> {
                        val paths = call.argument<List<String>>("paths") ?: emptyList()
                        val mime = call.argument<String>("mime") ?: "text/plain"
                        val text = call.argument<String>("text") ?: ""
                        shareFiles(paths, mime, text)
                        result.success(null)
                    }
                    // v0.1.5 在线更新安装：复用 FileProvider（与视频播放 /
                    // 分享同一配置），ACTION_VIEW 调起系统安装器；用户未
                    // 授予“安装未知应用”时系统引导去授权，本侧不静默失败。
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            val file = File(path)
                            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("INSTALL_FAILED", e.message, null)
                        }
                    }
                    // 云端登录会话：Dart 调用安全存储；Keystore + AES/GCM。
                    "secureWrite" -> {
                        val key = call.argument<String>("key") ?: ""
                        val value = call.argument<String>("value") ?: ""
                        result.success(secureWriteValue(key, value))
                    }
                    "secureRead" -> {
                        val key = call.argument<String>("key") ?: ""
                        result.success(secureReadValue(key))
                    }
                    "secureDelete" -> {
                        val key = call.argument<String>("key") ?: ""
                        secureDeleteValue(key)
                        result.success(null)
                    }
                    // v1.9.0 安全加固：签名完整性 + 运行环境检测。
                    "getAppIntegrity" -> {
                        result.success(
                            mapOf(
                                "signatureSha256" to currentSignatureSha256(),
                                "signatureTrusted" to isSignatureTrusted(),
                                "rooted" to isDeviceRooted(),
                            ) + detectDebugAndHooks()
                        )
                    }
                    // 证书锁定（TOFU）：只认云端网关域名，变更只上报不阻断。
                    "checkCloudCertPin" -> {
                        val host = call.argument<String>("host") ?: ""
                        // MethodChannel 回调默认跑在主线程；checkCloudCertPin
                        // 内含 HttpsURLConnection.connect() 的 DNS 解析，主线程
                        // 网络会触发 NetworkOnMainThreadException（日志中反复
                        // 出现）。丢到单线程池，完成后回主线程交付结果。
                        Thread {
                            val out = checkCloudCertPin(host)
                            mainHandler.post { result.success(out) }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/location")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { locSink = events }
                override fun onCancel(args: Any?) { locSink = null }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/sensors")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { senSink = events }
                override fun onCancel(args: Any?) { senSink = null }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/bleDevices")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { bleDevSink = events }
                override fun onCancel(args: Any?) { bleDevSink = null }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/bleData")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { bleDataSink = events }
                override fun onCancel(args: Any?) { bleDataSink = null }
            })
        // 外置蓝牙 GPS 专用发现流（无过滤 BLE 扫描 + 经典蓝牙发现），
        // 与 bleDevices 分离，避免 GPS 扫描结果污染页级扫描列表。
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/btGpsDevices")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { btGpsDevSink = events }
                override fun onCancel(args: Any?) { btGpsDevSink = null }
            })
        // OBD（ELM327）响应行事件流（obdConnected / obdLine /
        // obdDisconnected），与 GPS / 传感器流分离，响应行不混进
        // main.dart 的 GPS 监听。
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/obd")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { obdSink = events }
                override fun onCancel(args: Any?) { obdSink = null }
            })
        // v0.1.4：GNSS 卫星事件流与 TTS 完成事件流。
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/gnss")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { gnssSink = events }
                override fun onCancel(args: Any?) { gnssSink = null }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "drivetrack/tts")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, events: EventChannel.EventSink) { ttsSink = events }
                override fun onCancel(args: Any?) { ttsSink = null }
            })
    }

    private fun hasPerm(p: String) =
        ContextCompat.checkSelfPermission(this, p) == PackageManager.PERMISSION_GRANTED

    private fun foregroundGranted(): Boolean =
        hasPerm(Manifest.permission.ACCESS_FINE_LOCATION) ||
            hasPerm(Manifest.permission.ACCESS_COARSE_LOCATION)

    private fun candidatePerms(): List<String> {
        val list = mutableListOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            list.add(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            list.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            list.add(Manifest.permission.BLUETOOTH_SCAN)
            list.add(Manifest.permission.BLUETOOTH_CONNECT)
        }
        list.add(Manifest.permission.CAMERA)
        list.add(Manifest.permission.RECORD_AUDIO)
        return list
    }

    private fun checkPermissionsMap(): Map<String, Any> {
        val backgroundGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            hasPerm(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        } else true
        val notificationsGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            hasPerm(Manifest.permission.POST_NOTIFICATIONS)
        } else true
        val bluetoothGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            hasPerm(Manifest.permission.BLUETOOTH_SCAN) &&
                hasPerm(Manifest.permission.BLUETOOTH_CONNECT)
        } else true
        // 永久拒绝判定（按任务约定）：已拒绝且 shouldShowRequestPermissionRationale
        // 为 false。注意：从未申请过时 rationale 同样为 false，因此 Dart 侧只在
        // 刚发起过一次该步请求、复查仍拒绝时，才把该列表当作永久拒绝。
        val permanentlyDenied = candidatePerms().filter { perm ->
            !hasPerm(perm) &&
                !ActivityCompat.shouldShowRequestPermissionRationale(this, perm)
        }
        return mapOf(
            "location" to foregroundGranted(),
            "foreground" to foregroundGranted(),
            "camera" to hasPerm(Manifest.permission.CAMERA),
            "microphone" to hasPerm(Manifest.permission.RECORD_AUDIO),
            "background" to backgroundGranted,
            "notifications" to notificationsGranted,
            "bluetooth" to bluetoothGranted,
            "media" to mediaPermissionNames().all { hasPerm(it) },
            "permanentlyDenied" to permanentlyDenied
        )
    }

    /// v1.7.x 读取相册视频所需权限名（按系统版本分派）。
    private fun mediaPermissionNames(): List<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            listOf(Manifest.permission.READ_MEDIA_VIDEO)
        } else {
            listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }

    private fun requestOrImmediate(
        requestCode: Int,
        step: String,
        needed: List<String>,
        result: MethodChannel.Result
    ) {
        if (needed.isEmpty()) {
            result.success(checkPermissionsMap() + mapOf("step" to step, "requested" to false))
            return
        }
        // 同 code 已有未回执的请求时不再重复拉系统框，也不覆盖旧回执：
        // 新调用直接以当前状态回执，旧回执仍等系统回调分发。
        if (pendingPermResults.containsKey(requestCode)) {
            result.success(checkPermissionsMap() + mapOf("step" to step, "requested" to false))
            return
        }
        pendingPermResults[requestCode] = result
        ActivityCompat.requestPermissions(this, needed.toTypedArray(), requestCode)
    }

    private fun requestStep(step: String, result: MethodChannel.Result) {
        when (step) {
            "foreground" -> {
                val needed = listOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ).filter { !hasPerm(it) }
                requestOrImmediate(1001, "foreground", needed, result)
            }
            "extras" -> {
                val needed = mutableListOf<String>()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    !hasPerm(Manifest.permission.POST_NOTIFICATIONS)
                ) {
                    needed.add(Manifest.permission.POST_NOTIFICATIONS)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    if (!hasPerm(Manifest.permission.BLUETOOTH_SCAN)) {
                        needed.add(Manifest.permission.BLUETOOTH_SCAN)
                    }
                    if (!hasPerm(Manifest.permission.BLUETOOTH_CONNECT)) {
                        needed.add(Manifest.permission.BLUETOOTH_CONNECT)
                    }
                }
                requestOrImmediate(1002, "extras", needed, result)
            }
            "background" -> {
                // Android 11+ 强制分步：仅在前台定位已授予时才发起后台定位请求，
                // 否则不拉系统框（打包/前置申请都会被系统静默丢弃）。
                if (!foregroundGranted()) {
                    result.success(
                        checkPermissionsMap() + mapOf(
                            "step" to "background",
                            "requested" to false,
                            "reason" to "foreground_not_granted"
                        )
                    )
                    return
                }
                val needed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                    !hasPerm(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
                ) {
                    listOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
                } else emptyList()
                requestOrImmediate(1003, "background", needed, result)
            }
            "camera" -> {
                // 按需：仅在用户勾选同步视频并开始记录时才拉相机/麦克风框，
                // 不在首屏自动申请；麦克风被拒时仍可录无声视频（本实现不设音频源）。
                val needed = listOf(
                    Manifest.permission.CAMERA,
                    Manifest.permission.RECORD_AUDIO
                ).filter { !hasPerm(it) }
                requestOrImmediate(1004, "camera", needed, result)
            }
            // v0.1.3：麦克风独立分步（仅 RECORD_AUDIO），与相机步分开。
            "microphone" -> {
                val needed = listOf(Manifest.permission.RECORD_AUDIO).filter { !hasPerm(it) }
                requestOrImmediate(1005, "microphone", needed, result)
            }
            // v1.7.x 相册视频读取：Android 13+ READ_MEDIA_VIDEO，
            // 低版本 READ_EXTERNAL_STORAGE。拒绝时 Dart 侧退回系统选择器。
            "media" -> {
                val needed = mediaPermissionNames().filter { !hasPerm(it) }
                requestOrImmediate(1006, "media", needed, result)
            }
            else -> result.error("INVALID_STEP", "Unknown permission step: $step", null)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val pending = pendingPermResults.remove(requestCode) ?: return
        val step = permStepByCode[requestCode] ?: "unknown"
        pending.success(checkPermissionsMap() + mapOf("step" to step, "requested" to true))
    }

    private fun startLocation() {
        if (!hasPerm(Manifest.permission.ACCESS_FINE_LOCATION) && !hasPerm(Manifest.permission.ACCESS_COARSE_LOCATION)) return
        locationActive = true
        registerLocationProviders()
        registerGnssCallback()
    }

    // v0.1.4：按直连模式注册 Provider。直连时只注册 GPS（网络仅辅星历，
    // 不直接出位置）；关闭时恢复 GPS + NETWORK（即 v0.1.3 原有行为）。
    private fun registerLocationProviders() {
        try {
            locationManager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000, 0f, this, Looper.getMainLooper())
        } catch (_: Exception) {}
        if (!directSatelliteMode) {
            try {
                locationManager.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 1000, 0f, this, Looper.getMainLooper())
            } catch (_: Exception) {}
        }
    }

    override fun onLocationChanged(location: Location) {
        val map = mapOf<String, Any>(
            "lat" to location.latitude,
            "lon" to location.longitude,
            "alt" to location.altitude,
            // v0.1.7：NETWORK 定位常无海拔，此时 altitude 恒为占位 0；
            // Dart 侧以 hasAlt=false 标记无效，绝不把 0 当海平面数据。
            "hasAlt" to location.hasAltitude(),
            "speed" to location.speed.toDouble(),
            "bearing" to location.bearing.toDouble(),
            "hAcc" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) location.accuracy.toDouble() else 999.0,
            "vAcc" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) location.verticalAccuracyMeters.toDouble() else 999.0,
            "sAcc" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) location.speedAccuracyMetersPerSecond.toDouble() else 999.0,
            "provider" to (location.provider ?: ""),
            // v0.1.4：最近一次 GNSS 历元的参与解算卫星数；从未收到回调时为 -1，
            // Dart 侧（Recorder 接线）收到 -1 应存 null，不要写进轨迹文件。
            "satCount" to lastGnssUsed,
            "timeMs" to location.time
        )
        runOnUiThread { locSink?.success(map) }
    }

    // ---------- v0.1.4 TTS ----------
    private fun ttsStatusMap(): Map<String, Any> {
        val map = mutableMapOf<String, Any>(
            "available" to ttsReady,
            "language" to ttsLanguage
        )
        if (!ttsReady) map["error"] = "tts_unavailable"
        return map
    }

    // TTS 引擎初始化是异步的：未完成时把调用排队，回调里依次执行；
    // 已完成时直接执行。Dart 侧保证同一时间只有一个 ttsSpeak 在途。
    private fun whenTtsReady(action: () -> Unit) {
        if (ttsInitDone) {
            action()
            return
        }
        ttsPendingActions.add(action)
        if (tts != null) return // 初始化进行中，等回调
        try {
            val initListener = TextToSpeech.OnInitListener { status ->
                ttsInitDone = true
                if (status == TextToSpeech.SUCCESS) {
                    // v1.2.1 语言候选：不少国产引擎对裸 zh 返回
                    // LANG_MISSING_DATA / LANG_NOT_SUPPORTED，却支持
                    // zh_CN，因此按 zh_CN → zh → zh_TW → 系统默认顺序
                    // 试，第一个返回 LANG_AVAILABLE /
                    // LANG_COUNTRY_AVAILABLE 的胜出；ttsLanguage 存
                    // 最终选中的语言代码原样（如 zh_CN），不再只写
                    // zh/default，系统默认回退时存其 toString() 代码。
                    val candidates = listOf(
                        java.util.Locale.SIMPLIFIED_CHINESE to "zh_CN",
                        java.util.Locale.CHINESE to "zh",
                        java.util.Locale.TRADITIONAL_CHINESE to "zh_TW",
                        java.util.Locale.getDefault() to java.util.Locale.getDefault().toString()
                    )
                    var found = false
                    for ((locale, code) in candidates) {
                        val res = tts?.setLanguage(locale)
                        if (res == TextToSpeech.LANG_AVAILABLE || res == TextToSpeech.LANG_COUNTRY_AVAILABLE) {
                            ttsLanguage = code
                            ttsReady = true
                            found = true
                            break
                        }
                    }
                    if (!found) {
                        ttsLanguage = "none"
                        ttsReady = false
                    }
                    if (ttsReady) {
                        try { tts?.setSpeechRate(ttsRate) } catch (_: Exception) {}
                        try { tts?.setPitch(ttsPitch) } catch (_: Exception) {}
                        try { tts?.setOnUtteranceProgressListener(ttsListener) } catch (_: Exception) {}
                    }
                } else {
                    ttsLanguage = "none"
                    ttsReady = false
                }
                val actions = ttsPendingActions.toList()
                ttsPendingActions.clear()
                actions.forEach { it() }
            }
            tts = if (ttsEngineOverride != null) {
                TextToSpeech(this, initListener, ttsEngineOverride)
            } else {
                TextToSpeech(this, initListener)
            }
        } catch (_: Exception) {
            ttsInitDone = true
            ttsReady = false
            ttsLanguage = "none"
            val actions = ttsPendingActions.toList()
            ttsPendingActions.clear()
            actions.forEach { it() }
        }
    }

    private val ttsListener = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String?) {}
        override fun onDone(utteranceId: String?) {
            runOnUiThread {
                abandonVoiceFocus()
                ttsSink?.success(mapOf("type" to "done", "utteranceId" to (utteranceId ?: "")))
            }
        }

        @Deprecated("Deprecated in Java")
        override fun onError(utteranceId: String?) {
            runOnUiThread {
                abandonVoiceFocus()
                ttsSink?.success(mapOf("type" to "error", "utteranceId" to (utteranceId ?: ""), "errorCode" to -1))
            }
        }

        override fun onError(utteranceId: String?, errorCode: Int) {
            // 不调 super：默认实现会转调单参数版，避免一次失败报两次。
            // v1.2.1：把原生错误码随事件回给 Dart，试听失败时不再
            // 只有一句笼统的 tts_speak_error。
            runOnUiThread {
                abandonVoiceFocus()
                ttsSink?.success(mapOf("type" to "error", "utteranceId" to (utteranceId ?: ""), "errorCode" to errorCode))
            }
        }
    }

    private fun ttsSpeak(text: String, utteranceId: String, result: MethodChannel.Result) {
        whenTtsReady {
            if (!ttsReady) {
                result.success(mapOf("ok" to false, "error" to "tts_unavailable"))
                return@whenTtsReady
            }
            try {
                val params = android.os.Bundle()
                params.putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, ttsVolume)
                requestVoiceFocus()
                val code = tts?.speak(text, TextToSpeech.QUEUE_ADD, params, utteranceId)
                if (code == TextToSpeech.SUCCESS) {
                    result.success(mapOf("ok" to true, "utteranceId" to utteranceId))
                } else {
                    result.success(mapOf("ok" to false, "error" to "tts_speak_failed"))
                }
            } catch (_: Exception) {
                result.success(mapOf("ok" to false, "error" to "tts_speak_failed"))
            }
        }
    }

    // ---------- v0.1.4 GNSS 卫星状态 ----------
    private fun registerGnssCallback() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        if (gnssCallback != null) return
        try {
            val cb = object : GnssStatus.Callback() {
                override fun onSatelliteStatusChanged(status: GnssStatus) {
                    var used = 0
                    var cn0Sum = 0.0
                    var cn0Count = 0
                    var l5 = false
                    val by = mutableMapOf<String, Int>()
                    val usedBy = mutableMapOf<String, Int>()
                    for (i in 0 until status.satelliteCount) {
                        val c = when (status.getConstellationType(i)) {
                            GnssStatus.CONSTELLATION_GPS -> "gps"
                            GnssStatus.CONSTELLATION_BEIDOU -> "beidou"
                            GnssStatus.CONSTELLATION_GALILEO -> "galileo"
                            GnssStatus.CONSTELLATION_GLONASS -> "glonass"
                            else -> "other" // QZSS / IRNSS / SBAS 统一归 other
                        }
                        by[c] = (by[c] ?: 0) + 1
                        if (status.usedInFix(i)) {
                            used++
                            usedBy[c] = (usedBy[c] ?: 0) + 1
                        }
                        // CN0 需 Android 10+；无数据时 avgCn0 发 -1，Dart 侧转 null。
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val cn0 = status.getCn0DbHz(i)
                            if (cn0 > 0) {
                                cn0Sum += cn0
                                cn0Count++
                            }
                        }
                        // L5 频点（1176.45 MHz ± 2 MHz）仅说明本历元见过 L5，
                        // 不是机型双频能力的鉴定结论，界面不得写成“支持双频”。
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            status.hasCarrierFrequencyHz(i)
                        ) {
                            val f = status.getCarrierFrequencyHz(i)
                            if (f >= 1174450000.0 && f <= 1178450000.0) l5 = true
                        }
                    }
                    lastGnssUsed = used
                    val snap: Map<String, Any> = mapOf(
                        "visible" to status.satelliteCount,
                        "used" to used,
                        "avgCn0" to if (cn0Count > 0) cn0Sum / cn0Count else -1.0,
                        "byConstellation" to by,
                        "usedByConstellation" to usedBy,
                        "l5Seen" to l5,
                        "timeMs" to System.currentTimeMillis()
                    )
                    lastGnssSnapshot = snap
                    runOnUiThread { gnssSink?.success(snap) }
                }
            }
            gnssCallback = cb
            locationManager.registerGnssStatusCallback(cb, Handler(Looper.getMainLooper()))
        } catch (_: Exception) {}
    }

    private fun unregisterGnssCallback() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val cb = gnssCallback as? GnssStatus.Callback ?: return
        try {
            locationManager.unregisterGnssStatusCallback(cb)
        } catch (_: Exception) {}
        gnssCallback = null
    }

    private fun startSensors() {
        val types = listOf(
            Sensor.TYPE_LINEAR_ACCELERATION,
            Sensor.TYPE_ACCELEROMETER,
            Sensor.TYPE_GYROSCOPE,
            Sensor.TYPE_ROTATION_VECTOR,
            Sensor.TYPE_PRESSURE
        )
        for (t in types) {
            sensorManager.getDefaultSensor(t)?.let {
                sensorManager.registerListener(this, it, SensorManager.SENSOR_DELAY_GAME)
            }
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        when (event.sensor.type) {
            Sensor.TYPE_ROTATION_VECTOR -> latestRv = event.values.copyOf()
            Sensor.TYPE_PRESSURE -> latestPressure = event.values[0]
            Sensor.TYPE_GYROSCOPE -> latestGyro = event.values.copyOf()
            // v1.5.3 压弯倾角融合：原始加速度计（含重力）供 Dart 侧
            // LeanEstimator 做重力参考；线加速度（已扣重力）不适用。
            Sensor.TYPE_ACCELEROMETER -> latestAccel = event.values.copyOf()
            Sensor.TYPE_LINEAR_ACCELERATION -> {
                val rv = latestRv
                val gyro = latestGyro
                val accel = latestAccel
                val map = mapOf<String, Any>(
                    "ax" to event.values[0].toDouble(),
                    "ay" to event.values[1].toDouble(),
                    "az" to event.values[2].toDouble(),
                    "rax" to (accel?.getOrNull(0)?.toDouble() ?: 0.0),
                    "ray" to (accel?.getOrNull(1)?.toDouble() ?: 0.0),
                    "raz" to (accel?.getOrNull(2)?.toDouble() ?: 0.0),
                    "rv" to (rv?.map { it.toDouble() } ?: emptyList<Double>()),
                    "pressure" to latestPressure.toDouble(),
                    "gx" to (gyro?.getOrNull(0)?.toDouble() ?: 0.0),
                    "gy" to (gyro?.getOrNull(1)?.toDouble() ?: 0.0),
                    "gz" to (gyro?.getOrNull(2)?.toDouble() ?: 0.0),
                    "timeMs" to System.currentTimeMillis()
                )
                runOnUiThread { senSink?.success(map) }
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun startBleScan() {
        val scanner = bluetoothAdapter?.bluetoothLeScanner ?: return
        // 同一回调重复 startScan 会以 SCAN_FAILED_ALREADY_STARTED 静默失败，
        // 新过滤不生效；先停掉上一轮。
        try { scanner.stopScan(bleScanCallback) } catch (_: Exception) {}
        // v0.1.3：scanBleWithServices 传入过滤列表时优先用它，否则用骑行三类默认过滤。
        val filters = scanServiceFilter?.mapNotNull { s ->
            try {
                val full = when {
                    s.length == 4 -> "0000$s-0000-1000-8000-00805f9b34fb"
                    s.length == 8 -> "$s-0000-1000-8000-00805f9b34fb"
                    else -> s
                }
                ScanFilter.Builder().setServiceUuid(android.os.ParcelUuid(UUID.fromString(full))).build()
            } catch (_: Exception) { null }
        }?.takeIf { it.isNotEmpty() } ?: listOf(
            ScanFilter.Builder().setServiceUuid(android.os.ParcelUuid(UUID.fromString("00001818-0000-1000-8000-00805f9b34fb"))).build(),
            ScanFilter.Builder().setServiceUuid(android.os.ParcelUuid(UUID.fromString("00001816-0000-1000-8000-00805f9b34fb"))).build(),
            ScanFilter.Builder().setServiceUuid(android.os.ParcelUuid(UUID.fromString("0000180d-0000-1000-8000-00805f9b34fb"))).build()
        )
        // v1.9.0-test18：已有 BLE 链路（遥测硬件或相机）在跑时，扫描必须降级。
        // SCAN_MODE_LOW_LATENCY 会持续占满控制器时隙，并行连接的对端（尤其是
        // 空闲 5s 就断 BLE 的 DJI）会因 supervision timeout 掉线——这正是
        // 「连上相机后再连 GPS，相机就断」的第二个成因。
        val busy = gatt != null || cameraGatt != null
        val mode = if (busy) ScanSettings.SCAN_MODE_BALANCED else ScanSettings.SCAN_MODE_LOW_LATENCY
        val settings = ScanSettings.Builder().setScanMode(mode).build()
        try {
            scanner.startScan(filters, settings, bleScanCallback)
        } catch (_: Exception) {
            try { scanner.startScan(bleScanCallback) } catch (_: Exception) {}
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // v0.1.7 拍照：成功且文件非空返回路径；取消/失败返回 null，
        // 并删掉可能残留的空文件，不留 0 字节占位。
        if (requestCode == 2003) {
            val res = photoResult
            val file = photoFile
            photoResult = null
            photoFile = null
            if (res == null) return
            if (resultCode == Activity.RESULT_OK && file != null && file.exists() && file.length() > 0) {
                res.success(file.absolutePath)
            } else {
                try { if (file != null && file.exists()) file.delete() } catch (_: Exception) {}
                res.success(null)
            }
            return
        }
        // v1.7.x 导入运动相机视频：拷贝到 filesDir/videos，返回路径+拍摄时间。
        if (requestCode == 2004) {
            val res = videoPickResult
            videoPickResult = null
            if (res == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                res.success(null)
                return
            }
            try {
                val uri = data.data!!
                val dir = File(filesDir, "videos")
                if (!dir.exists()) dir.mkdirs()
                val out = File(dir, "imported_${System.currentTimeMillis()}.mp4")
                contentResolver.openInputStream(uri)?.use { input ->
                    out.outputStream().use { output -> input.copyTo(output) }
                }
                var createdMs: Long = out.lastModified()
                try {
                    val proj =
                        arrayOf(android.provider.MediaStore.Video.Media.DATE_TAKEN)
                    contentResolver.query(uri, proj, null, null, null)?.use { c ->
                        if (c.moveToFirst()) {
                            val idx = c.getColumnIndex(
                                android.provider.MediaStore.Video.Media.DATE_TAKEN
                            )
                            if (idx >= 0 && !c.isNull(idx)) createdMs = c.getLong(idx)
                        }
                    }
                } catch (_: Exception) {
                }
                val map = HashMap<String, Any>()
                map["path"] = out.absolutePath
                map["createdMs"] = createdMs
                res.success(map)
            } catch (e: Exception) {
                res.error("COPY_FAILED", e.message, null)
            }
            return
        }
        if (requestCode != 2001 && requestCode != 2002) return
        val res = pickResult
        pickResult = null
        if (res == null) return
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            res.success(null)
            return
        }
        try {
            val uri = data.data!!
            val out = File(filesDir, if (pickKind == "image") "avatar.jpg" else "custom_font.ttf")
            contentResolver.openInputStream(uri)?.use { input ->
                out.outputStream().use { output -> input.copyTo(output) }
            }
            res.success(out.absolutePath)
        } catch (e: Exception) {
            res.error("COPY_FAILED", e.message, null)
        }
    }

    // ---------- 同步视频（无预览录制） ----------
    private fun backCameraId(cm: CameraManager): String? {
        return try {
            cm.cameraIdList.firstOrNull { id ->
                cm.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_BACK
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun buildRecorder(file: File): MediaRecorder? {
        return try {
            val cm = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val backId = backCameraId(cm) ?: return null
            val map = cm.getCameraCharacteristics(backId)
                .get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return null
            val sizes = map.getOutputSizes(MediaRecorder::class.java) ?: return null
            // 1080p 优先，设备不支持则取最大的 ≤1080p 档位。
            val size = sizes.filter { it.width <= 1920 && it.height <= 1080 }
                .maxByOrNull { it.width * it.height } ?: sizes.firstOrNull() ?: return null
            val rec = MediaRecorder()
            rec.setVideoSource(MediaRecorder.VideoSource.SURFACE)
            rec.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            rec.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
            rec.setVideoSize(size.width, size.height)
            rec.setVideoFrameRate(30)
            rec.setVideoEncodingBitRate(8_000_000)
            rec.setMaxDuration(10 * 60 * 1000) // 每段最长 10 分钟，防长途无限写满存储
            rec.setOnInfoListener { _, what, _ ->
                if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED && videoRecording) {
                    restartVideoSegment()
                }
            }
            rec.setOutputFile(file.absolutePath)
            rec.prepare()
            rec
        } catch (_: Exception) {
            null
        }
    }

    private fun newVideoFile(): File {
        val dir = File(filesDir, "videos")
        if (!dir.exists()) dir.mkdirs()
        return File(dir, "trip_${System.currentTimeMillis()}.mp4")
    }

    private fun createVideoSession(onStarted: ((Boolean) -> Unit)? = null) {
        val cam = cameraDevice
        val rec = mediaRecorder
        if (cam == null || rec == null) {
            videoRecording = false
            updateVideoRecordingState(false)
            onStarted?.invoke(false)
            return
        }
        try {
            val surface = rec.surface
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val config = SessionConfiguration(
                    SessionConfiguration.SESSION_REGULAR,
                    listOf(OutputConfiguration(surface)),
                    mainExecutor,
                    object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(session: CameraCaptureSession) {
                            captureSession = session
                            try {
                                val req = cam.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                                    .apply { addTarget(surface) }.build()
                                session.setRepeatingRequest(req, null, Handler(Looper.getMainLooper()))
                                // 只有 MediaRecorder 真正开始后才允许对外显示 REC。
                                rec.start()
                                onStarted?.invoke(true)
                            } catch (_: Exception) {
                                videoRecording = false
                                updateVideoRecordingState(false)
                                onStarted?.invoke(false)
                            }
                        }

                        override fun onConfigureFailed(session: CameraCaptureSession) {
                            videoRecording = false
                            updateVideoRecordingState(false)
                            onStarted?.invoke(false)
                        }
                    }
                )
                cam.createCaptureSession(config)
            } else {
                @Suppress("DEPRECATION")
                cam.createCaptureSession(
                    listOf(surface),
                    object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(session: CameraCaptureSession) {
                            captureSession = session
                            try {
                                val req = cam.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                                    .apply { addTarget(surface) }.build()
                                session.setRepeatingRequest(req, null, Handler(Looper.getMainLooper()))
                                rec.start()
                                onStarted?.invoke(true)
                            } catch (_: Exception) {
                                videoRecording = false
                                updateVideoRecordingState(false)
                                onStarted?.invoke(false)
                            }
                        }

                        override fun onConfigureFailed(session: CameraCaptureSession) {
                            videoRecording = false
                            updateVideoRecordingState(false)
                            onStarted?.invoke(false)
                        }
                    },
                    Handler(Looper.getMainLooper())
                )
            }
        } catch (_: Exception) {
            videoRecording = false
            updateVideoRecordingState(false)
            onStarted?.invoke(false)
        }
    }

    private fun restartVideoSegment() {
        if (!videoRecording) return
        try { captureSession?.close() } catch (_: Exception) {}
        captureSession = null
        try { mediaRecorder?.stop() } catch (_: Exception) {}
        try { mediaRecorder?.release() } catch (_: Exception) {}
        mediaRecorder = null
        val file = newVideoFile()
        val rec = buildRecorder(file)
        if (rec == null) {
            videoRecording = false
            updateVideoRecordingState(false)
            return
        }
        mediaRecorder = rec
        videoSegments.add(file.absolutePath)
        createVideoSession()
    }

    private fun updateVideoRecordingState(active: Boolean) {
        TrackService.updateVideoRecordingState(this, active)
        nativeChannel?.invokeMethod("videoRecordingState", mapOf("active" to active))
    }

    private fun startVideoRecording(result: MethodChannel.Result) {
        if (videoRecording) {
            result.success(mapOf("ok" to true, "path" to (videoSegments.lastOrNull() ?: "")))
            return
        }
        val file = newVideoFile()
        val rec = buildRecorder(file)
        if (rec == null) {
            result.success(mapOf("ok" to false, "error" to "设备不支持无预览录制（无后置摄像头或编码器不可用）"))
            return
        }
        mediaRecorder = rec
        videoSegments.add(file.absolutePath)
        videoRecording = true
        var sent = false
        try {
            val cm = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val backId = backCameraId(cm)
            if (backId == null) {
                videoRecording = false
                result.success(mapOf("ok" to false, "error" to "设备无后置摄像头"))
                return
            }
            cm.openCamera(backId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    createVideoSession(onStarted = { started ->
                        if (started) {
                            updateVideoRecordingState(true)
                            if (!sent) {
                                sent = true
                                result.success(mapOf("ok" to true, "path" to file.absolutePath))
                            }
                        } else {
                            camera.close()
                            if (cameraDevice === camera) cameraDevice = null
                            if (!sent) {
                                sent = true
                                result.success(mapOf("ok" to false, "error" to "相机会话或录像编码器启动失败"))
                            }
                        }
                    })
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    cameraDevice = null
                    videoRecording = false
                    updateVideoRecordingState(false)
                    if (!sent) {
                        sent = true
                        result.success(mapOf("ok" to false, "error" to "相机连接已断开"))
                    }
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    cameraDevice = null
                    videoRecording = false
                    updateVideoRecordingState(false)
                    if (!sent) {
                        sent = true
                        result.success(mapOf("ok" to false, "error" to "相机打开失败（错误码 $error），该设备可能不支持无预览录制"))
                    }
                }
            }, Handler(Looper.getMainLooper()))
        } catch (e: Exception) {
            videoRecording = false
            updateVideoRecordingState(false)
            if (!sent) result.success(mapOf("ok" to false, "error" to (e.message ?: "相机打开失败")))
        }
    }

    private fun stopVideoRecording(result: MethodChannel.Result) {
        result.success(releaseVideoRecording())
    }

    /** 停止并释放录像资源，返回保留的非空分段路径（不经 MethodChannel）。 */
    private fun releaseVideoRecording(): List<String> {
        videoRecording = false
        updateVideoRecordingState(false)
        try { captureSession?.close() } catch (_: Exception) {}
        captureSession = null
        try { mediaRecorder?.stop() } catch (_: Exception) {}
        try { mediaRecorder?.release() } catch (_: Exception) {}
        mediaRecorder = null
        try { cameraDevice?.close() } catch (_: Exception) {}
        cameraDevice = null
        val kept = videoSegments.filter { File(it).exists() && File(it).length() > 0 }
        videoSegments.clear()
        return kept
    }

    // Activity 真正销毁时 Flutter 引擎随之销毁，Dart Recorder 不再跑。
    // - 记录中（TrackService.recordingActive）：不要停前台服务，让它继续
    //   用自己的 LocationListener 往 native 侧车写点；下次启动合并恢复。
    // - 未在记录：停掉服务（若还在）并释放全部资源。
    // 无论是否在记录，Activity 持有的定位/传感器/相机/BLE/TTS 都要释放，
    // 否则会指向已死的 EventSink。旋转等配置变化不清理。
    override fun onDestroy() {
        if (!isChangingConfigurations) {
            locationActive = false
            try { unregisterGnssCallback() } catch (_: Exception) {}
            try { locationManager.removeUpdates(this) } catch (_: Exception) {}
            try { sensorManager.unregisterListener(this) } catch (_: Exception) {}
            try { releaseVideoRecording() } catch (_: Exception) {}
            try { bluetoothAdapter?.bluetoothLeScanner?.stopScan(bleScanCallback) } catch (_: Exception) {}
            lastBleAddress = null
            clearBondReceiver()
            try { gatt?.close() } catch (_: Exception) {}
            gatt = null
            try { cameraGatt?.close() } catch (_: Exception) {}
            cameraGatt = null
            try { btGpsManager?.stopUnfilteredScan() } catch (_: Exception) {}
            try { btGpsManager?.stopClassicDiscovery() } catch (_: Exception) {}
            try { btGpsManager?.disconnectSpp() } catch (_: Exception) {}
            try { obdManager?.disconnect() } catch (_: Exception) {}
            try { tts?.shutdown() } catch (_: Exception) {}
            tts = null
            try { customAudioPlayer?.release() } catch (_: Exception) {}
            customAudioPlayer = null
            // Flutter 引擎销毁后这些 sink 全部失效；必须置空，
            // 否则残留的 BLE/OBD/定位回调会往死引擎里送事件。
            locSink = null
            senSink = null
            bleDevSink = null
            bleDataSink = null
            btGpsDevSink = null
            obdSink = null
            pendingReadResult = null
            pendingReadUuid = null
            pendingPermResults.clear()
            if (!TrackService.recordingActive) {
                try { stopService(Intent(this, TrackService::class.java)) } catch (_: Exception) {}
            }
            mainHandler.removeCallbacksAndMessages(null)
            handler.removeCallbacksAndMessages(null)
        }
        super.onDestroy()
    }

    private fun shareFiles(paths: List<String>, mime: String, text: String) {
        val uris = paths.map { p ->
            FileProvider.getUriForFile(this, "$packageName.fileprovider", File(p))
        }
        val intent = if (uris.size > 1) {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = mime
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            }
        } else if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uris[0])
            }
        } else {
            Intent(Intent.ACTION_SEND).apply { type = "text/plain" }
        }
        intent.putExtra(Intent.EXTRA_TEXT, text)
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        startActivity(Intent.createChooser(intent, "分享行程"))
    }
}

// v0.1.7 视频回顾 PlatformView：一个 Dart AndroidView 对应一个 VideoView。
// 方法通道按视图 id 分离（drivetrack/video_view_<id>），Dart 在
// onPlatformViewCreated 后建通道并接回调，避免多段切换时串台。
// 方法：play / pause / seekTo{position} / getPosition / getDuration /
// isPlaying；回调：onPrepared{duration} / onCompleted / onError{what,extra}。
// seekTo 走 VideoView（MediaPlayer）关键帧就近定位，不是帧精确。
// 注意：本类只做应用内播放，不做烧录重编码，HUD 由 Dart 层叠加。
class DriveTrackVideoViewFactory(
    private val messenger: BinaryMessenger
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val path = (args as? Map<*, *>)?.get("path") as? String ?: ""
        return DriveTrackVideoView(context, messenger, viewId, path)
    }
}

class DriveTrackVideoView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    path: String
) : PlatformView {
    private val videoView = VideoView(context)
    private val channel = MethodChannel(messenger, "drivetrack/video_view_$viewId")

    init {
        videoView.setMediaController(null)
        // 首帧解码出来前，VideoView 的 Surface 是系统默认灰底，看起来像
        // “灰屏”。先铺一层深色背景把灰底盖住，首帧渲染出来后会自然覆盖。
        videoView.setBackgroundColor(0xFF0B0B0C.toInt())
        if (path.isNotEmpty()) {
            videoView.setVideoPath(path)
        }
        videoView.setOnPreparedListener { mp ->
            // 准备好后 seek 到 1ms 强制解码并渲染首帧：停在 0ms 时部分机型
            // 不触发渲染，会一直停在上面那层深色背景（像没加载出来）。
            // 这样进入视频同步页立刻能看到画面，不必等用户点播放。
            try {
                videoView.seekTo(1)
            } catch (_: Exception) {
            }
            channel.invokeMethod(
                "onPrepared", mapOf("duration" to mp.duration)
            )
        }
        videoView.setOnCompletionListener {
            channel.invokeMethod("onCompleted", null)
        }
        videoView.setOnErrorListener { _, what, extra ->
            channel.invokeMethod(
                "onError", mapOf("what" to what, "extra" to extra)
            )
            true
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> {
                    try {
                        videoView.start()
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("PLAY_FAILED", e.message, null)
                    }
                }
                "pause" -> {
                    try {
                        videoView.pause()
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("PAUSE_FAILED", e.message, null)
                    }
                }
                "seekTo" -> {
                    val pos = call.argument<Int>("position") ?: 0
                    try {
                        videoView.seekTo(pos)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("SEEK_FAILED", e.message, null)
                    }
                }
                "getPosition" -> result.success(videoView.currentPosition)
                "getDuration" -> result.success(videoView.duration)
                "isPlaying" -> result.success(videoView.isPlaying)
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = videoView

    override fun dispose() {
        try {
            videoView.stopPlayback()
        } catch (_: Exception) {
        }
        channel.setMethodCallHandler(null)
    }
}
