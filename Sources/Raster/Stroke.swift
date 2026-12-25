// Raster/Stroke.swift
// The area that a pen covers when it follows a path.
//
// A stroke is one line along its left side, around its end, and back along its right side. Closed paths have a line for each side. Where the pen turns, the
// outer side gets a corner, and the inner one goes through the middle, so that no part of the area is ever counted backwards.

public struct StrokeStyle: Equatable, Sendable {
    public enum Cap: UInt8, Sendable { case butt, round, square }
    public enum Join: UInt8, Sendable { case miter, round, bevel }
    public var width: Float
    public var cap: Cap
    public var join: Join
    /// How long a miter may be, in line widths, before the corner is cut off instead.
    public var miterLimit: Float
    /// Lengths of dashes and gaps in turn. Empty for an unbroken line.
    public var dashes: [Float]
    public var dashOffset: Float
    public init(width: Float = 1, cap: Cap = .butt, join: Join = .miter, miterLimit: Float = 4, dashes: [Float] = [], dashOffset: Float = 0) {
        self.width = width; self.cap = cap; self.join = join; self.miterLimit = miterLimit
        self.dashes = dashes; self.dashOffset = dashOffset
    }
}

extension Path {
    /// The area a pen covers that follows this path. `scale` is how much it will be enlarged when drawn, so that round parts are smooth.
    public func stroked(_ style: StrokeStyle, scale: Float = 1) -> Path {
        var s = Stroker(), out = Path()
        s.stroke(self, style, scale: scale, into: &out)
        return out
    }
    /// The dashes alone, as lines.
    public func dashed(_ lengths: [Float], offset: Float = 0, scale: Float = 1) -> Path {
        if !(lengths.reduce(0, +) > 0) || lengths.contains(where: { $0 < 0 }) { return self }
        var s = Stroker(), out = Path()
        s.stroke(self, StrokeStyle(width: 0, dashes: lengths, dashOffset: offset), scale: scale, into: &out)
        return out
    }
}

/// Makes strokes. Keep one around: it reuses its memory.
public struct Stroker: Sendable {
    typealias Point = SIMD2<Float>
    /// The current contour as lines, and for each point whether it is a corner of the path and not just between two lines of a curve.
    private var points: [Point] = [], corners: [Bool] = []
    /// The dash that is being made.
    private var dash: [Point] = [], dashCorners: [Bool] = []
    /// The right side, which is drawn backwards later.
    private var back = Path()
    private var directions: [Point] = [], lengths: [Float] = []
    private var radius: Float = 0, tolerance: Float = 0, bend: Float = 0
    private var style = StrokeStyle()
    private var hasDashes = false

    public init() {}

    /// Adds the stroke of a path to `out`. A width of 0 adds the line itself.
    public mutating func stroke(_ path: Path, _ style: StrokeStyle, scale: Float = 1, into out: inout Path) {
        radius = style.width / 2
        guard radius >= 0, radius.isFinite else { return }
        self.style = style
        tolerance = 0.06 / max(scale, 1e-6)
        // Curves turn by at most this much between two lines, so that the outer side stays within the tolerance as well.
        bend = max(0.02, (8 * tolerance / max(radius, 1e-9)).squareRoot())
        hasDashes = style.dashes.reduce(0, +) > 0 && !style.dashes.contains { $0 < 0 }
        points.removeAll(keepingCapacity: true); corners.removeAll(keepingCapacity: true)
        var p = 0, first = Point.zero, isAfterClose = false
        for v in path.verbs {
            // What follows a closed contour without a move starts where that did.
            if isAfterClose, v != .move, v != .close { add(first, true) }
            isAfterClose = false
            func at(_ i: Int) -> Point { let q = path.points[i]; return Point(q.x, q.y) }
            switch v {
            case .move: contour(isClosed: false, into: &out); first = at(p); add(first, true); p &+= 1
            case .line: add(at(p), true); p &+= 1
            case .quad:
                let s = points.last ?? first, c = at(p), e = at(p &+ 1), a = s - c - c + e
                let n = steps((a * a).sum().squareRoot() * 0.25, c - s, e - c)
                for i in 1..<max(1, n) { let t = Float(i) / Float(n); add(s + (c - s) * (2 * t) + a * (t * t), false) }
                add(e, true); p &+= 2
            case .cubic:
                let s = points.last ?? first, a = at(p), b = at(p &+ 1), e = at(p &+ 2), k = s - a - a + b, m = a - b - b + e
                let n = steps(max((k * k).sum(), (m * m).sum()).squareRoot() * 0.75, a == s ? b - s : a - s, b - a, e == b ? e - a : e - b)
                let k1 = (a - s) * 3, k2 = k * 3, k3 = m - k
                for i in 1..<max(1, n) { let t = Float(i) / Float(n); add(s + (k1 + (k2 + k3 * t) * t) * t, false) }
                add(e, true); p &+= 3
            case .close: contour(isClosed: true, into: &out); isAfterClose = true
            }
        }
        contour(isClosed: false, into: &out)
    }

    private mutating func add(_ p: Point, _ isCorner: Bool) {
        if points.last == p { corners[corners.count &- 1] = corners[corners.count &- 1] || isCorner; return }
        points.append(p); corners.append(isCorner)
    }
    /// Into how many lines a curve is cut, by how far it is from a line and by how much it turns.
    private func steps(_ far: Float, _ a: Point, _ b: Point, _ c: Point? = nil) -> Int {
        func turn(_ a: Point, _ b: Point) -> Float {
            let l = ((a * a).sum() * (b * b).sum()).squareRoot()
            return l > 0 ? max(0, 2 - 2 * (a * b).sum() / l).squareRoot() * 1.2 : 0
        }
        let angle = radius == 0 ? 0 : turn(a, b) + (c.map { turn(b, $0) } ?? 0)
        let n = max((far / tolerance).squareRoot(), angle / bend).rounded(.up)
        return n >= 1 ? Int(min(n, 512)) : 1
    }

    private mutating func contour(isClosed: Bool, into out: inout Path) {
        defer { points.removeAll(keepingCapacity: true); corners.removeAll(keepingCapacity: true) }
        if points.isEmpty { return }
        if isClosed, points.count > 1, points[0] == points[points.count &- 1] { points.removeLast(); corners.removeLast() }
        if !hasDashes { return pen(points, corners, isClosed: isClosed, into: &out) }

        if isClosed { points.append(points[0]); corners.append(true) }
        let pattern = style.dashes, whole = pattern.reduce(0, +) * (pattern.count & 1 == 0 ? 1 : 2)
        var index = 0, left = style.dashOffset - (style.dashOffset / whole).rounded(.down) * whole, isOn = true, count = 0
        while left >= pattern[index] { left -= pattern[index]; index = (index &+ 1) % pattern.count; isOn.toggle(); count &+= 1; if count > 1000 { return } }
        left = pattern[index] - left
        dash.removeAll(keepingCapacity: true); dashCorners.removeAll(keepingCapacity: true)
        dash.append(points[0]); dashCorners.append(true)
        count = 0
        for i in 1..<max(1, points.count) {
            var a = points[i &- 1]
            let d = points[i] - a
            var length = (d * d).sum().squareRoot()
            let u = d * (1 / length)
            while length > left, count < 100_000 {
                a += u * left
                length -= left
                if isOn {
                    if dash[dash.count &- 1] != a { dash.append(a); dashCorners.append(true) }
                    pen(dash, dashCorners, isClosed: false, into: &out)
                }
                dash.removeAll(keepingCapacity: true); dashCorners.removeAll(keepingCapacity: true)
                dash.append(a); dashCorners.append(true)
                index = (index &+ 1) % pattern.count
                isOn.toggle()
                left = pattern[index]
                count &+= 1
            }
            left -= length
            if isOn, dash[dash.count &- 1] != points[i] { dash.append(points[i]); dashCorners.append(corners[i]) }
        }
        if isOn, dash.count > 1 { pen(dash, dashCorners, isClosed: false, into: &out) }
    }

    private mutating func pen(_ p: [Point], _ corners: [Bool], isClosed: Bool, into out: inout Path) {
        let r = radius
        if r == 0 {
            for i in p.indices { if i == 0 { out.moveTo(Point2D(p[i])) } else { out.lineTo(Point2D(p[i])) } }
            if isClosed { out.close() }
            return
        }
        if p.count < 2 {
            let c = p[0]
            if style.cap == .round { out.addEllipse(center: Point2D(c), rx: r, ry: r) }
            if style.cap == .square { out.addRect(Rect2D(minX: c.x - r, minY: c.y - r, maxX: c.x + r, maxY: c.y + r)) }
            return
        }
        let n = isClosed ? p.count : p.count &- 1
        directions.removeAll(keepingCapacity: true); lengths.removeAll(keepingCapacity: true)
        for i in 0..<n {
            let d = p[i &+ 1 == p.count ? 0 : i &+ 1] - p[i], l = (d * d).sum().squareRoot()
            directions.append(d * (1 / l)); lengths.append(l)
        }
        back.removeAll()
        let u = directions[0], side = Point(-u.y, u.x) * r
        if isClosed {
            // Both sides start at the first line, after its corner.
            out.moveTo(Point2D(p[0] + side)); back.moveTo(Point2D(p[0] - side))
            for i in 1..<n { corner(p[i], i &- 1, i, corners[i], &out) }
            corner(p[0], n &- 1, 0, corners[0], &out)
            out.close()
            Self.reverse(back, into: &out, isClosed: true)
            return
        }
        out.moveTo(Point2D(p[0] + side)); back.moveTo(Point2D(p[0] - side))
        for i in 1..<max(1, n) { corner(p[i], i &- 1, i, corners[i], &out) }
        let e = p[n], v = directions[n &- 1], end = Point(-v.y, v.x) * r
        cap(e, v, end, &out)
        back.lineTo(Point2D(e - end))
        Self.reverse(back, into: &out, isClosed: false)
        cap(p[0], -u, -side, &out)
        out.close()
    }

    /// From `p + o`, around in the direction `u`, to `p - o`.
    private func cap(_ p: Point, _ u: Point, _ o: Point, _ out: inout Path) {
        let a = u * radius
        out.lineTo(Point2D(p + o))
        switch style.cap {
        case .butt: out.lineTo(Point2D(p - o))
        case .square: out.lineTo(Point2D(p + o + a)); out.lineTo(Point2D(p - o + a)); out.lineTo(Point2D(p - o))
        case .round:
            let k: Float = 0.552_284_75
            out.cubicTo(c1: Point2D(p + o + a * k), c2: Point2D(p + a + o * k), to: Point2D(p + a))
            out.cubicTo(c1: Point2D(p + a - o * k), c2: Point2D(p - o + a * k), to: Point2D(p - o))
        }
    }

    /// Goes around `p`, where line `i` ends and line `j` starts.
    @inline(__always)
    private mutating func corner(_ p: Point, _ i: Int, _ j: Int, _ isCorner: Bool, _ out: inout Path) {
        let r = radius, u = directions[i], v = directions[j], cross = u.x * v.y - u.y * v.x, dot = u.x * v.x + u.y * v.y
        let a = Point(-u.y, u.x) * r, b = Point(-v.y, v.x) * r
        // Where both offset lines meet, and how far that is along them.
        let half = 1 + dot, meet = (a + b) * (1 / max(half, 1e-6)), along = r * cross.magnitude / max(half, 1e-6)
        if dot > 0.8, along * 2 <= min(lengths[i], lengths[j]), !isCorner || style.join == .miter && half * style.miterLimit * style.miterLimit >= 2 || along * cross.magnitude < tolerance {
            out.lineTo(Point2D(p + meet)); back.lineTo(Point2D(p - meet))
            return
        }
        // Where it turns left, the right side is the outer one.
        if cross > 0 {
            Self.inner(p, a, b, &out)
            outer(p, -a, -b, -meet, cross, dot, isCorner, &back)
        } else {
            Self.inner(p, -a, -b, &back)
            outer(p, a, b, meet, cross, dot, isCorner, &out)
        }
    }
    private static func inner(_ p: Point, _ a: Point, _ b: Point, _ out: inout Path) {
        out.lineTo(Point2D(p + a)); out.lineTo(Point2D(p)); out.lineTo(Point2D(p + b))
    }
    private func outer(_ p: Point, _ a: Point, _ b: Point, _ meet: Point, _ cross: Float, _ dot: Float, _ isCorner: Bool, _ out: inout Path) {
        out.lineTo(Point2D(p + a))
        // Curves are always round.
        switch isCorner ? style.join : .round {
        case .miter where (1 + dot) * style.miterLimit * style.miterLimit >= 2: out.lineTo(Point2D(p + meet))
        case .round:
            // Around in the direction of the first line. Half a turn or less, as one or two pieces of less than a quarter.
            let sign: Float = cross > 0 ? -1 : 1
            let mid = dot > 0 ? b : (a.x * b.x + a.y * b.y > -0.9999 * radius * radius ? (a + b) * (radius / ((a + b) * (a + b)).sum().squareRoot()) : Point(a.y, -a.x) * sign)
            Self.arc(p, a, mid, sign, radius, &out)
            if dot <= 0 { Self.arc(p, mid, b, sign, radius, &out) }
            return
        default: break
        }
        out.lineTo(Point2D(p + b))
    }
    private static func arc(_ p: Point, _ a: Point, _ b: Point, _ sign: Float, _ r: Float, _ out: inout Path) {
        let dot = (a * b).sum() / (r * r), t = (max(0, 1 - dot) / (1 + dot)).squareRoot()
        // From the tangent of half the angle to that of a quarter.
        let k = 4 / 3 * t / (1 + (1 + t * t).squareRoot()) * sign
        out.cubicTo(c1: Point2D(p + a + Point(a.y, -a.x) * k), c2: Point2D(p + b - Point(b.y, -b.x) * k), to: Point2D(p + b))
    }

    /// Adds a path that starts with a move the other way around.
    private static func reverse(_ path: Path, into out: inout Path, isClosed: Bool) {
        var i = path.points.count &- 1
        if isClosed { out.moveTo(path.points[i]) } else { out.lineTo(path.points[i]) }
        for v in path.verbs.reversed() {
            if v == .line { i &-= 1; out.lineTo(path.points[i]) }
            if v == .cubic { out.cubicTo(c1: path.points[i &- 1], c2: path.points[i &- 2], to: path.points[i &- 3]); i &-= 3 }
        }
        if isClosed { out.close() }
    }
}

extension Point2D { @inline(__always) init(_ v: SIMD2<Float>) { self.init(x: v.x, y: v.y) } }
