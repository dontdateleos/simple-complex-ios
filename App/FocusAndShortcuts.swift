import AppIntents
import SwiftData

/// Lets a Focus (Settings → Focus → Focus Filters) drive the app:
/// when that Focus turns on, switch to the chosen mode and, by default, start the clock.
struct ModeFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Set mode"
    static var description: IntentDescription? = IntentDescription("Switch Dot Points to a mode when this Focus turns on.")

    @Parameter(title: "Mode") var mode: ModeEntity?
    @Parameter(title: "Start the clock", default: true) var startClock: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(mode?.name ?? "Choose a mode")",
                              subtitle: startClock ? "Starts the clock" : "Switches without starting")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // With no mode chosen there's nothing to switch to, so leave the clock alone.
        guard let mode else { return .result() }
        let ctx = ModelContext(Store.container)
        Clock.settle(ctx)
        if startClock { Clock.start(mode.id, ctx) } else { Clock.select(mode.id, ctx) }
        return .result()
    }
}

/// Siri phrases and Spotlight actions, ready with no setup.
struct SimpleComplexShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartModeIntent(),
                    phrases: ["Start \(\.$mode) in \(.applicationName)",
                              "Switch \(.applicationName) to \(\.$mode)"],
                    shortTitle: "Start mode",
                    systemImageName: "circle.fill")
        AppShortcut(intent: PauseClockIntent(),
                    phrases: ["Pause \(.applicationName)",
                              "Pause the \(.applicationName) clock"],
                    shortTitle: "Pause",
                    systemImageName: "pause.fill")
        AppShortcut(intent: StartClockIntent(),
                    phrases: ["Start the \(.applicationName) clock",
                              "Resume the \(.applicationName) clock"],
                    shortTitle: "Start",
                    systemImageName: "play.fill")
        AppShortcut(intent: AddTaskIntent(),
                    phrases: ["Add a task to \(.applicationName)",
                              "Capture in \(.applicationName)"],
                    shortTitle: "Add task",
                    systemImageName: "plus")
    }
}
