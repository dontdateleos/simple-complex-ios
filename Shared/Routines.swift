import Foundation
import SwiftData

/// One step inside a task. `days` limits it to some weekdays (1 = Sunday … 7 = Saturday); empty means every time.
struct TaskStep: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var title: String
    var days: [Int] = []
}

enum Weekday {
    static let short = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    /// Monday first, the way the week reads.
    static let order = [2, 3, 4, 5, 6, 7, 1]

    static func of(_ date: Date) -> Int { Calendar.current.component(.weekday, from: date) }

    /// "Every day", "Weekdays", "Weekends" or "Mon · Wed · Fri".
    static func label(_ days: Set<Int>) -> String {
        if days.count == 7 { return "Every day" }
        if days == [2, 3, 4, 5, 6] { return "Weekdays" }
        if days == [1, 7] { return "Weekends" }
        return order.filter(days.contains).map { short[$0 - 1] }.joined(separator: " · ")
    }

    /// "everyDay", "weekdays", "weekends", or day names like "mon" / "Monday".
    static func parse(_ words: [String]) -> Set<Int> {
        var out = Set<Int>()
        for w in words.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) {
            switch w {
            case "everyday", "every day", "daily", "all": out.formUnion(1...7)
            case "weekdays": out.formUnion(2...6)
            case "weekends": out.formUnion([1, 7])
            default:
                if let i = short.firstIndex(where: { w.hasPrefix($0.lowercased()) }) { out.insert(i + 1) }
            }
        }
        return out
    }
}

extension TaskItem {
    var steps: [TaskStep] {
        get { (try? JSONDecoder().decode([TaskStep].self, from: Data(stepsJSON.utf8))) ?? [] }
        set { stepsJSON = String(data: (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]" }
    }

    var repeatSet: Set<Int> {
        get { Set(repeatDays.compactMap { Int(String($0)) }.filter { (1...7).contains($0) }) }
        set { repeatDays = newValue.sorted().map(String.init).joined() }
    }

    var repeats: Bool { !repeatSet.isEmpty }
    var hasDetail: Bool { repeats || !note.isEmpty || !steps.isEmpty }

    /// Change the days it comes back on, keeping what's ticked today in line.
    func setRepeat(_ days: Set<Int>, now: Date = .now) {
        let was = repeats
        repeatSet = days
        guard was != repeats else { return }
        var t = ticks
        let today = Self.dayKey(now)
        if repeats {
            // Its record starts now, not on the day it was first written down.
            if !t.keys.contains(where: { $0.first?.isNumber == true }) { t["since"] = [today] }
            if let once = t.removeValue(forKey: "once") { t[today] = once }
            ticks = t
            if done, let at = doneAt, Self.dayKey(at) == today { setDone(true, on: at, steps: false) }
        } else {
            t["once"] = (t[today] ?? []).filter { $0 != "done" }
            ticks = t
        }
    }

    /// Change how many times a day, and whether today's count already gets there.
    func setTarget(_ n: Int, now: Date = .now) {
        target = n
        guard counted else { return }
        let hit = count(on: now) >= target
        if hit != done { setDone(hit, on: now, steps: false) }
    }

    /// The first day its record counts from.
    var routineStart: Date {
        ticks["since"]?.first.flatMap(Self.day) ?? Calendar.current.startOfDay(for: createdAt)
    }

    /// The start of the day a key like "2026-12-21" names.
    static func day(_ key: String) -> Date? {
        let n = key.split(separator: "-").compactMap { Int($0) }
        guard n.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: n[0], month: n[1], day: n[2])).map(Calendar.current.startOfDay)
    }

    /// A one-off task is always due; a routine only on its days.
    func isDue(on date: Date = .now) -> Bool { !repeats || repeatSet.contains(Weekday.of(date)) }

    /// The steps that apply on a day.
    func steps(on date: Date = .now) -> [TaskStep] {
        let w = Weekday.of(date)
        return steps.filter { $0.days.isEmpty || $0.days.contains(w) }
    }

    private var ticks: [String: [String]] {
        get { (try? JSONDecoder().decode([String: [String]].self, from: Data(ticksJSON.utf8))) ?? [:] }
        set { ticksJSON = String(data: (try? JSONEncoder().encode(newValue)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}" }
    }

    /// "2026-12-21" in the phone's own time zone.
    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    private func key(_ date: Date) -> String { repeats ? Self.dayKey(date) : "once" }

    func isTicked(_ step: TaskStep, on date: Date = .now) -> Bool { ticks[key(date)]?.contains(step.id.uuidString) == true }

    /// For routines: whether it was done on that day.
    func wasDone(on date: Date) -> Bool { ticks[Self.dayKey(date)]?.contains("done") == true }

    /// The tasks finished on each day since `from`, for every count of them in the app. A repeating task counts on each
    /// day it was done. Habits are left out: they have a count of their own.
    static func cleared(_ tasks: [TaskItem], since from: Date) -> [Date: [TaskItem]] {
        let cal = Calendar.current
        var out: [Date: [TaskItem]] = [:]
        for t in tasks where !t.isHabit {
            if t.repeats {
                for (key, marks) in t.ticks where marks.contains("done") {
                    if let d = day(key), d >= from { out[d, default: []].append(t) }
                }
            } else if t.done, let at = t.doneAt, at >= from {
                out[cal.startOfDay(for: at), default: []].append(t)
            }
        }
        return out
    }

    var counted: Bool { target > 1 }

    /// Today's count for a counted habit.
    func count(on date: Date = .now) -> Int {
        ticks[key(date)]?.first { $0.hasPrefix("count:") }.flatMap { Int($0.dropFirst(6)) } ?? 0
    }

    /// Add (or with -1, take back) one. Reaching the target ticks the habit.
    func addCount(_ d: Int, on date: Date = .now) {
        let c = max(0, count(on: date) + d)
        writeCount(c, on: date)
        if c >= target && !done { setDone(true, on: date, steps: false) }
        if c < target && done { setDone(false, on: date, steps: false) }
    }

    private func writeCount(_ c: Int, on date: Date) {
        var t = ticks, k = key(date), list = t[k] ?? []
        list.removeAll { $0.hasPrefix("count:") }
        if c > 0 { list.append("count:\(c)") }
        t[k] = list
        ticks = t
    }

    /// The pill's one-tap action: one more for a count, the next step for steps, else tick.
    func logOne(on date: Date = .now) {
        // At its target it stays there: a stray tap isn't a ninth glass.
        if counted {
            if count(on: date) < target { addCount(1, on: date) }
            else if !done { setDone(true, on: date, steps: false) }
            return
        }
        if let next = steps(on: date).first(where: { !isTicked($0, on: date) }) { toggle(next, on: date); return }
        setDone(!done, on: date)
    }

    /// Days in a row it was done, counting today only once it's done.
    func streak(now: Date = .now) -> Int {
        let cal = Calendar.current
        let t = ticks, days = repeatSet, start = routineStart
        func did(_ d: Date) -> Bool { t[Self.dayKey(d)]?.contains("done") == true }
        var day = cal.startOfDay(for: now), run = 0
        if !did(day) { day = cal.date(byAdding: .day, value: -1, to: day)! }
        while day >= start && run < 800 {
            if days.isEmpty || days.contains(Weekday.of(day)) {
                guard did(day) else { break }
                run += 1
            }
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        return run
    }

    /// (done, due) over the last `days` days, today included.
    func record(days: Int = 28, now: Date = .now) -> (Int, Int) {
        let cal = Calendar.current
        let start = routineStart
        let t = ticks
        let list = (0..<days).compactMap { cal.date(byAdding: .day, value: -$0, to: cal.startOfDay(for: now)) }
            .filter { $0 >= start && isDue(on: $0) }
        return (list.filter { t[Self.dayKey($0)]?.contains("done") == true }.count, list.count)
    }

    /// (done, total) for today: a count, or steps.
    func progress(on date: Date = .now) -> (Int, Int) {
        if counted { return (min(count(on: date), target), target) }
        let s = steps(on: date)
        return (s.filter { isTicked($0, on: date) }.count, s.count)
    }

    /// Tick a step. Ticking the last one ticks the task; unticking one unticks it.
    func toggle(_ step: TaskStep, on date: Date = .now) {
        var t = ticks, k = key(date), list = t[k] ?? []
        if let i = list.firstIndex(of: step.id.uuidString) { list.remove(at: i) } else { list.append(step.id.uuidString) }
        t[k] = list
        ticks = t
        let (n, of) = progress(on: date)
        if of > 0 && n == of && !done { setDone(true, on: date, steps: false) }
        if n < of && done { setDone(false, on: date, steps: false) }
    }

    /// Tick or untick the whole task. With `steps`, its steps follow.
    func setDone(_ value: Bool, on date: Date = .now, steps alsoSteps: Bool = true) {
        done = value
        doneAt = value ? date : nil
        var t = ticks, k = key(date), list = t[k] ?? []
        if counted && alsoSteps {
            list.removeAll { $0.hasPrefix("count:") }
            if value { list.append("count:\(target)") }
        }
        if alsoSteps && !counted {
            let ids = steps(on: date).map(\.id.uuidString)
            list.removeAll { ids.contains($0) }
            if value { list += ids }
        }
        list.removeAll { $0 == "done" }
        if value && repeats { list.append("done") }
        t[k] = list
        // Keep two months of steps and counts, and two years of just "done", for the streak.
        let cal = Calendar.current
        if repeats, let cut = cal.date(byAdding: .day, value: -62, to: date), let old = cal.date(byAdding: .day, value: -800, to: date) {
            let c = Self.dayKey(cut), o = Self.dayKey(old)
            for (k, v) in t where k.first?.isNumber == true && k < c {
                t[k] = k >= o && v.contains("done") ? ["done"] : nil
            }
        }
        ticks = t
    }

    /// Hide it without deleting: done, but with no done date, so no list or count picks it up.
    func letGo() { done = true; doneAt = nil; letGoAt = .now; focusDay = "" }
    func restore() { done = false; doneAt = nil; letGoAt = nil }
    var isLetGo: Bool { letGoAt != nil }

    /// Planned for this day (by the day wrap or Grok's morning plan), and still open.
    func isFocus(on date: Date = .now) -> Bool { !done && !focusDay.isEmpty && focusDay == Self.dayKey(date) }

    /// Its place among the day's three, if it was locked in for that day (see `LockIn`).
    func lock(on day: String) -> Int? {
        // Most tasks never have one, and this is asked on every redraw.
        guard ticksJSON.contains("\"lock\"") else { return nil }
        return lockEntry(day)?.n
    }

    /// Lock it in for a day, change its place, or with nil take it out. Kept with the ticks, so the iCloud copy needs
    /// no new field: "2026-12-31:1:" is the day, its place, and the day it was planned for before.
    func setLock(_ n: Int?, on day: String) {
        var t = ticks
        let before = lockEntry(day)?.before ?? focusDay
        var list = (t["lock"] ?? []).filter { !$0.hasPrefix(day + ":") }
        if let n { list.append("\(day):\(n):\(before)") }
        // The last few days are enough to say how each one went.
        t["lock"] = list.isEmpty ? nil : Array(list.suffix(3))
        ticks = t
    }

    /// The day it was planned for before it was locked in.
    func dayBeforeLock(on day: String) -> String { lockEntry(day)?.before ?? "" }

    private func lockEntry(_ day: String) -> (n: Int, before: String)? {
        for e in ticks["lock"] ?? [] {
            let p = e.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if p.count == 3, p[0] == day, let n = Int(p[1]) { return (n, p[2]) }
        }
        return nil
    }

    /// Whole days since a one-off task was added and still open: 1 is "from yesterday".
    func daysOpen(now: Date = .now) -> Int {
        guard !done, !repeats else { return 0 }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: createdAt), to: cal.startOfDay(for: now)).day ?? 0
    }
}

extension Store {
    /// Routines come back each morning: untick any done before today. One ticked today but showing open
    /// (another phone's copy can arrive in halves) is put right too, or it could never be finished.
    @MainActor
    static func resetRoutines(_ ctx: ModelContext) {
        let now = Date.now, start = Calendar.current.startOfDay(for: now)
        let routines = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.repeatDays != "" }))) ?? []
        var changed = false
        for t in routines {
            if t.done && (t.doneAt ?? .distantPast) < start {
                t.done = false
                t.doneAt = nil
                changed = true
            }
            if !t.done && t.wasDone(on: now) {
                t.done = true
                t.doneAt = now
                changed = true
            }
        }
        if changed { try? ctx.save() }
        purgeLetGo(ctx)
    }

    /// Let-go tasks are kept 30 days in case you want one back, then removed.
    static func purgeLetGo(_ ctx: ModelContext) {
        let cut = Date.now.addingTimeInterval(-30 * 86400)
        let old = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.letGoAt != nil }))) ?? []
        let gone = old.filter { ($0.letGoAt ?? .now) < cut }
        guard !gone.isEmpty else { return }
        gone.forEach(ctx.delete)
        try? ctx.save()
    }
}
