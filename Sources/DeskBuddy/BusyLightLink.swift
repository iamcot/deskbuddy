import Foundation
import CoreBluetooth

/// Đẩy trạng thái rảnh/bận (MascotMood) xuống đèn BusyLight (ESP32-C3) qua Bluetooth LE.
/// Firmware và hướng dẫn lắp: `hardware/busylight/`.
///
/// Mặc định TẮT: chỉ tạo CBCentralManager khi người dùng bật trong menu, để máy không
/// có đèn không bị macOS hỏi quyền Bluetooth.
@MainActor
final class BusyLightLink: NSObject {
    static let enabledKey = "busyLight.enabled"
    nonisolated(unsafe) static let serviceUUID = CBUUID(string: "6F1C0001-3B0E-4D7A-9D2A-6B8E5C1A7F00")
    nonisolated(unsafe) static let stateUUID = CBUUID(string: "6F1C0002-3B0E-4D7A-9D2A-6B8E5C1A7F00")
    /// Không đổi trạng thái thì gửi lại sau chừng này giây làm heartbeat
    /// (firmware 45 giây không nghe gì thì coi như mất kết nối).
    static let heartbeat: TimeInterval = 10

    /// Byte 0 của characteristic.
    enum Light: UInt8 { case free = 0, busy = 1, waiting = 2, off = 3 }

    /// Ánh xạ mood → đèn. Pure để unit-test.
    nonisolated static func light(for mood: MascotMood) -> Light {
        switch mood {
        case .noSession, .idle: return .free
        case .working, .error:  return .busy
        case .attention:        return .waiting
        }
    }

    private(set) var status = "Tắt"
    var onStatusChange: (() -> Void)?
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var isConnected: Bool { stateChar != nil }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var stateChar: CBCharacteristic?
    private var current: Light = .free
    private var lastSent: (Light, Date)?
    private var timer: Timer?

    func start() {
        guard isEnabled else { return }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.heartbeat, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(force: true) }
        }
        setStatus("Đang bật Bluetooth…")
    }

    func stop() {
        timer?.invalidate(); timer = nil
        if let p = peripheral, let c = stateChar {
            p.writeValue(Data([Light.off.rawValue]), for: c, type: .withoutResponse)
        }
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil; stateChar = nil; central = nil
        setStatus("Tắt")
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        on ? start() : stop()
    }

    func update(mood: MascotMood) {
        current = Self.light(for: mood)
        send(force: false)
    }

    private func send(force: Bool) {
        guard let p = peripheral, let c = stateChar else { return }
        if !force, let (l, _) = lastSent, l == current { return }
        p.writeValue(Data([current.rawValue]), for: c, type: .withResponse)
        lastSent = (current, Date())
    }

    private func setStatus(_ s: String) {
        status = s
        onStatusChange?()
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { return }
        if let known = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]).first {
            connect(known); return
        }
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
        setStatus("Đang tìm đèn…")
    }

    private func connect(_ p: CBPeripheral) {
        central?.stopScan()
        peripheral = p
        p.delegate = self
        central?.connect(p, options: nil)
        setStatus("Đang kết nối…")
    }

    private func lost() {
        peripheral = nil; stateChar = nil; lastSent = nil
        guard central != nil else { return }
        setStatus("Mất kết nối, đang tìm lại…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.scan() }
    }
}

extension BusyLightLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        let state = c.state
        MainActor.assumeIsolated {
            switch state {
            case .poweredOn: scan()
            case .unauthorized: setStatus("Chưa có quyền Bluetooth (Cài đặt hệ thống › Quyền riêng tư › Bluetooth)")
            case .poweredOff: setStatus("Bluetooth của Mac đang tắt")
            default: setStatus("Bluetooth chưa sẵn sàng")
            }
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                                    advertisementData: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated { if peripheral == nil { connect(p) } }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([BusyLightLink.serviceUUID])
    }

    nonisolated func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { lost() }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { lost() }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == BusyLightLink.serviceUUID }) else { return }
        p.discoverCharacteristics([BusyLightLink.stateUUID], for: s)
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let c = s.characteristics?.first(where: { $0.uuid == BusyLightLink.stateUUID }) else { return }
        let name = p.name ?? "BusyLight"
        MainActor.assumeIsolated {
            stateChar = c
            setStatus("Đã nối \(name)")
            send(force: true)
        }
    }
}
