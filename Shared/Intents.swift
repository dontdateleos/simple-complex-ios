import AppIntents
import SwiftData
import Foundation
import WidgetKit

// Used by Siri, Shortcuts, Spotlight, the widget's buttons and the Live Activity.

struct ModeEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Mode"
    static var defaultQuery = ModeQuery()

    var id: UUID
    var name: String
    var colorHex: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: UUID, name: String, colorHex: String) {
        self.id = id; self.name = name; self.colorHex = colorHex
    }

    @MainActor init(_ m: Mode) { self.init(id: m.id, name: m.name, colorHex: m.colorHex) }
}

struct ModeQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [ModeEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [ModeEntity] { all() }

    @MainActor
    private func all() -> [ModeEntity] {
        Store.modes(ModelContext(Store.container)).map(ModeEntity.init)
    }
}

struct StartModeIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start mode"
    static var description = IntentDescription("Switch to a mode and start the clock.")

    @Parameter(title: "Mode") var mode: ModeEntity

    init() {}
    init(mode: ModeEntity) { self.mode = mode }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = ModelContext(Store.container)
        Clock.settle(ctx)
        Clock.start(mode.id, ctx)
        return .result(dialog: "\(mode.name) started.")
    }
}

struct ToggleClockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start or pause the clock"
    static var description = IntentDescription("Starts the clock in the current mode, or pauses it.")

    @MainActor
    func perform() async throws -> some IntentResult {
        let ctx = ModelContext(Store.container)
        // A forgotten clock that just stopped at your last touch is what Pause was for; don't start it again.
        if !Clock.settle(ctx) { Clock.toggle(ctx) }
        return .result()
    }
}

/// The Control Center switch: on starts the clock where it last was, off pauses it.
struct SetClockIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "Turn the clock on or off"
    static var isDiscoverable = false

    @Parameter(title: "Running") var value: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        let ctx = ModelContext(Store.container)
        Clock.settle(ctx)
        if value != Clock.isRunning { Clock.toggle(ctx) }
        return .result()
    }
}

/// Opens the app on Quick capture.
struct OpenCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Quick capture"
    static var description = IntentDescription("Opens Dot Points ready to add tasks.")
    static var openAppWhenRun = true

    static let notice = Notification.Name("sc.openCapture")
    /// Read by the main screen when it comes up.
    static var pending: Bool {
        get { Store.defaults.bool(forKey: "capture.pending") }
        set { Store.defaults.set(newValue, forKey: "capture.pending") }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.pending = true
        NotificationCenter.default.post(name: Self.notice, object: nil)
        return .result()
    }
}

/// "Yes, keep going" on the Still working? question: counts as a touch, so it asks again three blocks later.
struct KeepGoingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Keep going"
    static var description = IntentDescription("Tells the clock you're still working.")
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        Clock.touch()
        Clock.changed(ModelContext(Store.container))
        return .result()
    }
}

/// "Stop at 11:40": ends the running clock at your last touch instead of now.
struct StopAtLastTouchIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop at last touch"
    static var description = IntentDescription("Stops the clock at the last time you used it.")
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        Clock.pause(ModelContext(Store.container), at: Clock.stopPoint)
        return .result()
    }
}

struct AddTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Add task"
    static var description = IntentDescription("Adds a task to a mode. Several lines become several tasks.")

    @Parameter(title: "Task") var text: String
    @Parameter(title: "Mode") var mode: ModeEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = ModelContext(Store.container)
        guard let target = mode?.id ?? Clock.activeModeID ?? Store.modes(ctx).first?.id else {
            return .result(dialog: "There are no modes yet.")
        }
        let lines = text.split(whereSeparator: \.isNewline).map { CaptureParser.clean(String($0)) }.filter { !$0.isEmpty }
        let now = Date.now
        for (i, line) in lines.enumerated() {
            ctx.insert(TaskItem(modeID: target, projectID: nil, title: line, createdAt: now.addingTimeInterval(Double(i) / 1000)))
        }
        try? ctx.save()
        let name = Store.mode(target, ctx)?.name ?? "your mode"
        return .result(dialog: lines.count == 1 ? "Added to \(name)." : "Added \(lines.count) tasks to \(name).")
    }
}

// MARK: Habits

struct HabitEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Habit"
    static var defaultQuery = HabitQuery()

    var id: UUID
    var title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct HabitQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [HabitEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [HabitEntity] { all() }

    @MainActor
    private func all() -> [HabitEntity] {
        let ctx = ModelContext(Store.container)
        let list = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.isHabit }, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        return list.map { HabitEntity(id: $0.id, title: $0.title) }
    }
}

/// Log one: a glass of water, the next step, or a tick. Used by the Habits widget and Siri.
struct LogHabitIntent: AppIntent {
    static var title: LocalizedStringResource = "Log a habit"
    static var description = IntentDescription("Adds one to a habit: a glass, the next step, or a tick.")

    @Parameter(title: "Habit") var habit: HabitEntity

    init() {}
    init(habit: HabitEntity) { self.habit = habit }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = ModelContext(Store.container)
        Store.resetRoutines(ctx)
        let id = habit.id
        var d = FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        guard let h = try? ctx.fetch(d).first else { return .result(dialog: "That habit is gone.") }
        h.logOne()
        try? ctx.save()
        WidgetCenter.shared.reloadAllTimelines()
        let p = h.progress()
        let said = h.done ? "\(h.title) done." : (p.1 > 0 ? "\(h.title): \(p.0) of \(p.1)." : "\(h.title) logged.")
        return .result(dialog: "\(said)")
    }
}

/// Tidies a pasted line: strips bullets, numbering, checkboxes and markdown bold.
enum CaptureParser {
    static func clean(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        s = s.replacingOccurrences(of: #"^([-*•–]|\d+[.)](?!\d)|\[ ?[xX]?\])\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "**", with: "")
        return s.trimmingCharacters(in: .whitespaces)
    }
}
