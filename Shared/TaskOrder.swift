import Foundation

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
        guard !done, focusDay > Self.dayKey(now) else { return nil }
        let n = focusDay.split(separator: "-").compactMap { Int($0) }
        guard n.count == 3, let d = Calendar.current.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: 12)) else { return nil }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: d).day ?? 0
        if days == 1 { return "Tomorrow" }
        return days <= 7 ? d.formatted(.dateTime.weekday(.wide)) : d.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// A mode's list: what's planned for today, then what's open, then what's done.
enum TaskOrder {
    static func rank(_ t: TaskItem) -> Int { t.done ? 2 : t.isFocus() ? 0 : 1 }

    static func sorted(_ list: [TaskItem]) -> [TaskItem] {
        list.map { ($0, rank($0), $0.sortKey) }.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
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
