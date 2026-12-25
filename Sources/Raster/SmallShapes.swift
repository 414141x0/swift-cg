// Raster/SmallShapes.swift
// The coverage of shapes of a few thousand pixels, which is what text is made of.

import SIMDKit

/// Adds whole shapes that are inside a small rectangle. All there is to do is done in as few steps as possible, since for small glyphs nothing else counts.
///
/// Each pixel has two numbers: how much of its height the edges in it go down, and the area left of them. A pixel is covered by the heights of all pixels up to it, less its own area. Rows of
/// a whole shape add up to nothing, so they follow each other without a gap and the sum just goes on.
struct SmallShapeWriter: ~Copyable, ~Escapable {
    private var cells: MutableSpan<SIMD2<Float>>
    private let stride: Float, height: Float, limit: Float
    /// For lines less wide than this the area up to the curve that they stand for counts.
    static var short: Float { 2 }

    @inline(__always) @_lifetime(copy cells)
    init(_ cells: consuming MutableSpan<SIMD2<Float>>, _ rect: PixelRect, _ tolerance: Float) {
        self.cells = cells
        stride = Float(rect.width); height = Float(rect.height); limit = tolerance * 4
    }

    // MARK: - Prepared glyphs

    /// `scale` and `move` go from font units to the rectangle, whose corner is taken off afterwards so that rounding leaves nothing outside.
    @inline(never) @_lifetime(self: copy self)
    mutating func draw(_ e: EdgeList, _ r: Span<SIMD4<Float>>, _ scale: SIMD2<Float>, _ move: SIMD2<Float>, _ corner: SIMD2<Float>) {
        var cells = cells._mutatingExtracting(0...)
        let m = SIMD4(lowHalf: scale, highHalf: scale), t = SIMD4(lowHalf: move, highHalf: move), o = SIMD4(lowHalf: corner, highHalf: corner)
        let stride = stride, step = Self.whole(stride)
        var i = 0
        while i < e.stems {
            let p = r[i], v = p * m + t - o
            Self.stem(&cells, step, stride, v.x, v.y, v.w, p.z)
            i &+= 1
        }
        while i < e.lines {
            let v = r[i] * m + t - o
            Self.fall(&cells, stride, v.x, v.y, v.z, v.w, i < e.falling ? 1 : -1, 0)
            i &+= 1
        }
        // The root of how bent a curve is grows with the root of the scale. The most bent ones come first.
        let factor = (max(scale.x.magnitude, scale.y.magnitude) / limit).squareRoot(), size = SIMD2(stride, height)
        while i < r.count, r[i &+ 1].z * factor > 1 {
            let v = r[i] * m + t - o, w = r[i &+ 1]
            Self.cut(&cells, size, v.lowHalf, w.lowHalf * scale, v.highHalf, min((w.z * factor).rounded(.up), 256), w.w)
            i &+= 2
        }
        while i < r.count {
            let v = r[i] * m + t - o, w = r[i &+ 1], k = w.lowHalf * scale
            // The area is a sixth of `bend` x d, `bend` is d - 2k, and d x d is nothing.
            let area = w.w * (1 / 3) * ((v.w - v.y) * k.x - (v.z - v.x) * k.y)
            if v.w > v.y { Self.fall(&cells, stride, v.x, v.y, v.z, v.w, w.w, area) } else { Self.level(&cells, size, v.x, v.z, v.y, area) }
            i &+= 2
        }
    }

    /// A curve from `s` to `e` that starts towards `s + k`, in `n` lines.
    @inline(__always)
    private static func cut(_ cells: inout MutableSpan<SIMD2<Float>>, _ size: SIMD2<Float>, _ s: SIMD2<Float>, _ k: SIMD2<Float>, _ e: SIMD2<Float>, _ n: Float, _ sign: Float) {
        // The second difference is constant, so each point follows from the one before.
        let h = 1 / n, a = (e - s - k - k) * (h * h), more = a + a
        // On average the curve is `a / 6` away from its lines, so with the corners moved by that much their areas are right.
        let shift = a * (1 / 6)
        var d = k * (2 * h) + a, p = s, last = s, left = n
        while left > 0 {
            p += d; d += more; left -= 1
            let q = left == 0 ? e : inside(p - shift, size)
            slope(&cells, size.x, last, q, sign)
            last = q
        }
    }

    // MARK: - Other shapes

    /// Follows on-curve and off-curve points.
    @_lifetime(self: copy self)
    mutating func draw(_ points: Span<OutlinePoint>, _ origin: Point2D) {
        var sink = Follower(self.copy(), SIMD2(origin.x, origin.y))
        OutlinePoint.trace(points, into: &sink)
        sink.close()
    }
    @_lifetime(&self)
    private mutating func copy() -> SmallShapeWriter { SmallShapeWriter(cells._mutatingExtracting(0...), stride, height, limit) }
    @inline(__always) @_lifetime(copy cells)
    private init(_ cells: consuming MutableSpan<SIMD2<Float>>, _ stride: Float, _ height: Float, _ limit: Float) {
        self.cells = cells; self.stride = stride; self.height = height; self.limit = limit
    }
    private struct Follower: ~Copyable, ~Escapable, OutlineSink {
        var writer: SmallShapeWriter
        let corner: SIMD2<Float>
        var start = SIMD2<Float>.zero, current = SIMD2<Float>.zero
        @_lifetime(copy writer)
        init(_ writer: consuming SmallShapeWriter, _ corner: SIMD2<Float>) { self.writer = writer; self.corner = corner }
        @inline(__always) private func at(_ p: Point2D) -> SIMD2<Float> { SIMD2(p.x, p.y) - corner }
        @_lifetime(self: copy self) mutating func moveTo(_ p: Point2D) { close(); start = at(p); current = start }
        @_lifetime(self: copy self) mutating func lineTo(_ p: Point2D) { let e = at(p); writer.line(current, e); current = e }
        @_lifetime(self: copy self) mutating func quadTo(control: Point2D, to: Point2D) { let e = at(to); writer.quad(current, at(control), e); current = e }
        @_lifetime(self: copy self) mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { let e = at(to); writer.cubic(current, at(c1), at(c2), e); current = e }
        @_lifetime(self: copy self) mutating func close() { writer.line(current, start); current = start }
    }

    @_lifetime(self: copy self)
    mutating func draw(_ path: Path, _ t: AffineTransform2D) {
        let points = path.points.span
        let across = SIMD2(t.xx, t.yx), up = SIMD2(t.xy, t.yy), offset = SIMD2(t.dx, t.dy), high = SIMD2(stride, height)
        @inline(__always) func at(_ i: Int) -> SIMD2<Float> {
            let v = across * points[i].x + up * points[i].y + offset
            // Rounding can move points out of the rectangle. What is not a number becomes 0.
            let low = SIMD2<Float>(repeating: 0).replacing(with: v, where: v .>= 0)
            return high.replacing(with: low, where: low .<= high)
        }
        var p = 0, start = SIMD2<Float>.zero, s = start
        for v in path.verbs {
            switch v {
            case .move: line(s, start); start = at(p); s = start; p &+= 1
            case .line: let e = at(p); line(s, e); s = e; p &+= 1
            case .quad: let e = at(p &+ 1); quad(s, at(p), e); s = e; p &+= 2
            case .cubic: let e = at(p &+ 2); cubic(s, at(p), at(p &+ 1), e); s = e; p &+= 3
            case .close: line(s, start); s = start
            }
        }
        line(s, start)
    }

    @inline(__always) @_lifetime(self: copy self)
    mutating func line(_ s: SIMD2<Float>, _ e: SIMD2<Float>) { if s.y != e.y { piece(s, e, 0) } }
    @_lifetime(self: copy self)
    mutating func quad(_ s: SIMD2<Float>, _ c: SIMD2<Float>, _ e: SIMD2<Float>) {
        // The curve is this far from its line, times t (1 - t).
        let bend = s - c - c + e, far = (bend * bend).sum()
        if far <= limit * limit { return piece(s, e, (bend.y * (e.x - s.x) - bend.x * (e.y - s.y)) * (1 / 6)) }
        var cells = cells._mutatingExtracting(0...)
        Self.cut(&cells, SIMD2(stride, height), s, c - s, e, max(2, min((far.squareRoot() / limit).squareRoot().rounded(.up), 256)), 1)
    }
    @_lifetime(self: copy self)
    mutating func cubic(_ s: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ e: SIMD2<Float>) {
        let first = s - a - a + b, last = a - b - b + e, far = max((first * first).sum(), (last * last).sum())
        if far <= limit * limit / 9 { let k = (first + last) * 0.25; return piece(s, e, k.y * (e.x - s.x) - k.x * (e.y - s.y)) }
        // As a polynomial: s + t (k1 + t (k2 + t k3))
        let n = min((far.squareRoot() * 3 / limit).squareRoot().rounded(.up), 256), h = 1 / n
        let k1 = (a - s) * 3, k2 = first * 3, k3 = last - first, shift = 0.5 * h * h
        var p = s, i: Float = 1
        while i <= n {
            let t = i * h
            // A short piece is almost a quadratic curve; see there.
            let q = i == n ? e : Self.inside(s + t * (k1 + t * (k2 + t * k3)) - shift * (first + t * k3), SIMD2(stride, height))
            piece(p, q, 0)
            p = q; i += 1
        }
    }
    @inline(never) @_lifetime(self: copy self)
    private mutating func piece(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ area: Float) {
        var cells = cells._mutatingExtracting(0...)
        if a.y < b.y { Self.fall(&cells, stride, a.x, a.y, b.x, b.y, 1, area) }
        else if a.y > b.y { Self.fall(&cells, stride, b.x, b.y, a.x, a.y, -1, area) }
        else { Self.level(&cells, SIMD2(stride, height), a.x, b.x, a.y, area) }
    }

    // MARK: - Edges

    @inline(__always) private static func inside(_ p: SIMD2<Float>, _ size: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(min(max(p.x, 0), size.x), min(max(p.y, 0), size.y))
    }
    /// A small whole number as an integer, without the checks that converting has: from 2^23 on, floats have their whole part in the lowest bits.
    @inline(__always) private static func whole(_ v: Float) -> Int { Int(truncatingIfNeeded: (v + 8_388_608).bitPattern & 0x7F_FFFF) }
    /// The first cell is spare, for rounding errors: x can be a little less than 0.
    @inline(__always) private static func row(_ y: Float, _ stride: Float) -> Float { y * stride + 8_388_609 }
    @inline(__always) private static func index(_ x: Float, _ row: Float) -> Int { Int(truncatingIfNeeded: (x + row).bitPattern & 0x7F_FFFF) }

    /// A curve whose ends are at the same height has only its area.
    @inline(__always)
    private static func level(_ cells: inout MutableSpan<SIMD2<Float>>, _ size: SIMD2<Float>, _ a: Float, _ b: Float, _ y: Float, _ area: Float) {
        if (a - b).magnitude >= short { return }
        // What lies on the bottom edge belongs to the last row.
        cells[index(min(a, b).rounded(.down), row(min(y.rounded(.down), size.y - 1), size.x))].y += area
    }

    /// An upright line: the same pixel gets the same in each row. Most long lines in text are like this.
    @inline(__always)
    private static func stem(_ cells: inout MutableSpan<SIMD2<Float>>, _ step: Int, _ stride: Float, _ x: Float, _ top: Float, _ bottom: Float, _ sign: Float) {
        let left = x.rounded(.down), all = SIMD2(sign, (x - left) * sign), from = top.rounded(.down), end = bottom.rounded(.up)
        var i = index(left, row(from, stride)), count = whole(end - from)
        // The first and last row may be covered only in part; both when there is just one.
        let first = from + 1 - top, last = 1 - (end - bottom)
        if count <= 1 { if count == 1 { cells[i] += all * (first + last - 1) }; return }
        cells[i] += all * first
        i &+= step; count &-= 2
        while count > 0 { cells[i] += all; i &+= step; count &-= 1 }
        cells[i] += all * last
    }

    /// A line in either direction.
    @inline(__always)
    private static func slope(_ cells: inout MutableSpan<SIMD2<Float>>, _ stride: Float, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ sign: Float) {
        let d = b.y - a.y
        if d == 0 { return }
        let isUp = d < 0
        fall(&cells, stride, isUp ? b.x : a.x, isUp ? b.y : a.y, isUp ? a.x : b.x, isUp ? a.y : b.y, isUp ? -sign : sign, 0)
    }

    /// A line that goes down from (x0, y0) to (x1, y1), counted `sign` times. `area` is what lies between it and the curve that it stands for.
    ///
    /// Most of the time goes here. There are no calls, so that everything stays in registers.
    @inline(__always)
    private static func fall(_ cells: inout MutableSpan<SIMD2<Float>>, _ stride: Float, _ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ sign: Float, _ area: Float) {
        let top = y0.rounded(.down), dx = x1 - x0, dy = y1 - y0, wide = dx.magnitude
        var at = row(top, stride), next = top + 1
        // How much it goes down per pixel to the side.
        let steep = dy * sign / max(wide, 1e-9), area = wide < short ? area : 0
        if y1 <= next { return cell(&cells, at, x0, x1, sign * dy, area, steep) }
        // The area is shared out by height, which is the same as moving the line sideways.
        let inverse = 1 / dy, slope = dx * inverse, share = area * inverse
        var d = next - y0, x = x0
        while true {
            let end = x0.addingProduct(next - y0, slope)
            cell(&cells, at, x, end, sign * d, share * d, steep)
            at += stride; x = end; d = 1
            if y1 <= next + 1 { break }
            next += 1
        }
        d = y1 - next
        cell(&cells, at, x, x1, sign * d, share * d, steep)
    }

    /// A line within one row, from `a` to `b`, that goes down by `d`, `steep` for each pixel to the side.
    @inline(__always)
    private static func cell(_ cells: inout MutableSpan<SIMD2<Float>>, _ row: Float, _ a: Float, _ b: Float, _ d: Float, _ area: Float, _ steep: Float) {
        let wide = (b - a).magnitude, low = (a + b - wide) * 0.5, left = low.rounded(.down), from = low - left, out = from + wide - 1
        var i = index(left, row)
        if out <= 0 { cells[i] += SIMD2(d, area.addingProduct(d, from.addingProduct(wide, 0.5))); return }
        // Up to the right side of the first pixel, then the pixels it crosses, then the rest.
        let part = steep * (1 - from)
        cells[i] += SIMD2(part, area + part * (1 + from) * 0.5)
        i &+= 1
        var rest = out
        while rest > 1 { cells[i] += SIMD2(steep, steep * 0.5); i &+= 1; rest -= 1 }
        let last = steep * rest
        cells[i] += SIMD2(last, last * rest * 0.5)
    }

    // MARK: - Sums

    /// Turns cells into coverage and clears them.
    static func sum(_ cells: inout [SIMD2<Float>], into pixels: inout [UInt8], _ n: Int, isEvenOdd: Bool) {
        var out = pixels.mutableSpan, all = cells.mutableSpan
        var bytes = out.mutableBytes, table = all.mutableBytes
        var i = 0, sum: Float = 0
        while i < n {
            let at = (i &+ 1) &* 8, a = table.bytes.load(fromByteOffset: at, as: SIMD8<Float>.self), b = table.bytes.load(fromByteOffset: at &+ 32, as: SIMD8<Float>.self)
            table.storeBytes(of: SIMD16<Float>(repeating: 0), toByteOffset: at, as: SIMD16<Float>.self)
            let v = SIMD8(lowHalf: a.evenHalf, highHalf: b.evenHalf).runningSums + sum
            sum = v[7]
            // Rounding errors must not leave a haze over the rest of the row.
            if sum.magnitude < 1e-3 { sum = 0 }
            let c = CoverageBuilder.covered(v - SIMD8(lowHalf: a.oddHalf, highHalf: b.oddHalf), isEvenOdd)
            if i &+ 8 <= n { bytes.storeBytes(of: c, toByteOffset: i, as: SIMD8<UInt8>.self) }
            else { for k in 0..<n &- i { bytes.storeBytes(of: c[k], toByteOffset: i &+ k, as: UInt8.self) } }
            i &+= 8
        }
        // What rounding put before the first pixel and after the last.
        if n > 0 { table.storeBytes(of: SIMD2<Float>(repeating: 0), toByteOffset: 0, as: SIMD2<Float>.self); table.storeBytes(of: SIMD4<Float>(repeating: 0), toByteOffset: (n &+ 1) &* 8, as: SIMD4<Float>.self) }
    }
}
