#if DEBUG
import SwiftUI
import SwiftData

/// Screenshots only (`-shots glance`): the widgets and Lock Screen card, drawn inside the app,
/// because the simulator can't be scripted to add a widget. The system draws the real ones,
/// so sizes here are close rather than exact.
struct GlanceGallery: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Mode.order) private var modes: [Mode]

    var body: some View {
        let totals = Clock.totals(on: .now, ctx)
        let snaps = modes.map {
            ModeSnapshot(id: $0.id, name: $0.name, hex: $0.colorHex, progress: min((totals[$0.id] ?? 0) / Clock.goal(for: $0), 1), symbol: $0.shownSymbol)
        }
        let current = snaps.first { $0.id == Clock.activeModeID } ?? snaps.first
        ScrollView {
            VStack(spacing: 18) {
                if let c = current, let since = Clock.runningSince {
                    let next = snaps.first { $0.id != c.id }
                    let state = ClockAttributes.ContentState(start: since, blockMinutes: 60, nextID: next?.id, nextName: next?.name,
                                                             nextHex: next?.hex, symbol: c.symbol, nextSymbol: next?.symbol, blockNumber: 2)
                    HStack {
                        IslandMark(state: state, color: Palette.isLight(c.hex) ? Color(hex: c.hex) : Palette.tint(c.hex))
                        Spacer()
                        Text(since, style: .timer).monospacedDigit().frame(maxWidth: 48).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12).frame(width: 230, height: 37).background(.black, in: Capsule())
                    ClockCard(name: c.name, state: state, on: Palette.on(c.hex))
                        .background(Color(hex: c.hex)).clipShape(RoundedRectangle(cornerRadius: 28))
                }
                widget(ModeEntry(date: .now, current: current, runningSince: Clock.runningSince, today: 7500, modes: snaps), medium: true)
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

    private func widget(_ e: ModeEntry, medium: Bool) -> some View {
        ModeWidgetView(entry: e, medium: medium)
            .padding(16)
            .frame(width: medium ? 364 : 170, height: 170)
            .background { ModeFlood(current: e.current, medium: medium) }
            .clipShape(RoundedRectangle(cornerRadius: 26))
    }
}
#endif
