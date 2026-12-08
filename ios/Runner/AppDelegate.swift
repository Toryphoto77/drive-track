import Flutter
import UIKit

/// Flutter 3.41+ / Xcode 27 已强制要求 UIScene 生命周期：
/// - 插件注册与原生通道创建必须放到 didInitializeImplicitFlutterEngine；
/// - 不能在 application:didFinishLaunchingWithOptions: 里直接取 FlutterViewController，
///   否则在 UIScene 启动顺序下可能崩溃。
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var bridge: DriveTrackBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard bridge == nil else { return }
    let registrar = engineBridge.applicationRegistrar
    bridge = DriveTrackBridge(
      messenger: registrar.messenger(),
      registrar: registrar
    )
  }
}
