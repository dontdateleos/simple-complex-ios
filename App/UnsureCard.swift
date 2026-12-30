import SwiftUI
import SwiftData

/// "Were you in Work until 12:20?" after the clock ran a long time with no tap. Either answer is one tap,
/// and until you give it the time is kept.
struct UnsureCard: View {
    let ask: Unsure
    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app

    var body: some View {
        let name = Store.everyMode(ctx).first { $0.id == ask.mode }?.name ?? "that mode"
        VStack(alignment: .leading, spacing: 6) {
            Text("Were you in \(name) until \(time(ask.to))?")
                .font(.title3.weight(.heavy)).tracking(-0.4)
                .foregroundStyle(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(ask.afterEvent == true ? "The clock stopped when the event ended, \(when)."
                 : ask.counted ? "The clock ran on after your last tap, \(when)." : "The clock stopped at your last tap, \(when).")
                .font(.subheadline).foregroundStyle(Color.mute)
                .fixedSize(horizontal: false, vertical: true)
            Beside(spacing: 6) {
                Button("Yes, count it") { answer(true) }
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .foregroundStyle(Color.paper)
                    .background(Color.ink, in: Capsule())
                Button("No, end at \(time(ask.from))") { answer(false) }
                    .font(.subheadline)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .foregroundStyle(Color.mute)
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 22))
    }

    private func answer(_ yes: Bool) {
        let ran = Clock.isRunning
        let undo = withAnimation(.snappy) { let u = Clock.answer(ask, yes: yes, ctx); app.refresh(); return u }
        if !yes { app.show("Ended at \(time(ask.from))") { undo(); app.refresh() } }
        else if !ran && Clock.isRunning { app.show("Counted. The clock's still going.") }
    }

    private func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// "9:00 AM", or "9:00 AM yesterday".
    private var when: String {
        let cal = Calendar.current
        if cal.isDateInToday(ask.from) { return time(ask.from) }
        return time(ask.from) + (cal.isDateInYesterday(ask.from) ? " yesterday" : " on \(ask.from.formatted(.dateTime.weekday(.wide)))")
    }
}
