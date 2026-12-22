import BudsCore
import Foundation
import IOBluetooth

public struct PairedDevice: Equatable, Identifiable {
    public let id: String // Bluetooth address
    public let name: String
    public let isConnected: Bool
    public var looksLikeMoto: Bool { name.lowercased().contains("moto") }
}

/// Talks to one pair of earbuds. Use it from the main thread only: IOBluetooth
/// delivers its callbacks on the run loop of the thread that opened the channel.
public final class BudsClient: NSObject {
    public enum Status: Equatable {
        case disconnected
        case connecting
        case ready(channel: UInt8)
        case failed(String)
    }

    public private(set) var status: Status = .disconnected {
        didSet { if status != oldValue { onChange?() } }
    }
    public private(set) var state = BudsState() {
        didSet { if state != oldValue { onChange?() } }
    }
    public var onChange: (() -> Void)?
    public var onLog: ((String) -> Void)?
    public var onFrame: ((Frame) -> Void)?

    /// Service UUID of the control channel: fc9d9fe0-4899-11ee-be56-0242ac120002
    private static let controlUUID: [UInt8] = [
        0xFC, 0x9D, 0x9F, 0xE0, 0x48, 0x99, 0x11, 0xEE,
        0xBE, 0x56, 0x02, 0x42, 0xAC, 0x12, 0x00, 0x02,
    ]
    /// Used if the buds do not advertise that UUID: 16 = Buds / Buds+, 28 = Buds 2.
    private static let fallbackChannels: [UInt8] = [16, 28]
    private static let commandSpacing = 0.2
    private static let openAttempts = 4
    /// Short for the first try, because that is the one macOS tends to stall. If it was only
    /// slow and completes later, it is still accepted.
    private static let firstOpenTimeout = 0.8
    private static let openTimeout = 3.0

    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    /// Opens that have not completed. On some macOS versions the first open in a process
    /// stalls silently and a retry works, but closing the stalled one can tear down the
    /// retry. So stalled opens are kept alive here and never closed.
    private var stalledOpens: [(IOBluetoothRFCOMMChannel?, ChannelDelegate)] = []
    private var channelsToTry: [UInt8] = []
    private var parser = FrameParser()
    private var queue: [Command] = []
    private var isSending = false
    private var waitingForServices = false
    /// Bumped on every attempt and teardown, so late callbacks and timers are ignored.
    private var generation = 0

    public static func pairedDevices() -> [PairedDevice] {
        let all = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        return all.compactMap { d in
            guard let address = d.addressString else { return nil }
            return PairedDevice(id: address, name: d.name ?? address, isConnected: d.isConnected())
        }
    }

    // MARK: Connecting

    public func connect(to address: String) {
        disconnect()
        guard let device = IOBluetoothDevice(addressString: address) else {
            status = .failed("Unknown device")
            return
        }
        // Opening a channel to an unconnected device would pull the buds off your phone.
        guard device.isConnected() else {
            status = .failed("Connect the earbuds to this Mac first")
            return
        }
        self.device = device
        status = .connecting

        waitingForServices = true
        // macOS usually has the service list cached, and recent versions may never
        // finish a new query, so only ask when the control service is not known yet.
        if controlChannel(of: device) != nil {
            servicesReady()
            return
        }
        let attempt = generation
        if device.performSDPQuery(self) != kIOReturnSuccess {
            servicesReady()
        } else {
            after(2, attempt) { [weak self] in self?.servicesReady() }
        }
    }

    @objc public func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in self?.servicesReady() }
    }

    private func servicesReady() {
        guard waitingForServices, let device = device else { return }
        waitingForServices = false

        for record in device.services as? [IOBluetoothSDPServiceRecord] ?? [] {
            var id: BluetoothRFCOMMChannelID = 0
            if record.getRFCOMMChannelID(&id) == kIOReturnSuccess {
                onLog?("Service on channel \(id): \(record.getServiceName() ?? "unnamed")")
            }
        }

        channelsToTry = Self.fallbackChannels
        if let advertised = controlChannel(of: device) {
            onLog?("Control service advertised on channel \(advertised)")
            channelsToTry = [advertised] // the buds told us, so there is nothing to guess
        }
        tryNextChannel()
    }

    private func controlChannel(of device: IOBluetoothDevice) -> UInt8? {
        let uuid = Self.controlUUID.withUnsafeBytes {
            IOBluetoothSDPUUID(bytes: $0.baseAddress, length: $0.count)
        }
        var id: BluetoothRFCOMMChannelID = 0
        guard let record = device.getServiceRecord(for: uuid),
              record.getRFCOMMChannelID(&id) == kIOReturnSuccess else { return nil }
        return id
    }

    private func tryNextChannel() {
        closeChannel()
        guard device != nil else { return }
        guard !channelsToTry.isEmpty else {
            status = .failed("These earbuds did not answer the control protocol")
            return
        }
        open(channelsToTry.removeFirst(), try: 1)
    }

    private func open(_ id: UInt8, try number: Int) {
        guard let device = device else { return }
        let attempt = generation
        onLog?("Opening channel \(id), try \(number) of \(Self.openAttempts)")

        var opening: IOBluetoothRFCOMMChannel?
        let delegate = ChannelDelegate()
        delegate.opened = { [weak self] result in
            guard let self = self, self.generation == attempt else { return }
            if result == kIOReturnSuccess {
                self.channelOpened(opening, id)
            } else {
                self.onLog?("Channel \(id) refused: \(hex(result))")
            }
        }
        delegate.received = { [weak self] bytes in
            guard let self = self, self.generation == attempt else { return }
            self.receive(bytes, on: id)
        }
        delegate.closed = { [weak self] in
            // Only the channel in use matters. A stalled open may close at any time.
            guard let self = self, self.generation == attempt,
                  let active = self.channel, active === opening else { return }
            self.onLog?("Channel \(id) was closed by the earbuds")
            if case .ready = self.status { self.disconnect() } else { self.tryNextChannel() }
        }

        let result = device.openRFCOMMChannelAsync(&opening, withChannelID: id, delegate: delegate)
        if result != kIOReturnSuccess {
            onLog?("Channel \(id) could not be opened: \(hex(result))")
        }
        stalledOpens.append((opening, delegate))
        waitForOpen(opening, id, try: number,
                    deadline: Date() + (number == 1 ? Self.firstOpenTimeout : Self.openTimeout))
    }

    /// Polls as well as listening, because the "open complete" callback is not reliable.
    private func waitForOpen(_ opening: IOBluetoothRFCOMMChannel?, _ id: UInt8,
                             try number: Int, deadline: Date) {
        after(0.1, generation) { [weak self] in
            guard let self = self, self.channel == nil else { return }
            if opening?.isOpen() == true {
                self.channelOpened(opening, id)
            } else if Date() < deadline {
                self.waitForOpen(opening, id, try: number, deadline: deadline)
            } else if number < Self.openAttempts {
                self.open(id, try: number + 1)
            } else {
                self.onLog?("Channel \(id) never finished opening")
                self.tryNextChannel()
            }
        }
    }

    private func channelOpened(_ opened: IOBluetoothRFCOMMChannel?, _ id: UInt8) {
        guard channel == nil, let opened = opened else { return }
        channel = opened
        onLog?("Channel \(id) is open, packet limit \(opened.getMTU()) bytes")

        // An open channel proves little. Only a valid reply proves it is the right one.
        // Some firmware may ignore the first request, so try three harmless reads.
        for (i, command) in [Command.identify, .startSession, .readBattery].enumerated() {
            after(0.05 + Double(i) * 1.2, generation) { [weak self] in
                guard let self = self, self.status == .connecting else { return }
                self.onLog?("Sending request \(i + 1) of 3")
                self.write(command)
            }
        }
        after(5, generation) { [weak self] in
            guard let self = self, self.status == .connecting else { return }
            self.onLog?("Channel \(id) opened, but no valid reply came")
            self.tryNextChannel()
        }
    }

    public func disconnect() {
        closeChannel()
        device = nil
        waitingForServices = false
        channelsToTry = []
        state = BudsState()
        status = .disconnected
    }

    private func closeChannel() {
        generation += 1
        queue = []
        isSending = false
        parser = FrameParser()
        if let channel = channel {
            _ = channel.setDelegate(nil)
            _ = channel.close()
        }
        channel = nil
    }

    // MARK: Messages

    public func send(_ commands: [Command]) {
        guard case .ready = status else { return }
        for command in commands {
            queue.append(command)
            queue += command.confirmation
        }
        sendNext()
    }

    /// Commands go out one at a time with a gap, because small firmware drops bursts.
    private func sendNext() {
        guard !isSending, !queue.isEmpty else { return }
        isSending = true
        write(queue.removeFirst())
        after(Self.commandSpacing, generation) { [weak self] in
            self?.isSending = false
            self?.sendNext()
        }
    }

    private func write(_ command: Command) {
        guard let channel = channel else { return }
        var bytes = command.frame.encoded()
        let size = bytes.count
        // The equalizer is the largest command at 195 bytes. A channel with a smaller packet
        // limit would need splitting, so refuse rather than send half a message.
        guard size <= Int(channel.getMTU()) else {
            onLog?("Message of \(size) bytes is over the packet limit")
            return
        }
        let result = bytes.withUnsafeMutableBytes {
            channel.writeSync($0.baseAddress, length: UInt16(size))
        }
        if result != kIOReturnSuccess { onLog?("Write failed: \(hex(result))") }
    }

    private func receive(_ bytes: [UInt8], on id: UInt8) {
        let hadNote = parser.trailerNote != nil
        let frames = parser.feed(bytes)
        if !hadNote, let note = parser.trailerNote { onLog?("Trailer differs (harmless): \(note)") }
        guard !frames.isEmpty else {
            // Header bytes only: the rest of a reply can hold serial numbers.
            let start = bytes.prefix(14).map { String(format: "%02x", Int($0)) }.joined(separator: " ")
            onLog?("Received \(bytes.count) bytes, no complete message yet: \(start)")
            return
        }
        var updated = state
        for frame in frames {
            updated.apply(frame)
            onFrame?(frame)
        }
        state = updated
        if status == .connecting {
            // Queue the start-up reads before announcing "ready", so they go out first.
            queue = [.startSession] + Command.readAll
            status = .ready(channel: id)
            sendNext()
        }
    }

    private func after(_ seconds: Double, _ attempt: Int, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.generation == attempt { work() }
        }
    }
}

/// One per attempt, so a callback from an old channel can never reach a new one.
private final class ChannelDelegate: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var opened: ((IOReturn) -> Void)?
    var received: (([UInt8]) -> Void)?
    var closed: (() -> Void)?

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        DispatchQueue.main.async { self.opened?(error) }
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!,
                           data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        // Copy now: the pointer is only valid during this call.
        let bytes = [UInt8](UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        DispatchQueue.main.async { self.received?(bytes) }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async { self.closed?() }
    }
}

private func hex(_ code: IOReturn) -> String {
    "0x" + String(UInt32(bitPattern: code), radix: 16)
}
