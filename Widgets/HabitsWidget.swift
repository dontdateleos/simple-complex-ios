import WidgetKit
import SwiftUI
import SwiftData
import AppIntents

// MARK: - Habits widget: the strip of pills, on the Home Screen. Tap a pill to log one.

struct HabitSnap: Hashable {
    let id: UUID
    let title: String
    let done: Bool
    let n: Int
    let of: Int
    var symbol: String? = nil
    var fraction: Double { done ? 1 : (of > 0 ? Double(n) / Double(of) : 0) }
}

struct HabitsEntry: TimelineEntry {
    let date: Date
    let habits: [HabitSnap]
    var doneCount: Int { habits.filter(\.done).count }
}

struct HabitsProvider: TimelineProvider {
    func placeholder(in context: Context) -> HabitsEntry {
        HabitsEntry(date: .now, habits: [
            HabitSnap(id: UUID(), title: "Water", done: false, n: 5, of: 8, symbol: "glass"),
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
            return HabitSnap(id: h.id, title: h.title, done: h.done, n: p.0, of: p.1, symbol: h.shownSymbol)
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
                    Text("Open a task in simple complex and set it to every mode.")
                        .font(.caption).foregroundStyle(Color.mute)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                let limit = family == .systemSmall ? 4 : 6
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Habits").font(.footnote.weight(.bold))
                        Spacer()
                        Text(entry.doneCount == total ? "all done" : "\(entry.doneCount) of \(total)")
                            .font(.caption).foregroundStyle(Color.mute)
                    }
                    if family == .systemSmall {
                        ForEach(entry.habits.prefix(limit), id: \.id) { pill($0) }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                            ForEach(entry.habits.prefix(limit), id: \.id) { pill($0) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.ink)
            }
        }
    }

    private func pill(_ h: HabitSnap) -> some View {
        Button(intent: LogHabitIntent(habit: HabitEntity(id: h.id, title: h.title))) {
            HStack(spacing: 4) {
                if let sym = h.symbol { SymbolShape(name: sym).frame(width: 14, height: 14) }
                Text(h.title).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                if h.done {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                } else if h.of > 0 {
                    Text("\(h.n)/\(h.of)").font(.caption2).monospacedDigit().foregroundStyle(Color.mute)
                }
            }
            .foregroundStyle(h.done ? Color.paper : Color.ink)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 26)
            .background {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Color.card
                        Color.mute.opacity(0.28).frame(width: g.size.width * h.fraction)
                        if h.done { Color.ink }
                    }
                }
            }
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
