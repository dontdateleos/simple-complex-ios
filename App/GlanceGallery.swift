#if DEBUG
import SwiftUI
import SwiftData

/// Screenshots only (`-shots glance`): the widgets and Lock Screen card, drawn inside the app,
/// because the simulator can't be scripted to add a widget. The system draws the real ones,
/// so sizes here are close rather than exact.
struct GlanceGallery: View {
    @Environment(\.modelContext) private var ctx
    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]

    @Query(filter: #Predicate<TaskItem> { $0.isHabit }, sort: \TaskItem.createdAt) private var habits: [TaskItem]

    var body: some View {
        let totals = Clock.totals(on: .now, ctx)
        let snaps = modes.map {
            ModeSnapshot(id: $0.id, name: $0.name, hex: $0.colorHex, progress: min((totals[$0.id] ?? 0) / Clock.goal(for: $0), 1))
        }
        let current = snaps.first { $0.id == Clock.activeModeID } ?? snaps.first
        ScrollView {
            VStack(spacing: 18) {
                if let c = current, let since = Clock.runningSince {
                    let next = snaps.first { $0.id != c.id }
                    let state = ClockAttributes.ContentState(start: since, blockMinutes: 60, nextID: next?.id, nextName: next?.name,
                                                             nextHex: next?.hex, blockNumber: 2)
                    HStack {
                        BlockRing(state: state, color: Color(watchRing: c.hex)).frame(width: 18, height: 18)
                        Spacer()
                        Text(since, style: .timer).monospacedDigit().frame(maxWidth: 48).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12).frame(width: 230, height: 37).background(.black, in: Capsule())
                    ClockCard(name: c.name, state: state, on: Palette.on(c.hex))
                        .background(Color(hex: c.hex)).clipShape(RoundedRectangle(cornerRadius: 28))
                }
                widget(ModeEntry(date: .now, current: current, runningSince: Clock.runningSince, today: 7500, modes: snaps), medium: true)
                habitWidget(small: false, flat: false)
                habitWidget(small: false, flat: true)
                HStack(spacing: 18) {
                    habitWidget(small: true, flat: false)
                    habitWidget(small: true, flat: true)
                }
                HStack(spacing: 18) {
                    ForEach(snaps.filter { $0.id != current?.id }.suffix(2), id: \.id) { m in
                        widget(ModeEntry(date: .now, current: m, runningSince: nil, today: 3900, modes: snaps), medium: false)
                    }
                }
            }
            .padding(20)
        }
        .background(Color(hex: "#8A8FA8"))
    }

    /// The Habits widget as it is, and on a tinted Home Screen.
    private func habitWidget(small: Bool, flat: Bool) -> some View {
        let entry = HabitsEntry(date: .now, habits: habits.filter { $0.isDue() }.map { h in
            let p = h.progress()
            return HabitSnap(id: h.id, title: h.title, done: h.done, n: p.0, of: p.1)
        })
        return HabitPills(entry: entry, small: small, flat: flat)
            .padding(16)
            .frame(width: small ? 170 : 364, height: 170)
            .background { flat ? Color(hex: "#2C2A33") : Color.paper }
            .clipShape(RoundedRectangle(cornerRadius: 26))
    }

    private func widget(_ e: ModeEntry, medium: Bool) -> some View {
        ModeWidgetView(entry: e, medium: medium)
            .padding(16)
            .frame(width: medium ? 364 : 170, height: 170)
            .background { Color(hex: e.current?.hex ?? "#2626D1") }
            .clipShape(RoundedRectangle(cornerRadius: 26))
    }
}
#endif
