import SwiftUI
import SwiftData

/// Everything the app wants to ask or tell you, in one stack above the tasks: only one card shows, and the
/// rest wait behind it. In order: wrapping up the day, "Was this Print Run?", Grok's suggestions, the week.
struct Deck: View {
    let mode: UUID?
    let openWrap: () -> Void
    let openTime: () -> Void

    @Environment(\.modelContext) private var ctx
    @State private var link = GrokLink.shared
    @Query(filter: #Predicate<TaskItem> { !$0.done }) private var open: [TaskItem]
    @Query(filter: #Predicate<TaskItem> { $0.done }) private var done: [TaskItem]
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query private var projects: [Project]
    @Query private var sessions: [Session]
    @State private var left = Set(Store.defaults.stringArray(forKey: ProjectAsk.key) ?? [])

    init(mode: UUID?, openWrap: @escaping () -> Void, openTime: @escaping () -> Void) {
        self.mode = mode
        self.openWrap = openWrap
        self.openTime = openTime
        // Looking back three days is enough to remember what it was.
        let from = Calendar.current.date(byAdding: .day, value: -3, to: Calendar.current.startOfDay(for: .now))!
        let id = mode ?? UUID()
        _sessions = Query(filter: #Predicate<Session> { $0.modeID == id && $0.start > from && $0.projectID == nil },
                          sort: \Session.start, order: .reverse)
    }

    enum Card: Identifiable {
        case wrap(Int)
        case ask(ProjectAsk)
        case grok(Suggestion)
        case week(String)

        var id: String {
            switch self {
            case .wrap: "wrap"
            case .ask(let a): "ask-\(a.session.id)"
            case .grok(let s): "grok-\(s.id)"
            case .week: "week"
            }
        }
    }

    private var cards: [Card] {
        var out: [Card] = []
        if DayWrap.enabled && DayWrap.isEvening() {
            let tomorrow = TaskItem.dayKey(Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)
            let n = open.filter { !$0.repeats && !$0.isHabit && $0.focusDay != tomorrow }.count
            if n > 0 { out.append(.wrap(n)) }
        }
        if let a = ProjectAsk.find(in: sessions, done: done, projects: projects, skipping: left) { out.append(.ask(a)) }
        // The Sunday review goes ahead of Grok's other cards.
        out += (link.suggestions.filter { $0.type == "week_review" } + link.suggestions.filter { $0.type != "week_review" }).map(Card.grok)
        // Sundays and Mondays, once there's a week to look back on.
        if [1, 2].contains(Calendar.current.component(.weekday, from: .now)) {
            let r = Recap.make(ctx, modes: modes)
            if r.on >= 60 {
                let mostly = r.top.flatMap { id in modes.first { $0.id == id }?.name }.map { ", mostly \($0)" } ?? ""
                out.append(.week("Your week: \(fmt(r.on)) on\(mostly)"))
            }
        }
        return out
    }

    var body: some View {
        let all = cards
        if !all.isEmpty {
            Stack(cards: all) { card in
                switch card {
                case .wrap(let n): line("\(n) left to sort today", button: "Wrap up", action: openWrap)
                case .ask(let a): ProjectAskCard(ask: a) { withAnimation(.snappy) { _ = left.insert(a.session.id.uuidString) } }
                case .grok(let s): SuggestionCard(s: s)
                case .week(let text): line(text, button: "Recap", action: openTime)
                }
            }
        }
    }

    private func line(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(text).font(.subheadline).foregroundStyle(Color.ink).lineLimit(1)
                Spacer(minLength: 0)
                Text(button)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .background(Color.ink, in: Capsule())
                    .foregroundStyle(Color.paper)
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6)
            .background(Color.card, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// The front card, with the edges of the next two underneath. Swipe, or tap the count, for the next.
    private struct Stack<Content: View>: View {
        let cards: [Card]
        @ViewBuilder let content: (Card) -> Content
        @State private var front: String?
        @State private var drag: CGFloat = 0

        private var index: Int { cards.firstIndex { $0.id == front } ?? 0 }

        private func turn(_ by: Int) {
            withAnimation(.snappy) { drag = 0; front = cards[(index + by + cards.count) % cards.count].id }
        }

        var body: some View {
            let card = cards[index]
            let behind = min(cards.count - 1, 2)
            let grok = if case .grok = card { true } else { false }
            VStack(alignment: .leading, spacing: 2) {
                if cards.count > 1 {
                    Button { turn(1) } label: {
                        HStack(spacing: 5) {
                            Text("\(index + 1) of \(cards.count)").monospacedDigit()
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.mute)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Card \(index + 1) of \(cards.count). Show the next")
                }
                content(card)
                    .id(card.id)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)), removal: .opacity))
                    .background(alignment: .bottom) {
                        ZStack(alignment: .bottom) {
                            ForEach(0..<behind, id: \.self) { k in
                                RoundedRectangle(cornerRadius: 22)
                                    .fill(Color.ink.opacity(k == 0 ? 0.1 : 0.05))
                                    .padding(.horizontal, CGFloat(k + 1) * 10)
                                    .offset(y: CGFloat(k + 1) * 6)
                            }
                        }
                    }
                    .background(alignment: .topTrailing) {
                        // Grok peeks up from behind its own cards; the card hides the rest of it.
                        if grok {
                            HeadView(kind: .cloud, color: Heads.orange)
                                .frame(width: 64, height: 64)
                                .offset(x: -64, y: -40)
                                .id(card.id)
                                .transition(.offset(y: 40))
                        }
                    }
                    .offset(x: drag)
                    .rotationEffect(.degrees(Double(drag) / 40), anchor: .bottom)
                    .gesture(cards.count > 1 ? DragGesture(minimumDistance: 20)
                        .onChanged { v in if abs(v.translation.width) > abs(v.translation.height) { drag = v.translation.width } }
                        .onEnded { v in
                            if abs(v.translation.width) > 60 && abs(v.translation.width) > abs(v.translation.height) { turn(v.translation.width < 0 ? 1 : -1) }
                            else { withAnimation(.snappy) { drag = 0 } }
                        } : nil)
                    .accessibilityAction(named: "Next card") { turn(1) }
            }
            // Room above for the head, when there's no count to give it.
            .padding(.top, cards.count > 1 ? 4 : grok ? 34 : 4)
            .padding(.bottom, CGFloat(behind) * 6 + 12)
            .sensoryFeedback(.selection, trigger: front)
            .animation(.easeOut(duration: 0.2), value: cards.map(\.id))
        }
    }
}
