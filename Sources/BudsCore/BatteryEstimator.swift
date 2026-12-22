import Foundation

/// Predicts listening time and tracks wear from how fast each bud really drains.
///
/// Every stretch of playback is compared with what a typical new pair would have used in
/// the same time and noise mode. The ratio is the bud's `strength`: 1.0 means it lasts as
/// long as reviewers measured, 0.5 half as long. One number per bud means listening with
/// noise control on also teaches us about listening with it off.
///
/// This is plain arithmetic on purpose: a language model would only guess here.
public struct BatteryEstimator: Codable, Equatable {
    public struct Estimate: Equatable {
        public let hours: Double
        public let isRightBud: Bool
        /// True once at least an hour of this bud's own playback is included.
        public let isLearned: Bool
    }

    public struct Health: Equatable {
        public let isRightBud: Bool
        public let hoursMeasured: Double
        /// Playback on a full charge with noise control off. Nil until there is enough evidence.
        public let fullChargeHours: Double?
        /// Change since the first weeks of tracking, for example -0.15 for 15% shorter.
        /// Nil until there are two well-measured periods at least a month apart.
        public let change: Double?
    }

    private struct Usage: Codable, Equatable {
        var hours = 0.0
        var expected = 0.0 // percent a typical new bud would have used
        var actual = 0.0   // percent this bud used

        mutating func add(_ other: Usage, scale: Double = 1) {
            hours += other.hours * scale
            expected += other.expected * scale
            actual += other.actual * scale
        }
    }
    private struct Day: Codable, Equatable {
        var number: Int
        var buds = [Usage(), Usage()]
    }
    private struct Reading: Codable, Equatable {
        var date: Date
        var levels: [Int?] // left, right; nil while charging or unknown
        var noiseControl: Bool
        var playing: Bool
    }

    /// Reviews put Moto Buds+ at roughly 8 hours with noise control off and 6 with it on.
    private static let typicalOff = 100.0 / 8
    private static let typicalOn = 100.0 / 6
    /// A longer gap means the Mac slept or the buds were away.
    private static let longestGap = 60.0
    private static let sessionBreak = 1800.0
    private static let recentDays = 14
    private static let keptDays = 730
    /// Levels come in whole percents, so short measurements are mostly rounding error.
    public static let hoursNeeded = 3.0

    private var days: [Day] = []
    private var session = [Usage(), Usage()]
    private var lastPlayed: Date?
    private var last: Reading?

    public init() {}

    // MARK: Measuring

    public mutating func observe(_ state: BudsState, playing: Bool, at now: Date) {
        guard let noise = state.noise else { return }
        let levels = [state.left, state.right].map { b in b.flatMap { $0.charging ? nil : $0.percent } }
        defer {
            last = Reading(date: now, levels: levels, noiseControl: noise != .off, playing: playing)
            if playing { lastPlayed = now }
        }
        if let played = lastPlayed, now.timeIntervalSince(played) > Self.sessionBreak {
            session = [Usage(), Usage()]
        }

        guard let last = last else { return }
        let gap = now.timeIntervalSince(last.date)
        guard gap > 0, gap <= Self.longestGap, last.playing else { return }
        for bud in 0..<2 {
            guard let before = last.levels[bud], let after = levels[bud] else { continue }
            guard after <= before else { // it was charged in between
                session[bud] = Usage()
                continue
            }
            let hours = gap / 3600
            let use = Usage(hours: hours, expected: hours * Self.typical(last.noiseControl),
                            actual: Double(before - after))
            session[bud].add(use)
            days[indexOfDay(now)].buds[bud].add(use)
        }
    }

    private mutating func indexOfDay(_ date: Date) -> Int {
        let number = Self.dayNumber(date)
        if days.last?.number != number {
            days.append(Day(number: number))
            if days.count > Self.keptDays { days.removeFirst() }
        }
        return days.count - 1
    }

    // MARK: Predicting

    /// Playback time until the first bud in use runs out.
    public func estimate(_ state: BudsState, noiseControl: Bool, at now: Date) -> Estimate? {
        [state.left, state.right].enumerated().compactMap { bud, battery -> Estimate? in
            guard let battery = battery, !battery.charging else { return nil }
            let recent = total(bud, since: Self.dayNumber(now) - Self.recentDays)

            // Start from one hour of typical use, add recent weeks (worth at most 3 hours),
            // then today's session in full, so a loud session shows up quickly.
            var evidence = Usage(hours: 1, expected: Self.typicalOff, actual: Self.typicalOff)
            if recent.hours > 0 { evidence.add(recent, scale: min(1, 3 / recent.hours)) }
            evidence.add(session[bud])

            let strength = min(max(Self.strength(evidence), 0.1), 2)
            let hours = Double(battery.percent) / Self.typical(noiseControl) * strength
            return Estimate(hours: hours, isRightBud: bud == 1, isLearned: recent.hours >= 1)
        }.min { $0.hours < $1.hours }
    }

    /// Percent per hour in this listening session, for the bud draining fastest.
    public var currentDrain: Double? {
        session.filter { $0.hours >= 0.25 && $0.actual >= 2 }.map { $0.actual / $0.hours }.max()
    }

    // MARK: Wear

    public func health(at now: Date) -> [Health] {
        (0..<2).map { bud in
            let today = Self.dayNumber(now)
            let recent = total(bud, since: today - Self.recentDays)
            let full = recent.hours >= Self.hoursNeeded && recent.actual > 0
                ? 100 / Self.typicalOff * Self.strength(recent) : nil
            return Health(isRightBud: bud == 1, hoursMeasured: recent.hours, fullChargeHours: full,
                          change: change(bud, recent, today))
        }
    }

    private func change(_ bud: Int, _ recent: Usage, _ today: Int) -> Double? {
        guard let start = days.first(where: { $0.buds[bud].hours > 0 })?.number, today - start >= 45 else { return nil }
        let first = total(bud, since: start, until: start + Self.recentDays)
        guard first.hours >= Self.hoursNeeded, recent.hours >= Self.hoursNeeded,
              first.actual > 0, recent.actual > 0 else { return nil }
        return Self.strength(recent) / Self.strength(first) - 1
    }

    private func total(_ bud: Int, since first: Int, until end: Int = .max) -> Usage {
        days.filter { $0.number >= first && $0.number < end }.reduce(into: Usage()) { $0.add($1.buds[bud]) }
    }

    private static func strength(_ use: Usage) -> Double { use.expected / max(use.actual, 0.01) }
    private static func typical(_ noiseControl: Bool) -> Double { noiseControl ? typicalOn : typicalOff }
    private static func dayNumber(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 86400) }

    /// Rounded to 5 minutes, because more precision would be pretend precision.
    public static func text(hours: Double) -> String {
        let minutes = Int((hours * 12).rounded()) * 5
        if minutes < 5 { return "under 5 min" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
}
