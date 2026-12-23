import SwiftUI

/// A circle with hand-cut edges, a little different every time it's used.
/// Each call site gets its own shape (from its line number); pass a seed to tell apart circles drawn in a loop.
/// `time` makes it wobble like the old blob; leave it at 0 for a still circle.
struct RoughCircle: InsettableShape {
    var seed: Int
    var time: Double = 0
    var inset: CGFloat = 0

    init(seed: Int = 0, time: Double = 0, line: Int = #line) {
        self.seed = seed &* 7919 &+ line
        self.time = time
    }

    var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    func inset(by amount: CGFloat) -> RoughCircle {
        var c = self
        c.inset += amount
        return c
    }

    func path(in rect: CGRect) -> Path {
        let r0 = min(rect.width, rect.height) / 2 - inset
        guard r0 > 0 else { return Path() }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var rng = SeededRandom(seed)
        let p1 = rng.next() * 6.28, p2 = rng.next() * 6.28, p3 = rng.next() * 6.28
        let lump = 0.018 + rng.next() * 0.014
        // Small circles get fewer, relatively bigger nicks so they still read as cut; big ones stay calm.
        let n = r0 < 14 ? 36 : 72
        let nick = r0 < 14 ? 0.03 : 0.008
        var path = Path()
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi
            var k = 1 + lump * sin(2 * a + p1) + lump * 0.7 * sin(3 * a + p2) + lump * 0.4 * sin(5 * a + p3)
            k += (rng.next() - 0.5) * 2 * nick
            if time != 0 { k += 0.1 * sin(time * 1.3 + a * 1.4 + p1) + 0.07 * cos(time * 0.9 + a * 2.6 + p2) }
            let pt = CGPoint(x: c.x + cos(a) * r0 * k, y: c.y + sin(a) * r0 * k)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

/// A tiny repeatable random sequence, so a circle looks the same every time it's drawn.
struct SeededRandom {
    private var state: UInt64
    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state % 1_000_000) / 1_000_000
    }
}

extension UUID {
    /// A stable number from the id, for seeding a circle.
    var seed: Int { Int(truncatingIfNeeded: uuid.0) << 8 | Int(uuid.1) ^ Int(uuid.5) << 16 }
}
