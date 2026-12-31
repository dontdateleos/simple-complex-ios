import SwiftUI
import SwiftData

/// The day's three, locked in the night before, one at a time: Start moves the clock to it, then the button is Done.
/// It shows on every mode until all are done.
struct ThreeCard: View {
    let task: TaskItem
    let done: Int
    let of: Int
    let open: (TaskItem) -> Void

    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var type
    @Query(sort: \Mode.order) private var modes: [Mode]
    /// The next one comes up under your finger, so a double tap can't finish two.
    @State private var ready = false

    var body: some View {
        let on = app.isOn(task)
        let mode = modes.first { $0.id == task.modeID }
        Beside {
            Button { open(task) } label: {
                HStack(spacing: 12) {
                    ThreeDots(done: done, of: of, color: Palette.dot(mode?.colorHex ?? "#4A4744"))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(task.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                            .lineLimit(type.isAccessibilitySize ? 4 : 1)
                            .multilineTextAlignment(.leading)
                        Text("\(min(done + 1, of)) of \(of) for today\(mode.map { " · \($0.name)" } ?? "")")
                            .font(.footnote).foregroundStyle(Color.mute)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(task.title), \(min(done + 1, of)) of \(of) for today")
            .accessibilityHint("Opens it")
            Button(on ? "Done" : "Start") { on ? finish() : app.start(task, ctx) }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(minHeight: 34)
                .background(Color.ink, in: Capsule())
                .foregroundStyle(Color.paper)
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(!ready)
                .accessibilityLabel(on ? "Mark \(task.title) done" : "Start the clock on \(task.title)")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 23))
        .task { try? await Task.sleep(for: .milliseconds(500)); ready = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("three")
    }

    private func finish() {
        let before = TaskCopy(task), ctx = ctx
        withAnimation(.snappy) { task.setDone(true) }
        try? ctx.save()
        app.show(done + 1 >= of ? (of == 1 ? "Done. That was the one." : "All \(of == 3 ? "three" : "two") done.") : "Done") { before.putBack(ctx) }
    }
}

/// One dot for each of the three, filled as they're done.
struct ThreeDots: View {
    let done: Int
    let of: Int
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            ForEach(0..<of, id: \.self) { i in
                RoughCircle(seed: i).fill(i < done ? color : .clear)
                    .overlay(RoughCircle(seed: i).stroke(i <= done ? color : Color.mute.opacity(0.5), lineWidth: 1.5))
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityHidden(true)
    }
}
