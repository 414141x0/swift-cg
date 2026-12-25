// Raster/Outline.swift
// Shapes piece by piece: whoever has one draws it into a sink, and whoever wants one is a sink.

/// Receives the curves of an outline. A sink may borrow the memory it draws into.
public protocol OutlineSink: ~Copyable, ~Escapable {
    @_lifetime(self: copy self) mutating func moveTo(_ p: Point2D)
    @_lifetime(self: copy self) mutating func lineTo(_ p: Point2D)
    @_lifetime(self: copy self) mutating func quadTo(control: Point2D, to: Point2D)
    @_lifetime(self: copy self) mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D)
    @_lifetime(self: copy self) mutating func close()
}

/// A TrueType outline point after variation and composition.
@frozen
public struct OutlinePoint: Equatable, BitwiseCopyable, Sendable {
    public var x: Float
    public var y: Float
    public var isOnCurve: Bool
    public var endsContour: Bool
    @inlinable public init(x: Float, y: Float, isOnCurve: Bool = true, endsContour: Bool = true) {
        self.x = x; self.y = y; self.isOnCurve = isOnCurve; self.endsContour = endsContour
    }
}

extension OutlinePoint {
    /// Draws contours of on-curve and off-curve points as lines and quadratic curves.
    @inlinable @_lifetime(sink: copy sink)
    public static func trace<S: OutlineSink & ~Copyable & ~Escapable>(_ points: Span<OutlinePoint>, into sink: inout S) {
        var start = 0
        while start < points.count {
            var end = start
            while end < points.count &- 1, !points[end].endsContour { end &+= 1 }
            defer { start = end &+ 1 }
            if end == start { continue }
            func at(_ i: Int) -> Point2D { Point2D(x: points[i].x, y: points[i].y) }
            // Start on the curve; between two control points if there's no other way.
            var i = start, n = end &- start
            let origin: Point2D
            if points[start].isOnCurve { origin = at(start); i &+= 1 }
            else if points[end].isOnCurve { origin = at(end) }
            else { origin = at(end).midpoint(to: at(start)); n &+= 1 }
            sink.moveTo(origin)
            var control: Point2D? = nil
            for _ in 0..<n {
                let p = at(i)
                if points[i].isOnCurve {
                    if let c = control { sink.quadTo(control: c, to: p); control = nil } else { sink.lineTo(p) }
                } else {
                    if let c = control { sink.quadTo(control: c, to: c.midpoint(to: p)) }
                    control = p
                }
                i &+= 1
            }
            if let c = control { sink.quadTo(control: c, to: origin) }
            sink.close()
        }
    }
}

/// A quadratic Bézier curve segment `(p0, p1, p2)` with contour ownership.
public struct QuadraticSegment: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var p0: Point2D
    public var p1: Point2D
    public var p2: Point2D
    public var isLine: Bool

    @inline(__always)
    public init(p0: Point2D, p1: Point2D, p2: Point2D, isLine: Bool = false) {
        self.p0 = p0
        self.p1 = p1
        self.p2 = p2
        self.isLine = isLine
    }
}

/// Collects any outline (TrueType or CFF) as pure quadratic Bézier segments,
/// adaptively subdividing cubic Béziers to quadratics within `cubicTolerance`.
public struct QuadraticOutlineCollector: OutlineSink, Sendable {
    public var segments: [QuadraticSegment] = []
    public var bounds: Rect2D = .empty
    public var cubicTolerance: Float
    private var startPoint: Point2D = .zero
    private var currentPoint: Point2D = .zero
    private var hasPoint: Bool = false

    public init(cubicTolerance: Float = 0.25) {
        self.cubicTolerance = max(cubicTolerance, 0.01)
    }

    public mutating func moveTo(_ p: Point2D) {
        startPoint = p
        currentPoint = p
        hasPoint = true
        bounds.include(p)
    }

    public mutating func lineTo(_ p: Point2D) {
        if !hasPoint { moveTo(p); return }
        if p != currentPoint {
            let mid = currentPoint.midpoint(to: p)
            segments.append(QuadraticSegment(p0: currentPoint, p1: mid, p2: p, isLine: true))
            bounds.include(p)
            currentPoint = p
        }
    }

    public mutating func quadTo(control: Point2D, to: Point2D) {
        if !hasPoint { moveTo(to); return }
        segments.append(QuadraticSegment(p0: currentPoint, p1: control, p2: to, isLine: false))
        bounds.include(control)
        bounds.include(to)
        currentPoint = to
    }

    public mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) {
        if !hasPoint { moveTo(to); return }
        subdivideCubic(p0: currentPoint, c1: c1, c2: c2, p3: to, depth: 0)
        currentPoint = to
    }

    public mutating func close() {
        if hasPoint && currentPoint != startPoint {
            lineTo(startPoint)
        }
        hasPoint = false
    }

    private mutating func subdivideCubic(p0: Point2D, c1: Point2D, c2: Point2D, p3: Point2D, depth: Int) {
        // Quadratic approximation error metric (exact midpoint cubic-to-quad deviation)
        let ex = (p3.x - 3.0 * c2.x + 3.0 * c1.x - p0.x)
        let ey = (p3.y - 3.0 * c2.y + 3.0 * c1.y - p0.y)
        let errSq = (ex * ex + ey * ey) * (1.0 / 36.0)
        if errSq <= cubicTolerance * cubicTolerance || depth >= 8 {
            // Single quadratic midpoint approximation: Q = (3(c1+c2) - (p0+p3)) / 4
            let qx = (3.0 * (c1.x + c2.x) - (p0.x + p3.x)) * 0.25
            let qy = (3.0 * (c1.y + c2.y) - (p0.y + p3.y)) * 0.25
            let ctrl = Point2D(x: qx, y: qy)
            segments.append(QuadraticSegment(p0: p0, p1: ctrl, p2: p3, isLine: false))
            bounds.include(ctrl)
            bounds.include(p3)
            return
        }
        // de Casteljau split at t = 0.5
        let m01 = p0.midpoint(to: c1)
        let m12 = c1.midpoint(to: c2)
        let m23 = c2.midpoint(to: p3)
        let m012 = m01.midpoint(to: m12)
        let m123 = m12.midpoint(to: m23)
        let mid = m012.midpoint(to: m123)
        subdivideCubic(p0: p0, c1: m01, c2: m012, p3: mid, depth: depth &+ 1)
        subdivideCubic(p0: mid, c1: m123, c2: m23, p3: p3, depth: depth &+ 1)
    }
}

/// Passes curves on after transforming them.
public struct TransformedSink<Target: OutlineSink>: OutlineSink {
    public var target: Target
    public let transform: AffineTransform2D

    public init(_ target: Target, transform: AffineTransform2D) { self.target = target; self.transform = transform }

    public mutating func moveTo(_ p: Point2D) { target.moveTo(transform.apply(p)) }
    public mutating func lineTo(_ p: Point2D) { target.lineTo(transform.apply(p)) }
    public mutating func quadTo(control: Point2D, to: Point2D) { target.quadTo(control: transform.apply(control), to: transform.apply(to)) }
    public mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) {
        target.cubicTo(c1: transform.apply(c1), c2: transform.apply(c2), to: transform.apply(to))
    }
    public mutating func close() { target.close() }
}
