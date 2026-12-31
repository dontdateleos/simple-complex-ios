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
        ClockControl()
        ModeControl()
        CaptureControl()
    }
}

// MARK: - Home Screen / Lock Screen widget

struct ModeProvider: TimelineProvider {
    func placeholder(in context: Context) -> ModeEntry {
        let m = ModeSnapshot(id: UUID(), name: "Build", hex: "#2626D1", progress: 0.55)
        return ModeEntry(date: .now, current: m, runningSince: .now.addingTimeInterval(-2052), today: 7500, modes: [m])
    }

    func getSnapshot(in context: Context, completion: @escaping (ModeEntry) -> Void) {
        Task { @MainActor in completion(Now().entry(at: .now)) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ModeEntry>) -> Void) {
        Task { @MainActor in
            // The app redraws this whenever the clock changes, and what comes next is known, so it's drawn ahead rather
            // than asked for: the ring every ten minutes while the clock runs, and the new day's zeros at midnight.
            let now = Now()
            let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now.date))!
            var dates = [now.date]
            if now.since != nil { dates += (1...12).map { now.date.addingTimeInterval(TimeInterval($0 * 600)) } }
            let end = dates.last!
            if now.since == nil || midnight < end { dates.append(midnight) }
            completion(Timeline(entries: dates.sorted().map { now.entry(at: $0) }, policy: now.since == nil ? .after(midnight.addingTimeInterval(60)) : .atEnd))
        }
    }

    /// The clock as it is now, from which any later moment can be drawn.
    @MainActor
    private struct Now {
        let date = Date.now
        let since = Clock.runningSince
        let active = Clock.activeModeID
        let modes: [(id: UUID, name: String, hex: String, today: TimeInterval, goal: TimeInterval)]

        init() {
            let ctx = ModelContext(Store.container)
            let totals = Clock.totals(on: .now, ctx)
            modes = Store.modes(ctx).map { ($0.id, $0.name, $0.colorHex, totals[$0.id] ?? 0, Clock.goal(for: $0)) }
        }

        func entry(at then: Date) -> ModeEntry {
            let sameDay = Calendar.current.isDate(then, inSameDayAs: date)
            let time = { (id: UUID, today: TimeInterval) -> TimeInterval in
                let ran = since == nil || id != active ? 0 : then.timeIntervalSince(sameDay ? date : Calendar.current.startOfDay(for: then))
                return (sameDay ? today : 0) + ran
            }
            let snaps = modes.map { ModeSnapshot(id: $0.id, name: $0.name, hex: $0.hex, progress: min(time($0.id, $0.today) / $0.goal, 1)) }
            let i = modes.firstIndex { $0.id == active } ?? 0
            return ModeEntry(date: then, current: snaps.indices.contains(i) ? snaps[i] : nil, runningSince: since,
                             today: modes.indices.contains(i) ? time(modes[i].id, modes[i].today) : 0, modes: snaps)
        }
    }
}

struct CurrentModeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CurrentMode", provider: ModeProvider()) { entry in
            CurrentModeView(entry: entry)
                .containerBackground(for: .widget) { Color(hex: entry.current?.hex ?? "#2626D1") }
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
        switch family {
        case .accessoryCircular:
            Gauge(value: entry.current?.progress ?? 0) {
                EmptyView()
            } currentValueLabel: {
                Text(String(entry.current?.name.prefix(1) ?? "")).fontWeight(.heavy)
            }
                .gaugeStyle(.accessoryCircularCapacity)
                .accessibilityLabel(entry.current?.name ?? "")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text(entry.current?.name ?? "").font(.headline)
                if let since = entry.runningSince { Text(since, style: .timer).monospacedDigit() }
                else { Text("\(fmt(entry.today)) today") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            ModeWidgetView(entry: entry, medium: family == .systemMedium)
        }
    }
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

private extension ActivityViewContext<ClockAttributes> {
    /// The mode now. The attributes hold the one the card began with.
    var mode: String { state.modeName ?? attributes.modeName }
    var hex: String { state.colorHex ?? attributes.colorHex }
}

struct ClockLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ClockAttributes.self) { context in
            let on = Palette.on(context.hex)
            Group {
            if context.isStale {
                StillAsk(name: context.mode, state: context.state, on: on, accent: Color(hex: context.hex))
                    .padding(18)
            } else {
                ClockCard(name: context.mode, state: context.state, on: on)
            }
            }
            .foregroundStyle(on)
            .activityBackgroundTint(Color(hex: context.hex))
            .activitySystemActionForegroundColor(on)
        } dynamicIsland: { context in
            let tint = Color(hex: context.hex)
            // On the black island a dark mode colour would vanish, so the ring uses a lighter tint.
            let ring = Color(watchRing: context.hex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        BlockRing(state: context.state, color: ring).frame(width: 22, height: 22)
                        Text(context.mode).font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.start, style: .timer).font(.title3.weight(.semibold)).monospacedDigit()
                        .frame(maxWidth: 90, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale {
                        StillAsk(name: context.mode, state: context.state, on: .white, accent: Palette.isLight(context.hex) ? Color(hex: "#1D1C1A") : tint)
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
