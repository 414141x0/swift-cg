// Raster/Coverage.swift
// How much of each pixel a shape covers, computed exactly rather than by sampling.
//
// Each edge adds, to the pixels it crosses, the change in covered area it causes; a running sum along the row turns the
// changes into coverage.
//
// Curves become a few lines, but the area between each piece of a curve and its line is added as well: it has a simple formula. So the
// covered area is right to about a thousandth, however few lines there are, and only its place can be off, by less than `tolerance`.

import SIMDKit

/// A rectangle of pixels. Rows count downwards.
public struct PixelRect: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = max(0, width); self.height = max(0, height) }
    public static let zero = PixelRect(x: 0, y: 0, width: 0, height: 0)

    /// The pixels touched by a box.
    public init(around r: Rect2D) {
        guard !r.isEmpty, r.minX.isFinite, r.minY.isFinite, r.maxX.isFinite, r.maxY.isFinite else { self = .zero; return }
        func pixel(_ v: Float) -> Int { Int(min(max(v, -1e8), 1e8)) }
        let x0 = pixel(r.minX.rounded(.down)), y0 = pixel(r.minY.rounded(.down))
        self.init(x: x0, y: y0, width: pixel(r.maxX.rounded(.up)) &- x0, height: pixel(r.maxY.rounded(.up)) &- y0)
    }
    public var isEmpty: Bool { width == 0 || height == 0 }
    public func intersection(_ o: PixelRect) -> PixelRect {
        let x0 = max(x, o.x), y0 = max(y, o.y)
        let r = PixelRect(x: x0, y: y0, width: min(x &+ width, o.x &+ o.width) &- x0, height: min(y &+ height, o.y &+ o.height) &- y0)
        return r.isEmpty ? PixelRect(x: x0, y: y0, width: 0, height: 0) : r
    }
    public func union(_ o: PixelRect) -> PixelRect {
        if isEmpty { return o }
        if o.isEmpty { return self }
        let x0 = min(x, o.x), y0 = min(y, o.y)
        return PixelRect(x: x0, y: y0, width: max(x &+ width, o.x &+ o.width) &- x0, height: max(y &+ height, o.y &+ o.height) &- y0)
    }
}

/// Coverage of a rectangle of pixels, from 0 to 255.
public struct Mask: Equatable, Sendable {
    public var rect: PixelRect
    public var pixels: [UInt8]
    public init(rect: PixelRect, pixels: [UInt8]) { self.rect = rect; self.pixels = pixels }
    public static let empty = Mask(rect: .zero, pixels: [])
}

public enum FillRule: UInt8, Sendable { case nonZero, evenOdd }

/// Turns shapes into coverage. Draw into it like into any sink, in pixels with y pointing down, then `finish`.
/// Keep one around: it reuses its memory.
public struct CoverageBuilder: OutlineSink, Sendable {
    private var changes: [Float] = []
    /// What `SmallShapeWriter` adds to. Always empty in between.
    private var cells: [SIMD2<Float>] = []
    /// One bit for each eight changes in a row: whether any of them may not be zero.
    private var touched: [UInt64] = []
    private var words = 0
    private var rect = PixelRect.zero
    private var stride = 0
    private var origin = Point2D.zero
    private var size = Point2D.zero
    private var start = Point2D.zero, current = Point2D.zero
    /// Largest distance between a curve and the lines that stand in for it.
    public var tolerance: Float = 0.0625
    /// Whether everything that is drawn is inside the rectangle.
    private var isInside = false
    /// Small shapes are left to `SmallShapeWriter`.
    private var isDense = false

    public init() {}

    /// Starts over. Whatever is drawn outside `rect` is left out. Its sides must be shorter than 2^22.
    /// - Parameter isInside: Promises that nothing will be drawn outside `rect`, which makes drawing faster. Points that are a little outside are moved to the edge.
    public mutating func begin(_ rect: PixelRect, isInside: Bool = false) {
        precondition(rect.width < 1 << 22 && rect.height < 1 << 22)
        self.rect = rect
        // One more for what an edge in the last column leaves for the next.
        self.isInside = isInside
        isDense = isInside && Self.isSmall(rect)
        origin = Point2D(x: Float(rect.x), y: Float(rect.y))
        size = Point2D(x: Float(rect.width), y: Float(rect.height))
        start = .zero; current = .zero
        if isDense {
            let n = rect.width &* rect.height &+ 24
            if cells.count < n { cells.append(contentsOf: repeatElement(.zero, count: n &- cells.count)) }
            return
        }
        stride = (rect.width &+ 2 &+ 7) & ~7
        words = (stride &+ 511) / 512
        let n = stride &* rect.height &+ 24
        if changes.count < n { changes.append(contentsOf: repeatElement(0, count: n &- changes.count)) }
        let m = words &* rect.height
        if touched.count < m { touched.append(contentsOf: repeatElement(0, count: m &- touched.count)) }
    }

    /// Draws a whole path, faster than drawing it piece by piece.
    public mutating func draw(_ path: Path, _ t: AffineTransform2D = .identity) {
        // From here on everything is relative to the corner.
        let t = AffineTransform2D(xx: t.xx, yx: t.yx, xy: t.xy, yy: t.yy, dx: t.dx - origin.x, dy: t.dy - origin.y)
        if isDense { return Self.dense(&cells, rect, tolerance, path, t) }
        write { w in
            let points = path.points.span
            var p = 0
            for v in path.verbs {
                switch v {
                case .move: w.move(t.apply(points[p])); p &+= 1
                case .line: w.line(t.apply(points[p])); p &+= 1
                case .quad: w.quad(t.apply(points[p]), t.apply(points[p &+ 1])); p &+= 2
                case .cubic: w.cubic(t.apply(points[p]), t.apply(points[p &+ 1]), t.apply(points[p &+ 2])); p &+= 3
                case .close: w.close()
                }
            }
        }
    }

    /// Draws contours of on-curve and off-curve points, which are where they shall be already.
    public mutating func draw(_ points: Span<OutlinePoint>) {
        if isDense { Self.dense(&cells, rect, tolerance, points, origin) }
        else { let t = AffineTransform2D.translation(dx: -origin.x, dy: -origin.y); write { $0.transform = t; OutlinePoint.trace(points, into: &$0) } }
    }
    /// Draws prepared edges. The transform must be upright.
    public mutating func draw(_ e: EdgeList, _ records: Span<SIMD4<Float>>, _ t: AffineTransform2D) {
        let scale = SIMD2(t.xx, t.yy), move = SIMD2(t.dx, t.dy), corner = SIMD2(origin.x, origin.y)
        if isDense { return Self.dense(&cells, rect, tolerance, e, records, scale, move, corner) }
        write { w in
            let s = scale, m = move, o = corner
            func at(_ x: Float, _ y: Float) -> Point2D { let v = SIMD2(x, y) * s + m - o; return Point2D(x: v.x, y: v.y) }
            var i = 0
            while i < records.count {
                let r = records[i], isDown: Bool
                if i < e.stems { isDown = r.z > 0 } else if i < e.lines { isDown = i < e.falling } else { isDown = records[i &+ 1].w > 0 }
                let x = i < e.stems ? r.x : r.z, a = isDown ? at(r.x, r.y) : at(x, r.w), b = isDown ? at(x, r.w) : at(r.x, r.y)
                w.jump(to: a)
                if i < e.lines { w.line(b); i &+= 1 } else { w.quad(at(r.x + records[i &+ 1].x, r.y + records[i &+ 1].y), b); i &+= 2 }
            }
            w.jump(to: .zero)
        }
    }
    private static func dense(_ cells: inout [SIMD2<Float>], _ rect: PixelRect, _ tolerance: Float, _ e: EdgeList, _ records: Span<SIMD4<Float>>,
                              _ scale: SIMD2<Float>, _ move: SIMD2<Float>, _ corner: SIMD2<Float>) {
        var w = SmallShapeWriter(cells.mutableSpan, rect, tolerance)
        w.draw(e, records, scale, move, corner)
    }
    private static func dense(_ cells: inout [SIMD2<Float>], _ rect: PixelRect, _ tolerance: Float, _ points: Span<OutlinePoint>, _ origin: Point2D) {
        var w = SmallShapeWriter(cells.mutableSpan, rect, tolerance)
        w.draw(points, origin)
    }
    private static func dense(_ cells: inout [SIMD2<Float>], _ rect: PixelRect, _ tolerance: Float, _ path: Path, _ t: AffineTransform2D) {
        var w = SmallShapeWriter(cells.mutableSpan, rect, tolerance)
        w.draw(path, t)
    }

    @inline(__always)
    private mutating func write(_ body: (inout CoverageWriter) -> Void) {
        (start, current) = Self.write(&changes, &touched, rect, stride, words, start, current, isInside, tolerance, body)
    }
    @inline(__always)
    private static func write(_ changes: inout [Float], _ touched: inout [UInt64], _ rect: PixelRect, _ stride: Int, _ words: Int,
                              _ start: Point2D, _ current: Point2D, _ isInside: Bool, _ tolerance: Float, _ body: (inout CoverageWriter) -> Void) -> (Point2D, Point2D) {
        var w = CoverageWriter(changes.mutableSpan, touched.mutableSpan, rect, stride, words, start, current, isInside, tolerance)
        body(&w)
        return (w.start, w.current)
    }
    /// Adds one edge or curve to a small shape.
    private mutating func small(_ to: Point2D, _ body: (inout SmallShapeWriter, SIMD2<Float>, SIMD2<Float>) -> Void) {
        let to = Point2D(x: min(max(to.x, 0), size.x), y: min(max(to.y, 0), size.y))
        Self.small(&cells, rect, tolerance, SIMD2(current.x, current.y), SIMD2(to.x, to.y), body)
        current = to
    }
    private static func small(_ cells: inout [SIMD2<Float>], _ rect: PixelRect, _ tolerance: Float, _ a: SIMD2<Float>, _ b: SIMD2<Float>,
                              _ body: (inout SmallShapeWriter, SIMD2<Float>, SIMD2<Float>) -> Void) {
        var w = SmallShapeWriter(cells.mutableSpan, rect, tolerance)
        body(&w, a, b)
    }
    public mutating func moveTo(_ p: Point2D) {
        let o = origin
        if isDense { close(); start = Point2D(x: min(max(p.x - o.x, 0), size.x), y: min(max(p.y - o.y, 0), size.y)); current = start } else { write { $0.move(p - o) } }
    }
    public mutating func lineTo(_ p: Point2D) {
        let o = origin
        if isDense { small(p - o) { $0.line($1, $2) } } else { write { $0.line(p - o) } }
    }
    public mutating func quadTo(control: Point2D, to: Point2D) {
        let o = origin, c = control - o
        if isDense { small(to - o) { $0.quad($1, SIMD2(c.x, c.y), $2) } } else { write { $0.quad(c, to - o) } }
    }
    public mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) {
        let o = origin, a = c1 - o, b = c2 - o
        if isDense { small(to - o) { $0.cubic($1, SIMD2(a.x, a.y), SIMD2(b.x, b.y), $2) } } else { write { $0.cubic(a, b, to - o) } }
    }
    public mutating func close() { if isDense { small(start) { $0.line($1, $2) } } else { write { $0.close() } } }

    /// The coverage of everything drawn since `begin`.
    public mutating func finish(_ rule: FillRule = .nonZero) -> Mask {
        if current != start { close() }
        let n = rect.width &* rect.height
        // Quicker than `Array(repeating:count:)`, which looks up its type each time.
        var pixels: [UInt8] = []
        pixels.append(addingCapacity: n) { $0.append(repeating: 0, count: n) }
        if isDense { SmallShapeWriter.sum(&cells, into: &pixels, n, isEvenOdd: rule == .evenOdd) }
        else {
            var writer = MaskWriter(pixels.mutableSpan, rect.width)
            Self.sum(&changes, &touched, into: &writer, rect.width, rect.height, stride, words, isEvenOdd: rule == .evenOdd)
        }
        return Mask(rect: rect, pixels: pixels)
    }

    /// Like `finish`, but hands out the coverage piece by piece instead of keeping it. Only for rectangles of more than 4096 pixels.
    @inline(__always)
    mutating func finish<S: CoverageSink & ~Copyable & ~Escapable>(_ rule: FillRule, into sink: inout S) {
        if current != start { close() }
        if rule == .nonZero { Self.sum(&changes, &touched, into: &sink, rect.width, rect.height, stride, words, isEvenOdd: false) }
        else { Self.sum(&changes, &touched, into: &sink, rect.width, rect.height, stride, words, isEvenOdd: true) }
    }
    /// Like `finish`, but puts the coverage into memory that is used again. After it are at least eight more bytes. Only for rectangles of up to 4096 pixels that everything is inside of.
    mutating func finish(_ rule: FillRule, into pixels: inout [UInt8]) {
        if current != start { close() }
        let n = rect.width &* rect.height
        if pixels.count < n &+ 8 { pixels.append(contentsOf: repeatElement(0, count: n &+ 8 &- pixels.count)) }
        SmallShapeWriter.sum(&cells, into: &pixels, n, isEvenOdd: rule == .evenOdd)
    }
    static func isSmall(_ r: PixelRect) -> Bool { r.width &* r.height <= 4096 }

    /// Turns eight changes into coverage and clears them.
    @inline(__always)
    private static func coverage(_ table: inout MutableRawSpan, _ at: Int, _ sum: inout Float, _ isEvenOdd: Bool) -> SIMD8<UInt8> {
        var v = table.bytes.load(fromByteOffset: at, as: SIMD8<Float>.self)
        table.storeBytes(of: SIMD8<Float>(repeating: 0), toByteOffset: at, as: SIMD8<Float>.self)
        v = v.runningSums + sum
        sum = v[7]
        // Rounding errors must not leave a haze over the rest of the row.
        if sum.magnitude < 1e-3 { sum = 0 }
        return covered(v, isEvenOdd)
    }

    /// What a winding number stands for.
    @inline(__always)
    static func covered(_ winding: SIMD8<Float>, _ isEvenOdd: Bool) -> SIMD8<UInt8> {
        var v = winding.replacing(with: -winding, where: winding .< 0)
        if isEvenOdd {
            v -= (v * 0.5).rounded(.down) * 2
            v.replace(with: 2 - v, where: v .> 1)
        } else { v.replace(with: 1, where: v .> 1) }
        return v.unitBytes
    }

    @inline(__always)
    private static func sum<S: CoverageSink & ~Copyable & ~Escapable>(_ changes: inout [Float], _ touched: inout [UInt64], into sink: inout S, _ w: Int, _ h: Int, _ stride: Int, _ words: Int, isEvenOdd: Bool) {
        var changes = changes.mutableSpan
        var table = changes.mutableBytes
        var touched = touched.mutableSpan
        for y in 0..<h {
            // Between the blocks that edges touch nothing changes.
            var sum: Float = 0, level: UInt8 = 0, from = 0
            let base = y &* stride
            for k in 0..<words {
                var bits = touched[y &* words &+ k]
                if bits == 0 { continue }
                touched[y &* words &+ k] = 0
                while bits != 0 {
                    let x = (k &<< 6 &+ bits.trailingZeroBitCount) &<< 3
                    bits &= bits &- 1
                    if level != 0, x > from { sink.run(from..<min(x, w), y, level) }
                    from = x &+ 8
                    let c = coverage(&table, (base &+ x) &* 4, &sum, isEvenOdd)
                    if x &+ 8 <= w { sink.block(x, y, c) } else if x < w { sink.block(x, y, c, first: w &- x) }
                    level = c[7]
                }
            }
            if level != 0, from < w { sink.run(from..<w, y, level) }
        }
    }
}

/// Takes coverage row by row, from the left.
protocol CoverageSink: ~Copyable, ~Escapable {
    @_lifetime(self: copy self) mutating func block(_ x: Int, _ y: Int, _ c: SIMD8<UInt8>)
    /// A block of which only the first `n` pixels are there.
    @_lifetime(self: copy self) mutating func block(_ x: Int, _ y: Int, _ c: SIMD8<UInt8>, first n: Int)
    /// Pixels that are all covered to the same degree.
    @_lifetime(self: copy self) mutating func run(_ x: Range<Int>, _ y: Int, _ level: UInt8)
}

private struct MaskWriter: ~Copyable, ~Escapable, CoverageSink {
    private var pixels: MutableSpan<UInt8>
    private let width: Int
    @_lifetime(copy pixels) init(_ pixels: consuming MutableSpan<UInt8>, _ width: Int) { self.pixels = pixels; self.width = width }
    @inline(__always) @_lifetime(self: copy self) mutating func block(_ x: Int, _ y: Int, _ c: SIMD8<UInt8>) { var bytes = pixels.mutableBytes; bytes.storeBytes(of: c, toByteOffset: y &* width &+ x, as: SIMD8<UInt8>.self) }
    @inline(__always) @_lifetime(self: copy self) mutating func block(_ x: Int, _ y: Int, _ c: SIMD8<UInt8>, first n: Int) {
        for i in 0..<n { pixels[y &* width &+ x &+ i] = c[i] }
    }
    @inline(__always) @_lifetime(self: copy self) mutating func run(_ x: Range<Int>, _ y: Int, _ level: UInt8) {
        var bytes = pixels.mutableBytes
        var part = bytes._mutatingExtracting(y &* width &+ x.lowerBound..<y &* width &+ x.upperBound)
        part.storeBytes(repeating: level, count: x.count, as: UInt8.self)
    }
}

/// Adds edges to the memory of a `CoverageBuilder`. Holding on to it for a whole path saves looking it up for each line.
private struct CoverageWriter: ~Copyable, ~Escapable, OutlineSink {
    private var changes: MutableSpan<Float>
    private var touched: MutableSpan<UInt64>
    private let rows: Int, stride: Int, words: Int
    private let size: Point2D
    private let isInside: Bool
    private let tolerance: Float
    var start: Point2D, current: Point2D
    /// Applied to what comes in as a sink.
    var transform = AffineTransform2D.identity

    @inline(__always) @_lifetime(copy changes, copy touched)
    init(_ changes: consuming MutableSpan<Float>, _ touched: consuming MutableSpan<UInt64>, _ rect: PixelRect, _ stride: Int, _ words: Int, _ start: Point2D, _ current: Point2D, _ isInside: Bool, _ tolerance: Float) {
        self.isInside = isInside; self.tolerance = tolerance
        self.changes = changes; self.touched = touched
        rows = rect.height; self.stride = stride; self.words = words
        size = Point2D(x: Float(rect.width), y: Float(rect.height))
        self.start = start; self.current = current
    }

    @inline(__always) @_lifetime(self: copy self) mutating func moveTo(_ p: Point2D) { move(transform.apply(p)) }
    @inline(__always) @_lifetime(self: copy self) mutating func lineTo(_ p: Point2D) { line(transform.apply(p)) }
    @inline(__always) @_lifetime(self: copy self) mutating func quadTo(control: Point2D, to: Point2D) { quad(transform.apply(control), transform.apply(to)) }
    @inline(__always) @_lifetime(self: copy self) mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) {
        cubic(transform.apply(c1), transform.apply(c2), transform.apply(to))
    }
    /// Goes on somewhere else without closing anything.
    @inline(__always) @_lifetime(self: copy self) mutating func jump(to p: Point2D) { start = p; current = p }
    @inline(__always) @_lifetime(self: copy self) mutating func move(_ p: Point2D) { close(); start = inside(p); current = start }
    @inline(__always) @_lifetime(self: copy self) mutating func line(_ p: Point2D) { let p = inside(p); piece(current, p, 0); current = p }
    @inline(__always) @_lifetime(self: copy self) mutating func close() { piece(current, start, 0); current = start }
    @inline(__always) @_lifetime(self: copy self) mutating func quad(_ c: Point2D, _ e: Point2D) {
        let s = current, e = inside(e)
        // The curve is this far from its line, times t (1 - t).
        let bend = s - c - c + e, far = bend.x * bend.x + bend.y * bend.y, limit = tolerance * 4
        // Between a line `v` and its curve is an area of `bend` x `v` / 6.
        if far <= limit * limit { piece(s, e, Self.bulge(bend, e - s)) }
        else {
            let n = far.isFinite ? max(2, min((far.squareRoot() / (limit)).squareRoot().rounded(.up), 256)) : 1
            // The second difference is constant, so each point follows from the one before.
            let h = 1 / n, a = bend * (h * h)
            // On average the curve is `a / 6` away from its lines, so with the corners moved by that much their areas are right.
            let shift = a * (1 / 6)
            var d = (c - s) * (2 * h) + a, p = s, last = s
            for _ in 1..<Self.whole(n) {
                p = p + d; d = d + a + a
                let q = inside(p - shift)
                piece(last, q, 0)
                last = q
            }
            piece(last, e, 0)
        }
        current = e
    }
    @inline(__always) @_lifetime(self: copy self) mutating func cubic(_ a: Point2D, _ b: Point2D, _ e: Point2D) {
        let s = current, e = inside(e), n = Flattener.steps(cubic: s, a, b, e, tolerance), h = 1 / Float(n)
        let first = (s - a - a + b) * (0.5 * h * h), last = (a - b - b + e) * (0.5 * h * h)
        if n == 1 { piece(s, e, Self.bulge((first + last) * 3, e - s)); current = e; return }
        var p = s, i = 1
        while i <= n {
            // A short piece is almost a quadratic curve; see there.
            let t = Float(i) * h, q = i == n ? e : inside(Flattener.point(s, a, b, e, t) - (first * (1 - t) + last * t))
            piece(p, q, 0)
            p = q; i &+= 1
        }
        current = e
    }

    /// The area between a curve and its line, `d`. It goes to one pixel, so that of long ones is left out.
    @inline(__always) private static func bulge(_ bend: Point2D, _ d: Point2D) -> Float {
        d.x.magnitude + d.y.magnitude < SmallShapeWriter.short ? (bend.y * d.x - bend.x * d.y) * (1 / 6) : 0
    }
    /// Rounding can move points out of the rectangle.
    @inline(__always) private func inside(_ p: Point2D) -> Point2D {
        if !isInside { return p }
        // What is not a number becomes 0.
        let v = SIMD2(p.x, p.y), high = SIMD2(size.x, size.y)
        let low = SIMD2<Float>(repeating: 0).replacing(with: v, where: v .>= 0), r = high.replacing(with: low, where: low .<= high)
        return Point2D(x: r.x, y: r.y)
    }

    /// A line that stands for a curve with an area of `extra` between them.
    @inline(__always) @_lifetime(self: copy self)
    private mutating func piece(_ a: Point2D, _ b: Point2D, _ extra: Float) {
        if isInside {
            let v = SIMD4(a.x, a.y, b.x, b.y)
            var cells = v.rounded(.down)
            // What lies on the bottom edge belongs to the last row.
            cells.replace(with: SIMD4(.infinity, size.y - 1, .infinity, size.y - 1), where: cells .> SIMD4(.infinity, size.y - 1, .infinity, size.y - 1))
            if cells.lowHalf == cells.highHalf {
                // Many are within one pixel.
                let d = b.y - a.y, right = d * ((a.x + b.x) * 0.5 - cells.x) + extra
                put(SIMD2(d - right, right), Self.whole(cells.y), Self.whole(cells.x))
                return
            }
            if a.y < b.y { edge(a, b, (b.x - a.x) / (b.y - a.y), 1) } else if a.y > b.y { edge(b, a, (b.x - a.x) / (b.y - a.y), -1) }
            if extra != 0 { bulge(a, b, extra) }
        } else {
            segment(a, b)
            if extra != 0, extra.isFinite { bulge(a, b, extra) }
        }
    }
    /// Adds the area between a curve and its line to the pixel that is in the middle.
    @inline(__always) @_lifetime(self: copy self)
    private mutating func bulge(_ a: Point2D, _ b: Point2D, _ extra: Float) {
        let x = (a.x + b.x) * 0.5, y = (a.y + b.y) * 0.5
        guard x >= 0, x < size.x, y >= 0, y < size.y else { return }
        put(SIMD2(-extra, extra), Self.whole(y.rounded(.down)), Self.whole(x.rounded(.down)))
    }
    @inline(__always) @_lifetime(self: copy self)
    private mutating func put(_ v: SIMD2<Float>, _ row: Int, _ column: Int) {
        add(v, row &* stride &+ column)
        touch(row, column &>> 3)
        if column & 7 == 7 { touch(row, (column &+ 1) &>> 3) }
    }

    /// A small whole number as an integer, without the checks that converting has.
    @inline(__always) private static func whole(_ v: Float) -> Int { Int(truncatingIfNeeded: (v + 8_388_608).bitPattern & 0x7F_FFFF) }
    /// One by one: the last edge has often just written one of the two, and reading both at once would have to wait for that.
    @inline(__always) @_lifetime(self: copy self) private mutating func add(_ v: SIMD2<Float>, _ i: Int) {
        changes[i] += v.x
        changes[i &+ 1] += v.y
    }
    @inline(__always) @_lifetime(self: copy self) private mutating func touch(_ row: Int, _ block: Int) {
        touched[row &* words &+ block &>> 6] |= 1 &<< UInt64(block & 63)
    }

    @_lifetime(self: copy self)
    private mutating func segment(_ a: Point2D, _ b: Point2D) {
        if a.y == b.y || !(a.x + a.y + b.x + b.y).isFinite { return }
        let sign: Float = a.y < b.y ? 1 : -1
        var p = a.y < b.y ? a : b, q = a.y < b.y ? b : a
        if q.y <= 0 || p.y >= size.y { return }
        let slope = (q.x - p.x) / (q.y - p.y)
        if p.y < 0 { p.x -= p.y * slope; p.y = 0 }
        if q.y > size.y { q.x += (size.y - q.y) * slope; q.y = size.y }
        // What is left of the rectangle counts as being on its edge, and what is right of it changes nothing.
        let w = size.x
        if p.x >= w, q.x >= w { return }
        if p.x <= 0, q.x <= 0 { edge(Point2D(x: 0, y: p.y), Point2D(x: 0, y: q.y), 0, sign); return }
        if min(p.x, q.x) < 0 || max(p.x, q.x) > w {
            let inverse = 1 / slope
            var cuts = SIMD2<Float>(p.y + (0 - p.x) * inverse, p.y + (w - p.x) * inverse)
            if cuts.x > cuts.y { cuts = SIMD2(cuts.y, cuts.x) }
            var from = p
            for y in [cuts.x, cuts.y, q.y] where y > from.y {
                let end = min(y, q.y)
                let to = Point2D(x: end == q.y ? q.x : p.x + (end - p.y) * slope, y: end)
                let middle = (from.x + to.x) * 0.5
                if middle <= 0 { edge(Point2D(x: 0, y: from.y), Point2D(x: 0, y: to.y), 0, sign) }
                else if middle < w {
                    edge(Point2D(x: min(max(from.x, 0), w), y: from.y), Point2D(x: min(max(to.x, 0), w), y: to.y), slope, sign)
                }
                from = to
            }
            return
        }
        edge(p, q, slope, sign)
    }

    /// An edge that is inside the rectangle and goes down.
    @inline(__always) @_lifetime(self: copy self)
    private mutating func edge(_ p: Point2D, _ q: Point2D, _ slope: Float, _ sign: Float) {
        let w = size.x
        var x = p.x, y = p.y
        var row = Self.whole(y.rounded(.down))
        while y < q.y, row < rows {
            let bottom = min(Float(row &+ 1), q.y), dy = bottom - y
            let next = bottom == q.y ? q.x : min(max(x + slope * dy, 0), w)
            let d = sign * dy, base = row &* stride
            let x0 = min(x, next), x1 = max(x, next)
            let left = x0.rounded(.down), first = Self.whole(left)
            if x1 <= left + 1 {
                // Within one column.
                let right = d * ((x0 + x1) * 0.5 - left)
                put(SIMD2(d - right, right), row, first)
            } else {
                let last = Self.whole(x1.rounded(.up))
                let s = 1 / (x1 - x0), f0 = 1 - (x0 - left), f1 = x1 - Float(last &- 1)
                let a = 0.5 * s * f0 * f0, z = 0.5 * s * f1 * f1
                if last == first &+ 2 { add(SIMD2(d * a, d * (1 - a - z)), base &+ first); changes[base &+ last] += d * z }
                else {
                    changes[base &+ first] += d * a
                    let b = s * (f0 + 0.5)
                    changes[base &+ first &+ 1] += d * (b - a)
                    var i = first &+ 2
                    while i < last &- 1 { changes[base &+ i] += d * s; i &+= 1 }
                    changes[base &+ last &- 1] += d * (1 - (b + Float(last &- first &- 3) * s) - z)
                    changes[base &+ last] += d * z
                }
                var b = first &>> 3
                while b <= last &>> 3 { touch(row, b); b &+= 1 }
            }
            x = next; y = bottom; row &+= 1
        }
    }
}
