// The same drawings with Apple's framework, to compare with. This is the only file that knows it.
#if canImport(CoreGraphics)
public import CoreGraphics

/// A shape as a list of letters and numbers: M, L, Q, C and Z.
public struct Outline { public var pieces: [(Character, [Double])] = []; public init() {} }

public enum Apple {
    public static func path(_ o: Outline) -> CoreGraphics.CGPath {
        let p = CoreGraphics.CGMutablePath()
        func at(_ v: [Double], _ i: Int) -> CoreFoundation.CGPoint { .init(x: v[i * 2], y: v[i * 2 + 1]) }
        for (c, v) in o.pieces {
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
    public static func outline(_ p: CoreGraphics.CGPath) -> Outline {
        var o = Outline()
        p.applyWithBlock { e in
            let q = e.pointee.points
            func n(_ k: Int) -> [Double] { (0..<k).flatMap { [Double(q[$0].x), Double(q[$0].y)] } }
            switch e.pointee.type {
            case .moveToPoint: o.pieces.append(("M", n(1)))
            case .addLineToPoint: o.pieces.append(("L", n(1)))
            case .addQuadCurveToPoint: o.pieces.append(("Q", n(2)))
            case .addCurveToPoint: o.pieces.append(("C", n(3)))
            default: o.pieces.append(("Z", []))
            }
        }
        return o
    }
    public static func combined(_ op: String, _ a: Outline, _ b: Outline, evenOdd: Bool) -> Outline {
        let p = path(a), q = path(b), r: CoreGraphics.CGPathFillRule = evenOdd ? .evenOdd : .winding
        let out: CoreGraphics.CGPath = switch op {
        case "union": p.union(q, using: r)
        case "intersection": p.intersection(q, using: r)
        case "subtracting": p.subtracting(q, using: r)
        case "difference": p.symmetricDifference(q, using: r)
        case "lineIntersection": p.lineIntersection(q, using: r)
        case "lineSubtracting": p.lineSubtracting(q, using: r)
        default: p.normalized(using: r)
        }
        return outline(out)
    }
    public static func parts(_ a: Outline) -> Int { path(a).componentsSeparated(using: .winding).count }
}
#endif
