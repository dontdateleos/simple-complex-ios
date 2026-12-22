import SwiftUI
import WidgetKit

/// Watch-face complications: the block ring, and the mode with today's ribbon.
@main
struct SimpleComplexWatchWidgets: WidgetBundle {
    var body: some Widget { BlockComplication() }
}

struct BlockEntry: TimelineEntry {
    let date: Date
    let state: WatchState
}

struct BlockProvider: TimelineProvider {
    func placeholder(in context: Context) -> BlockEntry {
        let m = WatchState.Mode(id: UUID(), name: "Build", hex: "#2626D1", progress: 0.6, symbol: "hammer")
        return BlockEntry(date: .now, state: WatchState(modes: [m], active: m.id, since: .now.addingTimeInterval(-2000), block: 60))
    }
    func getSnapshot(in context: Context, completion: @escaping (BlockEntry) -> Void) {
        completion(BlockEntry(date: .now, state: WatchState.saved))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<BlockEntry>) -> Void) {
        completion(Timeline(entries: [BlockEntry(date: .now, state: WatchState.saved)], policy: .after(.now.addingTimeInterval(900))))
    }
}

struct BlockComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WatchBlock", provider: BlockProvider()) { entry in
            BlockComplicationView(entry: entry).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Block")
        .description("Your mode's block ring, or today's ribbon.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular])
    }
}

struct BlockComplicationView: View {
    let entry: BlockEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let s = entry.state
        let ring = Color(watchRing: s.current?.hex ?? "#9CA0FF")
        let letter = String(s.current?.name.prefix(1) ?? "·")
        switch family {
        case .accessoryCorner:
            mark(s, letter, size: 24)
                .widgetLabel { blockGauge(s, ring) }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if let sym = s.current?.symbol { SymbolShape(name: sym).fill(ring).frame(width: 16, height: 16) }
                    Text(s.current?.name ?? "simple complex").font(.headline).foregroundStyle(ring)
                    Spacer()
                    if let since = s.since { Text(since, style: .timer).monospacedDigit().font(.headline) }
                }
                ribbon(s).frame(height: 6)
                Text(s.since == nil ? "Paused" : "of \(s.block)m block").font(.caption2).foregroundStyle(.secondary)
            }
        default:
            ZStack {
                blockGauge(s, ring).gaugeStyle(.accessoryCircularCapacity)
                mark(s, letter, size: 22)
            }
        }
    }

    /// The mode's symbol, or its first letter when it has none.
    @ViewBuilder
    private func mark(_ s: WatchState, _ letter: String, size: CGFloat) -> some View {
        if let sym = s.current?.symbol {
            SymbolShape(name: sym).fill(.white).frame(width: size, height: size).accessibilityLabel(s.current?.name ?? "")
        } else {
            Text(letter).font(.headline.weight(.heavy))
        }
    }

    @ViewBuilder
    private func blockGauge(_ s: WatchState, _ ring: Color) -> some View {
        if let since = s.since, let end = s.blockEnd, end > since {
            ProgressView(timerInterval: since...end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(ring)
        } else {
            Gauge(value: s.current?.progress ?? 0) { EmptyView() }.tint(ring)
        }
    }

    /// Today in mode colours, midnight to midnight.
    private func ribbon(_ s: WatchState) -> some View {
        GeometryReader { g in
            let d0 = Calendar.current.startOfDay(for: entry.date)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                ForEach(Array(s.ribbon.enumerated()), id: \.offset) { _, r in
                    Color(watchRing: r.hex)
                        .frame(width: max(g.size.width * r.end.timeIntervalSince(r.start) / 86400, 1.5))
                        .offset(x: g.size.width * r.start.timeIntervalSince(d0) / 86400)
                }
            }
            .clipShape(Capsule())
        }
    }
}
