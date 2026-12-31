import SwiftUI
import WidgetKit
import AppIntents

// What the Habits widget draws on the Home Screen. In Shared, like Glance.swift, so screenshot mode can photograph it.

struct HabitSnap: Hashable {
    let id: UUID
    let title: String
    let done: Bool
    let n: Int
    let of: Int
    var fraction: Double { done ? 1 : (of > 0 ? Double(n) / Double(of) : 0) }
}

struct HabitsEntry: TimelineEntry {
    let date: Date
    /// What's left first, then what's done.
    let habits: [HabitSnap]
    var doneCount: Int { habits.filter(\.done).count }

    init(date: Date, habits: [HabitSnap]) {
        self.date = date
        self.habits = habits.filter { !$0.done } + habits.filter(\.done)
    }
}

/// The strip of pills. Tap one to log it.
struct HabitPills: View {
    let entry: HabitsEntry
    let small: Bool
    /// A tinted or clear Home Screen flattens every colour to one and keeps only how solid it is,
    /// so there a pill is drawn in strengths of white.
    let flat: Bool

    private var ink: Color { flat ? .white : .ink }
    private var mute: Color { flat ? .white.opacity(0.75) : .mute }

    var body: some View {
        let total = entry.habits.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Habits").font(.footnote.weight(.bold))
                Spacer()
                Text(entry.doneCount == total ? "all done" : "\(entry.doneCount) of \(total)")
                    .font(.caption).foregroundStyle(mute)
            }
            if small {
                ForEach(entry.habits.prefix(4), id: \.id) { pill($0) }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(entry.habits.prefix(6), id: \.id) { pill($0) }
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(ink)
    }

    private func pill(_ h: HabitSnap) -> some View {
        Button(intent: TapHabitIntent(habit: HabitEntity(id: h.id, title: h.title))) {
            HStack(spacing: 4) {
                Text(h.title).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                if h.done {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                } else if h.of > 0 {
                    Text("\(h.n)/\(h.of)").font(.caption2).monospacedDigit().foregroundStyle(mute)
                }
            }
            .foregroundStyle(h.done && !flat ? Color.paper : ink)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 26)
            .background {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        flat ? Color.white.opacity(0.12) : Color.card
                        (flat ? Color.white.opacity(0.22) : Color.mute.opacity(0.28)).frame(width: g.size.width * h.fraction)
                        if h.done && !flat { Color.ink }
                    }
                }
            }
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(h.title)
        .accessibilityValue(h.done ? "done" : h.of > 0 ? "\(h.n) of \(h.of)" : "not done")
    }
}
