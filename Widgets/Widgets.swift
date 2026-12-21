import WidgetKit
import SwiftUI
import SwiftData
import ActivityKit
import AppIntents

@main
struct SimpleComplexWidgets: WidgetBundle {
    var body: some Widget {
        CurrentModeWidget()
        HabitsWidget()
        ClockLiveActivity()
    }
}

// MARK: - Home Screen / Lock Screen widget

struct ModeSnapshot: Hashable {
    let id: UUID
    let name: String
    let hex: String
    let progress: Double
}

struct ModeEntry: TimelineEntry {
    let date: Date
    let current: ModeSnapshot?
    let runningSince: Date?
    let today: TimeInterval
    let modes: [ModeSnapshot]
}

struct ModeProvider: TimelineProvider {
    func placeholder(in context: Context) -> ModeEntry {
        let m = ModeSnapshot(id: UUID(), name: "Build", hex: "#2626D1", progress: 0.55)
        return ModeEntry(date: .now, current: m, runningSince: .now.addingTimeInterval(-2052), today: 7500, modes: [m])
    }

    func getSnapshot(in context: Context, completion: @escaping (ModeEntry) -> Void) {
        Task { @MainActor in completion(entry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ModeEntry>) -> Void) {
        Task { @MainActor in
            // Rings move on their own while the clock runs; refresh every 10 minutes so they stay close.
            completion(Timeline(entries: [entry()], policy: .after(.now.addingTimeInterval(600))))
        }
    }

    @MainActor
    private func entry() -> ModeEntry {
        let ctx = ModelContext(Store.container)
        let totals = Clock.totals(on: .now, ctx)
        let modes = Store.modes(ctx).map {
            ModeSnapshot(id: $0.id, name: $0.name, hex: $0.colorHex, progress: min((totals[$0.id] ?? 0) / Clock.goal(for: $0), 1))
        }
        let current = modes.first { $0.id == Clock.activeModeID } ?? modes.first
        return ModeEntry(date: .now, current: current, runningSince: Clock.runningSince,
                         today: current.map { totals[$0.id] ?? 0 } ?? 0, modes: modes)
    }
}

struct CurrentModeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CurrentMode", provider: ModeProvider()) { entry in
            CurrentModeView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(hex: entry.current?.hex ?? "#2626D1")
                }
        }
        .configurationDisplayName("Current mode")
        .description("Your mode, its ring and a play button. The medium size lets you switch modes.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct CurrentModeView: View {
    let entry: ModeEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let hex = entry.current?.hex ?? "#2626D1"
        let on = Palette.on(hex)
        switch family {
        case .accessoryCircular:
            Gauge(value: entry.current?.progress ?? 0) {
                Text(String(entry.current?.name.prefix(1) ?? ""))
            }
            .gaugeStyle(.accessoryCircularCapacity)
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text(entry.current?.name ?? "").font(.headline)
                if let since = entry.runningSince { Text(since, style: .timer).monospacedDigit() }
                else { Text("\(fmt(entry.today)) today") }
            }
        case .systemMedium:
            HStack(alignment: .top) {
                small(on: on)
                Spacer(minLength: 12)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entry.modes.prefix(4), id: \.id) { m in
                        Button(intent: StartModeIntent(mode: ModeEntity(id: m.id, name: m.name, colorHex: m.hex))) {
                            HStack(spacing: 8) {
                                ring(m, size: 24, on: on)
                                Text(m.name).font(.subheadline.weight(m.id == entry.current?.id ? .semibold : .regular))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .foregroundStyle(on)
        default:
            small(on: on).foregroundStyle(on)
        }
    }

    private func small(on: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(entry.current?.name ?? "")
                .font(.system(size: 28, weight: .heavy))
                .tracking(-1)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 4)
            if let since = entry.runningSince {
                Text(since, style: .timer).font(.title2.weight(.semibold)).monospacedDigit()
            } else {
                Text("\(fmt(entry.today)) today").font(.subheadline).opacity(0.85)
            }
            HStack {
                if let c = entry.current { ring(c, size: 30, on: on) }
                Spacer()
                Button(intent: ToggleClockIntent()) {
                    Image(systemName: entry.runningSince == nil ? "play" : "pause.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(on.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 6)
        }
    }

    private func ring(_ m: ModeSnapshot, size: CGFloat, on: Color) -> some View {
        ZStack {
            Circle().stroke(on.opacity(0.25), lineWidth: 2.5)
            Circle().trim(from: 0, to: m.progress).stroke(on, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            Circle().fill(Color(hex: m.hex)).padding(size * 0.18)
                .overlay(Circle().stroke(on.opacity(0.4), lineWidth: 1.5).padding(size * 0.18))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Live Activity (Lock Screen + Dynamic Island)

struct ClockLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ClockAttributes.self) { context in
            let on = Palette.on(context.attributes.colorHex)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.modeName).font(.system(size: 30, weight: .heavy)).tracking(-1)
                    Text("of \(context.state.blockMinutes)m block").font(.subheadline).opacity(0.85)
                }
                Spacer()
                Text(context.state.start, style: .timer)
                    .font(.system(size: 34, weight: .semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 130, alignment: .trailing)
                Button(intent: ToggleClockIntent()) {
                    Image(systemName: "pause.fill").frame(width: 40, height: 40).background(on.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(18)
            .foregroundStyle(on)
            .activityBackgroundTint(Color(hex: context.attributes.colorHex))
            .activitySystemActionForegroundColor(on)
        } dynamicIsland: { context in
            let tint = Color(hex: context.attributes.colorHex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        Circle().fill(tint).frame(width: 16, height: 16)
                        Text(context.attributes.modeName).font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.start, style: .timer).font(.title3.weight(.semibold)).monospacedDigit()
                        .frame(maxWidth: 90, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Button(intent: ToggleClockIntent()) { Label("Pause", systemImage: "pause.fill") }
                        .tint(tint)
                }
            } compactLeading: {
                Circle().fill(tint).frame(width: 14, height: 14)
            } compactTrailing: {
                Text(context.state.start, style: .timer).monospacedDigit().frame(maxWidth: 48)
            } minimal: {
                Circle().fill(tint).frame(width: 14, height: 14)
            }
            .keylineTint(tint)
        }
    }
}
