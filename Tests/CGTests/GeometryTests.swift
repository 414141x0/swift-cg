import CG
import Testing

/// The pieces of a path as text, with rounded numbers.
func text(_ p: CGPath) -> String {
    var out: [String] = []
    p.applyWithBlock { e in
        let (letter, n) = switch e.pointee.type { case .moveToPoint: ("M", 1); case .addLineToPoint: ("L", 1); case .addQuadCurveToPoint: ("Q", 2); case .addCurveToPoint: ("C", 3); case .closeSubpath: ("Z", 0) }
        func number(_ v: CGFloat) -> String { let r = (v * 100).rounded() / 100; return r == r.rounded() ? "\(Int(r))" : "\(r)" }
        out.append(letter + (0..<n).map { "\(number(e.pointee.points[$0].x)),\(number(e.pointee.points[$0].y))" }.joined(separator: " "))
    }
    return out.joined(separator: " ")
}

@Suite struct GeometryTests {
    let box = CGRect(x: 0, y: 0, width: 10, height: 10)

    @Test func rectangles() {
        let turned = CGRect(x: 5, y: 5, width: -3, height: -4)
        #expect(turned.standardized == CGRect(x: 2, y: 1, width: 3, height: 4) && turned == turned.standardized && turned.width == 3 && turned.insetBy(dx: 1, dy: 1) == CGRect(x: 3, y: 2, width: 1, height: 2))
        #expect(Set([turned, turned.standardized]).count == 1)
        // They touch, but have nothing in common.
        let next = CGRect(x: 10, y: 0, width: 5, height: 10)
        #expect(box.intersection(next) == CGRect(x: 10, y: 0, width: 0, height: 10) && !box.intersects(next) && box.intersection(next.offsetBy(dx: 1, dy: 0)).isNull)
        #expect(box.insetBy(dx: 5, dy: 0).size.width == 0 && box.insetBy(dx: 6, dy: 0).isNull && CGRect.null.offsetBy(dx: 1, dy: 1).isNull)
        #expect(box.union(CGRect(x: 20, y: 20, width: 0, height: 0)) == CGRect(x: 0, y: 0, width: 20, height: 20) && box.union(.null) == box)
        #expect(!box.contains(CGPoint(x: 10, y: 5)) && box.contains(CGPoint.zero) && box.contains(CGRect(x: 10, y: 10, width: 0, height: 0)) && box.contains(.null) && !CGRect.null.contains(box))
        #expect(CGRect(x: 0.2, y: -0.2, width: 1, height: 1).integral == CGRect(x: 0, y: -1, width: 2, height: 2))
        #expect(box.divided(atDistance: 3, from: .maxXEdge) == (CGRect(x: 7, y: 0, width: 3, height: 10), CGRect(x: 0, y: 0, width: 7, height: 10)))
        #expect(box.divided(atDistance: 30, from: .minYEdge) == (box, CGRect(x: 0, y: 10, width: 10, height: 0)))
        #expect(CGRect.infinite.applying(CGAffineTransform(scaleX: 2, y: 2)).isInfinite && CGRect.null.isNull && CGRect.null.isEmpty)
    }

    @Test func transforms() {
        let t = CGAffineTransform.identity.translatedBy(x: 1, y: 2).scaledBy(x: 2, y: 3).rotated(by: 0.5)
        for (a, b) in [(t.a, 1.7551651237807455), (t.b, 1.438276615812609), (t.c, -0.958851077208406), (t.d, 2.6327476856711183), (t.tx, 1), (t.ty, 2)] { #expect((a - b).magnitude < 1e-14) }
        #expect((CGAffineTransform(rotationAngle: .pi / 2).a - 6.123233995736766e-17).magnitude < 1e-30)
        let back = t.concatenating(t.inverted())
        #expect((back.a - 1).magnitude < 1e-14 && back.b.magnitude < 1e-14 && back.tx.magnitude < 1e-14)
        // There is no way back from a line.
        let flat = CGAffineTransform(a: 0, b: 0, c: 0, d: 0, tx: 3, ty: 4)
        #expect(flat.inverted() == flat)
        #expect(box.applying(CGAffineTransform(rotationAngle: .pi / 2)).integral.width >= 10)
    }

    @Test func paths() {
        #expect(text(CGPath(rect: CGRect(x: 1, y: 2, width: 3, height: 4), transform: nil)) == "M1,2 L4,2 L4,6 L1,6 Z")
        #expect(text(CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 10, height: 20), transform: nil)) == "M10,10 C10,15.52 7.76,20 5,20 C2.24,20 0,15.52 0,10 C0,4.48 2.24,0 5,0 C7.76,0 10,4.48 10,10 Z")
        #expect(text(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 10, height: 20), cornerWidth: 2, cornerHeight: 3, transform: nil))
            == "M10,10 L10,17 C10,18.66 9.1,20 8,20 L2,20 C0.9,20 0,18.66 0,17 L0,3 C0,1.34 0.9,0 2,0 L8,0 C9.1,0 10,1.34 10,3 Z")
        let p = CGMutablePath()
        p.addLine(to: .zero)
        #expect(p.isEmpty && p.boundingBox.isNull && p.currentPoint == .zero)
        p.move(to: .zero); p.move(to: CGPoint(x: 1, y: 1)); p.addLine(to: CGPoint(x: 5, y: 1)); p.closeSubpath(); p.closeSubpath()
        #expect(p.currentPoint == CGPoint(x: 1, y: 1) && p.boundingBox == CGRect(x: 1, y: 1, width: 4, height: 0))
        p.addLine(to: CGPoint(x: 9, y: 9))
        #expect(text(p) == "M1,1 L5,1 Z L9,9")
        #expect(p.mutableCopy() == p && p.copy(using: CGAffineTransform(translationX: 1, y: 0)) != p)
        var r = CGRect.zero
        #expect(CGPath(rect: box, transform: nil).isRect(&r) && r == box && !p.isRect(nil))
    }

    @Test func arcs() {
        func arc(_ s: CGFloat, _ e: CGFloat, _ clockwise: Bool) -> String { let p = CGMutablePath(); p.addArc(center: .zero, radius: 10, startAngle: s, endAngle: e, clockwise: clockwise); return text(p) }
        #expect(arc(0, 1, false) == "M10,0 C10,3.4 8.27,6.58 5.4,8.41")
        #expect(arc(0, 1, true) == "M10,0 C10,-5.52 5.52,-10 0,-10 C-5.52,-10 -10,-5.52 -10,0 C-10,5.52 -5.52,10 0,10 C1.92,10 3.79,9.45 5.4,8.41")
        #expect(arc(0, 2 * .pi, true) == "M10,0 C10,-5.52 5.52,-10 0,-10 C-5.52,-10 -10,-5.52 -10,0 C-10,5.52 -5.52,10 0,10 C5.52,10 10,5.52 10,0")
        #expect(arc(0, 7, false).hasSuffix("C5.52,-10 10,-5.52 10,0 C10,2.42 9.13,4.75 7.54,6.57") && arc(0, 7, true).hasSuffix("0,10 C2.89,10 5.64,8.75 7.54,6.57"))
        #expect(arc(1, 1, false) == "M5.4,8.41")
        let p = CGMutablePath()
        p.move(to: .zero); p.addArc(tangent1End: CGPoint(x: 10, y: 0), tangent2End: CGPoint(x: 10, y: 10), radius: 4)
        #expect(text(p) == "M0,0 L6,0 C8.21,0 10,1.79 10,4")
        p.addArc(tangent1End: CGPoint(x: 10, y: 10), tangent2End: CGPoint(x: 10, y: 20), radius: 4)
        #expect(text(p).hasSuffix("L10,10"))
    }

    @Test func inside() {
        let p = CGPath(ellipseIn: box, transform: nil), ring = CGMutablePath()
        #expect(p.contains(CGPoint(x: 5, y: 5)) && !p.contains(CGPoint(x: 1, y: 1)) && CGPath(rect: box, transform: nil).contains(CGPoint(x: 10, y: 5)))
        ring.addPath(p); ring.addEllipse(in: box.insetBy(dx: 3, dy: 3))
        #expect(ring.contains(CGPoint(x: 5, y: 5)) && !ring.contains(CGPoint(x: 5, y: 5), using: .evenOdd) && ring.contains(CGPoint(x: 1, y: 5), using: .evenOdd))
        // Curves don't reach their control points.
        let q = CGMutablePath()
        q.move(to: .zero); q.addQuadCurve(to: CGPoint(x: 10, y: 0), control: CGPoint(x: 5, y: 10))
        #expect(q.boundingBox.height == 10 && q.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 10, height: 5))
        let c = CGMutablePath()
        c.move(to: .zero); c.addCurve(to: CGPoint(x: 10, y: 0), control1: CGPoint(x: 0, y: 8), control2: CGPoint(x: 10, y: 8))
        #expect(c.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 10, height: 6))
    }

    @Test func strokes() {
        let p = CGMutablePath()
        p.move(to: .zero); p.addLine(to: CGPoint(x: 10, y: 0)); p.addLine(to: CGPoint(x: 10, y: 10))
        func pen(_ cap: CGLineCap, _ join: CGLineJoin, limit: CGFloat = 10) -> CGPath { p.copy(strokingWithWidth: 2, lineCap: cap, lineJoin: join, miterLimit: limit) }
        #expect(pen(.butt, .miter).boundingBoxOfPath == CGRect(x: 0, y: -1, width: 11, height: 11) && pen(.square, .miter).boundingBoxOfPath == CGRect(x: -1, y: -1, width: 12, height: 12))
        let corner = CGPoint(x: 10.9, y: -0.9), near = CGPoint(x: 10.6, y: -0.6)
        #expect(pen(.butt, .miter).contains(corner) && !pen(.butt, .round).contains(corner) && pen(.butt, .round).contains(near) && !pen(.butt, .bevel).contains(near) && !pen(.butt, .miter, limit: 1).contains(near))
        #expect(pen(.butt, .miter).contains(CGPoint(x: 5, y: 0.5)) && !pen(.butt, .miter).contains(CGPoint(x: 5, y: 2)))
        #expect(text(p.copy(dashingWithPhase: 1, lengths: [3, 2])) == "M0,0 L2,0 M4,0 L7,0 M9,0 L10,0 L10,2 M10,4 L10,7 M10,9 L10,10")
        // A pen that is wider than the curve is tight leaves no holes.
        let loop = CGPath(ellipseIn: CGRect(x: -2, y: -2, width: 4, height: 4), transform: nil).copy(strokingWithWidth: 10, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        for i in 0..<60 { #expect(loop.contains(CGPoint(x: CGFloat(i) * 0.1, y: 0.3))) }
    }

    @Test func `a transform can be taken apart`() {
        let t = CGAffineTransform(a: 2, b: 0.5, c: -0.7, d: 1.5, tx: 3, ty: 4), p = t.decomposed()
        #expect([p.scale.width - 2.0615528128088303, p.scale.height - 1.624988687743431, p.horizontalShear + 0.19402985074626863, p.rotation - 0.24497866312686414].allSatisfy { $0.magnitude < 1e-9 })
        for t in [t, CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0), CGAffineTransform(a: -2, b: 0, c: 0, d: 1, tx: 5, ty: 0)] {
            let u = CGAffineTransform(t.decomposed())
            #expect([t.a - u.a, t.b - u.b, t.c - u.c, t.d - u.d, t.tx - u.tx, t.ty - u.ty].allSatisfy { $0.magnitude < 1e-9 })
        }
    }
}
