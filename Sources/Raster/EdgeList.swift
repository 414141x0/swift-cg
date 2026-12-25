// Raster/EdgeList.swift
// Outlines as the rasterizer likes them best.


/// Where the edges of a glyph are among the records of `RecentEdges`, counted from the glyph's first one. All edges go down on the screen: those that went up are turned around and count negatively.
///
/// First come upright lines (x, top, sign, bottom), then lines (x, top, x, bottom), first those that went down and then the others. Then come curves, two records each: start and end like for lines;
/// from the start to the control point, the root of how bent the curve is, and the sign. The most bent curves come first, so at each size there is one place up to which they must be cut.
/// Level lines cover nothing and are left out.
public struct EdgeList: BitwiseCopyable, Sendable {
    var first: Int32 = 0, count: Int32 = 0
    /// Where upright lines, lines that went down and all lines end.
    var stems = 0, falling = 0, lines = 0
    /// The box around all points, in font units.
    var low = SIMD2<Float>.zero, high = SIMD2<Float>.zero

    public var range: Range<Int> { Int(first)..<Int(first) &+ Int(count) }

    /// The pixels it touches. The transform must be upright and turn y around.
    public func rect(_ t: AffineTransform2D) -> PixelRect {
        if count == 0 { return .zero }
        let a = low.x * t.xx + t.dx, b = high.x * t.xx + t.dx, top = high.y * t.yy + t.dy, bottom = low.y * t.yy + t.dy
        guard (a + b + top + bottom).isFinite else { return .zero }
        return PixelRect(around: Rect2D(minX: min(a, b), minY: top, maxX: max(a, b), maxY: bottom))
    }
}

/// The glyphs that were drawn last. Text needs few glyphs, but at several sizes and at several places between the pixels, and preparing an outline takes longer than drawing it small.
public struct RecentEdges: Sendable {
    public init() {}
    private struct Entry: BitwiseCopyable, Sendable { var glyph = UInt32.max, edges = EdgeList() }
    static var slots: Int { 1024 }
    /// Half a megabyte. Only as much as is needed gets allocated.
    static var room: Int { 32_768 }
    public private(set) var records: [SIMD4<Float>] = []
    private var entries: [Entry] = []
    private var sorter = EdgeSorter()
    /// Which of its four places a glyph gets if all are taken.
    private var turn = 0

    @inline(__always)
    public func find(_ glyph: UInt32) -> EdgeList? {
        if entries.isEmpty { return nil }
        for k in 0..<4 { let i = (Int(glyph) &+ k) & (Self.slots &- 1); if entries[i].glyph == glyph { return entries[i].edges } }
        return nil
    }

    /// Prepares an outline and keeps it, unless it is huge.
    public mutating func add(_ glyph: UInt32, _ outline: Span<OutlinePoint>) -> EdgeList? {
        if outline.count > Self.room / 32 { return nil }
        sorter.begin(outline)
        let n = sorter.stems.count &+ sorter.falling.count &+ sorter.rising.count &+ sorter.curves.count &* 2
        if records.count &+ n > Self.room || entries.isEmpty {
            records.removeAll(keepingCapacity: true)
            entries = [Entry](repeating: Entry(), count: Self.slots)
        }
        var e = EdgeList(first: Int32(records.count), count: Int32(n))
        records.append(contentsOf: sorter.stems); e.stems = sorter.stems.count
        records.append(contentsOf: sorter.falling); e.falling = e.stems &+ sorter.falling.count
        records.append(contentsOf: sorter.rising); e.lines = e.falling &+ sorter.rising.count
        for c in sorter.curves { records.append(c.ends); records.append(c.shape) }
        e.low = sorter.low; e.high = sorter.high
        turn = (turn &+ 1) & 3
        var place = (Int(glyph) &+ turn) & (Self.slots &- 1)
        for k in 0..<4 { let i = (Int(glyph) &+ k) & (Self.slots &- 1); if entries[i].glyph == .max { place = i; break } }
        entries[place] = Entry(glyph: glyph, edges: e)
        return e
    }
}

/// Sorts the edges of an outline by kind.
private struct EdgeSorter: OutlineSink, Sendable {
    struct Curve: BitwiseCopyable, Sendable { var ends: SIMD4<Float>, shape: SIMD4<Float> }
    private(set) var stems: [SIMD4<Float>] = [], falling: [SIMD4<Float>] = [], rising: [SIMD4<Float>] = [], curves: [Curve] = []
    private(set) var low = SIMD2<Float>.zero, high = SIMD2<Float>.zero
    private var start = Point2D.zero, current = Point2D.zero

    mutating func begin(_ outline: Span<OutlinePoint>) {
        stems.removeAll(keepingCapacity: true); falling.removeAll(keepingCapacity: true); rising.removeAll(keepingCapacity: true); curves.removeAll(keepingCapacity: true)
        start = .zero; current = .zero
        low = SIMD2(repeating: .infinity); high = -low
        for i in outline.indices {
            let p = SIMD2(outline[i].x, outline[i].y)
            low.replace(with: p, where: p .< low); high.replace(with: p, where: p .> high)
        }
        OutlinePoint.trace(outline, into: &self)
        close()
        curves.sort { $0.shape.z > $1.shape.z }
    }

    // Font units have y pointing up, so edges with falling y go down on the screen.
    mutating func moveTo(_ p: Point2D) { close(); start = p; current = p }
    mutating func close() { if current != start { lineTo(start) } }
    mutating func lineTo(_ p: Point2D) {
        let a = current, b = p, isDown = a.y > b.y
        current = p
        if a.y == b.y { return }
        if a.x == b.x { stems.append(SIMD4(a.x, max(a.y, b.y), isDown ? 1 : -1, min(a.y, b.y))) }
        else if isDown { falling.append(SIMD4(a.x, a.y, b.x, b.y)) } else { rising.append(SIMD4(b.x, b.y, a.x, a.y)) }
    }
    mutating func quadTo(control c: Point2D, to: Point2D) {
        let isDown = current.y >= to.y, a = isDown ? current : to, b = isDown ? to : current
        current = to
        let bend = a - c - c + b, far = (bend.x * bend.x + bend.y * bend.y).squareRoot()
        curves.append(Curve(ends: SIMD4(a.x, a.y, b.x, b.y), shape: SIMD4(c.x - a.x, c.y - a.y, far.squareRoot(), isDown ? 1 : -1)))
    }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { lineTo(to) }
}
