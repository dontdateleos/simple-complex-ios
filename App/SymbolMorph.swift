import SwiftUI

/// The shape behind the mode name: the mode's symbol, drifting. On a switch, the old symbol melts back into a
/// blob and the blob reforms as the new one. Modes with no symbol keep the wobbling blob.
struct SymbolMorph: View {
    /// The symbol to show, or nil for the blob.
    var symbol: String?
    var color: Color
    var fast: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: String?
    @State private var progress: Double = 1
    @State private var started = false

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate * (fast ? 0.55 : 0.3)
            MorphCanvas(symbol: shown, progress: progress, time: reduceMotion ? 0 : t, color: color, crossfade: reduceMotion)
                .rotationEffect(.degrees(reduceMotion ? 0 : sin(t * 0.7) * 6))
                .offset(x: reduceMotion ? 0 : sin(t * 0.5) * 8, y: reduceMotion ? 0 : cos(t * 0.4) * 10)
        }
        .onAppear {
            guard !started else { return }
            started = true
            shown = symbol
            progress = symbol == nil ? 0 : 1
        }
        .onChange(of: symbol) { _, new in morph(to: new) }
    }

    /// Melt to the blob, swap, then form the new symbol.
    private func morph(to new: String?) {
        let melt = Animation.easeIn(duration: reduceMotion ? 0.2 : 0.32)
        let form = Animation.easeOut(duration: reduceMotion ? 0.2 : 0.5)
        withAnimation(melt) { progress = 0 } completion: {
            shown = new
            guard new != nil else { return }
            withAnimation(form) { progress = 1 }
        }
    }
}

/// One frame: a blob of radius r and the symbol, drawn together and run through blur and a hard edge so they
/// melt into each other. At either end there's no blur, so the blob and the symbol are crisp.
private struct MorphCanvas: View, Animatable {
    var symbol: String?
    var progress: Double
    var time: Double
    var color: Color
    var crossfade: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let rect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            let p = symbol == nil ? 0 : min(max(progress, 0), 1)
            let blobR = side / 2 * pow(1 - p, 1.2)
            // The symbol sits in from the edge (the blob can hang off it), smaller, and fainter than the blob,
            // so the name stays the loudest thing.
            let symSide = side * 0.56 * (0.7 + 0.3 * p)
            let centre = CGPoint(x: rect.midX - side * 0.2 * p, y: rect.midY + side * 0.04 * p)
            let symRect = CGRect(x: centre.x - symSide / 2, y: centre.y - symSide / 2, width: symSide, height: symSide)
            let ink = color.opacity(1 - 0.45 * p)
            let blob = RoughCircle(seed: 11, time: time).path(in: CGRect(x: rect.midX - blobR, y: rect.midY - blobR, width: blobR * 2, height: blobR * 2))
            let sym = symbol.map { SymbolShape(name: $0).path(in: symRect) } ?? Path()

            if crossfade {
                ctx.fill(RoughCircle(seed: 11).path(in: rect), with: .color(color.opacity(1 - p)))
                let still = CGRect(x: rect.midX - side * 0.48, y: rect.midY - side * 0.24, width: side * 0.56, height: side * 0.56)
                ctx.fill(SymbolShape(name: symbol ?? "").path(in: still), with: .color(color.opacity(0.55 * p)))
                return
            }
            let melt = sin(.pi * p)
            if melt < 0.02 {
                ctx.fill(p < 0.5 ? blob : sym, with: .color(ink))
                return
            }
            ctx.addFilter(.alphaThreshold(min: 0.5, color: ink))
            ctx.addFilter(.blur(radius: side * 0.035 * melt))
            ctx.drawLayer { layer in
                if blobR > 0.5 { layer.fill(blob, with: .color(.black)) }
                layer.fill(sym, with: .color(.black))
            }
        }
    }
}
