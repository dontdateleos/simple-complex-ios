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

struct ModeProvider: TimelineProvider {
    func placeholder(in context: Context) -> ModeEntry {
        let m = ModeSnapshot(id: UUID(), name: "Build", hex: "#2626D1", progress: 0.55, symbol: "hammer")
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
            ModeSnapshot(id: $0.id, name: $0.name, hex: $0.colorHex, progress: min((totals[$0.id] ?? 0) / Clock.goal(for: $0), 1), symbol: $0.shownSymbol)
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
                .containerBackground(for: .widget) { CurrentModeBackground(current: entry.current) }
        }
        .configurationDisplayName("Current mode")
        .description("Your mode, its symbol and a play button. The medium size lets you switch modes.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct CurrentModeView: View {
    let entry: ModeEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: entry.current?.progress ?? 0) { EmptyView() }
                .gaugeStyle(.accessoryCircularCapacity)
                .overlay { ModeGlyph(symbol: entry.current?.symbol, size: 28) }
                .accessibilityLabel(entry.current?.name ?? "")
        case .accessoryRectangular:
            HStack(spacing: 8) {
                ModeGlyph(symbol: entry.current?.symbol, size: 32)
                VStack(alignment: .leading) {
                    Text(entry.current?.name ?? "").font(.headline)
                    if let since = entry.runningSince { Text(since, style: .timer).monospacedDigit() }
                    else { Text("\(fmt(entry.today)) today") }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            ModeWidgetView(entry: entry, medium: family == .systemMedium)
        }
    }
}

/// The colour behind the widget; the medium size places the symbol under the name, clear of the tiles.
struct CurrentModeBackground: View {
    let current: ModeSnapshot?
    @Environment(\.widgetFamily) private var family
    var body: some View { ModeFlood(current: current, medium: family == .systemMedium) }
}

// MARK: - Live Activity (Lock Screen + Dynamic Island)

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
                    .padding(18)
            } else {
                ClockCard(name: context.attributes.modeName, state: context.state, on: on)
            }
            }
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
                        IslandMark(state: context.state, color: ring, size: 24)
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
                        PauseButton(state: context.state, on: .white)
                        Spacer()
                        SwitchButton(state: context.state, on: .white)
                    }
                    .foregroundStyle(.white)
                    }
                }
            } compactLeading: {
                IslandMark(state: context.state, color: ring)
            } compactTrailing: {
                Text(context.state.start, style: .timer).monospacedDigit().frame(maxWidth: 48)
            } minimal: {
                IslandMark(state: context.state, color: ring)
            }
            .keylineTint(tint)
        }
    }
}
