import AppKit
import BudsCore
import BudsLink
import ServiceManagement
import SwiftUI

final class BudsModel: ObservableObject {
    @Published private(set) var status: BudsClient.Status = .disconnected
    @Published private(set) var buds = BudsState()
    @Published private(set) var devices: [PairedDevice] = []

    /// Lives here and not in the view, because @State needs full Xcode to compile
    /// on recent SDKs and this project should build with the command line tools alone.
    @Published var showsBands = false
    /// Slider positions while dragging, until the earbuds confirm the new values.
    @Published private(set) var draftGains: [Float]?

    /// Non-nil while battery saver is on: the settings to go back to.
    @Published private(set) var settingsBeforeSaver: PowerSettings? {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(settingsBeforeSaver), forKey: Self.saverKey) }
    }
    @Published var savesAutomatically = UserDefaults.standard.bool(forKey: "autoSaver") {
        didSet {
            UserDefaults.standard.set(savesAutomatically, forKey: "autoSaver")
            updateSaver()
        }
    }
    private static let saverKey = "settingsBeforeSaver"
    private static let lowLevel = 20
    private var saverStarted = Date.distantPast
    /// One automatic start per discharge, so turning saver off by hand is respected.
    private var mayStartSaver = true

    @Published var alertsWhenLow = UserDefaults.standard.object(forKey: "lowAlerts") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(alertsWhenLow, forKey: "lowAlerts")
            if alertsWhenLow { notifier.askPermission() }
        }
    }
    @Published private(set) var loginProblem: String?
    @Published var usesHotKey = UserDefaults.standard.object(forKey: "hotKey") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(usesHotKey, forKey: "hotKey")
            updateHotKey()
        }
    }
    @Published private(set) var hotKeyFailed = false
    private var hotKey: HotKey?
    /// The mode just chosen with the shortcut, shown in the menu bar for a moment.
    @Published private(set) var chosenNoise: NoiseMode?
    private var chosenVersion = 0
    @Published var showsSuggestions = false
    @Published var showsSettings = false

    private let notifier = Notifier()
    private var alerts = LowBatteryAlerts()
    private var retry = RetrySchedule()
    private var lastHeard = Date.distantPast
    private var watcher: ConnectionWatcher?
    private var wakeObserver: NSObjectProtocol?

    @Published var listeningTo = ""
    @Published private(set) var advice: ListeningAdvice?
    @Published private(set) var isThinking = false

    private var estimator = BatteryEstimator()
    private var ticks = 0
    private static let usageKey = "batteryHistory"
    @Published private(set) var isPlaying = false
    @Published var showsHealth = false

    private let client = BudsClient()
    private var draftVersion = 0
    private var timer: Timer?
    private var targetWasConnected = false
    private static let savedKey = "deviceAddress"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.saverKey) {
            settingsBeforeSaver = try? JSONDecoder().decode(PowerSettings.self, from: data)
        }
        client.onChange = { [weak self] in
            guard let self = self else { return }
            self.status = self.client.status
            self.buds = self.client.state
            self.rememberCase()
            self.updateSaver()
            if self.alertsWhenLow { self.alerts.check(self.buds).forEach(self.notifier.show) }
            if case .ready = self.status { self.retry.reset() }
        }
        client.onFrame = { [weak self] frame in
            self?.lastHeard = Date()
            // A bud went into or came out of the case, so its battery reading is out of date.
            if frame.opcode == Opcode.inCaseChanged {
                DispatchQueue.main.async { self?.client.send([.readBattery]) }
            }
        }
        if alertsWhenLow { notifier.askPermission() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // A channel rarely survives sleep, even when it still looks open.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                self?.retry.reset()
                if self?.target?.isConnected == true { self?.reconnect() }
            }
        }
        if let data = UserDefaults.standard.data(forKey: Self.usageKey),
           let saved = try? JSONDecoder().decode(BatteryEstimator.self, from: data) {
            estimator = saved
        }
        updateHotKey()
        refreshDevices()
        watcher = ConnectionWatcher { [weak self] in self?.refreshDevices() }
        // Kept as a safety net, and to pace retries and battery measurements.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refreshDevices()
            self?.measureBattery()
        }
    }

    /// The device picked by the user, or else the first connected one named like Moto buds.
    var target: PairedDevice? {
        let saved = UserDefaults.standard.string(forKey: Self.savedKey)
        return devices.first { $0.id == saved }
            ?? devices.first { $0.looksLikeMoto && $0.isConnected }
    }

    /// The case has no link of its own. Its level only arrives through a bud sitting in it,
    /// so keep the last one, with its time, for when both buds are out.
    var lastCase: (percent: Int, date: Date)? {
        guard let id = target?.id,
              let saved = UserDefaults.standard.dictionary(forKey: "lastCase-" + id),
              let percent = saved["percent"] as? Int, let date = saved["date"] as? Date else { return nil }
        return (percent, date)
    }

    private func rememberCase() {
        guard let id = target?.id, let level = buds.chargingCase else { return }
        UserDefaults.standard.set(["percent": level.percent, "date": Date()] as [String: Any],
                                  forKey: "lastCase-" + id)
    }

    /// Whether the earbuds are connected to this Mac at all.
    var isConnected: Bool { target?.isConnected == true }

    struct MenuBarLook: Equatable {
        let symbols: [String] // first one that exists on this macOS is used
        let title: String
    }

    /// Shows one bud when only one is in use, and nothing at all when disconnected.
    var menuBarLook: MenuBarLook? {
        guard isConnected else { return nil }
        if let mode = chosenNoise { return .init(symbols: ["earbuds"], title: " " + mode.title) }
        func percent(_ b: Battery?) -> String { b.map { " \($0.percent)%" } ?? "" }
        switch (buds.isLeftInUse, buds.isRightInUse) {
        case (true, false): return .init(symbols: ["earbud.left", "earbuds"], title: " L" + percent(buds.left))
        case (false, true): return .init(symbols: ["earbud.right", "earbuds"], title: " R" + percent(buds.right))
        case (true, true): return .init(symbols: ["earbuds"], title: lowestBattery.map { " \($0)%" } ?? "")
        case (false, false): return .init(symbols: ["earbuds"], title: "")
        }
    }

    private func updateHotKey() {
        hotKey = nil // release the old one first, or registering again fails
        if usesHotKey { hotKey = HotKey(controlOptionN: { [weak self] in self?.stepNoise() }) }
        hotKeyFailed = usesHotKey && hotKey == nil
    }

    /// Off, noise cancelling, transparency, off...
    private func stepNoise() {
        // Continue from the last choice, so quick presses do not wait for the buds to answer.
        guard case .ready = status, let current = chosenNoise ?? buds.noise else {
            NSSound.beep()
            return
        }
        let mode = current.next
        chosenNoise = mode
        chosenVersion += 1
        let version = chosenVersion
        send(.setNoise(mode))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.chosenVersion == version { self?.chosenNoise = nil }
        }
    }

    var startsAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setStartsAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch {
            loginProblem = "macOS refused: \(error.localizedDescription)"
        }
    }

    var lowestBattery: Int? {
        [buds.left, buds.right].compactMap { $0?.percent }.min()
    }

    func choose(_ device: PairedDevice) {
        UserDefaults.standard.set(device.id, forKey: Self.savedKey)
        client.connect(to: device.id)
    }

    func reconnect() {
        if let target = target { client.connect(to: target.id) }
    }

    func send(_ command: Command) { client.send([command]) }

    /// Runs every 5 seconds, but asks the buds only every 3 minutes, which costs them next to nothing.
    private func measureBattery() {
        guard case .ready = status else { return }
        let playing = target.map { AudioActivity.isActive(bluetoothAddress: $0.id) } ?? false
        if playing != isPlaying {
            isPlaying = playing
            client.send([.readBattery]) // a fresh level at both ends of a listening stretch
        }
        estimator.observe(buds, playing: playing, at: Date())
        ticks += 1
        if ticks % 36 == 0 { checkConnection() }
        if ticks % 12 == 0 {
            UserDefaults.standard.set(try? JSONEncoder().encode(estimator), forKey: Self.usageKey)
        }
    }

    /// Reads the battery, and treats silence as a dead connection that needs reopening.
    private func checkConnection() {
        let asked = Date()
        client.send([.readBattery])
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, case .ready = self.status, self.lastHeard < asked else { return }
            self.reconnect()
        }
    }

    func timeLeft(noiseControl: Bool) -> BatteryEstimator.Estimate? {
        estimator.estimate(buds, noiseControl: noiseControl, at: Date())
    }

    var currentDrain: Double? { isPlaying ? estimator.currentDrain : nil }
    var health: [BatteryEstimator.Health] { estimator.health(at: Date()) }

    func suggest() {
        let text = listeningTo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isThinking else { return }
        isThinking = true
        advice = nil
        let level = lowestBattery
        let prompt = "I am about to play: \(text.prefix(300))\nLowest bud battery: \(level.map { "\($0)%" } ?? "unknown")"
        Task { @MainActor [weak self] in
            let reply = await Advisor.ask(prompt)
            let answer = reply.flatMap { ListeningAdvice(reply: $0) } ?? ListeningAdvice(basicFor: text)
            self?.advice = answer.respecting(lowestBattery: level)
            self?.isThinking = false
        }
    }

    /// Suggestions are applied only when the user asks.
    func applyAdvice() {
        guard let advice = advice else { return }
        if buds.noise != advice.noise { send(.setNoise(advice.noise)) }
        applyGains(advice.preset.gains)
    }

    var isSaving: Bool { settingsBeforeSaver != nil }

    func setSaver(_ on: Bool) {
        guard case .ready = status, on != isSaving else { return }
        if on {
            let current = PowerSettings(buds)
            saverStarted = Date()
            settingsBeforeSaver = current
            client.send(current.saveCommands)
        } else if let previous = settingsBeforeSaver {
            settingsBeforeSaver = nil
            client.send(previous.restoreCommands)
        }
    }

    private func updateSaver() {
        // Noise control switched back on, here or by touching a bud: saver is over.
        // The delay gives saver's own commands time to be confirmed first.
        if isSaving, let noise = buds.noise, noise != .off, Date().timeIntervalSince(saverStarted) > 5 {
            settingsBeforeSaver = nil
        }

        let inUse = [buds.left, buds.right].compactMap { $0 }.filter { !$0.charging }
        guard let lowest = inUse.map(\.percent).min() else { return }
        if lowest > Self.lowLevel + 10 { mayStartSaver = true }
        // Wait for the noise mode, or there would be nothing known to restore later.
        if savesAutomatically, mayStartSaver, !isSaving, lowest <= Self.lowLevel, buds.noise != nil,
           case .ready = status {
            mayStartSaver = false
            setSaver(true)
        }
    }

    var gains: [Float]? { draftGains ?? buds.equalizer?.gains }

    /// What is playing now, as the earbuds report it.
    var soundName: String {
        if let draft = draftGains { return SoundPreset.matching(draft)?.title ?? "Custom" }
        guard let active = buds.soundPreset else { return "Choose" }
        if active != Equalizer.presetID { return Self.builtInName(active) }
        return gains.flatMap { SoundPreset.matching($0) }?.title ?? "Custom"
    }

    /// The earbuds give numbers without names, so do not pretend to know the names.
    static func builtInName(_ id: UInt8) -> String { "Motorola \(id)" }

    func chooseBuiltIn(_ id: UInt8) {
        draftVersion += 1
        draftGains = nil
        client.send([.setPreset(id)])
    }

    func dragGain(_ band: Int, to value: Float) {
        guard var gains = gains, gains.indices.contains(band) else { return }
        gains[band] = (value * 2).rounded() / 2 // half-decibel steps
        draftVersion += 1
        draftGains = gains
    }

    /// Sends once per change, not for every pixel of a drag.
    func applyGains(_ gains: [Float]? = nil) {
        guard let current = buds.equalizer, let wanted = gains ?? draftGains else { return }
        draftVersion += 1
        let version = draftVersion
        draftGains = wanted
        // Select the custom equalizer as well, because stored gains alone are not audible.
        client.send([.setPreset(Equalizer.presetID), .setEQ(current.with(gains: wanted))])
        // By now the read-back has arrived, so show what the earbuds really stored.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.draftVersion == version { self?.draftGains = nil }
        }
    }

    private func refreshDevices() {
        devices = BudsClient.pairedDevices()
        let connected = target?.isConnected ?? false
        if connected != targetWasConnected { retry.reset() }
        if !connected && targetWasConnected { client.disconnect() }
        targetWasConnected = connected

        // Covers both the buds appearing and the control channel dropping later.
        guard connected else { return }
        switch status {
        case .disconnected, .failed:
            if retry.shouldTry(at: Date()) { reconnect() }
        case .connecting, .ready:
            break
        }
    }
}
