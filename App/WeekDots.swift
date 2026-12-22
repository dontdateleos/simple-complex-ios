import SwiftUI

/// The week as a dot grid, drawn like the app icon: cream dots on black. Each column is a day,
/// each row a mode, and each dot is sized by the hours spent. Doubles as the share image.
struct WeekDots: View {
    let modes: [Mode]
    let days: [Date]
    let totals: [[UUID: TimeInterval]]
    let recap: Recap
    /// Repeating tasks, each with a row: a full dot on days it was done, a ring on days it was due.
    var routines: [TaskItem] = []
    var forSharing = false

    static let cream = Color(hex: "#F3F1E9")
    static let ink = Color(hex: "#0B0B0B")
    static let label = Color(hex: "#A39E95")

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(forSharing ? "My week in simple complex" : "Your week in dots")
                Spacer()
                Text(range)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Self.label)

            Grid(horizontalSpacing: 0, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1).gridColumnAlignment(.leading)
                    ForEach(days, id: \.self) { d in
                        Text(d.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption).foregroundStyle(Self.label)
                            .frame(maxWidth: .infinity)
                    }
                }
                ForEach(modes) { m in
                    GridRow {
                        Text(m.name).font(.caption).foregroundStyle(Self.label).lineLimit(1)
                            .frame(width: 72, alignment: .leading)
                        ForEach(Array(days.enumerated()), id: \.offset) { i, _ in
                            let t = totals[i][m.id] ?? 0
                            RoughCircle(seed: m.id.seed &+ i)
                                .fill(Self.cream)
                                .opacity(t >= 60 ? 1 : 0.25)
                                .frame(width: size(t), height: size(t))
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                    }
                }
                if !routines.isEmpty {
                    GridRow {
                        Text("Routines").font(.caption2.weight(.semibold)).foregroundStyle(Self.label)
                            .gridCellColumns(days.count + 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 10)
                    }
                    ForEach(routines) { r in
                        GridRow {
                            Text(r.title).font(.caption2).foregroundStyle(Self.label).lineLimit(2)
                                .frame(width: 72, alignment: .leading)
                            ForEach(Array(days.enumerated()), id: \.offset) { _, d in
                                routineDot(r, d)
                                    .frame(maxWidth: .infinity, minHeight: 24)
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fmt(recap.on)).font(.system(size: 30, weight: .heavy)).tracking(-1).foregroundStyle(Self.cream)
                    Text(recap.bestDay.map { "on · best day \($0.formatted(.dateTime.weekday(.wide)))" } ?? "on")
                        .font(.footnote).foregroundStyle(Self.label)
                }
                Spacer()
                if !forSharing { share }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
        .background(Self.ink, in: RoundedRectangle(cornerRadius: 22))
        // A hairline edge so the card still reads against the near-black page in dark mode.
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(forSharing ? 0 : 0.08), lineWidth: 1))
    }

    @ViewBuilder
    private func routineDot(_ r: TaskItem, _ d: Date) -> some View {
        if r.wasDone(on: d) {
            RoughCircle().fill(Self.cream).frame(width: 12, height: 12)
        } else if r.isDue(on: d) && d >= Calendar.current.startOfDay(for: r.createdAt) {
            RoughCircle().stroke(Self.cream.opacity(0.45), lineWidth: 1.5).frame(width: 12, height: 12)
        } else {
            RoughCircle().fill(Self.cream).opacity(0.18).frame(width: 3, height: 3)
        }
    }

    /// 4 pt for nothing, growing to 30 pt at four hours.
    private func size(_ t: TimeInterval) -> CGFloat {
        t < 60 ? 4 : 4 + CGFloat(min(t / 3600, 4)) * 6.5
    }

    private var range: String {
        guard let a = days.first, let b = days.last else { return "" }
        return a.formatted(.dateTime.month(.abbreviated).day()) + "–" + b.formatted(.dateTime.day())
    }

    private var spoken: String {
        modes.map { m in
            let total = totals.reduce(0) { $0 + ($1[m.id] ?? 0) }
            return "\(m.name) \(fmt(total))"
        }.joined(separator: ", ") + " this week" + routines.map { r in
            ". \(r.title) \(days.filter { r.wasDone(on: $0) }.count) of \(days.filter { r.isDue(on: $0) }.count) days"
        }.joined()
    }

    @MainActor
    private var share: some View {
        let renderer = ImageRenderer(content:
            WeekDots(modes: modes, days: days, totals: totals, recap: recap, routines: routines, forSharing: true)
                .frame(width: 360)
                .padding(16)
                .background(Self.ink)
        )
        renderer.scale = 3
        let image = renderer.uiImage.map { Image(uiImage: $0) } ?? Image(systemName: "circle.grid.3x3.fill")
        return ShareLink(item: image, preview: SharePreview("My week in simple complex", image: image)) {
            Label("Share", systemImage: "square.and.arrow.up")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundStyle(Self.ink)
                .background(Self.cream, in: Capsule())
        }
    }
}
