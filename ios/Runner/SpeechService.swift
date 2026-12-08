import Foundation
import AVFoundation
import Flutter

/// 语音播报（对应 Android TextToSpeech 通道）。
///
/// 语言优先中文（zh-CN → zh-TW → zh-HK → 系统当前语言）；
/// 完成/失败经 drivetrack/tts 事件流回报，队列仍由 Dart 侧管理，
/// 原生只负责单条播报，不做排队策略。
final class SpeechService: NSObject, AVSpeechSynthesizerDelegate {
  var onEvent: (([String: Any]) -> Void)?

  private let synthesizer = AVSpeechSynthesizer()
  private var audioPlayer: AVAudioPlayer?
  private var utteranceIds: [ObjectIdentifier: String] = [:]
  private var engineIdentifier = ""

  var rate: Double = 1.0
  var pitch: Double = 1.0
  var volume: Double = 1.0

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  private var languageCode: String {
    for code in ["zh-CN", "zh-TW", "zh-HK"] {
      if AVSpeechSynthesisVoice(language: code) != nil { return code }
    }
    return AVSpeechSynthesisVoice.currentLanguageCode()
  }

  private var selectedVoice: AVSpeechSynthesisVoice? {
    if !engineIdentifier.isEmpty,
       let voice = AVSpeechSynthesisVoice(identifier: engineIdentifier) {
      return voice
    }
    return AVSpeechSynthesisVoice(language: languageCode)
  }

  func status() -> [String: Any] {
    guard selectedVoice != nil else {
      return ["available": false, "language": "none", "error": "tts_unavailable"]
    }
    return ["available": true, "language": languageCode]
  }

  func speak(text: String, utteranceId: String, result: @escaping FlutterResult) {
    guard !text.isEmpty, let voice = selectedVoice else {
      result(["ok": false, "error": "tts_unavailable"])
      return
    }
    configureSession()
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    // Android 1.0 ≈ 正常语速；AVSpeechUtteranceDefaultSpeechRate 对应正常语速。
    let androidRate = max(0.25, min(2.0, rate))
    utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(androidRate)
    utterance.pitchMultiplier = Float(max(0.5, min(2.0, pitch)))
    utterance.volume = Float(max(0.0, min(1.0, volume)))
    utteranceIds[ObjectIdentifier(utterance)] = utteranceId
    synthesizer.speak(utterance)
    result(["ok": true, "utteranceId": utteranceId])
  }

  func stop() {
    synthesizer.stopSpeaking(at: .immediate)
    utteranceIds.removeAll()
  }

  /// iOS 使用系统内置语音，没有 Android 那种可安装的 TTS 引擎包。
  /// 回一个可选的“系统内置语音”，避免设置页误显示“没有引擎”。
  private static let systemEngineName = "系统内置语音"

  func engines() -> [String: Any] {
    let current = engineIdentifier.isEmpty ? SpeechService.systemEngineName : engineIdentifier
    return ["engines": [SpeechService.systemEngineName], "current": current]
  }

  func setEngine(_ identifier: String) -> Bool {
    if identifier.isEmpty || identifier == SpeechService.systemEngineName {
      engineIdentifier = ""
      return true
    }
    guard AVSpeechSynthesisVoice(identifier: identifier) != nil else { return false }
    engineIdentifier = identifier
    return true
  }

  func playFile(path: String) -> [String: Any] {
    do {
      configureSession()
      let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
      audioPlayer = player
      player.prepareToPlay()
      player.play()
      return ["ok": true]
    } catch {
      return ["ok": false, "error": "play_failed"]
    }
  }

  private func configureSession() {
    let session = AVAudioSession.sharedInstance()
    // 驾驶场景常同时录视频：用 playAndRecord 让 TTS 与相机麦克风共存，
    // defaultToSpeaker 保证导航语音从扬声器出来而不是听筒。
    try? session.setCategory(
      .playAndRecord,
      mode: .spokenAudio,
      options: [.defaultToSpeaker, .allowBluetoothA2DP, .duckOthers]
    )
    try? session.setActive(true, options: [])
  }

  // MARK: - AVSpeechSynthesizerDelegate

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = utteranceIds.removeValue(forKey: ObjectIdentifier(utterance)) ?? ""
    DispatchQueue.main.async { [weak self] in
      self?.onEvent?(["type": "done", "utteranceId": id])
    }
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    utteranceIds.removeValue(forKey: ObjectIdentifier(utterance))
    // 主动 stop 由 Dart 队列自行清理，不回报 error，避免误判播报失败。
  }
}
