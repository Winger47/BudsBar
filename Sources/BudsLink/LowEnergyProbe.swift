import BudsCore
import CoreBluetooth
import Foundation

/// Read-only check of whether the earbuds can be controlled over Bluetooth LE.
/// An iPhone app has to use this route, because iOS does not let ordinary apps open RFCOMM.
/// CoreBluetooth is the same on Mac and iPhone, so the answer here should carry over.
public final class LowEnergyProbe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let log: (String) -> Void
    private let finished: (Bool) -> Void
    private var central: CBCentralManager?
    private var candidates: [CBPeripheral] = []
    private var active: CBPeripheral?
    private var writer: CBCharacteristic?
    private var pendingServices = 0
    private var otherDevices = Set<UUID>()
    private var gotReply = false
    private var step = 0

    /// All of Motorola's service UUIDs share this ending.
    private static let family = "-4899-11EE-BE56-0242AC120002"
    private static let controlService = CBUUID(string: "FC9D9FE0-4899-11EE-BE56-0242AC120002")

    public init(log: @escaping (String) -> Void, finished: @escaping (Bool) -> Void) {
        self.log = log
        self.finished = finished
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            for p in central.retrieveConnectedPeripherals(withServices: [Self.controlService]) {
                add(p, "already connected over LE")
            }
            log("Scanning for 12 seconds")
            central.scanForPeripherals(withServices: nil, options: nil)
            after(12) { [weak self] in
                guard let self = self else { return }
                self.central?.stopScan()
                self.log("Found \(self.candidates.count) possible match(es), ignored \(self.otherDevices.count) other device(s)")
                self.tryNext()
            }
        case .unauthorized:
            log("Bluetooth access is not allowed for this app")
            finished(false)
        case .poweredOff:
            log("Bluetooth is off")
            finished(false)
        default:
            break
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let isFamily = services.contains { $0.uuidString.uppercased().hasSuffix(Self.family) }
        if isFamily || name.lowercased().contains("moto") {
            add(peripheral, isFamily ? "advertises a Motorola service" : "name matches")
        } else {
            otherDevices.insert(peripheral.identifier) // counted only, never shown
        }
    }

    private func add(_ peripheral: CBPeripheral, _ reason: String) {
        guard !candidates.contains(where: { $0.identifier == peripheral.identifier }) else { return }
        candidates.append(peripheral)
        log("Candidate \(candidates.count): \(peripheral.name ?? "unnamed") (\(reason))")
    }

    private func tryNext() {
        step += 1
        if let active = active { central?.cancelPeripheralConnection(active) }
        active = nil
        writer = nil
        guard !gotReply, !candidates.isEmpty else {
            finished(gotReply)
            return
        }
        let next = candidates.removeFirst()
        active = next
        next.delegate = self
        log("Connecting to \(next.name ?? "unnamed")")
        central?.connect(next, options: nil)
        let current = step
        after(12) { [weak self] in
            guard let self = self, self.step == current else { return }
            if !self.gotReply { self.log("No usable reply from this one") }
            self.tryNext()
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("Connected, reading its services")
        peripheral.discoverServices(nil)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log("Could not connect: \(error?.localizedDescription ?? "unknown reason")")
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        pendingServices = services.count
        log("\(services.count) service(s)")
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        log("  Service \(service.uuid.uuidString)")
        var notifier: CBCharacteristic?
        for c in service.characteristics ?? [] {
            let id = c.uuid.uuidString.uppercased()
            var abilities: [String] = []
            if c.properties.contains(.read) { abilities.append("read") }
            if c.properties.contains(.write) { abilities.append("write") }
            if c.properties.contains(.writeWithoutResponse) { abilities.append("write-no-reply") }
            if c.properties.contains(.notify) { abilities.append("notify") }
            log("    \(id): \(abilities.joined(separator: ", "))")
            if id.hasPrefix("FC9D0002") { writer = c }
            if id.hasPrefix("FC9D0003") { notifier = c }
        }
        if let notifier = notifier { peripheral.setNotifyValue(true, for: notifier) }
        pendingServices -= 1
        if pendingServices == 0, writer == nil { log("  No Motorola control characteristic here") }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            log("Could not subscribe: \(error.localizedDescription)")
            return
        }
        guard let writer = writer else { return }
        log("Subscribed, sending read requests")
        let kind: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
        for (i, command) in [Command.identify, .readBattery, .readNoise].enumerated() {
            after(0.3 + Double(i) * 0.6) { [weak self] in
                guard self?.active === peripheral else { return }
                peripheral.writeValue(Data(command.frame.encodedForLowEnergy()), for: writer, type: kind)
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error { log("Write refused: \(error.localizedDescription)") }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        guard let frame = Frame(lowEnergy: [UInt8](data)) else {
            log("  Received \(data.count) bytes in an unknown format")
            return
        }
        gotReply = true
        var state = BudsState()
        state.apply(frame)
        var detail = ""
        if let left = state.left, let right = state.right {
            detail = ": left \(left.percent)%, right \(right.percent)%"
        } else if let noise = state.noise {
            detail = ": noise control is \(noise.title)"
        }
        log("  Reply to 0x\(String(frame.opcode, radix: 16))\(detail)")
    }

    private func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
