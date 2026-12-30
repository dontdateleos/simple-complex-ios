import SwiftUI
import SwiftData

/// Habits on every mode: one pill each that fills as you go. Tap to log one (a glass, the next
/// step, or a tick); hold to open it. Finished ones leave the row for a "2 done" pill at the end, which
/// brings them back; once all are done the row folds to a single line.
struct HabitStrip: View {
    @Environment(\.modelContext) private var ctx
    @Query(filter: #Predicate<TaskItem> { $0.isHabit }, sort: \TaskItem.createdAt) private var habits: [TaskItem]
    @Environment(AppModel.self) private var app
    /// Opens a habit. The main screen holds the sheet, so turning the phone doesn't close it.
    let open: (TaskItem) -> Void
    @State private var expanded = false

    var body: some View {
        let today = habits.filter { $0.isDue() }
        let done = today.filter(\.done).count
        VStack(spacing: 0) {
        if !today.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if done == today.count && !expanded {
                    Button { withAnimation(.snappy) { expanded = true } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Habits done").fontWeight(.semibold)
                            Text("· \(done) of \(today.count)").foregroundStyle(Color.mute)
                            Spacer()
                        }
                        .font(.subheadline)
                        .foregroundStyle(Color.ink)
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows your habits")
                } else {
                    HStack(spacing: 0) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(today.filter { expanded || !$0.done }) { h in
                                pill(h).transition(.scale(scale: 0.8).combined(with: .opacity))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.hidden)
                    // Fade the right edge so a cut-off pill reads as "more this way".
                    .overlay(alignment: .trailing) {
                        LinearGradient(colors: [Color.paper.opacity(0), Color.paper], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 24)
                            .allowsHitTesting(false)
                    }
                    // Outside the row, so it never scrolls or fades away.
                    if done > 0 {
                        Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                            // Its own outlined pill, so it can't be read as part of the habit before it.
                            HStack(spacing: 5) {
                                if !expanded { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                                Text(expanded ? "Fold" : "\(done) done")
                            }
                                .font(.subheadline)
                                .fixedSize()
                                .foregroundStyle(Color.mute)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .overlay(Capsule().stroke(Color.line))
                                .contentShape(Capsule())
                                .padding(.leading, 8)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(expanded ? "Hides finished habits" : "Shows finished habits")
                    }
                    }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
            .padding(.bottom, 6)
            .onChange(of: done == today.count) { _, all in if all { expanded = false } }
            #if DEBUG
            .onAppear { if Shots.screen == "habit" { if let h = today.first(where: { $0.counted }) { open(h) } } }
            #endif
        }
        }
        // Past this one pill fills the row. Opened, a habit has the full size.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// A tap on a pill, with a way back.
    private func log(_ h: TaskItem) {
        if h.counted && h.done { app.show("\(h.title) is done for today"); return }
        let before = TaskCopy(h), ctx = ctx
        withAnimation(.easeOut(duration: 0.25)) { h.logOne(); try? ctx.save() }
        let p = h.progress()
        app.show(h.done ? "\(h.title) done" : p.1 > 0 && p.0 > 0 ? "\(h.title): \(p.0) of \(p.1)" : "\(h.title) not done") { before.putBack(ctx) }
    }

    private func pill(_ h: TaskItem) -> some View {
        let p = h.progress()
        let fraction = h.done ? 1 : (p.1 > 0 ? Double(p.0) / Double(p.1) : 0)
        let label = h.done ? nil : (p.1 > 0 ? "\(p.0)/\(p.1)" : nil)
        return HStack(spacing: 6) {
                Text(h.title).fontWeight(.semibold).lineLimit(1)
                if let label { Text(label).foregroundStyle(Color.mute).monospacedDigit() }
                if h.done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
            }
            .font(.subheadline)
            .foregroundStyle(h.done ? Color.paper : Color.ink)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Color.card
                        Color.mute.opacity(0.28).frame(width: g.size.width * fraction)
                        if h.done { Color.ink }
                    }
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
        .onTapGesture { log(h) }
        .onLongPressGesture(minimumDuration: 0.4) { open(h) }
        .sensoryFeedback(.impact(weight: .light), trigger: p.0)
        .sensoryFeedback(.success, trigger: h.done) { _, new in new }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(h.title)
        .accessibilityValue(h.done ? "done" : (p.1 > 0 ? "\(p.0) of \(p.1)" : "not done"))
        .accessibilityHint(h.counted ? "Adds one" : "Logs it")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { log(h) }
        .accessibilityAction(named: "Open") { open(h) }
    }
}
