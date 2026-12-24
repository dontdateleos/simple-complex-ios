import SwiftUI
import SwiftData
import UIKit

/// Settings › Grok: make a key, copy it with the briefing, see when Grok last read, revoke keys.
struct GrokPage: View {
    @State private var link = GrokLink.shared
    @AppStorage("grok.canRead", store: Store.defaults) private var canRead = true
    @AppStorage("grok.calendar", store: Store.defaults) private var shareCalendar = false
    @State private var label = "Grok"
    @State private var newKey: String?
    @State private var copied = false
    @State private var making = false
    @State private var revoking: AIKey?
    @State private var failure: String?
    /// This phone has used the link at some point, so the server may hold something for it.
    @State private var everLinked = Backend.hasDevice
    @State private var confirmForget = false
    @State private var forgetting = false
    @State private var forgotten = false

    var body: some View {
        List {
            Section {
                Text("Grok reads your modes, tasks and time, and suggests what's next. Its suggestions wait on your task sheet until you tap Add or Let go.")
                    .font(.subheadline).foregroundStyle(Color.mute)
            }
            if !Backend.isConfigured {
                Section { Text("Not set up in this build yet.").foregroundStyle(Color.mute) }
            } else {
                Section("How") {
                    step(1, "Make a key below. You'll see it once.")
                    step(2, "Paste it into Grok with the briefing we copy for you.")
                    step(3, "Ask Grok to plan your day or week. Its suggestions turn up on your task sheet.")
                }
                Section {
                    TextField("Name", text: $label, prompt: Text("Grok"))
                    Toggle(isOn: $canRead) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("It can read my app")
                            Text(canRead ? "Modes, projects, tasks and time" : "It can only send suggestions")
                                .font(.footnote).foregroundStyle(Color.mute)
                        }
                    }
                    if canRead {
                        Toggle(isOn: $shareCalendar) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Include today's calendar")
                                Text("Event titles and times, for its morning plan").font(.footnote).foregroundStyle(Color.mute)
                            }
                        }
                        .onChange(of: shareCalendar) { _, _ in link.changed() }
                    }
                    Button(making ? "Making…" : "Make a key and copy") { Task { await make() } }
                        .disabled(making)
                } footer: {
                    Text("It never sees anything else on your phone. The summary it reads sits on our server unencrypted so it can read it; your tasks stay on your phone too.")
                }
                if let newKey {
                    Section("Your new key") {
                        Text(newKey).font(.footnote.monospaced()).textSelection(.enabled)
                        Button(copied ? "Copied" : "Copy key and briefing again") { copy(newKey) }
                    }
                }
                if !link.keys.isEmpty {
                    Section {
                        ForEach(link.keys) { k in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(k.label)
                                    Text(used(k)).font(.footnote).foregroundStyle(Color.mute)
                                }
                                Spacer()
                                Button("Revoke", role: .destructive) { revoking = k }.buttonStyle(.borderless)
                            }
                        }
                    } header: {
                        Text("Keys")
                    } footer: {
                        Text(status)
                    }
                }
                if everLinked {
                    Section {
                        Button(forgetting ? "Deleting…" : "Turn off and delete from our server", role: .destructive) { confirmForget = true }
                            .disabled(forgetting)
                    } footer: {
                        Text("Deletes the summary, every key and any suggestions still waiting. Your tasks and time stay on your phone.")
                    }
                }
                if forgotten {
                    Section { Text("Deleted. Nothing more is sent unless you make a new key.").font(.footnote).foregroundStyle(Color.mute) }
                }
                if let e = link.error ?? failure {
                    Section { Text(e).font(.footnote).foregroundStyle(.red) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .navigationTitle("Grok")
        .task {
            #if DEBUG
            if Shots.screen == "grok" { everLinked = true; return }
            #endif
            GrokLink.settleCalendarChoice()
            await link.loadKeys()
        }
        .refreshable { await link.push(); await link.loadKeys() }
        .confirmationDialog("Turn it off and delete what's on our server?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Turn off and delete", role: .destructive) { Task { await forget() } }
        } message: {
            Text("Anything using a key stops working straight away. This can't be undone.")
        }
        .confirmationDialog("Revoke \(revoking?.label ?? "this key")?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
            Button("Revoke", role: .destructive) { if let k = revoking { Task { await link.revoke(k) } } }
        } message: {
            Text("Anything using it stops working straight away.")
        }
    }

    private func forget() async {
        forgetting = true; defer { forgetting = false }
        guard await link.forget() else { return }
        newKey = nil; copied = false; failure = nil
        everLinked = false; forgotten = true
    }

    private var status: String {
        var parts: [String] = []
        if let p = link.pushedAt { parts.append("Sent to Grok \(p.formatted(.relative(presentation: .named)))") }
        parts.append(link.lastReadAt.map { "Grok last read it \($0.formatted(.relative(presentation: .named)))" } ?? "Grok hasn't read it yet")
        return parts.joined(separator: " · ")
    }

    private func used(_ k: AIKey) -> String {
        let kind = k.can_read ? "Reads and suggests" : "Suggests only"
        guard let d = Backend.date(k.last_used_at) else { return kind + " · not used yet" }
        return kind + " · used " + d.formatted(.relative(presentation: .named))
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.subheadline.weight(.bold)).foregroundStyle(Color.mute)
            Text(text).font(.subheadline)
        }
    }

    private func make() async {
        making = true; defer { making = false }
        do {
            let k = try await link.makeKey(label: label.trimmingCharacters(in: .whitespaces).isEmpty ? "Grok" : label, canRead: canRead)
            newKey = k
            everLinked = true; forgotten = false
            copy(k)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    private func copy(_ key: String) {
        UIPasteboard.general.string = GrokLink.briefing(key: key, canRead: canRead)
        copied = true
    }
}

/// Grok's waiting suggestions, at the top of the task sheet.
struct SuggestionCards: View {
    @State private var link = GrokLink.shared
    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app
    @State private var expanded: Set<String> = []
    @State private var front = 0
    @State private var drag: CGFloat = 0

    /// One card at a time, with the rest stacked behind it. Swipe for the next.
    var body: some View {
        // The Sunday review goes on top.
        let all = link.suggestions.filter { $0.type == "week_review" } + link.suggestions.filter { $0.type != "week_review" }
        if !all.isEmpty {
            let i = min(front, all.count - 1)
            let s = all[i]
            VStack(alignment: .leading, spacing: 8) {
                // The head says it's Grok, so only another AI needs naming.
                let label = [all.count > 1 ? "\(i + 1) / \(all.count)" : nil, s.sender == "Grok" ? nil : s.sender].compactMap { $0 }
                if !label.isEmpty {
                    Text(label.joined(separator: " · ")).monospacedDigit()
                    .font(.caption2.weight(.semibold))
                    .tracking(2.5)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.mute)
                    .padding(.horizontal, 6)
                }
                Group {
                    if s.type == "week_review" { WeekReviewCard(s: s) { decide(s, add: $0) } }
                    else if expanded.contains(s.id) { card(s) } else { line(s) }
                }
                .id(s.id)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)), removal: .opacity))
                .background(alignment: .bottom) {
                    // The cards behind peek out underneath.
                    ZStack(alignment: .bottom) {
                        ForEach(0..<min(all.count - 1, 2), id: \.self) { k in
                            RoundedRectangle(cornerRadius: 22)
                                .fill(Color.ink.opacity(k == 0 ? 0.1 : 0.05))
                                .padding(.horizontal, CGFloat(k + 1) * 10)
                                .offset(y: CGFloat(k + 1) * 6)
                        }
                    }
                }
                .background(alignment: .topTrailing) {
                    // Grok peeks up from behind its card; the card hides the rest of it.
                    HeadView(kind: .cloud, color: Heads.orange)
                        .frame(width: 64, height: 64)
                        .offset(x: -64, y: -40)
                        .id(s.id)
                        .transition(.offset(y: 40))
                }
                .offset(x: drag)
                .rotationEffect(.degrees(Double(drag) / 40), anchor: .bottom)
                .padding(.bottom, all.count > 1 ? CGFloat(min(all.count - 1, 2)) * 6 : 0)
                .gesture(all.count > 1 ? DragGesture(minimumDistance: 20)
                    .onChanged { v in if abs(v.translation.width) > abs(v.translation.height) { drag = v.translation.width } }
                    .onEnded { v in
                        let flip = abs(v.translation.width) > 60
                        withAnimation(.snappy) {
                            drag = 0
                            if flip { front = (i + (v.translation.width < 0 ? 1 : all.count - 1)) % all.count }
                        }
                    } : nil)
                .accessibilityAction(named: "Next suggestion") { withAnimation(.snappy) { front = (i + 1) % all.count } }
            }
            .padding(.top, 34)
            .sensoryFeedback(.selection, trigger: front)
            .animation(.easeOut(duration: 0.2), value: all)
        }
    }

    /// Folded: one line with the yes button. Tap the words to see the detail and the reason.
    private func line(_ s: Suggestion) -> some View {
        HStack(spacing: 10) {
            Button { withAnimation(.snappy) { _ = expanded.insert(s.id) } } label: {
                HStack(spacing: 8) {
                    if let c = s.color ?? Store.mode(byName: s.payload.mode, ctx)?.colorHex {
                        RoughCircle().fill(Color(hex: c)).frame(width: 12, height: 12)
                    }
                    Text(link.describe(s, ctx)).foregroundStyle(Color.ink)
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(s.sender) suggests: \(link.describe(s, ctx))")
            .accessibilityHint("Shows the detail")
            Button(s.actionLabel) { decide(s, add: true) }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(minHeight: 34)
                .background(s.isDestructive ? Color(hex: "#B3261E") : Color.ink, in: Capsule())
                .foregroundStyle(s.isDestructive ? .white : Color.paper)
                .buttonStyle(.plain)
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 6)
        .background(Color.card, in: Capsule())
    }

    private func card(_ s: Suggestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { _ = expanded.remove(s.id) } } label: {
                HStack(spacing: 8) {
                    if let c = s.color ?? Store.mode(byName: s.payload.mode, ctx)?.colorHex { RoughCircle().fill(Color(hex: c)).frame(width: 14, height: 14) }
                    Text(link.describe(s, ctx)).font(.body.weight(.semibold)).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up").font(.caption.weight(.semibold)).foregroundStyle(Color.mute)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(s.sender) suggests: \(link.describe(s, ctx))")
            .accessibilityHint("Folds the detail")
            let lines = link.lines(s, ctx)
            // One plain task is already in the title; show it again only if it has steps or repeats, or splits another.
            let single = s.type == "add_tasks" && lines.count == 1 && s.payload.replaces == nil && lines[0] == s.payload.tasks?.first?.title
            if !lines.isEmpty && !single {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(lines.prefix(8).enumerated()), id: \.offset) { _, l in
                        Text("· " + l).font(.subheadline).foregroundStyle(Color.ink)
                    }
                    if lines.count > 8 { Text("and \(lines.count - 8) more").font(.subheadline).foregroundStyle(Color.mute) }
                }
            }
            if let note = s.note, !note.isEmpty {
                Text(note).font(.footnote).foregroundStyle(Color.mute)
            }
            HStack(spacing: 10) {
                Button(s.actionLabel) { decide(s, add: true) }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .background(s.isDestructive ? Color(hex: "#B3261E") : Color.ink, in: Capsule())
                    .foregroundStyle(s.isDestructive ? .white : Color.paper)
                Button("Let go") { decide(s, add: false) }
                    .font(.subheadline)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .foregroundStyle(Color.mute)
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func decide(_ s: Suggestion, add: Bool) {
        Task {
            if let msg = await link.decide(s, add: add, ctx) { app.show(msg) }
            app.refresh()
        }
    }
}

/// Grok's Sunday review: the week in bars per mode (counted here, not by Grok), what slipped, and one change to try.
struct WeekReviewCard: View {
    let s: Suggestion
    let decide: (Bool) -> Void
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Mode.order) private var modes: [Mode]

    var body: some View {
        let link = GrokLink.shared
        let p = s.payload
        let week = Self.week(ctx)
        let top = max(week.values.map { $0.reduce(0, +) }.max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 10) {
            Text(p.headline ?? "Your week").font(.title3.weight(.heavy)).foregroundStyle(Color.ink)

            VStack(spacing: 6) {
                ForEach(modes.filter { (week[$0.id]?.reduce(0, +) ?? 0) >= 60 }) { m in
                    let days = week[m.id] ?? []
                    HStack(spacing: 8) {
                        Text(m.name).font(.caption).foregroundStyle(Color.mute).frame(width: 52, alignment: .leading).lineLimit(1)
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(days.indices, id: \.self) { i in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color(hex: m.colorHex))
                                    .frame(height: max(3, 22 * days[i] / (top / 3)))
                                    .frame(maxWidth: .infinity, maxHeight: 22, alignment: .bottom)
                                    .opacity(days[i] > 0 ? 1 : 0.25)
                            }
                        }
                        Text(fmt(days.reduce(0, +))).font(.caption.weight(.semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.8).frame(width: 62, alignment: .trailing)
                    }
                }
            }
            .accessibilityElement(children: .combine)

            if let slipped = p.slipped, !slipped.isEmpty {
                Text(slipped).font(.subheadline).foregroundStyle(Color.ink)
            }
            if let inner = s.inner {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Try this week").font(.caption.weight(.semibold)).foregroundStyle(Color.mute)
                    Text(p.change_text ?? link.describe(inner, ctx)).font(.body.weight(.semibold)).foregroundStyle(Color.ink)
                    if let note = s.note, !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Color.mute) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.paper.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            } else if let note = s.note, !note.isEmpty {
                Text(note).font(.footnote).foregroundStyle(Color.mute)
            }
            HStack(spacing: 10) {
                Button(s.actionLabel) { decide(true) }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .background(Color.ink, in: Capsule())
                    .foregroundStyle(Color.paper)
                if s.inner != nil {
                    Button("Not this week") { decide(false) }
                        .font(.subheadline)
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .foregroundStyle(Color.mute)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
    }

    /// Seconds per mode for each of the last seven days, oldest first.
    static func week(_ ctx: ModelContext) -> [UUID: [TimeInterval]] {
        let cal = Calendar.current
        var out: [UUID: [TimeInterval]] = [:]
        for i in 0..<7 {
            let day = cal.date(byAdding: .day, value: i - 6, to: .now) ?? .now
            for (id, t) in Clock.totals(on: day, ctx) {
                out[id, default: Array(repeating: 0, count: 7)][i] += t
            }
        }
        return out
    }
}
