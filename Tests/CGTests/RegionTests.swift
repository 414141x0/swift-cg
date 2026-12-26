import Apple
import CG
import Testing

#if canImport(CoreGraphics)
extension Outline {
    var path: CGPath {
        let p = CGMutablePath()
        func at(_ v: [Double], _ i: Int) -> CGPoint { CGPoint(x: v[i * 2], y: v[i * 2 + 1]) }
        for (c, v) in pieces {
            switch c {
            case "M": p.move(to: at(v, 0))
            case "L": p.addLine(to: at(v, 0))
            case "Q": p.addQuadCurve(to: at(v, 1), control: at(v, 0))
            case "C": p.addCurve(to: at(v, 2), control1: at(v, 0), control2: at(v, 1))
            default: p.closeSubpath()
            }
        }
        return p
    }
    init(_ p: CGPath) {
        self.init()
        p.applyWithBlock { e in
            func n(_ k: Int) -> [Double] { (0..<k).flatMap { [Double(e.points[$0].x), Double(e.points[$0].y)] } }
            switch e.type {
            case .moveToPoint: pieces.append(("M", n(1)))
            case .addLineToPoint: pieces.append(("L", n(1)))
            case .addQuadCurveToPoint: pieces.append(("Q", n(2)))
            case .addCurveToPoint: pieces.append(("C", n(3)))
            case .closeSubpath: pieces.append(("Z", []))
            }
        }
    }
    /// Lines and curves at random, on a coarse grid if they are to touch each other often.
    init(parts: Int, isCoarse: Bool, _ g: inout some RandomNumberGenerator) {
        self.init()
        func v(_ n: Int) -> [Double] { (0..<n * 2).map { _ in isCoarse ? Double(Int.random(in: 0...6, using: &g)) * 16 : .random(in: 0...96, using: &g) } }
        for _ in 0..<parts {
            pieces.append(("M", v(1)))
            for _ in 0..<Int.random(in: 2...6, using: &g) {
                switch Int.random(in: 0..<4, using: &g) { case 0: pieces.append(("Q", v(2))); case 1: pieces.append(("C", v(3))); default: pieces.append(("L", v(1))) }
            }
            if Bool.random(using: &g) { pieces.append(("Z", [])) }
        }
    }
}
struct Numbers: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state &+= 0x9E37_79B9_7F4A_7C15; var z = state; z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB; return z ^ z >> 31 }
}
/// How many pixels, of about 100 by 100, differ by more than a little.
func difference(_ a: CGPath, _ b: CGPath, isLine: Bool = false) -> Int {
    func drawn(_ p: CGPath) -> [UInt8] {
        let c = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: 1)!
        c.translateBy(x: 2, y: 2); c.addPath(p)
        if isLine { c.setLineWidth(1); c.strokePath() } else { c.fillPath(using: .evenOdd) }
        return c.data!
    }
    let p = drawn(a), q = drawn(b)
    return stride(from: 3, to: p.count, by: 4).count { abs(Int(p[$0]) - Int(q[$0])) > 24 }
}

/// Which of 400 by 400 points are inside.
func inside(_ p: CGPath, _ r: CGPathFillRule) -> [Bool] {
    let c = CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 1600, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: 1)!
    c.setShouldAntialias(false); c.scaleBy(x: 4, y: 4); c.translateBy(x: 2, y: 2); c.addPath(p); c.fillPath(using: r)
    let d = c.data!
    return stride(from: 3, to: d.count, by: 4).map { d[$0] > 0 }
}
/// Points that differ and have neighbours that do too, so that edges that are a little off don't count.
func wrong(_ a: [Bool], _ b: [Bool]) -> Int {
    var n = 0
    for y in 1..<399 { for x in 1..<399 where a[y * 400 + x] != b[y * 400 + x] {
        if [-401, -400, -399, -1, 1, 399, 400, 401].allSatisfy({ a[y * 400 + x + $0] != b[y * 400 + x + $0] }) { n += 1 }
    } }
    return n
}

@Suite struct RegionTests {
    @Test(arguments: ["union", "intersection", "subtracting", "difference", "normalized"])
    func right(_ op: String) {
        var g = Numbers(state: 7), ours = 0, theirs = 0
        for i in 0..<60 {
            let isCoarse = i % 2 == 0, evenOdd = i % 4 < 2, r: CGPathFillRule = evenOdd ? .evenOdd : .winding
            let a = Outline(parts: 1 + i % 3, isCoarse: isCoarse, &g), b = Outline(parts: 1 + i % 2, isCoarse: isCoarse, &g), p = a.path, q = b.path
            let s = inside(p, r), t = inside(q, r)
            let (path, truth): (CGPath, [Bool]) = switch op {
            case "union": (p.union(q, using: r), zip(s, t).map { $0 || $1 })
            case "intersection": (p.intersection(q, using: r), zip(s, t).map { $0 && $1 })
            case "subtracting": (p.subtracting(q, using: r), zip(s, t).map { $0 && !$1 })
            case "difference": (p.symmetricDifference(q, using: r), zip(s, t).map { $0 != $1 })
            default: (p.normalized(using: r), s)
            }
            let n = max(wrong(inside(path, .winding), truth), wrong(inside(path, .evenOdd), truth))
            if n > 0 { ours += 1; print("ours", op, i, n, evenOdd, a.pieces, b.pieces) }
            if wrong(inside(Apple.combined(op, a, b, evenOdd: evenOdd).path, .evenOdd), truth) > 0 { theirs += 1 }
        }
        print(op, "ours wrong", ours, "theirs", theirs)
        #expect(ours == 0)
    }

    @Test func lines() {
        let box = CGPath(rect: CGRect(x: 10, y: 10, width: 20, height: 20), transform: nil)
        func line(_ p: [(CGFloat, CGFloat)], isClosed: Bool = false) -> CGPath { let m = CGMutablePath(); m.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) }); if isClosed { m.closeSubpath() }; return m }
        #expect(text(line([(0, 20), (40, 20)]).lineIntersection(box)) == "M10,20 L30,20" && text(line([(0, 20), (40, 20)]).lineSubtracting(box)) == "M0,20 L10,20 M30,20 L40,20")
        #expect(text(line([(0, 20), (20, 20), (20, 40)], isClosed: true).lineIntersection(box)) == "M10,20 L20,20 L20,30")
        #expect(text(line([(0, 20), (20, 20), (20, 40)], isClosed: true).lineSubtracting(box)) == "M20,30 L20,40 L0,20 L10,20")
        #expect(line([(0, 10), (40, 10)]).lineIntersection(box).isEmpty && text(line([(0, 0), (5, 0), (5, 5)], isClosed: true).lineSubtracting(box)) == "M0,0 L5,0 L5,5 Z")
        #expect(text(line([(0, 15), (40, 25), (40, 15), (0, 25)]).lineIntersection(box)) == "M10,17.5 L30,22.5 M30,17.5 L10,22.5")
    }

    @Test func shapes() {
        let box = CGRect(x: 0, y: 0, width: 10, height: 10), a = CGPath(rect: box, transform: nil)
        // Boxes next to each other become one, with nothing left of the edge between them.
        #expect(text(a.union(CGPath(rect: box.offsetBy(dx: 10, dy: 0), transform: nil))).filter { $0 == "L" }.count == 3)
        #expect(a.subtracting(a).isEmpty && a.intersection(CGPath(rect: box.offsetBy(dx: 10, dy: 0), transform: nil)).isEmpty && !a.intersects(CGPath(rect: box.offsetBy(dx: 10, dy: 0), transform: nil)) && a.intersects(CGPath(rect: box.offsetBy(dx: 9.99, dy: 0), transform: nil)))
        // Two circles meet where they should, and stay circles.
        let c = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 200, height: 200), transform: nil), both = c.intersection(CGPath(ellipseIn: CGRect(x: 100, y: 0, width: 200, height: 200), transform: nil))
        #expect((both.boundingBoxOfPath.height - 173.205).magnitude < 0.05 && !text(both).contains("L"))
        let ring = CGMutablePath(); ring.addRect(CGRect(x: 0, y: 0, width: 30, height: 30)); ring.addRect(CGRect(x: 40, y: 0, width: 5, height: 5)); ring.addPath(CGPath(rect: CGRect(x: 10, y: 10, width: 10, height: 10), transform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 30, ty: 0)))
        let parts = ring.componentsSeparated()
        #expect(parts.count == 2 && parts.map { text($0).filter { $0 == "M" }.count }.sorted() == [1, 2])
        #expect(CGPath(ellipseIn: box, transform: nil).flattened(threshold: 0.1).boundingBox == box)
    }
}
#endif
