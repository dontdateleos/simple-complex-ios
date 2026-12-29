import SwiftUI
import SwiftData

/// The opening: on black, a dot for each of your modes lands in a row, they close up into the full
/// stop of the name, then the colour of the mode you're in grows out of it and becomes the screen.
/// About two seconds, and a tap skips it. Under Reduce Motion the name stands still, then fades.
struct Splash: View {
    /// Debug pictures only: hold the drawing at this second.
    var frozen: Double?

    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var clock = Ticker()
    @State private var gone = false

    private static let name = 1.06, filled = 1.75
    private static let cream = Color(hex: "#F5F2EC")

    var body: some View {
        TimelineView(.animation(paused: gone || frozen != nil || still)) { tl in
            let t = frozen ?? (still ? Self.name + 0.2 : clock.tick(tl.date))
            Canvas { c, size in draw(&c, size, t) }
        }
        .ignoresSafeArea()
        .opacity(gone ? 0 : 1)
        .contentShape(Rectangle())
        .onTapGesture { leave() }
        .allowsHitTesting(!gone)
        .accessibilityHidden(true)
        .task {
            guard frozen == nil else { return }
            if still {
                try? await Task.sleep(for: .milliseconds(900))
            } else {
                // The drawing keeps its own time, so a slow first launch never cuts it short.
                while clock.time < Self.filled && !gone && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            }
            leave()
        }
    }

    private func leave() {
        withAnimation(.easeOut(duration: 0.3)) { gone = true }
    }

    private func draw(_ c: inout GraphicsContext, _ size: CGSize, _ t: Double) {
        c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
        let width = min(size.width * 0.63, 280)
        let k = width / DotPointsName.width
        let base = CGPoint(x: (size.width - width) / 2, y: size.height * 0.515)
        let stop = CGPoint(x: base.x + DotPointsName.stop.x * k, y: base.y + DotPointsName.stop.y * k)
        let stopR = DotPointsName.stopRadius * k

        // The modes land one after another, then close up into the full stop.
        let dots = modes.prefix(6).map(\.colorHex)
        let step = min(68, size.width * 0.72 / CGFloat(max(dots.count - 1, 1)))
        let big = min(26, step * 0.42)
        let close = inOut(part(t, 0.58, 0.86))
        for (i, hex) in dots.enumerated() {
            let from = CGPoint(x: size.width / 2 + (CGFloat(i) - CGFloat(dots.count - 1) / 2) * step, y: size.height / 2)
            let land = overshoot(part(t, 0.05 + Double(i) * 0.09, 0.33 + Double(i) * 0.09))
            dot(c, CGPoint(x: from.x + (stop.x - from.x) * close, y: from.y + (stop.y - from.y) * close),
                (big + (stopR - big) * close) * land, Color(hex: hex))
        }
        dot(c, stop, stopR * part(t, 0.8, 0.86), Color(hex: Palette.orange))

        func name(_ opacity: Double) {
            guard opacity > 0 else { return }
            var n = c
            n.opacity = opacity
            n.translateBy(x: base.x, y: base.y)
            n.scaleBy(x: k, y: k)
            n.fill(DotPointsName.letters, with: .color(Self.cream))
        }
        name(1 - pow(1 - part(t, 0.8, Self.name), 3))

        // The mode you're in fills the screen from the full stop.
        let fill = inOut(part(t, 1.28, 1.66))
        if fill > 0, let mode = modes.first(where: { $0.id == app.shownID }) ?? modes.first {
            dot(c, stop, hypot(size.width, size.height) * fill, app.flood(mode.colorHex))
            name(1 - part(t, 1.45, 1.6))
        }
    }

    private func dot(_ c: GraphicsContext, _ at: CGPoint, _ r: CGFloat, _ color: Color) {
        guard r > 0 else { return }
        c.fill(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2)), with: .color(color))
    }

    private func part(_ t: Double, _ a: Double, _ b: Double) -> Double { min(1, max(0, (t - a) / (b - a))) }
    private func inOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(2 - 2 * x, 3) / 2 }
    private func overshoot(_ x: Double) -> Double { 1 + 2.6 * pow(x - 1, 3) + 1.6 * pow(x - 1, 2) }

    /// Time that moves only as frames are drawn, at most a thirtieth of a second each.
    @MainActor
    private final class Ticker {
        private(set) var time = 0.0
        private var last: Date?
        func tick(_ now: Date) -> Double {
            if let last { time += min(max(now.timeIntervalSince(last), 0), 1.0 / 30) }
            last = now
            return time
        }
    }
}

/// The app's name as the website draws it: outlines of Schibsted Grotesk, baseline at y = 0, with the
/// full stop kept apart because it is the orange dot.
enum DotPointsName {
    static let width: CGFloat = 10509
    static let stop = CGPoint(x: 10274, y: -235)
    static let stopRadius: CGFloat = 235

    static let letters: Path = {
        var p = Path()
        var it = outline.split(separator: " ").makeIterator()
        func point() -> CGPoint { CGPoint(x: Double(it.next() ?? "0") ?? 0, y: Double(it.next() ?? "0") ?? 0) }
        while let c = it.next() {
            switch c {
            case "M": p.move(to: point())
            case "L": p.addLine(to: point())
            case "Q": let a = point(); p.addQuadCurve(to: point(), control: a)
            default: p.closeSubpath()
            }
        }
        return p
    }()

    private static let outline = "M 125 0 L 125 -1440 L 764 -1440 Q 1027 -1440 1193 -1356 Q 1359 -1273 1438 -1112 Q 1516 -952 1516 -720 Q 1516 -488 1438 -328 Q 1359 -167 1193 -84 Q 1027 0 764 0 Z M 535 -350 L 720 -350 Q 1090 -350 1090 -720 Q 1090 -842 1048 -924 Q 1006 -1006 924 -1048 Q 842 -1090 720 -1090 L 535 -1090 Z M 2116 28 Q 1944 28 1813 -44 Q 1682 -116 1608 -244 Q 1535 -373 1535 -541 Q 1535 -708 1608 -836 Q 1682 -964 1813 -1036 Q 1944 -1108 2116 -1108 Q 2289 -1108 2420 -1036 Q 2551 -964 2625 -836 Q 2699 -708 2699 -540 Q 2699 -372 2625 -244 Q 2551 -116 2419 -44 Q 2288 28 2116 28 Z M 2117 -254 Q 2196 -254 2241 -331 Q 2287 -408 2287 -540 Q 2287 -672 2241 -749 Q 2196 -826 2117 -826 Q 2038 -826 1992 -749 Q 1947 -672 1947 -540 Q 1947 -407 1992 -330 Q 2038 -254 2117 -254 Z M 3153 0 Q 2988 0 2911 -71 Q 2834 -142 2834 -287 L 2834 -800 L 2695 -800 L 2695 -1080 L 2834 -1080 L 2834 -1281 L 3234 -1381 L 3234 -1080 L 3422 -1080 L 3422 -800 L 3234 -800 L 3234 -336 Q 3234 -302 3243 -291 Q 3253 -280 3284 -280 L 3449 -280 L 3449 0 Z M 3805 0 L 3805 -1440 L 4586 -1440 Q 4849 -1440 4980 -1328 Q 5111 -1216 5111 -989 Q 5111 -763 4965 -651 Q 4818 -539 4523 -539 L 4215 -539 L 4215 0 Z M 4215 -851 L 4552 -851 Q 4626 -851 4666 -886 Q 4706 -922 4706 -989 Q 4706 -1056 4664 -1092 Q 4622 -1128 4543 -1128 L 4215 -1128 Z M 5693 28 Q 5521 28 5390 -44 Q 5259 -116 5186 -244 Q 5112 -373 5112 -541 Q 5112 -708 5186 -836 Q 5259 -964 5390 -1036 Q 5521 -1108 5693 -1108 Q 5866 -1108 5997 -1036 Q 6128 -964 6202 -836 Q 6276 -708 6276 -540 Q 6276 -372 6202 -244 Q 6128 -116 5997 -44 Q 5865 28 5693 28 Z M 5694 -254 Q 5773 -254 5819 -331 Q 5864 -408 5864 -540 Q 5864 -672 5819 -749 Q 5773 -826 5694 -826 Q 5615 -826 5570 -749 Q 5524 -672 5524 -540 Q 5524 -407 5570 -330 Q 5615 -254 5694 -254 Z M 6364 0 L 6364 -1080 L 6764 -1080 L 6764 0 Z M 6564 -1168 Q 6450 -1168 6386 -1232 Q 6322 -1296 6322 -1410 Q 6322 -1524 6386 -1588 Q 6450 -1652 6564 -1652 Q 6678 -1652 6742 -1588 Q 6806 -1524 6806 -1410 Q 6806 -1296 6742 -1232 Q 6678 -1168 6564 -1168 Z M 6921 0 L 6921 -1080 L 7311 -1080 L 7311 -827 L 7303 -872 Q 7357 -990 7444 -1049 Q 7532 -1108 7656 -1108 Q 7790 -1108 7868 -1046 Q 7947 -984 7981 -878 Q 8015 -772 8015 -641 L 8015 0 L 7615 0 L 7615 -617 Q 7615 -718 7590 -767 Q 7565 -816 7496 -816 Q 7404 -816 7362 -726 Q 7321 -637 7321 -440 L 7321 0 Z M 8518 0 Q 8353 0 8276 -71 Q 8199 -142 8199 -287 L 8199 -800 L 8060 -800 L 8060 -1080 L 8199 -1080 L 8199 -1281 L 8599 -1381 L 8599 -1080 L 8787 -1080 L 8787 -800 L 8599 -800 L 8599 -336 Q 8599 -302 8608 -291 Q 8618 -280 8649 -280 L 8814 -280 L 8814 0 Z M 9367 28 Q 9241 28 9123 -5 Q 9005 -38 8923 -110 Q 8841 -183 8821 -303 L 9168 -372 Q 9176 -309 9216 -275 Q 9256 -241 9349 -241 Q 9437 -241 9470 -266 Q 9504 -292 9504 -323 Q 9504 -351 9474 -380 Q 9444 -409 9352 -420 L 9279 -429 Q 9218 -437 9145 -451 Q 9073 -465 9008 -496 Q 8943 -527 8901 -586 Q 8860 -644 8860 -740 Q 8860 -848 8918 -931 Q 8977 -1014 9087 -1061 Q 9197 -1108 9349 -1108 Q 9474 -1108 9585 -1073 Q 9696 -1038 9773 -968 Q 9851 -898 9873 -792 L 9533 -721 Q 9526 -747 9511 -776 Q 9496 -805 9463 -826 Q 9430 -846 9368 -846 Q 9304 -846 9275 -823 Q 9247 -800 9247 -770 Q 9247 -737 9275 -718 Q 9303 -699 9346 -689 Q 9390 -679 9436 -673 L 9532 -661 Q 9619 -650 9701 -615 Q 9784 -580 9837 -512 Q 9891 -444 9891 -334 Q 9891 -213 9821 -132 Q 9752 -52 9633 -12 Q 9514 28 9367 28 Z"
}
