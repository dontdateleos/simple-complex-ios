import SwiftUI

/// The opening: on black, the fan's five petals open from the middle, then the name comes up
/// under them with its orange dot, and it all fades to the app. Under Reduce Motion it is the
/// finished picture, then a fade. Touches pass through once it has gone.
struct Splash: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var open = false
    @State private var named = false
    @State private var gone = false

    private static let angles: [Double] = [-76, -38, 0, 38, 76]
    private let cream = Color(red: 0.96, green: 0.95, blue: 0.925)
    private let orange = Color(red: 1, green: 0.353, blue: 0.122)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 30) {
                ZStack {
                    ForEach(0..<5, id: \.self) { i in
                        Petal()
                            .fill(cream)
                            .rotationEffect(.degrees(open ? Self.angles[i] : 0), anchor: .bottom)
                    }
                }
                .frame(width: 47, height: 120)
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Text("Dot Points")
                        .font(.system(size: 34, weight: .black))
                        .tracking(-1)
                        .foregroundStyle(cream)
                    Circle().fill(orange).frame(width: 9, height: 9)
                }
                .opacity(named ? 1 : 0)
                .offset(y: named ? 0 : 10)
            }
        }
        .opacity(gone ? 0 : 1)
        .allowsHitTesting(!gone)
        .accessibilityHidden(true)
        .task {
            if still {
                open = true
                named = true
            } else {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.7).delay(0.15)) { open = true }
                withAnimation(.easeOut(duration: 0.4).delay(0.7)) { named = true }
            }
            try? await Task.sleep(for: .milliseconds(still ? 900 : 1700))
            withAnimation(.easeOut(duration: 0.35)) { gone = true }
        }
    }
}

/// One petal of the icon's fan: a round head at the top tapering to a small round foot. The
/// frame's bottom edge is the fan's centre, so turning it about `.bottom` opens the fan.
private struct Petal: Shape {
    func path(in r: CGRect) -> Path {
        let big = r.width / 2, foot = r.width * 0.09, footY = r.height * 0.77
        var p = Path()
        p.addArc(center: CGPoint(x: r.midX, y: r.minY + big), radius: big,
                 startAngle: .degrees(166), endAngle: .degrees(14), clockwise: false)
        p.addLine(to: CGPoint(x: r.midX + foot, y: r.minY + footY))
        p.addArc(center: CGPoint(x: r.midX, y: r.minY + footY), radius: foot,
                 startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        p.closeSubpath()
        return p
    }
}
