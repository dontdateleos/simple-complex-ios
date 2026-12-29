import Foundation
import SwiftData

/// The day, repeat and #project at the end of a captured line: "Water the plants every Sunday".
/// Only plain English endings count, so "Read the Friday report" stays as it is.
enum CaptureWords {
    struct Found: Equatable {
        var title: String
        /// The day it's planned for ("2026-12-29"), or empty.
        var day = ""
        /// Weekdays it comes back on, 1 = Sunday.
        var days: Set<Int> = []
        /// The #word that matched, as `key` writes it.
        var tag: String?
        var isPlain: Bool { day.isEmpty && days.isEmpty && tag == nil }
    }

    private static let full = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    /// Words that make the day part of the task: "Report by Friday", "Plan Black Friday".
    private static let keeps: Set<String> = ["by", "due", "before", "until", "till", "from", "since", "after", "for", "next", "last", "every", "other", "black", "good", "and", "or", "the", "a"]

    /// "#New-Site", "New Site" and "newsite" are the same project.
    static func key(_ name: String) -> String { String(name.lowercased().filter { $0.isLetter || $0.isNumber }) }

    static func read(_ line: String, now: Date = .now, isTag: (String) -> Bool = { _ in false }) -> Found {
        var words = line.split(separator: " ").map(String.init)
        var out = Found(title: line)
        if words.count > 1, let i = words.firstIndex(where: { $0.hasPrefix("#") && !key($0).isEmpty && isTag(key($0)) }) {
            out.tag = key(words[i])
            words.remove(at: i)
        }
        if let i = words.lastIndex(where: { $0.lowercased() == "every" }), i > 0, let days = repeats(words[(i + 1)...]) {
            out.days = days
            words.removeSubrange(i...)
        } else if words.count > 1, let day = day(words, now) {
            out.day = day
            words.removeLast()
            if words.count > 1, ["on", "this"].contains(words.last!.lowercased()) { words.removeLast() }
        }
        if !out.isPlain { out.title = words.joined(separator: " ") }
        return out
    }

    /// "Tomorrow", "Friday", "Sundays", "Weekdays".
    static func label(_ f: Found, now: Date = .now) -> String? {
        if f.days.count == 1, let d = f.days.first { return full[d - 1].capitalized + "s" }
        if !f.days.isEmpty { return Weekday.label(f.days) }
        guard !f.day.isEmpty else { return nil }
        for n in 0...7 {
            let d = Calendar.current.date(byAdding: .day, value: n, to: now)!
            if TaskItem.dayKey(d) == f.day { return n == 0 ? "Today" : n == 1 ? "Tomorrow" : full[Weekday.of(d) - 1].capitalized }
        }
        return nil
    }

    private static func bare(_ w: String) -> String { w.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,!;")) }

    private static func weekday(_ w: String, short: Bool) -> Int? {
        if let i = full.firstIndex(of: w) { return i + 1 }
        guard short else { return nil }
        return ["sun": 1, "mon": 2, "tue": 3, "tues": 3, "wed": 4, "thu": 5, "thur": 5, "thurs": 5, "fri": 6, "sat": 7][w]
    }

    /// What follows "every": "day", "weekday", "Mon, Wed and Fri". Nil if any word is something else.
    private static func repeats(_ words: ArraySlice<String>) -> Set<Int>? {
        var out = Set<Int>()
        for w in words.map(bare) where !["and", "&", ""].contains(w) {
            switch w {
            case "day": out.formUnion(1...7)
            case "weekday", "weekdays": out.formUnion(2...6)
            case "weekend", "weekends": out.formUnion([1, 7])
            default:
                guard let d = weekday(w, short: true) else { return nil }
                out.insert(d)
            }
        }
        return out.isEmpty ? nil : out
    }

    /// "today", "tomorrow", or the next time that weekday comes round. Short names only after "on": "sit in the sun" isn't Sunday.
    private static func day(_ words: [String], _ now: Date) -> String? {
        let last = bare(words[words.count - 1]), before = bare(words[words.count - 2])
        guard !keeps.contains(before) else { return nil }
        let ahead: Int
        if last == "today" { ahead = 0 }
        else if last == "tomorrow" { ahead = 1 }
        else if let d = weekday(last, short: before == "on" && words.count > 2) {
            let n = (d - Weekday.of(now) + 7) % 7
            ahead = n == 0 ? 7 : n
        } else { return nil }
        return Calendar.current.date(byAdding: .day, value: ahead, to: now).map(TaskItem.dayKey)
    }
}

/// One line typed or spoken into a task, reading a day, a repeat or a #project off its end the way Capture does.
@MainActor
enum QuickAdd {
    /// Where a #word goes: a project's name (this mode's first), or a mode's.
    static func place(_ tag: String, near mode: UUID, modes: [Mode], projects: [Project]) -> (mode: UUID, project: UUID?)? {
        let named = projects.filter { p in CaptureWords.key(p.name) == tag && modes.contains { $0.id == p.modeID } }
        if let p = named.first(where: { $0.modeID == mode }) ?? named.first { return (p.modeID, p.id) }
        return modes.first { CaptureWords.key($0.name) == tag }.map { ($0.id, nil) }
    }

    struct Added {
        let task: TaskItem
        /// "Tomorrow · Website", or nil when nothing was read off the line.
        let note: String?
    }

    static func add(_ line: String, mode: UUID, project: UUID?, at: Date = .now, _ ctx: ModelContext) -> Added {
        let modes = Store.modes(ctx), projects = Store.projects(ctx)
        let w = CaptureWords.read(line, now: at) { place($0, near: mode, modes: modes, projects: projects) != nil }
        let to = w.tag.flatMap { place($0, near: mode, modes: modes, projects: projects) } ?? (mode, project)
        let t = TaskItem(modeID: to.mode, projectID: to.project, title: w.title, createdAt: at)
        t.focusDay = w.day
        if !w.days.isEmpty { t.setRepeat(w.days, now: at) }
        ctx.insert(t)
        guard !w.isPlain else { return Added(task: t, note: nil) }
        let tag = w.tag == nil ? nil : projects.first { $0.id == to.project }?.name ?? modes.first { $0.id == to.mode }?.name
        return Added(task: t, note: [CaptureWords.label(w, now: at), tag].compactMap { $0 }.joined(separator: " · "))
    }

    /// Undo: the line exactly as it was typed, where it was typed.
    static func asTyped(_ t: TaskItem, _ line: String, mode: UUID, project: UUID?) {
        t.title = line
        t.modeID = mode
        t.projectID = project
        t.focusDay = ""
        if t.repeats { t.setRepeat([]) }
    }
}
