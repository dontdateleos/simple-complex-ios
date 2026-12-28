import WidgetKit
import SwiftUI
import SwiftData
import AppIntents

// Buttons for Control Center, the Lock Screen and the Action button.

/// The clock: on while it runs, named after the mode it's in.
struct ClockControl: ControlWidget {
    struct Value {
        var mode: String
        var running: Bool
    }

    struct Provider: ControlValueProvider {
        var previewValue: Value { Value(mode: "Build", running: true) }
        func currentValue() async throws -> Value { await Self.read() }

        @MainActor
        private static func read() -> Value {
            let ctx = ModelContext(Store.container)
            return Value(mode: (Store.mode(Clock.activeModeID, ctx) ?? Store.modes(ctx).first)?.name ?? "Clock", running: Clock.isRunning)
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.jordandf.simplecomplex.control.clock", provider: Provider()) { v in
            ControlWidgetToggle(v.mode, isOn: v.running, action: SetClockIntent()) { on in
                Label(on ? "Running" : "Paused", systemImage: on ? "pause.fill" : "play.fill")
            }
            .tint(Color(hex: Palette.orange))
        }
        .displayName("Clock")
        .description("Start or pause the clock.")
    }
}

/// One mode: tap to switch to it and start the clock. You pick the mode when you add it.
struct ModeControl: ControlWidget {
    struct Pick: ControlConfigurationIntent {
        static let title: LocalizedStringResource = "Mode"
        @Parameter(title: "Mode") var mode: ModeEntity?
    }

    struct Provider: AppIntentControlValueProvider {
        func previewValue(configuration: Pick) -> ModeEntity {
            configuration.mode ?? ModeEntity(id: UUID(), name: "Build", colorHex: "#2626D1")
        }
        func currentValue(configuration: Pick) async throws -> ModeEntity {
            await Self.read(configuration.mode?.id) ?? previewValue(configuration: configuration)
        }

        /// The mode as it's named now. With none picked, or one since deleted, the first.
        @MainActor
        private static func read(_ id: UUID?) -> ModeEntity? {
            let ctx = ModelContext(Store.container)
            return (Store.mode(id, ctx) ?? Store.modes(ctx).first).map(ModeEntity.init)
        }
    }

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "com.jordandf.simplecomplex.control.mode", provider: Provider()) { m in
            ControlWidgetButton(action: StartModeIntent(mode: m)) {
                Label(m.name, systemImage: "circle.fill")
            }
            .tint(Color(hex: m.colorHex))
        }
        .displayName("Switch mode")
        .description("Switch to a mode and start the clock.")
        .promptsForUserConfiguration()
    }
}

/// Opens Quick capture.
struct CaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.jordandf.simplecomplex.control.capture") {
            ControlWidgetButton(action: OpenCaptureIntent()) {
                Label("Add task", systemImage: "plus")
            }
        }
        .displayName("Add task")
        .description("Open Quick capture.")
    }
}
