import Foundation

/// The night before, up to three tasks locked in for tomorrow, in order. They lead their lists that day,
/// and a card brings up each in turn until all are done.
enum LockIn {
    static let most = 3

    /// The day's three in order, with the ones already done. One moved to another day since isn't in it.
    static func picks(_ tasks: [TaskItem], on day: String) -> [TaskItem] {
        tasks.compactMap { t -> (TaskItem, Int)? in
            guard let n = t.lock(on: day), !t.isLetGo, !t.repeats, t.done || t.focusDay == day else { return nil }
            return (t, n)
        }
        .sorted { ($0.1, $0.0.createdAt) < ($1.1, $1.0.createdAt) }
        .map(\.0)
    }

    /// How a day's three went. One put off to another day still counts as not done.
    static func result(_ tasks: [TaskItem], on day: String) -> (done: Int, of: Int) {
        let all = tasks.filter { $0.lock(on: day) != nil }
        return (all.filter { $0.done && !$0.isLetGo }.count, all.count)
    }

    /// False when there are three already.
    @discardableResult
    static func add(_ t: TaskItem, on day: String, to picks: [TaskItem]) -> Bool {
        guard picks.count < most, !picks.contains(where: { $0.id == t.id }) else { return false }
        order(picks + [t], on: day)
        t.focusDay = day
        return true
    }

    /// Back to where it was before.
    static func remove(_ t: TaskItem, on day: String, from picks: [TaskItem]) {
        t.focusDay = t.dayBeforeLock(on: day)
        t.setLock(nil, on: day)
        order(picks.filter { $0.id != t.id }, on: day)
    }

    static func order(_ picks: [TaskItem], on day: String) {
        for (i, t) in picks.enumerated() where t.lock(on: day) != i + 1 { t.setLock(i + 1, on: day) }
    }
}
