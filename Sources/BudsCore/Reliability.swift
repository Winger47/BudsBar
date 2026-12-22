import Foundation

/// Decides when a bud is low enough to mention. Each level is announced once per discharge.
public struct LowBatteryAlerts {
    public struct Alert: Equatable {
        public let isRightBud: Bool
        public let percent: Int

        public init(isRightBud: Bool, percent: Int) {
            self.isRightBud = isRightBud
            self.percent = percent
        }
    }

    private static let levels = [20, 10]
    private static let rearmAbove = 30
    /// Lowest level already announced for left and right.
    private var announced: [Int?] = [nil, nil]

    public init() {}

    public mutating func check(_ state: BudsState) -> [Alert] {
        var alerts: [Alert] = []
        for (bud, battery) in [state.left, state.right].enumerated() {
            guard let battery = battery else { continue }
            if battery.charging || battery.percent > Self.rearmAbove {
                announced[bud] = nil
                continue
            }
            // Only the lowest level reached counts, so a bud first seen at 8% alerts once, not twice.
            guard let level = Self.levels.filter({ battery.percent <= $0 }).min() else { continue }
            if let done = announced[bud], done <= level { continue }
            announced[bud] = level
            alerts.append(Alert(isRightBud: bud == 1, percent: battery.percent))
        }
        return alerts
    }
}

/// Spaces out reconnection attempts: quick at first, then rarely, so a pair of buds
/// that will not answer is not kept awake by endless retries.
public struct RetrySchedule {
    private static let first = 5.0
    private static let longest = 300.0
    private var delay = RetrySchedule.first
    private var next = Date.distantPast

    public init() {}

    public mutating func reset() { self = RetrySchedule() }

    /// True when an attempt should be made now. Schedules the following one.
    public mutating func shouldTry(at now: Date) -> Bool {
        guard now >= next else { return false }
        next = now.addingTimeInterval(delay)
        delay = min(delay * 2, Self.longest)
        return true
    }
}
