# DriveTrack release R8 保留规则
# 目标：混淆业务代码、压缩资源，同时保留 Flutter 引擎与 MethodChannel
# 反射入口。MethodChannel 的方法名是字符串匹配，本身不怕混淆；但
# FlutterActivity 子类、PlatformView 工厂、JNI 符号不能改名。

# Flutter 引擎与嵌入层
-keep class io.flutter.** { *; }
-dontwarn io.flutter.**
-keep class androidx.flutter.** { *; }

# 本 App 被 Android 系统按类名实例化的组件：Activity / Service /
# Application / Provider / BroadcastReceiver，改名会导致 Manifest 找不到。
-keep public class com.chixi.drive_track.MainActivity { *; }
-keep public class com.chixi.drive_track.TrackService { *; }
-keep public class * extends android.app.Activity
-keep public class * extends android.app.Service
-keep public class * extends android.content.BroadcastReceiver
-keep public class * extends android.content.ContentProvider
-keep public class * extends io.flutter.embedding.android.FlutterActivity

# PlatformView 工厂经 StandardMessageCodec 反射创建，保留其构造器。
-keep class com.chixi.drive_track.**PlatformViewFactory { *; }
-keep class com.chixi.drive_track.**PlatformView { *; }

# 注解与枚举保留（部分序列化依赖反射读取）
-keepattributes *Annotation*
-keepclassmembers enum * {
    public static **[] values();
    public static ** valueOf(java.lang.String);
}

# Kotlin 协程 / Kotlin 标准库
-dontwarn kotlin.**
-keepclassmembers class kotlin.Metadata { *; }
