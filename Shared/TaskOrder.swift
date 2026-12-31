import Foundation
import SwiftData

extension TaskItem {
    /// Where it sits in its list: when it was added, until you drag it somewhere.
    /// Kept in `symbol`, a field nothing else uses, so the iCloud copy needs no new one.
    var sortKey: Double {
        get {
            if symbol.hasPrefix("at:"), let v = Double(symbol.dropFirst(3)) { return v }
            return createdAt.timeIntervalSinceReferenceDate
        }
        set { symbol = "at:\(newValue)" }
    }

    /// "Tomorrow", or the day it's planned for. Nil when that's today, past or not set.
    func plannedLabel(now: Date = .now) -> String? {
        guard !done, focusDay > Self.dayKey(now), let d = Self.day(focusDay) else { return nil }
        let days = Self.daysBetween(now, d)
        if days == 1 { return "Tomorrow" }
        return days <= 7 ? d.formatted(.dateTime.weekday(.wide)) : d.formatted(.dateTime.day().month(.abbreviated))
    }

    /// Done at or after a moment. (SwiftData can't unwrap a date with `!`: it compiles, then finds nothing.)
    static func finished(since from: Date) -> Predicate<TaskItem> {
        let never = Date.distantPast
        return #Predicate { $0.done && ($0.doneAt ?? never) >= from }
    }

    static func openOrFinished(since from: Date) -> Predicate<TaskItem> {
        let never = Date.distantPast
        return #Predicate { !$0.done || ($0.doneAt ?? never) >= from }
    }

    /// "from Friday": it was planned for a day in the last week that has gone by. After that it's an ordinary open task again.
    func missedLabel(now: Date = .now) -> String? {
        guard !done, !repeats, !focusDay.isEmpty, focusDay < Self.dayKey(now), let d = Self.day(focusDay) else { return nil }
        let days = Self.daysBetween(d, now)
        guard days < 7 else { return nil }
        return days == 1 ? "from yesterday" : "from \(d.formatted(.dateTime.weekday(.wide)))"
    }

    /// Midnights between two moments. A night the clocks change is still one.
    private static func daysBetween(_ a: Date, _ b: Date) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: a), to: cal.startOfDay(for: b)).day ?? 0
    }
}

/// A mode's list: what's locked in for today, what's planned for today, what was planned for a day just gone,
/// then what's open, then what's done.
enum TaskOrder {
    static func rank(_ t: TaskItem) -> Int {
        if t.done { return 4 }
        if t.isFocus() { return t.lock(on: t.focusDay) != nil ? 0 : 1 }
        return t.missedLabel() != nil ? 2 : 3
    }

    static func sorted(_ list: [TaskItem]) -> [TaskItem] {
        list.map { t -> (TaskItem, Int, Double) in
            let r = rank(t)
            return (t, r, r == 0 ? Double(t.lock(on: t.focusDay) ?? 0) : t.sortKey)
        }
        .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }

    /// Put a task just before or after another. A task stays in its own part of the list:
    /// dropped on another part, it goes to the end nearest to it.
    static func place(_ t: TaskItem, after: Bool, of target: TaskItem, in list: [TaskItem]) {
        guard t.id != target.id else { return }
        let r = rank(t)
        let others = sorted(list.filter { $0.id != t.id && rank($0) == r })
        guard !others.isEmpty else { return }
        let i: Int
        if let n = others.firstIndex(where: { $0.id == target.id }) { i = after ? n + 1 : n }
        else { i = rank(target) < r ? 0 : others.count }
        if r == 0 {
            // The day's three keep their numbers between them, in the new order.
            var all = others
            all.insert(t, at: i)
            let numbers = all.compactMap { $0.lock(on: $0.focusDay) }.sorted()
            for (x, n) in zip(all, numbers) { x.setLock(n, on: x.focusDay) }
            return
        }
        let lo = i > 0 ? others[i - 1].sortKey : nil, hi = i < others.count ? others[i].sortKey : nil
        switch (lo, hi) {
        case (nil, let hi?): t.sortKey = hi - 1
        case (let lo?, nil): t.sortKey = lo + 1
        case (let lo?, let hi?):
            let mid = lo + (hi - lo) / 2
            if mid > lo && mid < hi { t.sortKey = mid; return }
            // No room between them: spread the whole part out again.
            var all = others
            all.insert(t, at: i)
            for (n, x) in all.enumerated() { x.sortKey = hi - Double(all.count - 1 - n) }
        default: break
        }
    }
}
