import Foundation

/// Compares actual weekly usage against a straight-line goal at the provider's reset.
struct WeeklyPace {
    static let week: TimeInterval = 7 * 24 * 60 * 60
    let used: Double
    let expected: Double
    let goal: Double
    var difference: Double { used - expected }

    init?(used: Double, resetsAt: Date?, now: Date, goal: Double = 100) {
        guard used.isFinite, goal.isFinite, goal > 0, goal <= 100, let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0, remaining <= Self.week else { return nil }
        self.used = min(100, max(0, used))
        self.goal = goal
        self.expected = (1 - remaining / Self.week) * goal
    }

    var status: String {
        let points = Int(abs(difference).rounded())
        guard points > 1 else { return "On pace" }
        return "\(points) pts \(difference > 0 ? "ahead" : "behind")"
    }
}
