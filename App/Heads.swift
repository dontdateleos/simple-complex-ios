import SwiftUI

/// The studio's flat, hand-cut heads. Grok peeks over its cards with one; Modes signs off with a row of them.
enum Heads {
    enum Kind: CaseIterable { case round, block, shroom, cloud }

    /// The four inks.
    static let orange = Color(hex: "#FF5A1F"), blue = Color(hex: "#2F6BFF"), yellow = Color(hex: "#FFC21A"), black = Color(hex: "#141414")

    /// Outlines in a 100×100 box: M, L and Q commands, absolute.
    static func outline(_ k: Kind) -> String {
        switch k {
        case .round: "M50 8 Q80 8 84 38 Q86 60 70 68 L66 70 L66 94 L34 94 L34 72 Q18 66 16 44 Q14 10 50 8 Z"
        case .block: "M18 12 L82 10 Q88 12 88 20 L86 64 Q84 70 76 70 L64 70 L64 94 L36 94 L36 70 L22 70 Q14 68 14 60 L14 20 Q14 12 18 12 Z"
        case .shroom: "M50 6 Q90 6 94 44 Q94 52 86 52 L62 52 L64 94 L38 94 L40 52 L14 52 Q6 52 6 44 Q10 6 50 6 Z"
        case .cloud: "M44 8 Q60 2 66 16 Q82 14 84 30 Q96 38 88 54 Q90 70 72 72 L64 74 L64 94 L36 94 L36 74 Q16 72 16 56 Q6 44 18 32 Q20 14 44 8 Z"
        }
    }

    /// Eyes: centre and whether they're dashes (else dots).
    static func eyes(_ k: Kind) -> (points: [CGPoint], dash: Bool) {
        switch k {
        case .round: ([CGPoint(x: 42, y: 36), CGPoint(x: 60, y: 36)], true)
        case .block: ([CGPoint(x: 58, y: 38), CGPoint(x: 70, y: 38)], false)
        case .shroom: ([CGPoint(x: 44, y: 66), CGPoint(x: 56, y: 66)], false)
        case .cloud: ([CGPoint(x: 66, y: 46), CGPoint(x: 78, y: 46)], false)
        }
    }

    private static var cache: [Kind: Path] = [:]

    /// The outline, sampled into points and nudged so the edge looks cut by hand.
    static func base(_ k: Kind) -> Path {
        if let p = cache[k] { return p }
        var pts: [CGPoint] = []
        var cur = CGPoint.zero
        // "M50 8 Q80 8 84 38 …" → ["M", "50", "8", "Q", "80", …]
        var spaced = ""
        for ch in outline(k) { if ch.isLetter { spaced += " \(ch) " } else { spaced.append(ch) } }
        let tokens = spaced.split(separator: " ").map(String.init)
        var i = 0
        func num() -> CGFloat { defer { i += 1 }; return i < tokens.count ? CGFloat(Double(tokens[i]) ?? 0) : 0 }
        func line(to p: CGPoint) {
            let n = max(Int(hypot(p.x - cur.x, p.y - cur.y) / 2), 1)
            for s in 1...n { let t = CGFloat(s) / CGFloat(n); pts.append(CGPoint(x: cur.x + (p.x - cur.x) * t, y: cur.y + (p.y - cur.y) * t)) }
            cur = p
        }
        while i < tokens.count {
            let cmd = tokens[i]; i += 1
            switch cmd {
            case "M": cur = CGPoint(x: num(), y: num()); pts.append(cur)
            case "L": line(to: CGPoint(x: num(), y: num()))
            case "Q":
                let a = cur, c = CGPoint(x: num(), y: num()), e = CGPoint(x: num(), y: num())
                for s in 1...12 {
                    let u = CGFloat(s) / 12
                    pts.append(CGPoint(x: (1 - u) * (1 - u) * a.x + 2 * (1 - u) * u * c.x + u * u * e.x,
                                       y: (1 - u) * (1 - u) * a.y + 2 * (1 - u) * u * c.y + u * u * e.y))
                }
                cur = e
            default: break
            }
        }
        var rng = SeededRandom((Heads.Kind.allCases.firstIndex(of: k) ?? 0) + 41)
        var path = Path()
        for (j, p) in pts.enumerated() {
            let w = sin(Double(j) * 0.7) * 0.45 + (rng.next() - 0.5) * 0.3
            let q = CGPoint(x: p.x + w, y: p.y + w * 0.6)
            if j == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        cache[k] = path
        return path
    }
}

struct HeadShape: Shape {
    let kind: Heads.Kind
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 100
        return Heads.base(kind).applying(CGAffineTransform(scaleX: s, y: s)).offsetBy(dx: rect.midX - 50 * s, dy: rect.midY - 50 * s)
    }
}

/// One head in an ink, with its paper-coloured eyes.
struct HeadView: View {
    let kind: Heads.Kind
    var color: Color = Heads.orange
    var shape = true
    var eyes = true

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height) / 100
            let e = Heads.eyes(kind)
            ZStack(alignment: .topLeading) {
                if shape { HeadShape(kind: kind).fill(color) }
                ForEach(eyes ? Array(e.points.indices) : [], id: \.self) { i in
                    let p = e.points[i]
                    Capsule().fill(Color(hex: "#F5F1EA"))
                        .frame(width: (e.dash ? 10 : 6) * s, height: (e.dash ? 3.6 : 6) * s)
                        .position(x: g.size.width / 2 + (p.x - 50) * s, y: g.size.height / 2 + (p.y - 50) * s)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The sign-off at the foot of Modes: four heads overlapping in the four inks.
struct StudioSignOff: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 12) {
            // The inks blend where they overlap; the eyes go on top, or blending would swallow them.
            ZStack {
                row(eyes: false).compositingGroup()
                row(eyes: true)
            }
            Text("Made by thinkswim")
                .font(.caption2.weight(.semibold))
                .tracking(2.5)
                .textCase(.uppercase)
                .foregroundStyle(Color.mute)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Made by thinkswim")
    }

    private func row(eyes: Bool) -> some View {
        let heads: [(Heads.Kind, Color)] = [(.round, Heads.orange), (.shroom, Heads.blue), (.cloud, Heads.yellow), (.block, Heads.orange)]
        return HStack(spacing: -24) {
            ForEach(heads.indices, id: \.self) { i in
                HeadView(kind: heads[i].0, color: heads[i].1, shape: !eyes, eyes: eyes)
                    .frame(width: 72, height: 72)
                    .blendMode(eyes ? .normal : scheme == .dark ? .screen : .multiply)
            }
        }
    }
}
