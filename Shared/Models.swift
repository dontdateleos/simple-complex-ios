import Foundation
import SwiftData

/// A mode such as Work, Build, Admin or Off. Each has its own colour, task list and projects.
@Model
final class Mode {
    var id: UUID = UUID()
    var name: String = ""
    var colorHex: String = "#2626D1"
    var order: Int = 0
    /// Optional daily target in minutes. 0 means the ring fills to the focus block instead.
    var targetMinutes: Int = 0
    /// Auto-switch times, stored as JSON so the schema stays simple.
    var rulesJSON: String = "[]"
    /// Once an icon's name. Now it holds what was added later, as fields can't be added to the iCloud copy without
    /// a deploy: "mode.gone" for a deleted mode, "mode.rest" or "mode.busy" for how its time counts.
    var symbol: String = ""

    init(name: String, colorHex: String, order: Int) {
        self.name = name
        self.colorHex = colorHex
        self.order = order
    }

    var rules: [AutoRule] {
        get { (try? JSONDecoder().decode([AutoRule].self, from: Data(rulesJSON.utf8))) ?? [] }
        set { rulesJSON = String(data: (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]" }
    }

    private func has(_ tag: String) -> Bool { symbol.split(separator: " ").contains { $0 == tag } }
    private func set(_ tag: String, _ on: Bool) {
        symbol = (symbol.split(separator: " ").map(String.init).filter { $0 != tag } + (on ? [tag] : [])).joined(separator: " ")
    }

    /// Deleted. It's kept out of every list, but its past time still has a name and a colour.
    var isGone: Bool {
        get { has("mode.gone") }
        set { set("mode.gone", newValue) }
    }

    /// The modes you have, without the deleted ones.
    static var live: Predicate<Mode> { #Predicate<Mode> { !$0.symbol.contains("mode.gone") } }

    /// Whether its time counts as off. One named Off or Rest does, until you say otherwise.
    var isRest: Bool {
        get { has("mode.rest") || (!has("mode.busy") && ["off", "rest"].contains(name.lowercased())) }
        set { set("mode.rest", newValue); set("mode.busy", !newValue) }
    }
}

struct AutoRule: Codable, Hashable, Identifiable {
    enum Days: String, Codable, CaseIterable, Identifiable {
        case weekdays, everyDay, weekends
        var id: String { rawValue }
        var label: String {
            switch self {
            case .weekdays: "Weekdays"
            case .everyDay: "Every day"
            case .weekends: "Weekends"
            }
        }
    }

    var id: UUID = UUID()
    var hour: Int
    var minute: Int
    var days: Days

    var minutesOfDay: Int { hour * 60 + minute }

    func applies(on date: Date) -> Bool {
        let weekday = Calendar.current.component(.weekday, from: date) // 1 = Sunday
        switch days {
        case .everyDay: return true
        case .weekdays: return (2...6).contains(weekday)
        case .weekends: return weekday == 1 || weekday == 7
        }
    }
}

@Model
final class Project {
    var id: UUID = UUID()
    var modeID: UUID = UUID()
    var name: String = ""
    var goal: String = ""
    var order: Int = 0

    init(modeID: UUID, name: String, goal: String = "", order: Int) {
        self.modeID = modeID
        self.name = name
        self.goal = goal
        self.order = order
    }
}

@Model
final class TaskItem {
    var id: UUID = UUID()
    var modeID: UUID = UUID()
    var projectID: UUID?
    var title: String = ""
    var done: Bool = false
    var doneAt: Date?
    var createdAt: Date = Date()
    /// A longer note, shown when the task is opened.
    var note: String = ""
    /// Steps inside the task, as JSON (see `TaskStep`).
    var stepsJSON: String = "[]"
    /// Weekdays it comes back on, as digits (1 = Sunday … 7 = Saturday). Empty means it happens once.
    var repeatDays: String = ""
    /// What was ticked, per day for a routine ("2026-12-21": [step ids, "done"]), or under "once".
    var ticksJSON: String = "{}"
    /// Who added it, when it wasn't you (e.g. "Grok").
    var origin: String = ""
    /// A habit shows in the strip on every mode instead of in one mode's list.
    var isHabit: Bool = false
    /// Times a day for a counted habit (8 glasses). 0 or 1 means a single tick.
    var target: Int = 0
    /// The day it's planned for ("2026-12-22"), set by the day wrap's Tomorrow or Grok's morning plan.
    var focusDay: String = ""
    /// When it was let go from the day wrap. It's hidden (done, with no done date) and kept 30 days in case.
    var letGoAt: Date?
    /// No longer used. It stays because fields can't be taken out of the iCloud copy.
    var symbol: String = ""

    init(modeID: UUID, projectID: UUID?, title: String, createdAt: Date = .now) {
        self.modeID = modeID
        self.projectID = projectID
        self.title = title
        self.createdAt = createdAt
    }
}

/// A finished stretch of time in one mode. The running stretch lives in `Clock` until it ends.
@Model
final class Session {
    var id: UUID = UUID()
    var modeID: UUID = UUID()
    var start: Date = Date()
    var end: Date = Date()
    /// The project inside the mode this time counts toward, if any.
    var projectID: UUID?

    init(modeID: UUID, start: Date, end: Date, projectID: UUID? = nil) {
        self.modeID = modeID
        self.projectID = projectID
        self.start = start
        self.end = end
    }
}
