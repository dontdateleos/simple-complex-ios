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

// MARK: - Symbols

enum Symbols {
    static var names: [String] { SymbolData.names }

    static func label(_ name: String) -> String { SymbolData.labels[name] ?? name.capitalized }

    static func isValid(_ name: String?) -> Bool { name.map { SymbolData.shapes[$0] != nil } ?? false }

    private static var cache: [String: Path] = [:]

    /// The symbol in its 100×100 box, cut-outs removed.
    static func base(_ name: String) -> Path {
        if let p = cache[name] { return p }
        guard let s = SymbolData.shapes[name] else { return Path() }
        var fill = Path()
        s.fill.forEach { add($0, to: &fill) }
        var cut = Path()
        s.cut.forEach { add($0, to: &cut) }
        let p = s.cut.isEmpty ? fill : fill.subtracting(cut)
        cache[name] = p
        return p
    }

    private static func add(_ points: String, to path: inout Path) {
        var first = true
        for pair in points.split(separator: " ") {
            let xy = pair.split(separator: ",")
            guard xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) else { continue }
            let pt = CGPoint(x: x, y: y)
            if first { path.move(to: pt); first = false } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
    }

    /// A mode's symbol from its name, for modes made before symbols existed.
    static func guess(mode name: String) -> String {
        let n = name.lowercased()
        let table: [(String, [String])] = [
            ("laptop", ["work", "job", "office", "desk", "code", "dev"]),
            ("hammer", ["build", "make", "project", "side", "create", "craft"]),
            ("envelope", ["admin", "email", "mail", "life", "errand", "bills"]),
            ("chair", ["off", "rest", "chill", "relax", "free"]),
            ("book", ["study", "read", "learn", "school", "uni", "class"]),
            ("dumbbell", ["gym", "train", "fitness", "workout", "sport", "exercise"]),
            ("pan", ["cook", "kitchen", "meal", "food"]),
            ("moon", ["sleep", "night", "bed"]),
            ("brush", ["art", "paint", "draw", "design"]),
            ("plant", ["garden", "plant", "yard"]),
            ("phone", ["call", "meeting", "chat"]),
            ("cup", ["break", "coffee", "tea"]),
        ]
        return table.first { _, words in words.contains { n.contains($0) } }?.0 ?? ""
    }

    /// A habit's symbol from its title.
    static func guess(habit title: String) -> String {
        let n = title.lowercased()
        let table: [(String, [String])] = [
            ("glass", ["water", "drink", "hydrat"]),
            ("bottle", ["skin", "serum", "moistur", "sunscreen", "spf", "cleanser"]),
            ("shoe", ["walk", "run", "steps", "jog"]),
            ("pill", ["vitamin", "pill", "supplement", "meds", "medic", "tablet"]),
            ("dumbbell", ["gym", "workout", "lift", "push", "train", "exercise", "stretch", "yoga"]),
            ("book", ["read", "study", "journal", "learn"]),
            ("moon", ["sleep", "bed", "wind down"]),
            ("pan", ["cook", "meal", "lunch", "dinner"]),
            ("plant", ["plant", "garden", "water the"]),
            ("phone", ["call", "text", "screen"]),
            ("cup", ["coffee", "tea", "break"]),
            ("brush", ["paint", "draw", "sketch", "teeth", "floss"]),
        ]
        // "Water the plants" is a plant, not a glass.
        if n.contains("water the") || n.contains("plant") { return "plant" }
        return table.first { _, words in words.contains { n.contains($0) } }?.0 ?? ""
    }
}

/// A symbol as a shape, scaled to fit its frame.
struct SymbolShape: Shape {
    let name: String
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 100
        return Symbols.base(name)
            .applying(CGAffineTransform(scaleX: s, y: s))
            .offsetBy(dx: rect.midX - 50 * s, dy: rect.midY - 50 * s)
    }
}
