import SwiftUI

/// Pixel-grid helpers for Canvas drawing.
///
/// On a 1x (non-Retina) monitor a 1 pt line drawn at a whole-point coordinate
/// straddles two pixel rows and comes out as a 2-pixel grey smear; text drawn at
/// a fractional position gets resampled and goes soft. Snapping hairlines to
/// pixel centres, filled edges to pixel edges and text baselines to whole pixels
/// keeps everything one crisp device pixel on any screen.
struct Crisp {
    let scale: CGFloat

    init(scale: CGFloat) { self.scale = max(scale, 1) }

    /// One device pixel, in points.
    var pixel: CGFloat { 1 / scale }

    /// Nearest pixel edge: where the side of a filled shape should sit.
    func edge(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }

    func rect(_ r: CGRect) -> CGRect {
        let x0 = edge(r.minX), y0 = edge(r.minY), x1 = edge(r.maxX), y1 = edge(r.maxY)
        return CGRect(x: x0, y: y0, width: max(x1 - x0, 0), height: max(y1 - y0, 0))
    }

    /// A horizontal line `pixels` device pixels thick, filled on whole pixels.
    func hLine(_ ctx: GraphicsContext, y: CGFloat, from x0: CGFloat, to x1: CGFloat,
               color: Color, pixels: CGFloat = 1) {
        let t = pixels * pixel
        let top = edge(y - t / 2)
        ctx.fill(Path(CGRect(x: edge(x0), y: top, width: edge(x1) - edge(x0), height: t)),
                 with: .color(color))
    }

    /// A vertical line `pixels` device pixels thick, filled on whole pixels.
    func vLine(_ ctx: GraphicsContext, x: CGFloat, from y0: CGFloat, to y1: CGFloat,
               color: Color, pixels: CGFloat = 1) {
        let t = pixels * pixel
        let left = edge(x - t / 2)
        ctx.fill(Path(CGRect(x: left, y: edge(y0), width: t, height: edge(y1) - edge(y0))),
                 with: .color(color))
    }

    /// One-pixel outline just inside `r`.
    func frame(_ ctx: GraphicsContext, _ r: CGRect, color: Color) {
        let r = rect(r)
        hLine(ctx, y: r.minY + pixel / 2, from: r.minX, to: r.maxX, color: color)
        hLine(ctx, y: r.maxY - pixel / 2, from: r.minX, to: r.maxX, color: color)
        vLine(ctx, x: r.minX + pixel / 2, from: r.minY, to: r.maxY, color: color)
        vLine(ctx, x: r.maxX - pixel / 2, from: r.minY, to: r.maxY, color: color)
    }

    /// Text placed by `anchor` like `GraphicsContext.draw(_:at:anchor:)`, but
    /// with its left edge and baseline on whole pixels so the glyphs stay sharp.
    func text(_ ctx: GraphicsContext, _ t: Text, at p: CGPoint, anchor: UnitPoint = .center) {
        let r = ctx.resolve(t)
        let sz = r.measure(in: CGSize(width: 2000, height: 400))
        let base = r.firstBaseline(in: sz)
        let x = edge(p.x - sz.width * anchor.x)
        let baseline = edge(p.y - sz.height * anchor.y + base)
        ctx.draw(r, at: CGPoint(x: x, y: baseline - base), anchor: .topLeading)
    }
}

/// Display-side ballistics: eases each value toward its latest reading on every
/// screen refresh, so a spectrum published 20 times a second moves at the
/// display's frame rate instead of jumping. Rises fast, falls a little slower.
///
/// Only the drawing glides. Readouts, hover values, captures and peak finding
/// all use the real values, and the time constants are short next to the RTA's
/// own averaging (Fast = 125 ms), so the trace never trails the data by much.
final class Glide {
    private(set) var values: [Float] = []
    private var last: Date?
    let rise: Double
    let fall: Double

    init(rise: Double = 0.02, fall: Double = 0.06) {
        self.rise = rise
        self.fall = fall
    }

    /// Advance to `now` and return the values to draw.
    func step(toward target: [Float], at now: Date) -> [Float] {
        defer { last = now }
        guard values.count == target.count, let last else {
            values = target
            return values
        }
        let dt = min(max(now.timeIntervalSince(last), 0), 0.25)
        let up = Float(1 - exp(-dt / rise)), down = Float(1 - exp(-dt / fall))
        for i in values.indices {
            let t = target[i], v = values[i]
            // The floor value means "no reading": jump to it and away from it.
            if t <= -150 || v <= -150 { values[i] = t; continue }
            values[i] = v + (t - v) * (t > v ? up : down)
        }
        return values
    }

    func reset() { values = []; last = nil }
}

/// Monotone cubic (Fritsch–Carlson) through points with increasing x: a smooth
/// curve that never overshoots its points, so a peak is never drawn higher than
/// the band that made it.
enum MonotoneCurve {
    static func add(_ pts: [CGPoint], to path: inout Path, startNewSubpath: Bool) {
        guard let first = pts.first else { return }
        if startNewSubpath { path.move(to: first) } else { path.addLine(to: first) }
        let n = pts.count
        guard n > 2 else {
            for p in pts.dropFirst() { path.addLine(to: p) }
            return
        }
        var d = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let h = pts[i + 1].x - pts[i].x
            d[i] = h > 0 ? (pts[i + 1].y - pts[i].y) / h : 0
        }
        var m = [CGFloat](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        for i in 1..<(n - 1) {
            m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2
        }
        for i in 0..<(n - 1) {
            if d[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / d[i], b = m[i + 1] / d[i]
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / s.squareRoot()
                m[i] = t * a * d[i]
                m[i + 1] = t * b * d[i]
            }
        }
        for i in 0..<(n - 1) {
            let p0 = pts[i], p1 = pts[i + 1]
            let h = p1.x - p0.x
            guard h > 0 else { path.addLine(to: p1); continue }
            path.addCurve(to: p1,
                          control1: CGPoint(x: p0.x + h / 3, y: p0.y + m[i] * h / 3),
                          control2: CGPoint(x: p1.x - h / 3, y: p1.y - m[i + 1] * h / 3))
        }
    }
}
