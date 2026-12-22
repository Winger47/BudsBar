import AppKit
import BudsCore
import BudsLink
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: BudsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if case .ready = model.status {
                batteries
                timeLeft
                noiseControl
                sound
                Divider()
                DisclosureGroup("Battery health", isExpanded: $model.showsHealth) {
                    health.padding(.top, 6)
                }
                DisclosureGroup("Suggest settings", isExpanded: $model.showsSuggestions) {
                    suggestion.padding(.top, 6)
                }
                DisclosureGroup("Settings", isExpanded: $model.showsSettings) {
                    VStack(alignment: .leading, spacing: 10) {
                        toggles
                        Divider()
                        saver
                        Toggle("Alert me at 20% and 10%", isOn: $model.alertsWhenLow).toggleStyle(.switch)
                        Toggle("Ctrl + Option + N changes noise control", isOn: $model.usesHotKey)
                            .toggleStyle(.switch)
                        if model.hotKeyFailed {
                            Text("Another app is probably using this shortcut.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Divider()
                        startupToggles
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
            }
            if model.status == .disconnected { startupToggles }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 320)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.target?.name ?? "No Motorola earbuds").font(.headline)
            Text(statusText).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusText: String {
        switch model.status {
        case .ready: return "Connected"
        case .connecting: return "Connecting…"
        case .failed(let reason): return reason
        case .disconnected:
            return model.target?.isConnected == true
                ? "Control connection closed, reconnecting soon"
                : "Connect your earbuds to this Mac in Bluetooth settings"
        }
    }

    private var batteries: some View {
        HStack {
            battery("Left", model.buds.left)
            Spacer()
            battery("Right", model.buds.right)
            Spacer()
            if model.buds.chargingCase == nil, let last = model.lastCase {
                lastKnownCase(last.percent, last.date)
            } else {
                battery("Case", model.buds.chargingCase)
            }
        }
    }

    /// Greyed out and dated, so an old level is never mistaken for a live one.
    private func lastKnownCase(_ percent: Int, _ date: Date) -> some View {
        VStack(spacing: 2) {
            Text("\(percent)%").font(.title3.monospacedDigit()).foregroundStyle(.secondary)
            Text("Case, \(age(of: date))").font(.caption).foregroundStyle(.secondary)
        }
        .help("Put a bud in the case with the lid open to update this")
        .accessibilityElement(children: .combine)
    }

    private func age(of date: Date) -> String {
        let minutes = Int(Date().timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if minutes < 24 * 60 { return "\(minutes / 60)h ago" }
        return "\(minutes / (24 * 60))d ago"
    }

    private func battery(_ title: String, _ value: Battery?) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                Text(value.map { "\($0.percent)%" } ?? "–")
                    .font(.title3.monospacedDigit())
                if value?.charging == true { Image(systemName: "bolt.fill").font(.caption) }
            }
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var timeLeft: some View {
        let noiseOn = model.buds.noise != .off
        if let now = model.timeLeft(noiseControl: noiseOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text("About \(BatteryEstimator.text(hours: now.hours)) of listening left").font(.headline)
                Text(timeLeftDetail(now, noiseOn))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func timeLeftDetail(_ now: BatteryEstimator.Estimate, _ noiseOn: Bool) -> String {
        var parts: [String] = []
        if let drain = model.currentDrain { parts.append("Using about \(Int(drain.rounded()))% an hour now.") }
        let side = now.isRightBud ? "right" : "left"
        parts.append(model.buds.isLeftInUse && model.buds.isRightInUse
            ? "The \(side) bud runs out first." : "Only the \(side) bud is in use.")
        if noiseOn, let off = model.timeLeft(noiseControl: false), off.hours > now.hours {
            parts.append("With noise control off: about \(BatteryEstimator.text(hours: off.hours)).")
        }
        parts.append(now.isLearned ? "Based on your own use." : "Rough guess until it learns your buds.")
        return parts.joined(separator: " ")
    }

    private var health: some View {
        let buds = model.health
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(buds, id: \.isRightBud) { bud in
                HStack(alignment: .firstTextBaseline) {
                    Text(bud.isRightBud ? "Right" : "Left")
                    Spacer()
                    Text(healthText(bud)).foregroundStyle(bud.fullChargeHours == nil ? .secondary : .primary)
                }
            }
            Text(healthNote(buds)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func healthText(_ bud: BatteryEstimator.Health) -> String {
        guard let hours = bud.fullChargeHours else {
            return String(format: "measured %.1f of %.0f hours", bud.hoursMeasured, BatteryEstimator.hoursNeeded)
        }
        let text = "\(BatteryEstimator.text(hours: hours)) per full charge"
        guard let change = bud.change, change <= -0.05 else { return text }
        return text + ", \(Int((-change * 100).rounded()))% less than at first"
    }

    private func healthNote(_ buds: [BatteryEstimator.Health]) -> String {
        guard buds.count == 2, let left = buds[0].fullChargeHours, let right = buds[1].fullChargeHours else {
            return "Keep listening through this Mac. Only time with sound playing counts."
        }
        let weaker = left < right ? "left" : "right"
        let gap = 1 - min(left, right) / max(left, right)
        if gap >= 0.25 {
            return "The \(weaker) bud lasts \(Int((gap * 100).rounded()))% less than the other. "
                + "Its battery may be worn, or it may be doing more of the work."
        }
        return "Both buds last about the same. Shown with noise control off; "
            + "typical new buds manage about 8 hours. Louder volume shortens this too."
    }

    private var suggestion: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("e.g. podcast on the metro", text: $model.listeningTo)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.suggest() }
                Button("Suggest") { model.suggest() }
                    .disabled(model.isThinking || model.listeningTo.isEmpty)
            }
            if model.isThinking { ProgressView().controlSize(.small) }
            if let advice = model.advice {
                Text("\(advice.preset.title), noise control: \(advice.noise.title.lowercased())").font(.callout)
                Text(advice.reason + (advice.isFromAI ? "" : " (Basic rules, the Mac's AI is not available.)"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Apply") { model.applyAdvice() }.controlSize(.small)
            }
        }
    }

    private var noiseControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Noise control").font(.caption).foregroundStyle(.secondary)
            Picker("Noise control", selection: Binding<NoiseMode?>(
                get: { model.buds.noise },
                set: { if let mode = $0 { model.send(.setNoise(mode)) } }
            )) {
                Text("Off").tag(NoiseMode?.some(.off))
                Text("ANC").tag(NoiseMode?.some(.cancelling))
                Text("Transparent").tag(NoiseMode?.some(.transparency))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private var sound: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sound").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.gains != nil {
                    Menu(model.soundName) {
                        Section("Custom equalizer") {
                            ForEach(SoundPreset.all) { preset in
                                choice(preset.title) { model.applyGains(preset.gains) }
                            }
                        }
                        Section("Built into the earbuds") {
                            ForEach(model.buds.builtInPresets, id: \.self) { id in
                                choice(BudsModel.builtInName(id)) { model.chooseBuiltIn(id) }
                            }
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
            if let gains = model.gains {
                if model.buds.usesCustomEqualizer == false {
                    Text("A built-in preset is playing. Moving a slider switches to your equalizer.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Equalizer", isExpanded: $model.showsBands) {
                    VStack(spacing: 4) {
                        ForEach(gains.indices, id: \.self) { band in
                            bandRow(band, gains[band])
                        }
                    }
                    .padding(.top, 6)
                }
            } else {
                Text("Your earbuds did not report an equalizer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The active choice gets a tick.
    private func choice(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if title == model.soundName {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func bandRow(_ band: Int, _ gain: Float) -> some View {
        let name = bandName(band)
        return HStack(spacing: 8) {
            Text(name).frame(width: 44, alignment: .trailing)
            Slider(
                value: Binding<Float>(get: { gain }, set: { model.dragGain(band, to: $0) }),
                in: Equalizer.gainRange,
                onEditingChanged: { editing in if !editing { model.applyGains() } }
            )
            .controlSize(.mini)
            .accessibilityLabel(name)
            Text(String(format: "%+.1f", Double(gain))).frame(width: 34, alignment: .trailing)
        }
        .font(.caption.monospacedDigit())
    }

    private func bandName(_ band: Int) -> String {
        guard let hz = model.buds.equalizer?.frequencies[band], hz.isFinite, hz > 0, hz < 100_000 else {
            return "Band \(band + 1)"
        }
        return hz >= 1000 ? "\(Int(hz / 1000)) kHz" : "\(Int(hz)) Hz"
    }

    /// A setting the buds never reported is disabled rather than shown as "off".
    private var toggles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Game mode (low latency)", isOn: Binding(
                get: { model.buds.gameMode ?? false },
                set: { model.send(.setGame($0)) }
            ))
            .disabled(model.buds.gameMode == nil)
            Toggle("Volume boost", isOn: Binding(
                get: { model.buds.volumeBoost ?? false },
                set: { model.send(.setBoost($0)) }
            ))
            .disabled(model.buds.volumeBoost == nil)
            Toggle("In-ear detection", isOn: Binding(
                get: { model.buds.inEarDetection ?? false },
                set: { model.send(.setInEar($0)) }
            ))
            .disabled(model.buds.inEarDetection == nil)
        }
        .toggleStyle(.switch)
    }

    /// Also shown while disconnected, so it can be set without the earbuds.
    private var startupToggles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Start BudsBar at login", isOn: Binding(
                get: { model.startsAtLogin },
                set: { model.setStartsAtLogin($0) }
            ))
            if let problem = model.loginProblem {
                Text(problem).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }

    private var saver: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Battery saver", isOn: Binding(
                get: { model.isSaving },
                set: { model.setSaver($0) }
            ))
            .disabled(model.buds.noise == nil)
            Text(model.isSaving
                ? "Noise control, game mode and boost are off. Turn this off to restore them."
                : "Turns off noise control, game mode and boost.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Start automatically at 20%", isOn: $model.savesAutomatically)
        }
        .toggleStyle(.switch)
    }

    private var footer: some View {
        HStack {
            Menu("Device") {
                ForEach(model.devices.filter { $0.isConnected }) { device in
                    Button(device.name) { model.choose(device) }
                }
            }
            .fixedSize()
            Button("Reconnect") { model.reconnect() }
                .disabled(model.target == nil || model.status == .connecting)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .controlSize(.small)
    }
}
