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
                        .background(on.opacity(0.18), in: RoughCircle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 6)
        }
    }

    private func ring(_ m: ModeSnapshot, size: CGFloat, on: Color) -> some View {
        ZStack {
            RoughCircle(seed: m.id.seed, line: 0).rotation(.degrees(-90)).stroke(on.opacity(0.25), lineWidth: 2.5)
            RoughCircle(seed: m.id.seed, line: 0).trim(from: 0, to: m.progress).stroke(on, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            RoughCircle().fill(Color(hex: m.hex)).padding(size * 0.18)
                .overlay(RoughCircle().stroke(on.opacity(0.4), lineWidth: 1.5).padding(size * 0.18))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Live Activity (Lock Screen + Dynamic Island)

/// The block as a ring that fills on its own until the block runs out.
private struct BlockRing: View {
    let state: ClockAttributes.ContentState
    let color: Color
    var line: CGFloat = 3

    var body: some View {
        ProgressView(timerInterval: state.start...max(state.blockEnd, state.start.addingTimeInterval(60)), countsDown: false) {
            EmptyView()
        } currentValueLabel: {
            EmptyView()
        }
        .progressViewStyle(.circular)
        .tint(color)
    }
}

/// "Switch to Admin": the end-of-block nudge, right on the Lock Screen and in the Dynamic Island.
private struct SwitchButton: View {
    let state: ClockAttributes.ContentState
    let on: Color

    var body: some View {
        if let id = state.nextID, let name = state.nextName {
            Button(intent: StartModeIntent(mode: ModeEntity(id: id, name: name, colorHex: state.nextHex ?? "#2626D1"))) {
                HStack(spacing: 6) {
                    RoughCircle().fill(Color(hex: state.nextHex ?? "#2626D1")).frame(width: 12, height: 12)
                        .overlay(RoughCircle().stroke(on.opacity(0.5), lineWidth: 1))
                    Text("Switch to \(name)").font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(on.opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Three blocks with no touch: "Still in Build?" with Keep going, or stop at the last touch.
private struct StillAsk: View {
    let name: String
    let state: ClockAttributes.ContentState
    let on: Color
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                BlockRing(state: state, color: on).frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Still in \(name)?").font(.system(size: 22, weight: .heavy))
                    HStack(spacing: 4) {
                        Text(state.start, style: .timer).monospacedDigit()
                        if let at = state.stopAt { Text("· last touch \(at.formatted(date: .omitted, time: .shortened))") }
                    }
                    .font(.subheadline).opacity(0.85)
                }
            }
            HStack(spacing: 8) {
                Button(intent: KeepGoingIntent()) {
                    Text("Yes, keep going").font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(on.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)
                Button(intent: StopAtLastTouchIntent()) {
                    Text(state.stopAt.map { "Stop at \($0.formatted(date: .omitted, time: .shortened))" } ?? "Stop")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(on, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ClockLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ClockAttributes.self) { context in
            let on = Palette.on(context.attributes.colorHex)
            Group {
            if context.isStale {
                StillAsk(name: context.attributes.modeName, state: context.state, on: on, accent: Color(hex: context.attributes.colorHex))
            } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    BlockRing(state: context.state, color: on)
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.modeName).font(.system(size: 26, weight: .heavy)).tracking(-1)
                        Text("of \(context.state.blockMinutes)m block").font(.subheadline).opacity(0.85)
                    }
                    Spacer()
                    Text(context.state.start, style: .timer)
                        .font(.system(size: 32, weight: .semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 130, alignment: .trailing)
                }
                HStack(spacing: 8) {
                    Button(intent: ToggleClockIntent()) {
                        Image(systemName: "pause.fill").frame(width: 36, height: 36).background(on.opacity(0.18), in: RoughCircle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pause")
                    Spacer()
                    SwitchButton(state: context.state, on: on)
                }
            }
            }
            }
            .padding(18)
            .foregroundStyle(on)
            .activityBackgroundTint(Color(hex: context.attributes.colorHex))
            .activitySystemActionForegroundColor(on)
        } dynamicIsland: { context in
            let tint = Color(hex: context.attributes.colorHex)
            // On the black island a dark mode colour would vanish, so the ring uses a lighter tint.
            let ring = Palette.isLight(context.attributes.colorHex) ? tint : Palette.tint(context.attributes.colorHex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        BlockRing(state: context.state, color: ring).frame(width: 22, height: 22)
                        Text(context.attributes.modeName).font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.start, style: .timer).font(.title3.weight(.semibold)).monospacedDigit()
                        .frame(maxWidth: 90, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale {
                        StillAsk(name: context.attributes.modeName, state: context.state, on: .white, accent: Palette.isLight(context.attributes.colorHex) ? Color(hex: "#1D1C1A") : tint)
                    } else {
                    HStack(spacing: 8) {
                        Button(intent: ToggleClockIntent()) {
                            Image(systemName: "pause.fill").frame(width: 36, height: 36).background(.white.opacity(0.15), in: RoughCircle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Pause")
                        Spacer()
                        SwitchButton(state: context.state, on: .white)
                    }
                    .foregroundStyle(.white)
                    }
                }
            } compactLeading: {
                BlockRing(state: context.state, color: ring).frame(width: 18, height: 18)
            } compactTrailing: {
                Text(context.state.start, style: .timer).monospacedDigit().frame(maxWidth: 48)
            } minimal: {
                BlockRing(state: context.state, color: ring).frame(width: 18, height: 18)
            }
            .keylineTint(tint)
        }
    }
}
