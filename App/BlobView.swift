import SwiftUI

/// The soft shape that drifts and warps behind the mode name. Moves faster while the clock runs.
struct BlobView: View {
    var color: Color
    var fast: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            RoughCircle().fill(color)
        } else {
            TimelineView(.animation) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate * (fast ? 0.55 : 0.3)
                BlobShape(time: t)
                    .fill(color)
                    .rotationEffect(.degrees(sin(t * 0.7) * 6))
                    .offset(x: sin(t * 0.5) * 8, y: cos(t * 0.4) * 10)
            }
        }
    }
}

/// A closed curve through points whose distance from the centre wobbles over time.
struct BlobShape: Shape {
    var time: Double

    func path(in rect: CGRect) -> Path {
        let n = 8
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let base = min(rect.width, rect.height) / 2
        let pts: [CGPoint] = (0..<n).map { i in
            let a = Double(i) / Double(n) * 2 * .pi
            let wobble = 1 + 0.12 * sin(time * 1.3 + Double(i) * 1.7) + 0.08 * cos(time * 0.9 + Double(i) * 2.3)
            let r = base * wobble
            return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
        }
        var p = Path()
        // Smooth closed curve: quadratic segments between midpoints, using each point as the control.
        p.move(to: mid(pts[n - 1], pts[0]))
        for i in 0..<n {
            let cur = pts[i], next = pts[(i + 1) % n]
            p.addQuadCurve(to: mid(cur, next), control: cur)
        }
        p.closeSubpath()
        return p
    }

    private func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
}
