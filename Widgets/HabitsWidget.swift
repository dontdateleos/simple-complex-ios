import WidgetKit
import SwiftUI
import SwiftData
import AppIntents

// MARK: - Habits widget: the strip of pills, on the Home Screen. Tap a pill to log one.

struct HabitsProvider: TimelineProvider {
    func placeholder(in context: Context) -> HabitsEntry {
        HabitsEntry(date: .now, habits: [
            HabitSnap(id: UUID(), title: "Water", done: false, n: 5, of: 8),
            HabitSnap(id: UUID(), title: "Vitamins", done: true, n: 0, of: 0),
            HabitSnap(id: UUID(), title: "Skincare", done: false, n: 3, of: 4),
            HabitSnap(id: UUID(), title: "Walk", done: false, n: 0, of: 0),
        ])
    }

    func getSnapshot(in context: Context, completion: @escaping (HabitsEntry) -> Void) {
        Task { @MainActor in completion(context.isPreview ? placeholder(in: context) : entry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HabitsEntry>) -> Void) {
        Task { @MainActor in
            // Habits reset at midnight, so refresh then (and every half hour, for logs from the app).
            let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!
            let next = min(midnight, .now.addingTimeInterval(1800))
            completion(Timeline(entries: [entry()], policy: .after(next)))
        }
    }

    @MainActor
    private func entry() -> HabitsEntry {
        let ctx = ModelContext(Store.container)
        Store.resetRoutines(ctx)
        let list = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.isHabit }, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let snaps = list.filter { $0.isDue() }.map { h in
            let p = h.progress()
            return HabitSnap(id: h.id, title: h.title, done: h.done, n: p.0, of: p.1)
        }
        return HabitsEntry(date: .now, habits: snaps)
    }
}

struct HabitsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Habits", provider: HabitsProvider()) { entry in
            HabitsView(entry: entry)
                .containerBackground(for: .widget) { Color.paper }
        }
        .configurationDisplayName("Habits")
        .description("Today's habits as pills that fill. Tap one to log it.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

struct HabitsView: View {
    let entry: HabitsEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering

    var body: some View {
        let total = entry.habits.count
        switch family {
        case .accessoryCircular:
            Gauge(value: Double(entry.doneCount), in: 0...Double(max(total, 1))) {
                Image(systemName: "checkmark")
            } currentValueLabel: {
                Text("\(entry.doneCount)/\(total)")
            }
            .gaugeStyle(.accessoryCircularCapacity)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Habits \(entry.doneCount) of \(total)").font(.headline)
                Text(entry.habits.filter { !$0.done }.map { $0.of > 1 ? "\($0.title) \($0.n)/\($0.of)" : $0.title }.joined(separator: " · "))
                    .font(.caption)
                    .lineLimit(2)
            }
        default:
            if total == 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Habits").font(.headline)
                    Text("Open a task in Dot Points and set it to every mode.")
                        .font(.caption).foregroundStyle(Color.mute)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HabitPills(entry: entry, small: family == .systemSmall, flat: rendering != .fullColor)
            }
        }
    }
}
