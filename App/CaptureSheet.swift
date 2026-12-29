import SwiftUI
import SwiftData

/// Add tasks to any mode without touching the clock. Paste a list from Grok:
/// headings like "Admin:" route the lines under them, or Apple Intelligence sorts them.
struct CaptureSheet: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query(sort: \Project.order) private var projects: [Project]

    let defaultMode: UUID?
    let defaultProject: UUID?

    @State private var text = ""
    @State private var mode: UUID?
    @State private var project: UUID?
    @State private var preview: [Draft]?
    @State private var sorting = false
    @State private var note = ""
    /// Lines to add exactly as typed.
    @State private var asTyped: Set<String> = []
    @State private var added = false
    @FocusState private var focused: Bool

    /// What you typed and haven't added yet, so closing the sheet loses nothing.
    private static var draft: String {
        get { Store.defaults.string(forKey: "capture.draft") ?? "" }
        set { Store.defaults.set(newValue, forKey: "capture.draft") }
    }

    struct Draft: Identifiable {
        let id = UUID()
        var title: String
        var mode: UUID
        var project: UUID?
        /// The day and repeat read off the end of the line, and the line itself, for putting them back.
        var words = CaptureWords.Found(title: "")
        var line = ""
        /// A #project on the line decides where it goes, whatever the sort thinks.
        var tagged: Bool { words.tag != nil }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("One task per line. Paste a list from anywhere.")
                        .font(.footnote).foregroundStyle(Color.mute)

                    TextEditor(text: $text)
                        .focused($focused)
                        .frame(minHeight: 110)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(Color.card, in: RoundedRectangle(cornerRadius: 14))
                        .onChange(of: text) { _, _ in preview = nil; note = "" }

                    if preview == nil { found }

                    if let preview {
                        VStack(spacing: 0) {
                            ForEach(preview) { d in
                                Button { cycle(d.id) } label: {
                                    HStack(spacing: 10) {
                                        RoughCircle().fill(color(d.mode)).frame(width: 12, height: 12)
                                        Text(d.title).frame(maxWidth: .infinity, alignment: .leading)
                                        Text([label(d), CaptureWords.label(d.words)].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(Color.mute)
                                    }
                                    .frame(minHeight: 46)
                                    .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text("Tap a task to move it to the next mode.").font(.footnote).foregroundStyle(Color.mute)
                    } else {
                        chips(modes.map { (Optional($0.id), $0.name, Optional($0.colorHex)) }, selected: mode) { mode = $0; project = nil }
                        let ps = projects.filter { $0.modeID == mode }
                        if !ps.isEmpty {
                            chips([(UUID?.none, "No project", String?.none)] + ps.map { (Optional($0.id), $0.name, String?.none) }, selected: project) { project = $0 }
                        }
                    }

                    if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Color.mute) }

                    Beside {
                        if Sorter.isAvailable && preview == nil && parsed().count > 1 {
                            Button { Task { await sort() } } label: {
                                Text(sorting ? "Sorting…" : "Sort with Apple Intelligence")
                                    .frame(maxWidth: .infinity, minHeight: 48)
                            }
                            .buttonStyle(.bordered)
                            .tint(Color.ink)
                            .disabled(sorting)
                        }
                        Button(action: add) {
                            let n = preview?.count ?? parsed().count
                            Text(n > 1 ? "Add \(n) tasks" : "Add").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.ink)
                        .foregroundStyle(Color.paper)
                    }
                    .padding(.top, 6)
                }
                .padding(20)
            }
            .background(Color.paper)
            .navigationTitle("Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
            }
        }
        .onChange(of: text) { _, t in
            #if DEBUG
            if Shots.screen != nil { return }
            #endif
            if !added { Self.draft = t }
        }
        .onAppear {
            mode = defaultMode ?? modes.first?.id
            project = defaultProject
            // Closed without adding last time: it's still here.
            if text.isEmpty { text = Self.draft }
            focused = true
            #if DEBUG
            if Shots.words {
                focused = false
                text = "Send the invoice tomorrow\nWater the plants every Sunday\nPick three photos #Website\nRead the Friday report"
            }
            if Shots.store {
                focused = false
                text = "Send Kim the numbers\nPhotos for the header\nBook the dentist\nPay the power bill\nCall Mum"
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    let into = ["Work", "Build", "Admin", "Admin", "Off"]
                    preview = parsed().enumerated().map { i, d in
                        let m = modes.first { $0.name == into[i] }?.id ?? d.mode
                        return Draft(title: d.title, mode: m, project: i == 1 ? projects.first { $0.modeID == m }?.id : nil)
                    }
                }
            }
            #endif
        }
    }

    // MARK: Parsing

    /// Lines become tasks. A line like "Admin:" or "# Admin" sends the lines after it to that mode.
    private func parsed() -> [Draft] {
        guard let start = mode else { return [] }
        var cur = start
        var curProject = project
        var out: [Draft] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let bare = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*: ")).lowercased()
            if (line.hasSuffix(":") || line.hasPrefix("#")), let m = modes.first(where: { $0.name.lowercased() == bare }) {
                cur = m.id; curProject = nil; continue
            }
            let t = CaptureParser.clean(line)
            guard !t.isEmpty else { continue }
            let w = asTyped.contains(t) ? CaptureWords.Found(title: t) : CaptureWords.read(t) { place($0, near: cur) != nil }
            let at = w.tag.flatMap { place($0, near: cur) } ?? (cur, cur == start ? curProject : nil)
            out.append(Draft(title: w.title, mode: at.0, project: at.1, words: w, line: t))
        }
        return out
    }

    /// Where a #word goes: a project's name (this mode's first), or a mode's.
    private func place(_ tag: String, near mode: UUID) -> (UUID, UUID?)? {
        let named = projects.filter { CaptureWords.key($0.name) == tag }
        if let p = named.first(where: { $0.modeID == mode }) ?? named.first { return (p.modeID, p.id) }
        return modes.first { CaptureWords.key($0.name) == tag }.map { ($0.id, nil) }
    }

    /// What was read off the ends of the lines. Tap one to keep that line as you typed it.
    @ViewBuilder
    private var found: some View {
        let list = parsed().filter { !$0.words.isPlain }
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(list.enumerated()), id: \.offset) { _, d in
                    Button { asTyped.insert(d.line) } label: {
                        HStack(spacing: 10) {
                            Text(d.title).foregroundStyle(Color.ink).frame(maxWidth: .infinity, alignment: .leading)
                            HStack(spacing: 6) {
                                Text([CaptureWords.label(d.words), d.tagged ? label(d) : nil].compactMap { $0 }.joined(separator: " · "))
                                Image(systemName: "xmark").font(.caption2.weight(.bold)).opacity(0.7)
                            }
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 11).padding(.vertical, 7)
                            .foregroundStyle(Color(hex: "#1D1C1A"))
                            .background(Color(hex: Palette.orange), in: Capsule())
                        }
                        .font(.subheadline)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Keeps the line as you typed it")
                }
            }
        }
    }

    private func sort() async {
        let drafts = parsed(), before = text
        sorting = true; note = ""
        defer { sorting = false }
        let catalog = modes.map { m in (m.name, projects.filter { $0.modeID == m.id }.map(\.name)) }
        do {
            let result = try await Sorter.sort(drafts.map(\.title), modes: catalog)
            // You kept typing: this sort is missing those lines, so leave the text as it is.
            guard text == before else { return }
            // One back for each line sent, or there's no telling which is which.
            guard result.count == drafts.count else {
                note = "Couldn't sort that list cleanly. Nothing's changed: add them to one mode, or try again."
                return
            }
            preview = drafts.enumerated().map { i, d in
                guard !d.tagged else { return d }
                let r = result[i]
                let m = modes.first { $0.name.lowercased() == r.mode.lowercased() }?.id ?? d.mode
                let p = projects.first { $0.modeID == m && $0.name.lowercased() == r.project.lowercased() }?.id
                return Draft(title: r.text.isEmpty ? d.title : r.text, mode: m, project: p, words: d.words, line: d.line)
            }
        } catch {
            note = "Couldn't sort right now. You can still add them to one mode."
        }
    }

    private func cycle(_ id: UUID) {
        guard var list = preview, let i = list.firstIndex(where: { $0.id == id }),
              let j = modes.firstIndex(where: { $0.id == list[i].mode }) else { return }
        list[i].mode = modes[(j + 1) % modes.count].id
        list[i].project = nil
        preview = list
    }

    private func add() {
        let items = preview ?? parsed()
        guard !items.isEmpty else { focused = true; return }
        let now = Date.now
        for (i, d) in items.enumerated() {
            let t = TaskItem(modeID: d.mode, projectID: d.project, title: d.title, createdAt: now.addingTimeInterval(Double(i) / 1000))
            t.focusDay = d.words.day
            if !d.words.days.isEmpty { t.setRepeat(d.words.days) }
            ctx.insert(t)
        }
        try? ctx.save()
        added = true
        Self.draft = ""
        let names = Array(Set(items.map { name($0.mode) })).sorted()
        app.show("Added \(items.count) task\(items.count == 1 ? "" : "s") to \(names.joined(separator: ", "))")
        dismiss()
    }

    // MARK: Bits

    private func color(_ id: UUID) -> Color { Color(hex: modes.first { $0.id == id }?.colorHex ?? "#9A958D") }
    private func name(_ id: UUID) -> String { modes.first { $0.id == id }?.name ?? "" }
    private func label(_ d: Draft) -> String {
        let p = projects.first { $0.id == d.project }?.name
        return name(d.mode) + (p.map { " · \($0)" } ?? "")
    }

    private func chips(_ items: [(UUID?, String, String?)], selected: UUID?, pick: @escaping (UUID?) -> Void) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let on = item.0 == selected
                Button { pick(item.0) } label: {
                    HStack(spacing: 6) {
                        if let hex = item.2 { RoughCircle().fill(Color(hex: hex)).frame(width: 12, height: 12) }
                        Text(item.1)
                    }
                    .font(.subheadline)
                    .fontWeight(on ? .semibold : .regular)
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .foregroundStyle(on ? Color.ink : Color.mute)
                    .overlay(Capsule().stroke(on ? Color.ink : Color.line))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
