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

/// "Start the Dot Points clock". Never pauses it.
struct StartClockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start the clock"
    static var description = IntentDescription("Starts the clock in the mode it was last in. If it's running, it carries on.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = ModelContext(Store.container)
        Clock.settle(ctx)
        let was = Clock.isRunning
        if was { Clock.touch(); Clock.changed(ctx) } else { Clock.toggle(ctx) }
        let name = Store.mode(Clock.activeModeID, ctx)?.name ?? "The clock"
        return .result(dialog: was ? "\(name) is already running." : "\(name) started.")
    }
}

/// "Pause Dot Points". Never starts it.
struct PauseClockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Pause the clock"
    static var description = IntentDescription("Pauses the clock. If it's already paused, nothing changes.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = ModelContext(Store.container)
        let was = Clock.isRunning ? Clock.activeModeID : nil
        Clock.settle(ctx, stopping: true)
        Clock.stop(ctx)
        guard let was else { return .result(dialog: "The clock was already paused.") }
        return .result(dialog: "\(Store.mode(was, ctx)?.name ?? "The clock") paused. \(fmt(Clock.totals(on: .now, ctx)[was] ?? 0)) today.")
    }
}

/// Kept for shortcuts made before Start and Pause were separate.
struct ToggleClockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start or pause the clock"
    static var description = IntentDescription("Starts the clock in the current mode, or pauses it.")

    @MainActor
    func perform() async throws -> some IntentResult {
        Clock.flip(ModelContext(Store.container))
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
        Clock.settle(ctx, stopping: !value)
        if value != Clock.isRunning { value ? Clock.toggle(ctx) : Clock.stop(ctx) }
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
        let ctx = ModelContext(Store.container)
        // An event that has ended keeps its whole time.
        Clock.settleCalendar?(ctx, .now)
        if Clock.isRunning { Clock.pause(ctx, at: Clock.stopPoint) }
        return .result()
    }
}

struct AddTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Add task"
    static var description = IntentDescription("Adds a task to a mode. Several lines become several tasks. A day, a repeat or a #project at the end of a line is read.")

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
        var added: [QuickAdd.Added] = []
        for (i, line) in lines.enumerated() {
            added.append(QuickAdd.add(line, mode: target, project: nil, at: now.addingTimeInterval(Double(i) / 1000), ctx))
        }
        try? ctx.save()
        let name = Store.mode(added.first?.task.modeID ?? target, ctx)?.name ?? "your mode"
        // Says what it understood: "Added to Work. Tomorrow."
        if added.count == 1 { return .result(dialog: "Added to \(name).\(added[0].note.map { " \($0)." } ?? "")") }
        return .result(dialog: "Added \(added.count) tasks.")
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

/// Log one: a glass of water, the next step, or a tick. Used by Siri and Shortcuts.
struct LogHabitIntent: AppIntent {
    static var title: LocalizedStringResource = "Log a habit"
    static var description = IntentDescription("Adds one to a habit: a glass, the next step, or a tick.")

    @Parameter(title: "Habit") var habit: HabitEntity

    init() {}
    init(habit: HabitEntity) { self.habit = habit }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ctx = ModelContext(Store.container)
        guard let h = Self.find(habit.id, ctx) else { return .result(dialog: "That habit is gone.") }
        // Asked for twice, it stays done.
        if h.done { return .result(dialog: "\(h.title) is already done today.") }
        h.logOne()
        try? ctx.save()
        WidgetCenter.shared.reloadAllTimelines()
        let p = h.progress()
        let said = h.done ? "\(h.title) done." : (p.1 > 0 ? "\(h.title): \(p.0) of \(p.1)." : "\(h.title) logged.")
        return .result(dialog: "\(said)")
    }

    @MainActor
    static func find(_ id: UUID, _ ctx: ModelContext) -> TaskItem? {
        Store.resetRoutines(ctx)
        var d = FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first
    }
}

/// A tap on the Habits widget. The same as in the app: a second tap on a finished one takes the tick back.
struct TapHabitIntent: AppIntent {
    static var title: LocalizedStringResource = "Tap a habit"
    static var isDiscoverable = false

    @Parameter(title: "Habit") var habit: HabitEntity

    init() {}
    init(habit: HabitEntity) { self.habit = habit }

    @MainActor
    func perform() async throws -> some IntentResult {
        let ctx = ModelContext(Store.container)
        guard let h = LogHabitIntent.find(habit.id, ctx) else { return .result() }
        h.logOne()
        try? ctx.save()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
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
