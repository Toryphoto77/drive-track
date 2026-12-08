import Foundation
import CoreBluetooth
import Flutter

/// BLE 传感器 / 外置 GPS / OBD 的 iOS 实现（对应 Android MainActivity 的
/// 通用 GATT + BtGpsManager + ObdManager）。
///
/// iOS 约束（如实处理，不假装能力）：
/// - 不暴露设备 MAC 地址，用 CBPeripheral.identifier 的 UUID 字符串作 address，
///   Dart 侧按字符串透传即可；
/// - 不支持经典蓝牙 SPP / 经典蓝牙发现，外置 GPS 只走 BLE 通道；
/// - 系统没有“已配对设备列表”查询接口，OBD 不做系统配对列表，
///   connectObd 回执“iOS 仅支持 BLE OBD”的断开事件。
final class BluetoothService: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var onDevices: (([String: Any]) -> Void)?
  var onBtGpsDevices: (([String: Any]) -> Void)?
  var onData: (([String: Any]) -> Void)?
  var onObd: (([String: Any]) -> Void)?
  var autoReconnect = true

  private enum ScanMode: Equatable {
    case none
    case sensor
    case unfiltered
  }

  private var central: CBCentralManager?
  private var scanMode: ScanMode = .none
  private var pendingFilter: [CBUUID]?
  private var pendingMode: ScanMode = .none
  private var knownPeripherals: [UUID: CBPeripheral] = [:]
  private var connectedPeripheral: CBPeripheral?
  private var connectedAddress: String?
  private var lastAddress: String?
  private var reconnectAttempts = 0
  private var reconnectWorkItem: DispatchWorkItem?
  private var pendingReadResult: FlutterResult?
  private var pendingReadUuid: String?
  private var prevCrankRevs: Int?
  private var prevCrankTime: Int?
  private var servicesToDiscover = 0
  private var connectedEmitted = false
  private var pendingConnectAddress: String?
  private var pendingConnectTimer: Timer?

  private static let batteryService = "180f"
  private static let batteryLevel = "2a19"

  private func ensureCentral() -> CBCentralManager {
    if let central = central { return central }
    let created = CBCentralManager(delegate: self, queue: .main, options: [
      CBCentralManagerOptionShowPowerAlertKey: true,
    ])
    central = created
    return created
  }

  // MARK: - 扫描

  func startScan(filter: [String]?) {
    let central = ensureCentral()
    stopScan()
    let uuids: [CBUUID]? = {
      if let filter = filter, !filter.isEmpty {
        return filter.map { CBUUID(string: $0) }
      }
      return nil
    }()
    let effective = uuids ?? [
      CBUUID(string: "1818"),
      CBUUID(string: "1816"),
      CBUUID(string: "180d"),
    ]
    guard central.state == .poweredOn else {
      pendingMode = .sensor
      pendingFilter = effective
      return
    }
    scanMode = .sensor
    central.scanForPeripherals(
      withServices: effective,
      options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
    )
  }

  func startUnfilteredScan() -> Bool {
    let central = ensureCentral()
    stopScan()
    guard central.state == .poweredOn else {
      pendingMode = .unfiltered
      pendingFilter = nil
      return true
    }
    scanMode = .unfiltered
    central.scanForPeripherals(
      withServices: nil,
      options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
    )
    return true
  }

  func stopScan() {
    pendingMode = .none
    pendingFilter = nil
    if scanMode != .none {
      central?.stopScan()
    }
    scanMode = .none
  }

  private func resumePendingScanIfNeeded() {
    guard pendingMode != .none else { return }
    let mode = pendingMode
    let filter = pendingFilter
    pendingMode = .none
    pendingFilter = nil
    if mode == .unfiltered {
      _ = startUnfilteredScan()
    } else {
      startScan(filter: filter?.map { $0.uuidString })
    }
  }

  // MARK: - 连接

  func connect(address: String) {
    guard !address.isEmpty, let uuid = UUID(uuidString: address) else { return }
    let central = ensureCentral()
    lastAddress = address
    reconnectAttempts = 0
    if let existing = connectedPeripheral {
      central.cancelPeripheralConnection(existing)
      connectedPeripheral = nil
    }
    var peripheral = knownPeripherals[uuid]
    if peripheral == nil {
      peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first
    }
    guard let target = peripheral else {
      // 冷启动后系统还没缓存该外设：先扫一轮，按 identifier 命中后再连。
      pendingConnectAddress = address
      pendingConnectTimer?.invalidate()
      pendingConnectTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
        guard let self = self, self.pendingConnectAddress == address else { return }
        self.pendingConnectAddress = nil
        self.onData?(["type": "disconnected"])
        self.stopScan()
      }
      _ = startUnfilteredScan()
      return
    }
    stopScan()
    knownPeripherals[uuid] = target
    target.delegate = self
    central.connect(target, options: nil)
  }

  func disconnect() {
    lastAddress = nil
    pendingConnectAddress = nil
    pendingConnectTimer?.invalidate()
    pendingConnectTimer = nil
    reconnectWorkItem?.cancel()
    reconnectWorkItem = nil
    if let peripheral = connectedPeripheral {
      central?.cancelPeripheralConnection(peripheral)
    }
    connectedPeripheral = nil
    connectedAddress = nil
  }

  // MARK: - 读写订阅

  func write(address: String, service: String, characteristic: String, bytes: [Int], withResponse: Bool) -> [String: Any] {
    guard let peripheral = connectedPeripheral, connectedAddress == address else {
      return ["ok": false, "error": "not_connected"]
    }
    guard let ch = findCharacteristic(peripheral: peripheral, service: service, characteristic: characteristic) else {
      return ["ok": false, "error": "characteristic_not_found"]
    }
    let data = Data(bytes.map { UInt8(truncatingIfNeeded: $0) })
    var type: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse
    if type == .withoutResponse && !ch.properties.contains(.writeWithoutResponse) {
      type = .withResponse
    }
    peripheral.writeValue(data, for: ch, type: type)
    return ["ok": true]
  }

  func subscribe(address: String, service: String, characteristic: String, enabled: Bool) -> [String: Any] {
    guard let peripheral = connectedPeripheral, connectedAddress == address else {
      return ["ok": false, "error": "not_connected"]
    }
    guard let ch = findCharacteristic(peripheral: peripheral, service: service, characteristic: characteristic) else {
      return ["ok": false, "error": "characteristic_not_found"]
    }
    peripheral.setNotifyValue(enabled, for: ch)
    return ["ok": true]
  }

  /// 当前连接的 RSSI。CBPeripheral 只在连接/主动读取后更新 rssi，
  /// 没有缓存值时触发一次异步读取，本次先返回 nil，由上层下次轮询再取。
  func currentRssi() -> Int? {
    guard let peripheral = connectedPeripheral else { return nil }
    if let rssi = peripheral.rssi {
      return rssi.intValue
    }
    peripheral.readRSSI()
    return nil
  }

  func read(address: String, service: String, characteristic: String, result: @escaping FlutterResult) {    guard let peripheral = connectedPeripheral, connectedAddress == address else {
      result(FlutterError(code: "NOT_CONNECTED", message: "not_connected", details: nil))
      return
    }
    guard let ch = findCharacteristic(peripheral: peripheral, service: service, characteristic: characteristic) else {
      result(FlutterError(code: "NOT_FOUND", message: "characteristic_not_found", details: nil))
      return
    }
    pendingReadResult = result
    pendingReadUuid = fullUuid(ch.uuid)
    peripheral.readValue(for: ch)
  }

  func zeroCalibrate() {
    var ok = false
    if let peripheral = connectedPeripheral, connectedAddress != nil {
      for service in peripheral.services ?? [] {
        guard fullUuid(service.uuid).contains("1818") else { continue }
        for ch in service.characteristics ?? [] where fullUuid(ch.uuid).contains("2a66") {
          peripheral.writeValue(Data([0x0C]), for: ch, type: .withResponse)
          ok = true
        }
      }
    }
    onData?(["type": "calibration", "value": ok ? 1 : 0])
  }

  // MARK: - OBD

  func connectObd(address: String) {
    // iOS 侧没有系统配对列表，且 OBD 客户端的设备选择依赖该列表；
    // 如实回报断开原因，不静默挂起。
    onObd?([
      "type": "obdDisconnected",
      "address": address,
      "reason": "ios_obd_ble_only",
    ])
  }

  func disconnectObd() {
    onObd?(["type": "obdDisconnected", "reason": "manual"])
  }

  func sendObdCommand(_ command: String) -> Bool {
    return false
  }

  // MARK: - CBCentralManagerDelegate

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    if central.state == .poweredOn {
      resumePendingScanIfNeeded()
    } else {
      if scanMode != .none {
        scanMode = .none
      }
    }
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    knownPeripherals[peripheral.identifier] = peripheral
    let address = peripheral.identifier.uuidString

    if address == pendingConnectAddress {
      pendingConnectAddress = nil
      pendingConnectTimer?.invalidate()
      pendingConnectTimer = nil
      stopScan()
      peripheral.delegate = self
      central.connect(peripheral, options: nil)
      return
    }

    let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
    let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
    let uuids = services.map { fullUuid($0) }

    switch scanMode {
    case .sensor:
      onDevices?([
        "address": address,
        "name": name.isEmpty ? address : name,
        "rssi": RSSI.intValue,
        "type": sensorType(for: uuids),
        "serviceUuids": uuids,
      ])
    case .unfiltered:
      let payload: [String: Any] = [
        "type": "ble",
        "address": address,
        "name": name,
        "rssi": RSSI.intValue,
        "serviceUuids": uuids,
      ]
      onBtGpsDevices?(payload)
      // iOS 同一时刻只能有一个扫描：无过滤扫描是超集，同时投递给页级
      // 设备列表，保证运动相机页（只监听 bleDevices）也能看到 Insta360/DJI。
      onDevices?([
        "address": address,
        "name": name.isEmpty ? address : name,
        "rssi": RSSI.intValue,
        "type": sensorType(for: uuids),
        "serviceUuids": uuids,
      ])
    case .none:
      break
    }
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    connectedPeripheral = peripheral
    connectedAddress = peripheral.identifier.uuidString
    pendingConnectAddress = nil
    pendingConnectTimer?.invalidate()
    pendingConnectTimer = nil
    connectedEmitted = false
    servicesToDiscover = 0
    reconnectAttempts = 0
    peripheral.delegate = self
    peripheral.discoverServices(nil)
  }

  /// 等 GATT 服务/特征发现完成后再通知 Dart“已连接”，
  /// 避免 Dart 收到 connected 立刻订阅时特征还没就绪（iOS 发现是异步的）。
  private func finishConnectedIfNeeded() {
    guard !connectedEmitted, let peripheral = connectedPeripheral else { return }
    connectedEmitted = true
    onData?([
      "type": "connected",
      "address": peripheral.identifier.uuidString,
      // Android 的 connected 事件带广播名；Dart 侧用它判断是不是自研硬件
      // （只有自研硬件才发 start/stop 私有命令）。iOS 不能漏。
      "name": peripheral.name ?? "",
    ])
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    onData?(["type": "disconnected"])
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    onData?(["type": "disconnected"])
    connectedEmitted = false
    servicesToDiscover = 0
    if connectedPeripheral === peripheral {
      connectedPeripheral = nil
      connectedAddress = nil
    }
    // 只有断开的正是目标设备时才重连，避免切换设备时旧连接回调触发误连。
    if peripheral.identifier.uuidString == lastAddress {
      attemptReconnectIfNeeded()
    }
  }

  private func attemptReconnectIfNeeded() {
    guard autoReconnect,
          let address = lastAddress,
          let uuid = UUID(uuidString: address),
          reconnectAttempts < 6 else { return }
    reconnectAttempts += 1
    reconnectWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, self.lastAddress == address else { return }
      let central = self.ensureCentral()
      guard let peripheral = self.knownPeripherals[uuid] else { return }
      peripheral.delegate = self
      central.connect(peripheral, options: nil)
    }
    reconnectWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
  }

  // MARK: - CBPeripheralDelegate

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard error == nil else {
      finishConnectedIfNeeded()
      return
    }
    let services = peripheral.services ?? []
    if services.isEmpty {
      finishConnectedIfNeeded()
      return
    }
    servicesToDiscover = services.count
    for service in services {
      peripheral.discoverCharacteristics(nil, for: service)
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    let su = fullUuid(service.uuid)
    for ch in service.characteristics ?? [] {
      let cu = fullUuid(ch.uuid)
      if su.contains("1818") && cu.contains("2a63") {
        peripheral.setNotifyValue(true, for: ch)
      } else if su.contains("1816") && cu.contains("2a5b") {
        peripheral.setNotifyValue(true, for: ch)
      } else if su.contains("180d") && cu.contains("2a37") {
        peripheral.setNotifyValue(true, for: ch)
      } else if su.contains("180f") && cu.contains("2a19") {
        peripheral.readValue(for: ch)
      }
    }
    servicesToDiscover -= 1
    if servicesToDiscover <= 0 {
      finishConnectedIfNeeded()
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    let uuid = fullUuid(characteristic.uuid)
    if let data = characteristic.value {
      let bytes = [UInt8](data)
      parseBle(uuid: uuid, bytes: bytes)
      if uuid.contains(Self.batteryLevel), let first = bytes.first {
        onData?(["type": "battery", "value": Int(first)])
      }
    }
    if let pending = pendingReadResult, let pendingUuid = pendingReadUuid, uuid == pendingUuid {
      pendingReadResult = nil
      pendingReadUuid = nil
      if error != nil {
        pending(FlutterError(code: "READ_FAILED", message: "read_failed", details: nil))
      } else {
        pending([UInt8](characteristic.value ?? Data()).map { Int($0) })
      }
    }
  }

  // MARK: - 数据解析（与 Android parseBle 保持一致）

  private func parseBle(uuid: String, bytes: [UInt8]) {
    if uuid.contains("2a63") {
      guard bytes.count >= 3 else { return }
      let power = Int(bytes[1]) | (Int(bytes[2]) << 8)
      onData?(["type": "power", "value": Double(power)])
    } else if uuid.contains("2a5b") {
      guard !bytes.isEmpty else { return }
      var offset = 1
      let flags = Int(bytes[0])
      if flags & 0x01 != 0 { offset += 6 }
      if flags & 0x02 != 0 && bytes.count >= offset + 4 {
        let revs = u16(bytes, offset)
        let time = u16(bytes, offset + 2)
        if let prevRevs = prevCrankRevs, let prevTime = prevCrankTime {
          var dRevs = revs - prevRevs
          var dTime = time - prevTime
          if dRevs < 0 { dRevs += 65536 }
          if dTime < 0 { dTime += 65536 }
          if dTime > 0 && dRevs >= 0 {
            let cadence = Double(dRevs) / (Double(dTime) / 1024.0) * 60.0
            if cadence >= 0 && cadence <= 300 {
              onData?(["type": "cadence", "value": cadence])
            }
          }
        }
        prevCrankRevs = revs
        prevCrankTime = time
      }
    } else if uuid.contains("2a37") {
      guard !bytes.isEmpty else { return }
      let flags = Int(bytes[0])
      let hr: Int
      if flags & 0x01 == 0 {
        guard bytes.count >= 2 else { return }
        hr = Int(bytes[1])
      } else {
        guard bytes.count >= 3 else { return }
        hr = u16(bytes, 1)
      }
      onData?(["type": "hr", "value": hr])
    } else {
      onData?([
        "type": "bleNotification",
        "characteristicUuid": uuid,
        "bytes": bytes.map { Int($0) },
      ])
    }
  }

  private func u16(_ bytes: [UInt8], _ offset: Int) -> Int {
    Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
  }

  // MARK: - 工具

  private func sensorType(for uuids: [String]) -> String {
    if uuids.contains(where: { $0.contains("1818") }) { return "功率计" }
    if uuids.contains(where: { $0.contains("1816") }) { return "踏频/速度传感器" }
    if uuids.contains(where: { $0.contains("180d") }) { return "心率带" }
    return "未知传感器"
  }

  private func findCharacteristic(
    peripheral: CBPeripheral,
    service: String,
    characteristic: String
  ) -> CBCharacteristic? {
    let targetService = normalizeUuidString(service)
    let targetChar = normalizeUuidString(characteristic)
    for svc in peripheral.services ?? [] {
      let su = fullUuid(svc.uuid)
      if !su.contains(targetService) && su != targetService { continue }
      for ch in svc.characteristics ?? [] {
        let cu = fullUuid(ch.uuid)
        if cu.contains(targetChar) || cu == targetChar { return ch }
      }
    }
    return nil
  }

  /// Android 侧常传完整 128 位或 4 位短 UUID，统一展开后做包含匹配。
  private func normalizeUuidString(_ raw: String) -> String {
    let s = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if s.count == 4 { return "0000\(s)-0000-1000-8000-00805f9b34fb" }
    if s.count == 8 { return "\(s)-0000-1000-8000-00805f9b34fb" }
    return s
  }

  private func fullUuid(_ uuid: CBUUID) -> String {
    normalizeUuidString(uuid.uuidString)
  }
}
