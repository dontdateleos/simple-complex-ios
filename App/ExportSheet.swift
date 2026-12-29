import SwiftUI
import SwiftData

/// Your sessions as a file any spreadsheet opens.
enum TimeExport {
    struct Row {
        var start: Date, end: Date, mode: String, project: String
    }

    enum Period: String, CaseIterable, Identifiable {
        case week = "This week", month = "This month", year = "This year", all = "All time"
        var id: String { rawValue }

        func start(_ now: Date = .now) -> Date {
            let unit: Calendar.Component
            switch self {
            case .week: unit = .weekOfYear
            case .month: unit = .month
            case .year: unit = .year
            case .all: return .distantPast
            }
            return Calendar.current.dateInterval(of: unit, for: now)?.start ?? .distantPast
        }
    }

    static func csv(_ rows: [Row]) -> String {
        let day = DateFormatter(), time = DateFormatter()
        for (f, format) in [(day, "yyyy-MM-dd"), (time, "HH:mm")] {
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = Calendar.current.timeZone
            f.dateFormat = format
        }
        let lines = rows.map { r in
            [day.string(from: r.start), time.string(from: r.start), time.string(from: r.end), field(r.mode), field(r.project),
             String(max(1, Int((r.end.timeIntervalSince(r.start) / 60).rounded())))].joined(separator: ",")
        }
        return (["date,start,end,mode,project,minutes"] + lines).joined(separator: "\r\n") + "\r\n"
    }

    private static func field(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Writes the file. It opens with a byte-order mark, or Excel garbles accents.
    static func write(_ csv: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Dot Points time.csv")
        do { try Data(("\u{FEFF}" + csv).utf8).write(to: url, options: .atomic); return url } catch { return nil }
    }
}

struct ExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query private var projects: [Project]
    @Query(sort: \Session.start) private var sessions: [Session]
    @State private var period = TimeExport.Period.month
    @State private var mode: UUID?
    @State private var csv = ""
    @State private var file: URL?
    @State private var count = 0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Period", selection: $period) { ForEach(TimeExport.Period.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Mode", selection: $mode) {
                        Text("All").tag(UUID?.none)
                        ForEach(modes.filter { !$0.isGone }) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                .tint(Color.mute)
                Section {
                    if count == 0 {
                        Text("No time tracked in that period.").foregroundStyle(Color.mute)
                    } else {
                        ScrollView(.horizontal) {
                            Text(csv.components(separatedBy: "\r\n").prefix(5).joined(separator: "\n"))
                                .font(.footnote.monospaced())
                                .foregroundStyle(Color.ink)
                        }
                        .scrollIndicators(.hidden)
                        .accessibilityLabel("Preview of the file")
                    }
                } footer: {
                    if count > 0 { Text("\(count) session\(count == 1 ? "" : "s"). Opens in Numbers or Excel. A clock that's still running is added once it stops.") }
                }
                if let file, count > 0 {
                    Section {
                        ShareLink(item: file) {
                            Text("Share file").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .foregroundStyle(Color.paper)
                        .listRowBackground(Color.ink)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Export time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } } }
        }
        .onAppear(perform: make)
        .onChange(of: period) { _, _ in make() }
        .onChange(of: mode) { _, _ in make() }
        .onChange(of: sessions.count) { _, _ in make() }
    }

    private func make() {
        let from = period.start()
        let names = Dictionary(modes.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let inside = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        // Hours logged by two phones at once are counted once, as everywhere else.
        let spans = Span.flat(sessions.filter { $0.start >= from }
            .map { Span(id: $0.id, modeID: $0.modeID, start: $0.start, end: $0.end, live: false, projectID: $0.projectID) })
        let rows = spans.filter { mode == nil || $0.modeID == mode }
            .map { TimeExport.Row(start: $0.start, end: $0.end, mode: names[$0.modeID] ?? "Deleted mode", project: $0.projectID.flatMap { inside[$0] } ?? "") }
        count = rows.count
        csv = TimeExport.csv(rows)
        file = TimeExport.write(csv)
    }
}
