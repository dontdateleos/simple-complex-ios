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
        if counted { addCount(1, on: date); return }
        if let next = steps(on: date).first(where: { !isTicked($0, on: date) }) { toggle(next, on: date); return }
        setDone(!done, on: date)
    }

    /// Days in a row it was done, counting today only once it's done.
    func streak(now: Date = .now) -> Int {
        let cal = Calendar.current
        var day = cal.startOfDay(for: now), run = 0
        if !wasDone(on: day) { day = cal.date(byAdding: .day, value: -1, to: day)! }
        let start = cal.startOfDay(for: createdAt)
        for _ in 0..<62 {
            if day < start { break }
            if isDue(on: day) {
                if wasDone(on: day) { run += 1 } else { break }
            }
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        return run
    }

    /// (done, due) over the last `days` days, today included.
    func record(days: Int = 28, now: Date = .now) -> (Int, Int) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: createdAt)
        let list = (0..<days).compactMap { cal.date(byAdding: .day, value: -$0, to: cal.startOfDay(for: now)) }
            .filter { $0 >= start && isDue(on: $0) }
        return (list.filter { wasDone(on: $0) }.count, list.count)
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
        // Keep about two months of routine history.
        if repeats, let cut = Calendar.current.date(byAdding: .day, value: -62, to: date) {
            let c = Self.dayKey(cut)
            t = t.filter { $0.key == "once" || $0.key >= c }
        }
        ticks = t
    }

    /// Whole days since a one-off task was added and still open: 1 is "from yesterday".
    /// Hide it without deleting: done, but with no done date, so no list or count picks it up.
    func letGo() { done = true; doneAt = nil; letGoAt = .now; focusDay = "" }
    func restore() { done = false; doneAt = nil; letGoAt = nil }
    var isLetGo: Bool { letGoAt != nil }

    /// A habit's symbol to draw, or nil for none.
    var shownSymbol: String? {
        if symbol == "none" { return nil }
        let s = symbol.isEmpty ? Symbols.guess(habit: title) : symbol
        return Symbols.isValid(s) ? s : nil
    }

    /// Planned for this day (by the day wrap or Grok's morning plan), and still open.
    func isFocus(on date: Date = .now) -> Bool { !done && !focusDay.isEmpty && focusDay == Self.dayKey(date) }

    func daysOpen(now: Date = .now) -> Int {
        guard !done, !repeats else { return 0 }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: createdAt), to: cal.startOfDay(for: now)).day ?? 0
    }
}

extension Store {
    /// Routines come back each morning: untick any done before today.
    @MainActor
    static func resetRoutines(_ ctx: ModelContext) {
        let start = Calendar.current.startOfDay(for: .now)
        let done = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.done && $0.repeatDays != "" }))) ?? []
        var changed = false
        for t in done where (t.doneAt ?? .distantPast) < start {
            t.done = false
            t.doneAt = nil
            changed = true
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
