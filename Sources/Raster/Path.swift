// Raster/Path.swift
// Shapes made of lines and curves.

public struct Path: OutlineSink, Equatable, Sendable {
    package enum Verb: UInt8, BitwiseCopyable, Sendable { case move, line, quad, cubic, close }
    package var verbs: [Verb] = []
    package var points: [Point2D] = []

    public init() {}
    public init(_ rect: Rect2D) { addRect(rect) }

    public var isEmpty: Bool { verbs.isEmpty }
    /// Where the next line or curve would start.
    public var end: Point2D { points.last ?? .zero }

    public mutating func removeAll() { verbs.removeAll(keepingCapacity: true); points.removeAll(keepingCapacity: true) }
    public mutating func moveTo(_ p: Point2D) { verbs.append(.move); points.append(p) }
    public mutating func lineTo(_ p: Point2D) { verbs.append(.line); points.append(p) }
    public mutating func quadTo(control: Point2D, to: Point2D) { verbs.append(.quad); points.append(control); points.append(to) }
    public mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) {
        verbs.append(.cubic)
        points.append(c1); points.append(c2); points.append(to)
    }
    public mutating func close() { verbs.append(.close) }

    public mutating func addRect(_ r: Rect2D) {
        moveTo(Point2D(x: r.minX, y: r.minY)); lineTo(Point2D(x: r.maxX, y: r.minY))
        lineTo(Point2D(x: r.maxX, y: r.maxY)); lineTo(Point2D(x: r.minX, y: r.maxY)); close()
    }

    public mutating func addEllipse(center c: Point2D, rx: Float, ry: Float) {
        let k: Float = 0.552_284_75
        moveTo(Point2D(x: c.x + rx, y: c.y))
        cubicTo(c1: Point2D(x: c.x + rx, y: c.y + ry * k), c2: Point2D(x: c.x + rx * k, y: c.y + ry), to: Point2D(x: c.x, y: c.y + ry))
        cubicTo(c1: Point2D(x: c.x - rx * k, y: c.y + ry), c2: Point2D(x: c.x - rx, y: c.y + ry * k), to: Point2D(x: c.x - rx, y: c.y))
        cubicTo(c1: Point2D(x: c.x - rx, y: c.y - ry * k), c2: Point2D(x: c.x - rx * k, y: c.y - ry), to: Point2D(x: c.x, y: c.y - ry))
        cubicTo(c1: Point2D(x: c.x + rx * k, y: c.y - ry), c2: Point2D(x: c.x + rx, y: c.y - ry * k), to: Point2D(x: c.x + rx, y: c.y))
        close()
    }

    /// Draws this shape into something else.
    public func draw<S: OutlineSink>(into sink: inout S, _ t: AffineTransform2D = .identity) {
        var p = 0
        for v in verbs {
            switch v {
            case .move: sink.moveTo(t.apply(points[p])); p &+= 1
            case .line: sink.lineTo(t.apply(points[p])); p &+= 1
            case .quad: sink.quadTo(control: t.apply(points[p]), to: t.apply(points[p &+ 1])); p &+= 2
            case .cubic: sink.cubicTo(c1: t.apply(points[p]), c2: t.apply(points[p &+ 1]), to: t.apply(points[p &+ 2])); p &+= 3
            case .close: sink.close()
            }
        }
    }

    /// The same shape somewhere else.
    public consuming func applying(_ t: AffineTransform2D) -> Path { apply(t); return self }
    public mutating func apply(_ t: AffineTransform2D) {
        var all = points.mutableSpan
        for i in all.indices { all[i] = t.apply(all[i]) }
    }

    /// A box around all points, control points included.
    public func bounds(_ t: AffineTransform2D = .identity) -> Rect2D {
        var r = Rect2D.empty
        for p in points { r.include(t.apply(p)) }
        return r
    }
}

/// Collects curves as short lines, one list of points per contour.
public struct Flattener: OutlineSink, Sendable {
    public struct Contour: Sendable { public var points: [Point2D] = []; public var isClosed = false }
    public private(set) var contours: [Contour] = []
    let tolerance: Float
    private var current = Contour()
    /// The current point is only where the last contour was closed.
    private var isLeftOver = false

    /// `tolerance` is how far lines may be from the curve.
    public init(tolerance: Float) { self.tolerance = max(tolerance, 1e-6) }

    /// To be called after everything is drawn.
    public mutating func finish() {
        if !current.points.isEmpty, !isLeftOver || current.points.count > 1 { contours.append(current) }
        current = Contour()
        isLeftOver = false
    }
    private mutating func add(_ p: Point2D) { if current.points.last != p { current.points.append(p) } }
    public mutating func moveTo(_ p: Point2D) { finish(); current.points = [p] }
    public mutating func lineTo(_ p: Point2D) { add(p) }
    public mutating func quadTo(control c: Point2D, to e: Point2D) {
        guard let s = current.points.last else { return moveTo(e) }
        let n = Flattener.steps(quad: s, c, e, tolerance)
        for i in 1...n { add(Flattener.point(s, c, e, Float(i) / Float(n))) }
    }
    public mutating func cubicTo(c1: Point2D, c2: Point2D, to e: Point2D) {
        guard let s = current.points.last else { return moveTo(e) }
        let n = Flattener.steps(cubic: s, c1, c2, e, tolerance)
        for i in 1...n { add(Flattener.point(s, c1, c2, e, Float(i) / Float(n))) }
    }
    public mutating func close() {
        guard let first = current.points.first else { return }
        if current.points.count > 1, current.points.last == first { current.points.removeLast() }
        if isLeftOver, current.points.count == 1 { return }
        current.isClosed = true
        finish()
        // Anything drawn next without a move continues from here.
        current.points = [first]
        isLeftOver = true
    }

    /// Wang's formula: into how many lines a curve must be split to stay within a distance.
    @inline(__always) static func steps(quad a: Point2D, _ b: Point2D, _ c: Point2D, _ tolerance: Float) -> Int {
        let x = a.x - 2 * b.x + c.x, y = a.y - 2 * b.y + c.y
        return count(((x * x + y * y).squareRoot() * 0.25 / tolerance).squareRoot())
    }
    @inline(__always) static func steps(cubic a: Point2D, _ b: Point2D, _ c: Point2D, _ d: Point2D, _ tolerance: Float) -> Int {
        let x1 = a.x - 2 * b.x + c.x, y1 = a.y - 2 * b.y + c.y, x2 = b.x - 2 * c.x + d.x, y2 = b.y - 2 * c.y + d.y
        return count((max(x1 * x1 + y1 * y1, x2 * x2 + y2 * y2).squareRoot() * 0.75 / tolerance).squareRoot())
    }
    @inline(__always) private static func count(_ n: Float) -> Int { n < 1 ? 1 : n < 256 ? Int(n.rounded(.up)) : 256 }
    @inline(__always) static func point(_ a: Point2D, _ b: Point2D, _ c: Point2D, _ t: Float) -> Point2D {
        let u = 1 - t, p = u * u, q = 2 * u * t, r = t * t
        return Point2D(x: p * a.x + q * b.x + r * c.x, y: p * a.y + q * b.y + r * c.y)
    }
    @inline(__always) static func point(_ a: Point2D, _ b: Point2D, _ c: Point2D, _ d: Point2D, _ t: Float) -> Point2D {
        let u = 1 - t, p = u * u * u, q = 3 * u * u * t, r = 3 * u * t * t, s = t * t * t
        return Point2D(x: p * a.x + q * b.x + r * c.x + s * d.x, y: p * a.y + q * b.y + r * c.y + s * d.y)
    }
}

extension Path {
    /// Makes a glyph's strokes thicker by moving every point outwards, half of `x` and `y` to each side. The glyph stays
    /// where it is. Corners move so that both edges next to them move by the same distance.
    public mutating func embolden(x: Float, y: Float) {
        let sx = x / 2, sy = y / 2
        var area: Float = 0, contours: [Range<Int>] = [], start = 0, at = 0
        for v in verbs {
            switch v {
            case .move: if at > start { contours.append(start..<at) }; start = at; at &+= 1
            case .line: at &+= 1
            case .quad: at &+= 2
            case .cubic: at &+= 3
            case .close: break
            }
        }
        if at > start { contours.append(start..<at) }
        for c in contours {
            var previous = points[c.upperBound &- 1]
            for i in c { area += previous.x * points[i].y - previous.y * points[i].x; previous = points[i] }
        }
        // Outlines that run the other way around have their inside on the other side.
        let isClockwise = area < 0
        for c in contours {
            // Paths repeat the first point at the end.
            var last = c.upperBound &- 1
            while last > c.lowerBound, points[last] == points[c.lowerBound] { last &-= 1 }
            let first = c.lowerBound
            guard last &- first >= 2 else { continue }
            func next(_ i: Int) -> Int { i < last ? i &+ 1 : first }
            var into = Point2D.zero, lengthIn: Float = 0, anchor = Point2D.zero, anchorLength: Float = 0
            var i = last, j = first, k = -1
            while j != i, i != k {
                var out = anchor, lengthOut = anchorLength
                if j != k {
                    let d = points[j] - points[i]
                    lengthOut = (d.x * d.x + d.y * d.y).squareRoot()
                    if lengthOut == 0 { j = next(j); continue }
                    out = d * (1 / lengthOut)
                }
                if lengthIn != 0 {
                    if k < 0 { k = i; anchor = into; anchorLength = lengthIn }
                    var shift = Point2D.zero
                    let d = into.x * out.x + into.y * out.y + 1
                    // Sharper turns than this would shoot out too far.
                    if d > 0.0625 {
                        shift = Point2D(x: into.y + out.y, y: into.x + out.x)
                        var q = out.x * into.y - out.y * into.x
                        if isClockwise { shift.x = -shift.x; q = -q } else { shift.y = -shift.y }
                        let l = min(lengthIn, lengthOut)
                        shift.x *= sx * q <= l * d ? sx / d : l / q
                        shift.y *= sy * q <= l * d ? sy / d : l / q
                    }
                    while i != j { points[i] = points[i] + shift; i = next(i) }
                } else { i = j }
                into = out; lengthIn = lengthOut
                j = next(j)
            }
            for t in last &+ 1..<max(last &+ 1, c.upperBound) { points[t] = points[first] }
        }
    }
}

extension Path {
    /// How far the shape reaches from left to right between two heights. `nil` if it isn't there.
    public func extent(from top: Float, to bottom: Float, _ t: AffineTransform2D = .identity) -> ClosedRange<Float>? {
        let box = bounds(t)
        guard !box.isEmpty, box.maxY > top, box.minY < bottom else { return nil }
        var flat = Flattener(tolerance: 0.1), low = Float.infinity, high = -Float.infinity
        draw(into: &flat, t)
        flat.finish()
        for c in flat.contours {
            var a = c.points[c.points.count &- 1]
            for b in c.points {
                defer { a = b }
                guard max(a.y, b.y) > top, min(a.y, b.y) < bottom else { continue }
                func x(_ y: Float) -> Float { a.y == b.y ? a.x : a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y) }
                let ends = a.y == b.y ? (a.x, b.x) : (x(max(top, min(a.y, b.y))), x(min(bottom, max(a.y, b.y))))
                low = min(low, ends.0, ends.1); high = max(high, ends.0, ends.1)
            }
        }
        return low <= high ? low...high : nil
    }
}
