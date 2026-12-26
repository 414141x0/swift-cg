// CG/Path.swift
// Shapes made of lines and curves.

import Raster

public enum CGPathElementType: Int32, Sendable { case moveToPoint, addLineToPoint, addQuadCurveToPoint, addCurveToPoint, closeSubpath }
public enum CGLineCap: Int32, Sendable { case butt, round, square }
public enum CGLineJoin: Int32, Sendable { case miter, round, bevel }
public enum CGPathFillRule: Int, Sendable { case winding, evenOdd }
public enum CGPathDrawingMode: Int32, Sendable { case fill, eoFill, stroke, fillStroke, eoFillStroke }

/// A piece of a path.
public struct CGPathElement: Sendable {
    /// Its one, two or three points, the last of which is where it ends.
    public struct Points: Sendable {
        fileprivate var all: InlineArray<3, CGPoint>
        public subscript(i: Int) -> CGPoint { all[i] }
    }
    public let type: CGPathElementType
    public let points: Points
    /// Itself, so that code that expects a pointer to an element compiles.
    public var pointee: CGPathElement { self }
}
public typealias CGPathApplyBlock = (CGPathElement) -> Void

public class CGPath {
    typealias Verb = Path.Verb
    fileprivate(set) final var verbs: [Verb]
    fileprivate(set) final var points: [CGPoint]
    /// Where the current part starts.
    fileprivate final var start = CGPoint.zero

    fileprivate init(_ verbs: [Verb], _ points: [CGPoint], _ start: CGPoint) { self.verbs = verbs; self.points = points; self.start = start }
    public convenience init(rect: CGRect, transform: CGAffineTransform?) {
        self.init([], [], .zero)
        addRect(rect, transform ?? .identity)
    }
    public convenience init(ellipseIn rect: CGRect, transform: CGAffineTransform?) {
        self.init([], [], .zero)
        addEllipse(rect, transform ?? .identity)
    }
    /// The corners may take up at most half of each side.
    public convenience init(roundedRect rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat, transform: CGAffineTransform?) {
        self.init([], [], .zero)
        addRoundedRect(rect, cornerWidth, cornerHeight, transform ?? .identity)
    }

    public final var isEmpty: Bool { verbs.isEmpty }
    public final var currentPoint: CGPoint { verbs.last == .close ? start : points.last ?? .zero }

    /// The rectangle around all points, also those that only pull at curves.
    public final var boundingBox: CGRect {
        guard var low = points.first.map({ SIMD2($0.x, $0.y) }) else { return .null }
        var high = low
        for p in points { let v = SIMD2(p.x, p.y); low.replace(with: v, where: v .< low); high.replace(with: v, where: v .> high) }
        return CGRect(low.x, low.y, high.x, high.y)
    }
    /// The rectangle around the lines and curves themselves.
    public final var boundingBoxOfPath: CGRect {
        guard let first = points.first else { return .null }
        var x = Extent(first.x), y = Extent(first.y)
        eachPiece { s, v, a, b, e in
            x.add(e.x); y.add(e.y)
            if v == .quad { x.add(s.x, a.x, e.x); y.add(s.y, a.y, e.y) }
            if v == .cubic { x.add(s.x, a.x, b.x, e.x); y.add(s.y, a.y, b.y, e.y) }
        }
        return CGRect(x.low, y.low, x.high, y.high)
    }
    private struct Extent {
        var low: CGFloat, high: CGFloat
        init(_ v: CGFloat) { low = v; high = v }
        mutating func add(_ v: CGFloat) { low = min(low, v); high = max(high, v) }
        /// Curves reach furthest where they turn around.
        mutating func add(_ s: CGFloat, _ c: CGFloat, _ e: CGFloat) {
            let t = (s - c) / (s - 2 * c + e)
            if t > 0, t < 1 { add((1 - t) * (1 - t) * s + 2 * t * (1 - t) * c + t * t * e) }
        }
        mutating func add(_ s: CGFloat, _ a: CGFloat, _ b: CGFloat, _ e: CGFloat) {
            if min(a, b) >= low, max(a, b) <= high { return }
            let p = e - 3 * b + 3 * a - s, q = 2 * (s - 2 * a + b), r = a - s, d = q * q - 4 * p * r
            if d < 0 { return }
            let k = -0.5 * (q + (q < 0 ? -d.squareRoot() : d.squareRoot()))
            for t in [k / p, r / k] where t > 0 && t < 1 {
                let u = 1 - t
                add(u * u * u * s + 3 * u * u * t * a + 3 * u * t * t * b + t * t * t * e)
            }
        }
    }

    /// Calls `f` with the start, the kind, the control points and the end of every piece. Where something is left open, it isn't closed.
    fileprivate final func eachPiece(_ f: (CGPoint, Verb, CGPoint, CGPoint, CGPoint) -> Void) {
        var p = 0, first = CGPoint.zero, s = first
        for v in verbs {
            switch v {
            case .move: first = points[p]; s = first; p += 1; f(s, v, s, s, s)
            case .line: f(s, v, s, s, points[p]); s = points[p]; p += 1
            case .quad: f(s, v, points[p], s, points[p + 1]); s = points[p + 1]; p += 2
            case .cubic: f(s, v, points[p], points[p + 1], points[p + 2]); s = points[p + 2]; p += 3
            case .close: f(s, v, s, s, first); s = first
            }
        }
    }

    public final func applyWithBlock(_ block: CGPathApplyBlock) {
        eachPiece { _, v, a, b, e in
            switch v {
            case .move: block(CGPathElement(type: .moveToPoint, points: .init(all: [e, .zero, .zero])))
            case .line: block(CGPathElement(type: .addLineToPoint, points: .init(all: [e, .zero, .zero])))
            case .quad: block(CGPathElement(type: .addQuadCurveToPoint, points: .init(all: [a, e, .zero])))
            case .cubic: block(CGPathElement(type: .addCurveToPoint, points: .init(all: [a, b, e])))
            case .close: block(CGPathElement(type: .closeSubpath, points: .init(all: [.zero, .zero, .zero])))
            }
        }
    }

    /// Whether this is an upright rectangle, and which.
    public final func isRect(_ rect: inout CGRect) -> Bool {
        guard verbs == [.move, .line, .line, .line, .close] || verbs == [.move, .line, .line, .line, .line, .close] && points[4] == points[0] else { return false }
        let (a, b, c, d) = (points[0], points[1], points[2], points[3])
        guard a.y == b.y && b.x == c.x && c.y == d.y && d.x == a.x || a.x == b.x && b.y == c.y && c.x == d.x && d.y == a.y else { return false }
        rect = boundingBox
        return true
    }
    public final func isRect(_: Never?) -> Bool { var r = CGRect.zero; return isRect(&r) }

    /// Whether a point is inside. Points on the edge are.
    public final func contains(_ point: CGPoint, using rule: CGPathFillRule = .winding, transform: CGAffineTransform = .identity) -> Bool {
        var winding = 0, isOnEdge = false
        let q = point
        func line(_ a: CGPoint, _ b: CGPoint) {
            if a.y == b.y { if q.y == a.y, q.x >= min(a.x, b.x), q.x <= max(a.x, b.x) { isOnEdge = true }; return }
            guard q.y >= min(a.y, b.y), q.y <= max(a.y, b.y) else { return }
            let side = (b.x - a.x) * (q.y - a.y) - (q.x - a.x) * (b.y - a.y)
            if side == 0 { isOnEdge = true; return }
            if q.y == max(a.y, b.y) { return }
            if a.y < b.y, side > 0 { winding += 1 } else if a.y > b.y, side < 0 { winding -= 1 }
        }
        func curve(_ s: CGPoint, _ e: CGPoint, _ at: (CGFloat) -> CGPoint) {
            var last = s
            for i in 1...64 { let p = i == 64 ? e : at(CGFloat(i) / 64); line(last, p); last = p }
        }
        var first = CGPoint.zero, last = first
        eachPiece { s, v, a, b, e in
            let s = s.applying(transform), a = a.applying(transform), b = b.applying(transform), e = e.applying(transform)
            switch v {
            case .move: line(last, first); first = e
            case .line, .close: line(s, e)
            case .quad: curve(s, e) { t in let u = 1 - t, p = u * u, q = 2 * u * t, r = t * t; return CGPoint(x: p * s.x + q * a.x + r * e.x, y: p * s.y + q * a.y + r * e.y) }
            case .cubic: curve(s, e) { t in
                let u = 1 - t, p = u * u * u, q = 3 * u * u * t, r = 3 * u * t * t, w = t * t * t
                return CGPoint(x: p * s.x + q * a.x + r * b.x + w * e.x, y: p * s.y + q * a.y + r * b.y + w * e.y)
            }
            }
            last = e
        }
        line(last, first)
        return isOnEdge || (rule == .winding ? winding != 0 : winding & 1 != 0)
    }

    public final func copy() -> CGPath? { CGPath(verbs, points, start) }
    public final func copy(using transform: CGAffineTransform?) -> CGPath? { mutableCopy(using: transform) }
    public final func mutableCopy() -> CGMutablePath? { CGMutablePath(verbs, points, start) }
    public final func mutableCopy(using transform: CGAffineTransform?) -> CGMutablePath? {
        guard let t = transform else { return mutableCopy() }
        return CGMutablePath(verbs, points.map { $0.applying(t) }, start.applying(t))
    }

    /// The outline of a pen that follows this path. It is made of overlapping pieces, to be filled with the winding rule.
    public final func copy(strokingWithWidth width: CGFloat, lineCap: CGLineCap, lineJoin: CGLineJoin, miterLimit: CGFloat, transform: CGAffineTransform = .identity) -> CGPath {
        CGPath(raster(transform).stroked(StrokeStyle(width: Float(width), cap: lineCap.raster, join: lineJoin.raster, miterLimit: Float(miterLimit)), scale: 4))
    }
    /// The dashes along this path. Curves become lines.
    public final func copy(dashingWithPhase phase: CGFloat, lengths: [CGFloat], transform: CGAffineTransform = .identity) -> CGPath {
        CGPath(raster(transform).dashed(lengths.map { Float($0) }, offset: Float(phase), scale: 4))
    }

    // MARK: Together with others

    private final var curves: Curves { Curves(verbs, points.map { SIMD2($0.x, $0.y) }) }
    private convenience init(_ c: Curves) {
        self.init(c.verbs, c.points.map { CGPoint(x: $0.x, y: $0.y) }, .zero)
        start = lastStart
    }
    private final func combined(_ op: RegionOperation, _ other: CGPath, _ rule: CGPathFillRule) -> CGPath { CGPath(Regions(curves, rule.raster, other.curves, rule.raster).shape(op)) }
    /// The same shape without outlines that cross, so that either rule fills it. What is open is closed.
    public final func normalized(using rule: CGPathFillRule = .winding) -> CGPath { CGPath(Regions(curves, rule.raster).shape(.union)) }
    /// What is in one or the other. In this and those below, curves stay curves, and the outlines of the result don't cross.
    public final func union(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { combined(.union, other, rule) }
    /// What is in both.
    public final func intersection(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { combined(.intersection, other, rule) }
    /// What is only in this one.
    public final func subtracting(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { combined(.subtraction, other, rule) }
    /// What is in one of them, but not in both.
    public final func symmetricDifference(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { combined(.difference, other, rule) }
    /// Whether there is anything that is in both.
    public final func intersects(_ other: CGPath, using rule: CGPathFillRule = .winding) -> Bool {
        boundingBox.intersects(other.boundingBox) && !Regions(curves, rule.raster, other.curves, rule.raster).isEmpty(.intersection)
    }
    /// The parts of these lines that are inside another shape.
    public final func lineIntersection(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { CGPath(Regions(other.curves, rule.raster, curves, isLine: true).lines(isInside: true)) }
    /// The parts of these lines that are outside of another shape.
    public final func lineSubtracting(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath { CGPath(Regions(other.curves, rule.raster, curves, isLine: true).lines(isInside: false)) }
    /// Each connected part, with the holes in it.
    public final func componentsSeparated(using rule: CGPathFillRule = .winding) -> [CGPath] { Regions(curves, rule.raster).parts().map { CGPath($0) } }
    /// The path with lines instead of curves, which are at most `threshold` away from them.
    public final func flattened(threshold: CGFloat) -> CGPath {
        let out = CGMutablePath(), most = max(threshold, 1e-9)
        func steps(_ v: CGFloat) -> Int { min(max(Int((v / most).squareRoot().rounded(.up)), 1), 4096) }
        func size(_ x: CGFloat, _ y: CGFloat) -> CGFloat { (x * x + y * y).squareRoot() }
        eachPiece { s, v, a, b, e in
            switch v {
            case .move: out.move(to: e)
            case .line: out.addLine(to: e)
            case .close: out.closeSubpath()
            case .quad:
                let n = steps(size(s.x - 2 * a.x + e.x, s.y - 2 * a.y + e.y) / 4)
                for i in 1...n { let t = CGFloat(i) / CGFloat(n), u = 1 - t, p = u * u, q = 2 * u * t, r = t * t; out.addLine(to: i == n ? e : CGPoint(x: p * s.x + q * a.x + r * e.x, y: p * s.y + q * a.y + r * e.y)) }
            case .cubic:
                let n = steps(max(size(s.x - 2 * a.x + b.x, s.y - 2 * a.y + b.y), size(a.x - 2 * b.x + e.x, a.y - 2 * b.y + e.y)) * 0.75)
                for i in 1...n {
                    let t = CGFloat(i) / CGFloat(n), u = 1 - t, p = u * u * u, q = 3 * u * u * t, r = 3 * u * t * t, w = t * t * t
                    out.addLine(to: i == n ? e : CGPoint(x: p * s.x + q * a.x + r * b.x + w * e.x, y: p * s.y + q * a.y + r * b.y + w * e.y))
                }
            }
        }
        return out
    }

    /// The first point of the last part.
    private final var lastStart: CGPoint {
        guard let i = verbs.lastIndex(of: .move) else { return .zero }
        return points[verbs[..<i].reduce(0) { $0 + $1.size }]
    }
    convenience init(_ p: Path) {
        self.init(p.verbs, p.points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }, .zero)
        start = lastStart
    }
    final func raster(_ t: CGAffineTransform) -> Path {
        var p = Path()
        write(into: &p, t)
        return p
    }
    /// Replaces the contents of `out`, whose memory is used again.
    final func write(into out: inout Path, _ t: CGAffineTransform) {
        out.verbs = verbs
        let all = points, n = all.count
        if out.points.count > n { out.points.removeLast(out.points.count - n) }
        else { out.points.append(contentsOf: repeatElement(.zero, count: n - out.points.count)) }
        let x = SIMD2(t.a, t.b), y = SIMD2(t.c, t.d), o = SIMD2(t.tx, t.ty), from = all.span
        var to = out.points.mutableSpan
        for i in 0..<n {
            let v = SIMD2<Float>(x * from[i].x + y * from[i].y + o)
            to[i] = Point2D(x: v.x, y: v.y)
        }
    }
}

extension Path.Verb { var size: Int { switch self { case .move, .line: 1; case .quad: 2; case .cubic: 3; case .close: 0 } } }
extension CGLineCap { var raster: StrokeStyle.Cap { switch self { case .butt: .butt; case .round: .round; case .square: .square } } }
extension CGLineJoin { var raster: StrokeStyle.Join { switch self { case .miter: .miter; case .round: .round; case .bevel: .bevel } } }

extension CGPath: Equatable {
    public static func == (a: CGPath, b: CGPath) -> Bool { a === b || a.verbs == b.verbs && a.points == b.points }
}

// MARK: - Building

extension CGPath {
    fileprivate final func move(_ p: CGPoint) {
        // Only the last of several moves counts.
        if verbs.last == .move { points[points.count - 1] = p } else { verbs.append(.move); points.append(p) }
        start = p
    }
    fileprivate final func line(_ p: CGPoint) {
        if verbs.isEmpty { return }
        verbs.append(.line); points.append(p)
    }
    fileprivate final func curve(_ a: CGPoint, _ b: CGPoint, _ e: CGPoint) {
        if verbs.isEmpty { return }
        verbs.append(.cubic); points.append(a); points.append(b); points.append(e)
    }
    fileprivate final func close() { if !verbs.isEmpty, verbs.last != .close { verbs.append(.close) } }

    fileprivate final func addRect(_ r: CGRect, _ t: CGAffineTransform) {
        if r.isNull { return }
        move(CGPoint(x: r.minX, y: r.minY).applying(t))
        line(CGPoint(x: r.maxX, y: r.minY).applying(t)); line(CGPoint(x: r.maxX, y: r.maxY).applying(t)); line(CGPoint(x: r.minX, y: r.maxY).applying(t))
        close()
    }
    fileprivate final func addEllipse(_ r: CGRect, _ t: CGAffineTransform) {
        if r.isNull { return }
        let u = CGAffineTransform(a: r.width / 2, b: 0, c: 0, d: r.height / 2, tx: r.midX, ty: r.midY).concatenating(t)
        move(CGPoint(x: 1, y: 0).applying(u))
        for q in 0..<4 { quarter(q, u) }
        close()
    }
    /// How far the control points of a quarter of a circle are from its ends.
    private static var round: CGFloat { 0.5522847498 }
    /// The quarter of the unit circle that starts at `q` right angles.
    private final func quarter(_ q: Int, _ t: CGAffineTransform) {
        let x: CGFloat = q & 1 != 0 ? 0 : q == 0 ? 1 : -1, y: CGFloat = q & 1 == 0 ? 0 : q == 1 ? 1 : -1
        arc(x, y, -y, x, Self.round, t)
    }
    /// From one point of the unit circle to another, with control points `k` along the tangents.
    private final func arc(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ k: CGFloat, _ t: CGAffineTransform) {
        curve(CGPoint(x: x0 - k * y0, y: y0 + k * x0).applying(t), CGPoint(x: x1 + k * y1, y: y1 - k * x1).applying(t), CGPoint(x: x1, y: y1).applying(t))
    }
    fileprivate final func addRoundedRect(_ rect: CGRect, _ width: CGFloat, _ height: CGFloat, _ t: CGAffineTransform) {
        if rect.isNull { return }
        let r = rect.standardized
        precondition(width >= 0 && 2 * width <= r.width && height >= 0 && 2 * height <= r.height, "corners must fit into the rectangle")
        if width == 0 || height == 0 { return addRect(r, t) }
        move(CGPoint(x: r.maxX, y: r.midY).applying(t))
        for (q, x, y) in [(0, r.maxX - width, r.maxY - height), (1, r.minX + width, r.maxY - height), (2, r.minX + width, r.minY + height), (3, r.maxX - width, r.minY + height)] {
            let u = CGAffineTransform(a: width, b: 0, c: 0, d: height, tx: x, ty: y).concatenating(t)
            line(CGPoint(x: q & 1 != 0 ? 0 : q == 0 ? 1 : -1, y: q & 1 == 0 ? 0 : q == 1 ? 1 : -1).applying(u))
            quarter(q, u)
        }
        close()
    }
    fileprivate final func addArc(_ center: CGPoint, _ radius: CGFloat, _ from: CGFloat, by delta: CGFloat, _ t: CGAffineTransform) {
        let u = CGAffineTransform(a: radius, b: 0, c: 0, d: radius, tx: center.x, ty: center.y).concatenating(t)
        var (y, x) = Maths.sincos(from)
        let s = CGPoint(x: x, y: y).applying(u)
        if verbs.isEmpty { move(s) } else if currentPoint != s { line(s) }
        guard delta != 0, delta.isFinite, delta.magnitude < 1e6 else { return }
        let sign: CGFloat = delta < 0 ? -1 : 1, quarters = Int(delta.magnitude / (.pi / 2) + 1e-9), rest = delta - CGFloat(quarters) * sign * (.pi / 2)
        for _ in 0..<quarters { let (a, b) = (-y * sign, x * sign); arc(x, y, a, b, Self.round * sign, u); (x, y) = (a, b) }
        if rest.magnitude > 1e-9 {
            let (b, a) = Maths.sincos(from + delta)
            arc(x, y, a, b, 4 / 3 * Maths.tan(rest / 4), u)
        }
    }
    fileprivate final func addArc(_ center: CGPoint, _ radius: CGFloat, _ start: CGFloat, _ end: CGFloat, _ clockwise: Bool, _ t: CGAffineTransform) {
        let turn = 2 * CGFloat.pi
        var delta = end - start
        // The other way around, up to a whole turn is added.
        if clockwise, delta > 0 { delta = delta == turn ? -turn : delta - (delta / turn).rounded(.up) * turn }
        if !clockwise, delta < 0 { delta += (-delta / turn).rounded(.up) * turn }
        addArc(center, radius, start, by: delta, t)
    }
    /// A line towards the first point and a piece of a circle that turns towards the second.
    fileprivate final func addArc(_ a: CGPoint, _ b: CGPoint, _ radius: CGFloat, _ t: CGAffineTransform) {
        if verbs.isEmpty { return }
        let s = currentPoint.applying(t.inverted()), ux = s.x - a.x, uy = s.y - a.y, vx = b.x - a.x, vy = b.y - a.y
        let lu = (ux * ux + uy * uy).squareRoot(), lv = (vx * vx + vy * vy).squareRoot(), cross = ux * vy - uy * vx, dot = ux * vx + uy * vy
        guard lu > 0, lv > 0, radius > 0, cross.magnitude > 1e-12 * lu * lv else { return line(a.applying(t)) }
        // The distance from the corner to where the circle touches: the radius by the tangent of half the angle.
        let d = radius * (lu * lv + dot) / cross.magnitude
        let p = CGPoint(x: a.x + ux / lu * d, y: a.y + uy / lu * d), side: CGFloat = cross > 0 ? 1 : -1
        let c = CGPoint(x: p.x - uy / lu * radius * side, y: p.y + ux / lu * radius * side)
        let turn = Maths.atan2(-cross, -dot)
        let from = Maths.atan2(p.y - c.y, p.x - c.x)
        line(p.applying(t))
        addArc(c, radius, from, by: turn, t)
    }
}

public final class CGMutablePath: CGPath {
    public init() { super.init([], [], .zero) }
    fileprivate override init(_ verbs: [Verb], _ points: [CGPoint], _ start: CGPoint) { super.init(verbs, points, start) }
    /// Starts over and keeps the memory.
    func removeAll() { verbs.removeAll(keepingCapacity: true); points.removeAll(keepingCapacity: true); start = .zero }

    public func move(to p: CGPoint, transform t: CGAffineTransform = .identity) { move(p.applying(t)) }
    public func addLine(to p: CGPoint, transform t: CGAffineTransform = .identity) { line(p.applying(t)) }
    public func addLines(between points: [CGPoint], transform t: CGAffineTransform = .identity) {
        guard let first = points.first else { return }
        move(first.applying(t))
        for p in points.dropFirst() { line(p.applying(t)) }
    }
    public func addQuadCurve(to p: CGPoint, control: CGPoint, transform t: CGAffineTransform = .identity) {
        if verbs.isEmpty { return }
        verbs.append(.quad); points.append(control.applying(t)); points.append(p.applying(t))
    }
    public func addCurve(to p: CGPoint, control1: CGPoint, control2: CGPoint, transform t: CGAffineTransform = .identity) { curve(control1.applying(t), control2.applying(t), p.applying(t)) }
    public func closeSubpath() { close() }

    public func addRect(_ rect: CGRect, transform: CGAffineTransform = .identity) { addRect(rect, transform) }
    public func addRects(_ rects: [CGRect], transform: CGAffineTransform = .identity) { for r in rects { addRect(r, transform) } }
    public func addEllipse(in rect: CGRect, transform: CGAffineTransform = .identity) { addEllipse(rect, transform) }
    public func addRoundedRect(in rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat, transform: CGAffineTransform = .identity) { addRoundedRect(rect, cornerWidth, cornerHeight, transform) }
    /// Angles count from the x axis towards the y axis. `clockwise` is meant for a y axis that points up.
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool, transform: CGAffineTransform = .identity) {
        addArc(center, radius, startAngle, endAngle, clockwise, transform)
    }
    public func addRelativeArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, delta: CGFloat, transform: CGAffineTransform = .identity) { addArc(center, radius, startAngle, by: delta, transform) }
    public func addArc(tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat, transform: CGAffineTransform = .identity) { addArc(tangent1End, tangent2End, radius, transform) }

    public func addPath(_ path: CGPath, transform t: CGAffineTransform = .identity) {
        if path.verbs.isEmpty { return }
        if verbs.last == .move, path.verbs.first == .move { verbs.removeLast(); points.removeLast() }
        verbs.append(contentsOf: path.verbs)
        if t.isIdentity { points.append(contentsOf: path.points); start = path.start; return }
        let from = path.points
        points.reserveCapacity(points.count + from.count)
        for p in from { points.append(p.applying(t)) }
        start = path.start.applying(t)
    }
}
