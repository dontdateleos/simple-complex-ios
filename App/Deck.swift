import SwiftUI
import SwiftData

/// Everything the app wants to ask or tell you, in one stack above the tasks: only one card shows, and the
/// rest wait behind it. In order: time to check, the day's three, wrapping up the day, "Was this Website?", Grok's suggestions, the week.
struct Deck: View {
    let mode: UUID?
    let openWrap: () -> Void
    /// Opens Time at the week.
    let openWeek: () -> Void
    let openTask: (TaskItem) -> Void

    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var type
    @State private var link = GrokLink.shared
    @Query(filter: #Predicate<TaskItem> { !$0.done }) private var open: [TaskItem]
    /// What was finished in the last few days.
    @Query private var done: [TaskItem]
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query private var projects: [Project]
    @Query private var sessions: [Session]
    /// Once you've opened the recap, its card is done until next week.
    @State private var weekSeen = Store.defaults.string(forKey: "week.seen") ?? ""
    private static var thisWeek: String {
        // Sunday and Monday are the same look back.
        let cal = Calendar.current
        let sunday = cal.component(.weekday, from: .now) == 2 ? cal.date(byAdding: .day, value: -1, to: .now)! : .now
        return TaskItem.dayKey(sunday)
    }
    /// The day you last wrapped up. Its card is done until the next evening.
    @AppStorage(DayWrap.wrappedKey, store: Store.defaults) private var wrapped = ""
    @State private var left = Set(Store.defaults.stringArray(forKey: ProjectAsk.key) ?? [])

    init(mode: UUID?, openWrap: @escaping () -> Void, openWeek: @escaping () -> Void, openTask: @escaping (TaskItem) -> Void) {
        self.mode = mode
        self.openWrap = openWrap
        self.openWeek = openWeek
        self.openTask = openTask
        // Looking back three days is enough to remember what it was.
        let from = Calendar.current.date(byAdding: .day, value: -3, to: Calendar.current.startOfDay(for: .now))!
        let id = mode ?? UUID()
        _sessions = Query(filter: #Predicate<Session> { $0.modeID == id && $0.start > from && $0.projectID == nil },
                          sort: \Session.start, order: .reverse)
        _done = Query(filter: #Predicate<TaskItem> { $0.done && $0.doneAt != nil && $0.doneAt! >= from })
    }

    enum Card: Identifiable {
        case welcome
        case unsure(Unsure)
        case three(TaskItem, done: Int, of: Int)
        case wrap(Int)
        case ask(ProjectAsk)
        case grok(Suggestion)
        case week(String)

        var id: String {
            switch self {
            case .welcome: "welcome"
            case .unsure(let u): "unsure-\(u.id)"
            case .three(let t, _, _): "three-\(t.id)"
            case .wrap: "wrap"
            case .ask(let a): "ask-\(a.session.id)"
            case .grok(let s): "grok-\(s.id)"
            case .week: "week"
            }
        }
    }

    private var cards: [Card] {
        var out: [Card] = []
        if app.runningSince == nil && !Clock.everStarted(ctx) { out.append(.welcome) }
        out += app.unsure.filter { u in modes.contains { $0.id == u.mode } && Clock.stands(u, ctx) }.map(Card.unsure)
        let today = TaskItem.dayKey(DayWrap.day())
        let picks = LockIn.picks(open + done, on: today)
        let three = picks.first { !$0.done }.map { Card.three($0, done: picks.filter(\.done).count, of: picks.count) }
        let evening = DayWrap.isEvening()
        if let three, !evening { out.append(three) }
        if DayWrap.enabled && evening && wrapped != today {
            let tomorrow = DayWrap.tomorrowKey()
            let n = open.filter { !$0.repeats && !$0.isHabit && $0.focusDay < tomorrow }.count
            if n > 0 || LockIn.picks(open, on: tomorrow).isEmpty { out.append(.wrap(n)) }
        }
        // In the evening, wrapping up comes first.
        if let three, evening { out.append(three) }
        if let a = ProjectAsk.find(in: sessions, done: done, projects: projects, skipping: left) { out.append(.ask(a)) }
        // The Sunday review goes ahead of Grok's other cards.
        let mine = link.suggestions.filter(belongsHere)
        out += (mine.filter { $0.type == "week_review" } + mine.filter { $0.type != "week_review" }).map(Card.grok)
        // Sundays and Mondays, once there's a week to look back on.
        if [1, 2].contains(Calendar.current.component(.weekday, from: .now)) && weekSeen != Self.thisWeek {
            let r = Recap.make(ctx, modes: modes)
            if r.on >= 60 {
                let mostly = r.top.flatMap { id in modes.first { $0.id == id }?.name }.map { ", mostly \($0)" } ?? ""
                out.append(.week("Your week: \(fmt(r.on)) on\(mostly)"))
            }
        }
        return out
    }

    /// A suggestion about one mode shows on that mode only: a task's own mode first, else the mode it names.
    /// One that names no mode we have (the week, a new mode) shows on all of them.
    private func belongsHere(_ s: Suggestion) -> Bool {
        guard let mode else { return true }
        if let id = s.payload.task_id.flatMap(UUID.init(uuidString:)), let t = open.first(where: { $0.id == id }) {
            return t.modeID == mode
        }
        if let m = Store.mode(byName: s.payload.mode, ctx) { return m.id == mode }
        return true
    }

    var body: some View {
        let all = cards
        if !all.isEmpty {
            Stack(cards: all) { card in
                switch card {
                case .welcome: welcome
                case .unsure(let u): UnsureCard(ask: u)
                case .three(let t, let done, let of): ThreeCard(task: t, done: done, of: of, open: openTask)
                case .wrap(let n): line(n > 0 ? "\(n) left to sort today" : "Pick tomorrow's three", button: "Wrap up", action: openWrap)
                case .ask(let a): ProjectAskCard(ask: a) { withAnimation(.snappy) { _ = left.insert(a.session.id.uuidString) } }
                case .grok(let s): SuggestionCard(s: s)
                case .week(let text): line(text, button: "Recap") {
                    weekSeen = Self.thisWeek
                    Store.defaults.set(weekSeen, forKey: "week.seen")
                    openWeek()
                }
                }
            }
        }
    }

    /// Until the clock has been started once.
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pick a mode. Press play.").font(.headline).foregroundStyle(Color.ink)
            Text("Swipe the top to change modes. Use + to add tasks.").font(.subheadline).foregroundStyle(Color.mute)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }

    private func line(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(text).font(.subheadline).foregroundStyle(Color.ink).lineLimit(type.isAccessibilitySize ? 4 : 1)
                Spacer(minLength: 0)
                Text(button)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .background(Color.ink, in: Capsule())
                    .foregroundStyle(Color.paper)
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 23))
            .contentShape(RoundedRectangle(cornerRadius: 23))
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
            VStack(spacing: 0) {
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
                if cards.count > 1 {
                    // One dot per card, under the edges of the ones behind. Tap for the next.
                    Button { turn(1) } label: {
                        HStack(spacing: 5) {
                            ForEach(cards.indices, id: \.self) { i in
                                Circle().fill(Color.ink.opacity(i == index ? 0.55 : 0.16)).frame(width: 5, height: 5)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        // Small to look at, big enough for a finger.
                        .contentShape(Rectangle().inset(by: -14))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, CGFloat(behind) * 6 + 2)
                    .accessibilityLabel("Card \(index + 1) of \(cards.count). Show the next")
                }
            }
            // Room above for Grok's head.
            .padding(.top, grok ? 34 : 4)
            .padding(.bottom, cards.count > 1 ? 4 : CGFloat(behind) * 6 + 12)
            .sensoryFeedback(.selection, trigger: front)
            .animation(.easeOut(duration: 0.2), value: cards.map(\.id))
        }
    }
}
