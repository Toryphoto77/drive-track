import Foundation
import UIKit
import AVFoundation
import AVKit
import Flutter
import UniformTypeIdentifiers

/// 相机录制、拍照、文件选择、系统分享、系统播放器与视频 PlatformView。
///
/// 对应 Android 的 Camera2 + MediaRecorder、ACTION_GET_CONTENT、
/// ACTION_IMAGE_CAPTURE、FileProvider 分享、VideoView PlatformView。
/// 方法名与返回结构保持一致，Dart 侧无需改协议。
final class MediaService: NSObject {
  // 录制
  private let sessionQueue = DispatchQueue(label: "drivetrack.video.session")
  private var session: AVCaptureSession?
  private var movieOutput: AVCaptureMovieFileOutput?
  private var recording = false
  private var segments: [String] = []
  private var pendingStart: FlutterResult?
  private var pendingStartPath: String?
  private var pendingStop: FlutterResult?
  var onRecordingStateChanged: ((Bool) -> Void)?
  private var stopTimer: Timer?

  // 选择器回调
  private var pendingPick: FlutterResult?
  private var pendingPickKind = ""
  private var pendingPhoto: FlutterResult?

  // 系统播放器
  private var playerController: AVPlayerViewController?

  // MARK: - 视频录制

  func startVideoRecording(result: @escaping FlutterResult) {
    if recording {
      if pendingStart != nil {
        result(["ok": false, "error": "相机正在启动，请稍候"])
      } else {
        result(["ok": true, "path": segments.last ?? ""])
      }
      return
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      beginRecording(result: result)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          guard let self = self else { return }
          if granted {
            self.beginRecording(result: result)
          } else {
            result(["ok": false, "error": "相机权限未授予"])
          }
        }
      }
    default:
      result(["ok": false, "error": "相机权限未授予，请在系统设置里开启"])
    }
  }

  private func beginRecording(result: @escaping FlutterResult) {
    guard let device = AVCaptureDevice.default(
      .builtInWideAngleCamera, for: .video, position: .back
    ) else {
      result(["ok": false, "error": "设备无后置摄像头"])
      return
    }

    let capture = AVCaptureSession()
    capture.beginConfiguration()
    capture.sessionPreset = .high
    defer { capture.commitConfiguration() }

    do {
      let input = try AVCaptureDeviceInput(device: device)
      if capture.canAddInput(input) { capture.addInput(input) }
    } catch {
      result(["ok": false, "error": "相机打开失败（\(error.localizedDescription)）"])
      return
    }

    // 有麦克风授权就同步录声音；未授权时仍可录无声视频（与 Dart 侧提示一致）。
    if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
       let mic = AVCaptureDevice.default(for: .audio),
       let audioInput = try? AVCaptureDeviceInput(device: mic),
       capture.canAddInput(audioInput) {
      capture.addInput(audioInput)
    }

    let output = AVCaptureMovieFileOutput()
    guard capture.canAddOutput(output) else {
      result(["ok": false, "error": "设备不支持无预览录制（编码器不可用）"])
      return
    }
    capture.addOutput(output)
    output.maxRecordedDuration = CMTime(seconds: 10 * 60, preferredTimescale: 600)
    // TTS 播报与录制同时进行时，由 App 统一管理音频会话，避免互相打断。
    capture.automaticallyConfiguresApplicationAudioSession = false
    // iPhone 传感器自然方向是横屏；与 Android 未设置 orientationHint 的成片方向对齐。
    if let connection = output.connection(with: .video),
       connection.isVideoOrientationSupported {
      connection.videoOrientation = .landscapeRight
    }

    session = capture
    movieOutput = output
    segments = []
    recording = true

    // 录制会话由 App 自己配置，保证与 TTS 播报共用 playAndRecord。
    let audioSession = AVAudioSession.sharedInstance()
    try? audioSession.setCategory(
      .playAndRecord,
      mode: .videoRecording,
      options: [.defaultToSpeaker, .allowBluetoothA2DP]
    )
    try? audioSession.setActive(true, options: [])

    let url = newVideoFile()
    pendingStart = result
    pendingStartPath = url.path
    sessionQueue.async {
      capture.startRunning()
      output.startRecording(to: url, recordingDelegate: self)
      // Dart 成功结果延后到 didStartRecordingTo，避免没有写入就亮 REC。
    }
  }

  func stopVideoRecording(result: @escaping FlutterResult) {
    // 尚未收到 didStart 就取消时也必须应答，不能让 Dart 永久等待。
    let pending = pendingStart
    pendingStart = nil
    pendingStartPath = nil
    pending?(["ok": false, "error": "录像已取消"])
    onRecordingStateChanged?(false)
    // 用户停止或取消录像时立即撤下系统界面，文件仍在后台完成封装。
    endLiveActivity()
    guard recording else {
      result(validSegments())
      return
    }
    recording = false
    pendingStop = result
    stopTimer?.invalidate()
    stopTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { [weak self] _ in
      self?.finishStopIfNeeded(force: true)
    }
    sessionQueue.async {
      self.movieOutput?.stopRecording()
    }
  }

  private func finishStopIfNeeded(force: Bool) {
    if !force, recording { return }
    // 无待应答的停止请求时也要清理编码失败留下的会话。
    guard pendingStop != nil || session != nil || movieOutput != nil else { return }
    let pending = pendingStop
    pendingStop = nil
    stopTimer?.invalidate()
    stopTimer = nil
    endLiveActivity()
    sessionQueue.async {
      self.session?.stopRunning()
      DispatchQueue.main.async {
        self.session = nil
        self.movieOutput = nil
        pending?(self.validSegments())
      }
    }
  }

  private func endLiveActivity() {
    if #available(iOS 16.1, *) {
      VideoRecordingLiveActivityController.shared.end()
    }
  }

  private func newVideoFile() -> URL {
    let dir = URL(fileURLWithPath: DriveTrackBridge.filesDirectory())
      .appendingPathComponent("videos", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let name = "trip_\(Int(Date().timeIntervalSince1970 * 1000)).mp4"
    return dir.appendingPathComponent(name)
  }

  private func validSegments() -> [String] {
    let fm = FileManager.default
    return segments.filter { path in
      guard let attrs = try? fm.attributesOfItem(atPath: path),
            let size = attrs[.size] as? NSNumber else { return false }
      return size.intValue > 0
    }
  }

  // MARK: - 拍照

  func takePhoto(result: @escaping FlutterResult) {
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
      result(FlutterError(code: "PHOTO_FAILED", message: "设备没有可用相机", details: nil))
      return
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      presentCamera(result: result)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          if granted {
            self?.presentCamera(result: result)
          } else {
            result(FlutterError(code: "PHOTO_FAILED", message: "相机权限未授予", details: nil))
          }
        }
      }
    default:
      result(FlutterError(code: "PHOTO_FAILED", message: "相机权限未授予", details: nil))
    }
  }

  private func presentCamera(result: @escaping FlutterResult) {
    guard let host = topViewController() else {
      result(FlutterError(code: "PHOTO_FAILED", message: "无法打开相机", details: nil))
      return
    }
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.cameraDevice = .rear
    picker.mediaTypes = ["public.image"]
    picker.delegate = self
    pendingPhoto = result
    host.present(picker, animated: true)
  }

  // MARK: - 文件选择

  func pickFile(kind: String, result: @escaping FlutterResult) {
    guard let host = topViewController() else {
      result(nil)
      return
    }
    pendingPick = result
    pendingPickKind = kind
    let picker: UIDocumentPickerViewController
    if #available(iOS 14.0, *) {
      let types: [UTType] = kind == "image" ? [.image] : [.item]
      picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    } else {
      let types = kind == "image" ? ["public.image"] : ["public.item"]
      picker = UIDocumentPickerViewController(documentTypes: types, in: .import)
    }
    picker.delegate = self
    picker.allowsMultipleSelection = false
    host.present(picker, animated: true)
  }

  // MARK: - 分享 / 播放

  func share(paths: [String], mime: String, text: String, result: @escaping FlutterResult) {
    guard let host = topViewController() else {
      result(nil)
      return
    }
    var items: [Any] = paths.map { URL(fileURLWithPath: $0) }
    if !text.isEmpty { items.append(text) }
    if items.isEmpty {
      result(nil)
      return
    }
    let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
    if let popover = controller.popoverPresentationController {
      popover.sourceView = host.view
      popover.sourceRect = CGRect(
        x: host.view.bounds.midX,
        y: host.view.bounds.midY,
        width: 1,
        height: 1
      )
    }
    host.present(controller, animated: true) {
      result(nil)
    }
  }

  func playVideo(path: String, result: @escaping FlutterResult) {
    guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
      result(FlutterError(code: "PLAY_FAILED", message: "视频文件不存在", details: nil))
      return
    }
    guard let host = topViewController() else {
      result(FlutterError(code: "PLAY_FAILED", message: "无法打开播放器", details: nil))
      return
    }
    let controller = AVPlayerViewController()
    controller.player = AVPlayer(url: URL(fileURLWithPath: path))
    controller.modalPresentationStyle = .fullScreen
    playerController = controller
    host.present(controller, animated: true) {
      controller.player?.play()
      result(nil)
    }
  }

  private func topViewController() -> UIViewController? {
    var root: UIViewController?
    if #available(iOS 13.0, *) {
      root = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
        .first(where: { $0.isKeyWindow })?
        .rootViewController
    }
    if root == nil {
      root = UIApplication.shared.keyWindow?.rootViewController
    }
    var current = root
    while let presented = current?.presentedViewController {
      current = presented
    }
    return current
  }

  private func copyPickedFile(from url: URL, kind: String) -> String? {
    let fm = FileManager.default
    let dest = URL(fileURLWithPath: DriveTrackBridge.filesDirectory())
      .appendingPathComponent(kind == "image" ? "avatar.jpg" : "custom_font.ttf")
    try? fm.removeItem(at: dest)
    do {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      try fm.copyItem(at: url, to: dest)
      return dest.path
    } catch {
      return nil
    }
  }

  deinit {
    // 服务异常释放时也不能把已结束的录像留在锁屏或灵动岛。
    endLiveActivity()
    stopTimer?.invalidate()
  }
}

// MARK: - AVCaptureFileOutputRecordingDelegate

extension MediaService: AVCaptureFileOutputRecordingDelegate {
  func fileOutput(
    _ output: AVCaptureFileOutput,
    didStartRecordingTo outputFileURL: URL,
    from connections: [AVCaptureConnection]
  ) {
    DispatchQueue.main.async {
      // 收到系统真实开始写文件回调后才显示实况活动；停止后不再补建。
      guard self.recording, self.movieOutput === output else { return }
      let pending = self.pendingStart
      let path = self.pendingStartPath ?? outputFileURL.path
      self.pendingStart = nil
      self.pendingStartPath = nil
      if #available(iOS 16.1, *) {
        VideoRecordingLiveActivityController.shared.start()
      }
      self.onRecordingStateChanged?(true)
      pending?(["ok": true, "path": path])
    }
  }

  func fileOutput(
    _ output: AVCaptureFileOutput,
    didFinishRecordingTo outputFileURL: URL,
    from connections: [AVCaptureConnection],
    error: Error?
  ) {
    DispatchQueue.main.async {
      let fm = FileManager.default
      if let attrs = try? fm.attributesOfItem(atPath: outputFileURL.path),
         let size = attrs[.size] as? NSNumber,
         size.intValue > 0 {
        self.segments.append(outputFileURL.path)
      }
      if error != nil {
        // 编码、磁盘或系统中断导致失败时停止续段并完整清理。
        self.recording = false
        if let pending = self.pendingStart {
          self.pendingStart = nil
          self.pendingStartPath = nil
          pending(["ok": false, "error": "录像启动失败：\(error!.localizedDescription)"])
        }
        self.onRecordingStateChanged?(false)
        self.endLiveActivity()
        self.finishStopIfNeeded(force: true)
      } else if self.recording {
        // 到达单段 10 分钟上限：无缝开启下一段。
        let next = self.newVideoFile()
        self.movieOutput?.startRecording(to: next, recordingDelegate: self)
      } else {
        self.finishStopIfNeeded(force: false)
      }
    }
  }
}

// MARK: - 选择器代理

extension MediaService: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
  func imagePickerController(
    _ picker: UIImagePickerController,
    didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
  ) {
    picker.dismiss(animated: true)
    guard let image = info[.originalImage] as? UIImage,
          let data = image.jpegData(compressionQuality: 0.9) else {
      pendingPhoto?(nil)
      pendingPhoto = nil
      return
    }
    let dir = URL(fileURLWithPath: DriveTrackBridge.filesDirectory())
      .appendingPathComponent("photo_points", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("photo_\(Int(Date().timeIntervalSince1970 * 1000)).jpg")
    do {
      try data.write(to: file)
      pendingPhoto?(file.path)
    } catch {
      pendingPhoto?(nil)
    }
    pendingPhoto = nil
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    picker.dismiss(animated: true)
    pendingPhoto?(nil)
    pendingPhoto = nil
  }
}

extension MediaService: UIDocumentPickerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first else {
      pendingPick?(nil)
      pendingPick = nil
      return
    }
    let copied = copyPickedFile(from: url, kind: pendingPickKind)
    pendingPick?(copied)
    pendingPick = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pendingPick?(nil)
    pendingPick = nil
  }
}

// MARK: - 视频 PlatformView

final class VideoViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return DriveTrackVideoView(
      frame: frame,
      viewId: viewId,
      args: (args as? [String: Any]) ?? [:],
      messenger: messenger
    )
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }
}

private final class PlayerContainerView: UIView {
  let playerLayer = AVPlayerLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    playerLayer.videoGravity = .resizeAspect
    layer.addSublayer(playerLayer)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    playerLayer.frame = bounds
  }
}

final class DriveTrackVideoView: NSObject, FlutterPlatformView {
  private let container: PlayerContainerView
  private let player = AVPlayer()
  private let channel: FlutterMethodChannel
  private var statusObserver: NSKeyValueObservation?
  private var endObserver: NSObjectProtocol?
  private var playerItem: AVPlayerItem?
  private var preparedSent = false

  init(frame: CGRect, viewId: Int64, args: [String: Any], messenger: FlutterBinaryMessenger) {
    container = PlayerContainerView(frame: frame)
    channel = FlutterMethodChannel(
      name: "drivetrack/video_view_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }

    if let path = args["path"] as? String, !path.isEmpty {
      let item = AVPlayerItem(url: URL(fileURLWithPath: path))
      playerItem = item
      player.replaceCurrentItem(with: item)
      container.playerLayer.player = player
      observe(item: item)
      // Dart 的 onPlatformViewCreated 在工厂 create 之后才注册回调，
      // 若 item 在上一步已 ready，KVO 通知会丢失；延迟补发一次。
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
        self?.emitPreparedIfReady()
      }
    }
  }

  func view() -> UIView {
    return container
  }

  private func observe(item: AVPlayerItem) {
    statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      guard let self = self else { return }
      DispatchQueue.main.async {
        if item.status == .readyToPlay {
          self.emitPreparedIfReady()
        } else if item.status == .failed {
          self.channel.invokeMethod("onError", arguments: [
            "what": -1,
            "extra": item.error?.localizedDescription ?? "player_failed",
          ])
        }
      }
    }
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.channel.invokeMethod("onCompleted", arguments: nil)
    }
  }

  private func emitPreparedIfReady() {
    guard !preparedSent, let item = playerItem, item.status == .readyToPlay else { return }
    preparedSent = true
    let seconds = item.duration.seconds
    let durationMs = seconds.isFinite ? Int(seconds * 1000) : 0
    channel.invokeMethod("onPrepared", arguments: ["duration": durationMs])
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "play":
      player.play()
      result(nil)
    case "pause":
      player.pause()
      result(nil)
    case "seekTo":
      let position = (call.arguments as? [String: Any])?["position"] as? Int ?? 0
      let time = CMTime(value: CMTimeValue(position), timescale: 1000)
      player.seek(to: time)
      result(nil)
    case "getPosition":
      let seconds = player.currentTime().seconds
      result(seconds.isFinite ? Int(seconds * 1000) : 0)
    case "getDuration":
      let seconds = player.currentItem?.duration.seconds ?? 0
      result(seconds.isFinite ? Int(seconds * 1000) : 0)
    case "isPlaying":
      result(player.rate > 0)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  deinit {
    statusObserver?.invalidate()
    if let endObserver = endObserver {
      NotificationCenter.default.removeObserver(endObserver)
    }
    player.pause()
  }
}
