import SwiftUI
import SwiftData

/// Every day this year as a dot, in the mode it mostly went to. Shareable as an image.
struct YearSheet: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Mode.order) private var modes: [Mode]
    @State private var data = YearData()
    @State private var image: Image?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Each dot is a day, in the mode you spent most of it in.")
                        .foregroundStyle(Color.mute)
                    // Screenshots only (`-shotShare 1`): show the share picture itself.
                    if ProcessInfo.processInfo.arguments.contains("-shotShare"), let image {
                        image.resizable().scaledToFit().shadow(color: .black.opacity(0.15), radius: 16, y: 8)
                    }
                    YearCard(data: data, modes: key)
                    HStack(spacing: 10) {
                        stat(data.on >= 3600 ? "\(Int(data.on / 3600).formatted())h" : fmt(data.on), "on this year")
                        stat(data.topMode.flatMap { id in modes.first { $0.id == id }?.name } ?? "–",
                             data.topMode == nil ? "most days" : "most days · \(data.topDays)")
                    }
                    HStack(spacing: 10) {
                        stat("\(data.tracked)", "days tracked")
                        stat("\(data.longest)", "longest run of days")
                    }
                    if let image {
                        ShareLink(item: image, preview: SharePreview("\(data.year) in dots", image: image)) {
                            Label("Share your year", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 20).frame(minHeight: 46)
                                .overlay(Capsule().stroke(Color.line))
                        }
                        .tint(Color.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 40)
            }
            .background(Color.paper)
            .navigationTitle("\(data.year.formatted(.number.grouping(.never))) in dots")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .tint(Color.ink)
        }
        .onAppear {
            data = YearData.make(ctx, modes: modes)
            render()
        }
    }

    /// The modes the dots need: yours, and any deleted one that still has a day.
    private var key: [Mode] { modes.filter { !$0.isGone || data.days.contains($0.id) } }

    private func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(.title2.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.6)
            Text(small).font(.footnote).foregroundStyle(Color.mute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
    }

    /// The card as a picture for sharing: a small poster, with tiny labels in the corners.
    @MainActor private func render() {
        let ink = Color(hex: "#1D1C1A"), mute = Color(hex: "#69645C")
        let year = data.year.formatted(.number.grouping(.never))
        let corner = Font.system(size: 9, weight: .medium, design: .monospaced)
        let hours = data.on >= 3600 ? "\(Int(data.on / 3600).formatted())h" : fmt(data.on)
        let top = data.topMode.flatMap { id in modes.first { $0.id == id }?.name }
        let card = VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text("DOT POINTS\nYEAR IN DOTS")
                Spacer()
                Text("\(year)\nJAN — DEC").multilineTextAlignment(.trailing)
            }
            .font(corner).foregroundStyle(ink)
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text(hours)
                    .font(.system(size: 72, weight: .heavy)).tracking(-3)
                    .foregroundStyle(ink)
                    .lineLimit(1).fixedSize()
                Text(top.map { "on, this year.\nMostly \($0)." } ?? "on, this year.")
                    .font(.subheadline).foregroundStyle(mute)
            }
            .padding(.top, 30)
            YearPrint(data: data, modes: key)
                .padding(.top, 20)
            HStack(alignment: .bottom) {
                Text("\(data.tracked) DAYS TRACKED\n\(data.longest) DAY RUN")
                Spacer()
                // The key to the colours, two to a line.
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                    ForEach(Array(stride(from: 0, to: key.count, by: 2)), id: \.self) { i in
                        GridRow {
                            ForEach(key[i..<min(i + 2, key.count)]) { m in
                                HStack(spacing: 5) {
                                    RoughCircle().fill(Color(hex: m.colorHex)).frame(width: 8, height: 8)
                                    Text(m.name.uppercased()).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .font(corner).foregroundStyle(ink)
            .padding(.top, 28)
        }
        .lineSpacing(2)
        .padding(26)
        .frame(width: 420)
        .background(Color(hex: "#F5F1EA"))
        .environment(\.colorScheme, .light)
        let r = ImageRenderer(content: card)
        r.scale = 3
        if let ui = r.uiImage { image = Image(uiImage: ui) }
    }
}

struct YearData {
    var year = Calendar.current.component(.year, from: .now)
    /// Main mode per day of the year (index 0 = 1 January), nil for nothing tracked or still to come.
    var days: [UUID?] = []
    var future: Int = 0
    var on: TimeInterval = 0
    var topMode: UUID?
    var topDays = 0
    var tracked = 0
    var longest = 0

    @MainActor static func make(_ ctx: ModelContext, modes: [Mode]) -> YearData {
        let cal = Calendar.current
        var d = YearData()
        let start = cal.date(from: DateComponents(year: d.year, month: 1, day: 1)) ?? cal.startOfDay(for: .now)
        let count = cal.range(of: .day, in: .year, for: start)?.count ?? 365
        let today = cal.ordinality(of: .day, in: .year, for: .now) ?? count
        let rest = Store.restIDs(modes)
        var perDay = Array(repeating: [UUID: TimeInterval](), count: count)
        let sessions = (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.end > start }))) ?? []
        var spans = sessions.map { Span(id: $0.id, modeID: $0.modeID, start: $0.start, end: $0.end, live: false) }
        if let since = Clock.runningSince, let m = Clock.activeModeID {
            // The running stretch, a part for each day it covers.
            var a = max(since, start)
            while a < .now, let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: a)) {
                spans.append(Span(id: UUID(), modeID: m, start: a, end: min(next, .now), live: true))
                a = next
            }
        }
        for s in Span.flat(spans) {
            guard let i = cal.ordinality(of: .day, in: .year, for: s.start), i >= 1, i <= count,
                  cal.component(.year, from: s.start) == d.year else { continue }
            perDay[i - 1][s.modeID, default: 0] += s.duration
            if !rest.contains(s.modeID) { d.on += s.duration }
        }
        d.days = perDay.map { day in day.filter { $0.value >= 60 }.max { $0.value < $1.value }?.key }
        d.future = max(count - today, 0)
        let counts = d.days.compactMap { $0 }.reduce(into: [UUID: Int]()) { $0[$1, default: 0] += 1 }
        if let top = counts.max(by: { $0.value < $1.value }) { d.topMode = top.key; d.topDays = top.value }
        d.tracked = d.days.compactMap { $0 }.count
        var run = 0
        for x in d.days.prefix(today) { run = x == nil ? 0 : run + 1; d.longest = max(d.longest, run) }
        return d
    }
}

/// The grid: a column per week, Monday at the top, months along the top, a legend below.
struct YearCard: View {
    let data: YearData
    let modes: [Mode]

    var body: some View {
        let cal = Calendar.current
        let jan1 = cal.date(from: DateComponents(year: data.year, month: 1, day: 1)) ?? .now
        let lead = (cal.component(.weekday, from: jan1) + 5) % 7 // Monday = 0
        let cells: [Int?] = Array(repeating: nil, count: lead) + data.days.indices.map { Optional($0) }
        let weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }
        let colour = { (id: UUID) in modes.first { $0.id == id }.map { Palette.dot($0.colorHex) } ?? Color.mute }
        let todayIndex = data.days.count - data.future - 1

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                ForEach(["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"].indices, id: \.self) { i in
                    Text(["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"][i]).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.caption2).foregroundStyle(Color.mute)

            HStack(alignment: .top, spacing: 1.5) {
                ForEach(weeks.indices, id: \.self) { w in
                    VStack(spacing: 1.5) {
                        ForEach(0..<7, id: \.self) { r in
                            let i = r < weeks[w].count ? weeks[w][r] : nil
                            RoughCircle(seed: w * 7 + r)
                                .fill(i.flatMap { data.days[$0] }.map(colour) ?? (i.map { $0 > todayIndex } == true ? Color.line.opacity(0.5) : Color.line))
                                .aspectRatio(1, contentMode: .fit)
                                .opacity(i == nil ? 0 : 1)
                        }
                    }
                }
            }

            HStack(spacing: 14) {
                ForEach(modes) { m in
                    HStack(spacing: 5) {
                        RoughCircle().fill(Palette.dot(m.colorHex)).frame(width: 9, height: 9).overlay(RoughCircle().stroke(Color.line))
                        Text(m.name)
                    }
                }
            }
            .font(.caption).foregroundStyle(Color.ink)
        }
        .padding(16)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(data.tracked) days tracked this year")
    }
}

/// Every day of the year in reading order, printed straight on the paper. For the share picture.
struct YearPrint: View {
    let data: YearData
    let modes: [Mode]
    /// 25 across leaves a decent last row for 365 or 366 days; 28 would strand one dot on its own.
    private let across = 25

    var body: some View {
        let colours = Dictionary(modes.map { ($0.id, Color(hex: $0.colorHex)) }, uniquingKeysWith: { a, _ in a })
        VStack(spacing: 2.5) {
            ForEach(Array(stride(from: 0, to: data.days.count, by: across)), id: \.self) { start in
                HStack(spacing: 2.5) {
                    ForEach(start..<(start + across), id: \.self) { i in
                        let mode = i < data.days.count ? data.days[i] : nil
                        RoughCircle(seed: i)
                            .fill(mode.map { colours[$0] ?? Color(hex: "#69645C") } ?? Color(hex: "#DFD9CD"))
                            .aspectRatio(1, contentMode: .fit)
                            .opacity(i < data.days.count ? 1 : 0)
                    }
                }
            }
        }
    }
}
