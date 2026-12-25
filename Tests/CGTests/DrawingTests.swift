import CG
import Testing

private func context(_ w: Int, _ h: Int = 1, _ info: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue, _ space: String = CGColorSpace.sRGB) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: space)!, bitmapInfo: info)!
}
extension CGContext {
    /// The four numbers of a pixel, counted from the top left.
    fileprivate func pixel(_ x: Int, _ y: Int = 0) -> [Int] { let i = y * bytesPerRow + x * 4; return data![i..<i + 4].map { Int($0) } }
    fileprivate func alphas(_ y: Int = 0) -> [Int] { (0..<width).map { pixel($0, y)[3] } }
}
private func near(_ a: [Int], _ b: [Int], _ slack: Int = 1) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= slack } }
private func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

@Suite struct DrawingTests {
    @Test func colors() {
        let c = context(8)
        let all: [(CGColor, [Int])] = [
            (CGColor(gray: 0.5, alpha: 1), [146, 146, 146, 255]), (CGColor(genericGrayGamma2_2Gray: 0.5, alpha: 1), [128, 128, 128, 255]), (CGColor(red: 0.5, green: 0.25, blue: 0.75, alpha: 1), [147, 90, 203, 255]),
            (CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [0.5, 0.25, 0.75, 1])!, [137, 59, 198, 255]),
            (CGColor(colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!, components: [0.5, 0.25, 0.75, 1])!, [188, 137, 225, 255]), (srgb(0.5, 0.25, 0.75, 0.5), [64, 32, 96, 128]),
        ]
        for (i, (color, pixel)) in all.enumerated() {
            c.setFillColor(color); c.fill(CGRect(x: i, y: 0, width: 1, height: 1))
            #expect(near(c.pixel(i), pixel), "\(i): \(c.pixel(i))")
        }
        c.setFillColor(red: 0.5, green: 0.25, blue: 0.75, alpha: 0.5); c.fill(CGRect(x: 7, y: 0, width: 1, height: 1))
        #expect(c.pixel(7) == [64, 32, 96, 128])
        let color = srgb(0.5, 0.25, 0.75).converted(to: CGColorSpace(name: CGColorSpace.displayP3)!, intent: .defaultIntent, options: nil)!.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)!
        #expect(zip(color.components!, [0.5, 0.25, 0.75, 1]).allSatisfy { ($0 - $1).magnitude < 1e-4 })
        #expect(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [1, 1, 1]) == nil && CGColor.white.numberOfComponents == 2 && CGColor.black.copy(alpha: 0.5)!.alpha == 0.5)
    }

    /// Over (0.8, 0.4, 0.2) with an opacity of 0.6 goes (0.3, 0.7, 0.9) with 0.7.
    @Test func blendModes() {
        let all = [[90, 143, 170, 225], [84, 98, 93, 225], [150, 156, 172, 225], [135, 128, 113, 225], [90, 111, 95, 225], [144, 143, 170, 225], [181, 210, 225, 225], [93, 83, 86, 225], [137, 121, 109, 225], [110, 137, 164, 225],
                   [111, 100, 148, 225], [124, 126, 153, 225], [80, 132, 160, 225], [145, 111, 96, 225], [79, 132, 160, 225], [155, 122, 107, 225], [0, 0, 0, 0], [54, 125, 161, 179], [32, 75, 97, 107], [22, 50, 64, 72],
                   [69, 93, 106, 153], [144, 111, 95, 225], [86, 43, 22, 107], [36, 18, 9, 46], [107, 93, 86, 179], [58, 68, 74, 117], [99, 109, 115, 255], [176, 186, 192, 255]]
        for (i, pixel) in all.enumerated() {
            let c = context(1)
            c.setFillColor(srgb(0.8, 0.4, 0.2, 0.6)); c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            c.setBlendMode(CGBlendMode(rawValue: Int32(i))!)
            c.setFillColor(srgb(0.3, 0.7, 0.9, 0.7)); c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(near(c.pixel(0), pixel, 2), "\(i): \(c.pixel(0)) instead of \(pixel)")
        }
    }

    @Test func edges() {
        // Whole and half pixels, wherever they are, through each of the ways to fill.
        for width in [20, 100] {
            for isPath in [false, true] {
                let c = context(width, 80)
                let r = CGRect(x: 2.5, y: 1, width: CGFloat(width) - 5, height: 70.5)
                if isPath { c.addRect(r); c.fillPath() } else { c.fill(r) }
                #expect(near(c.alphas(40), [0, 0, 128] + [Int](repeating: 255, count: width - 6) + [128, 0, 0]))
                #expect(near([c.pixel(10, 8)[3], c.pixel(10, 9)[3], c.pixel(2, 8)[3], c.pixel(10, 78)[3], c.pixel(10, 79)[3]], [128, 255, 64, 255, 0]))
            }
        }
        // The area of a circle, which is mostly made of edges.
        for size in [12, 90] {
            let c = context(100, 100)
            c.fillEllipse(in: CGRect(x: 3.2, y: 4.7, width: CGFloat(size), height: CGFloat(size)))
            let area = (0..<100).flatMap { c.alphas($0) }.reduce(0, +)
            #expect((CGFloat(area) / 255 - .pi / 4 * CGFloat(size * size)).magnitude < 0.02 * CGFloat(size))
        }
        let c = context(10, 10)
        c.setShouldAntialias(false); c.fillEllipse(in: CGRect(x: 1, y: 1, width: 8, height: 8))
        #expect((0..<10).allSatisfy { c.alphas($0).allSatisfy { $0 == 0 || $0 == 255 } })
    }

    @Test func state() {
        let c = context(8, 8)
        #expect(c.ctm.isIdentity && c.boundingBoxOfClipPath == CGRect(x: 0, y: 0, width: 8, height: 8) && c.path == nil && c.boundingBoxOfPath.isNull)
        c.saveGState()
        c.clip(to: CGRect(x: 1.5, y: 1, width: 3, height: 3))
        #expect(c.boundingBoxOfClipPath == CGRect(x: 1.5, y: 1, width: 3, height: 3))
        c.translateBy(x: 1, y: 0); c.setAlpha(0.5)
        #expect(c.convertToDeviceSpace(CGPoint(x: 1, y: 1)) == CGPoint(x: 2, y: 7) && c.convertToUserSpace(CGPoint(x: 2, y: 7)) == CGPoint(x: 1, y: 1))
        c.clip(to: CGRect(x: 10, y: 10, width: 1, height: 1))
        #expect(c.boundingBoxOfClipPath.isNull)
        c.restoreGState(); c.restoreGState()
        #expect(c.ctm.isIdentity && c.boundingBoxOfClipPath.width == 8)
        // The path stays where it is when the coordinates change.
        c.move(to: CGPoint(x: 1, y: 1)); c.addLine(to: CGPoint(x: 2, y: 3)); c.scaleBy(x: 2, y: 2)
        #expect(c.boundingBoxOfPath == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 1) && c.currentPointOfPath == CGPoint(x: 1, y: 1.5))
        c.beginPath(); c.addRect(CGRect(x: 0, y: 0, width: 2, height: 2))
        #expect(c.pathContains(CGPoint(x: 1, y: 1), mode: .fill) && !c.pathContains(CGPoint(x: 1, y: 1), mode: .stroke) && c.pathContains(CGPoint(x: 2.2, y: 1), mode: .stroke))
        c.replacePathWithStrokedPath(); c.fillPath()
        #expect(c.isPathEmpty && c.pixel(2, 5)[3] == 0 && c.pixel(0, 5)[3] == 255 && c.pixel(4, 5)[3] == 255)
    }

    @Test func clips() {
        let c = context(20, 20)
        c.addEllipse(in: CGRect(x: 0, y: 0, width: 20, height: 20)); c.clip()
        c.clip(to: [CGRect(x: 0, y: 0, width: 10, height: 20), CGRect(x: 15, y: 0, width: 5, height: 20)])
        c.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        #expect(c.pixel(0, 0)[3] == 0 && c.pixel(5, 10)[3] == 255 && c.pixel(12, 10)[3] == 0 && c.pixel(16, 10)[3] == 255)
        let mask = context(2, 1, 0, CGColorSpace.linearGray)
        mask.setFillColor(gray: 1, alpha: 1); mask.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let d = context(8, 4)
        d.interpolationQuality = .none
        d.clip(to: CGRect(x: 0, y: 0, width: 8, height: 4), mask: mask.makeImage()!)
        d.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        #expect(d.alphas(2) == [255, 255, 255, 255, 0, 0, 0, 0])
        d.resetClip(); d.fill(CGRect(x: 6, y: 0, width: 2, height: 4))
        #expect(d.alphas(2) == [255, 255, 255, 255, 0, 0, 255, 255])
    }

    @Test func gradients() {
        let c = context(8), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let g = CGGradient(colorsSpace: space, colors: [srgb(1, 0, 0), srgb(0, 0, 1)], locations: [0.25, 0.75])!
        c.drawLinearGradient(g, start: CGPoint(x: 1, y: 0), end: CGPoint(x: 7, y: 0), options: [])
        #expect(c.alphas() == [0, 255, 255, 255, 255, 255, 255, 0] && near(c.pixel(3), [170, 0, 85, 255]) && c.pixel(2) == [255, 0, 0, 255])
        c.clear(CGRect(x: 0, y: 0, width: 8, height: 1))
        c.drawLinearGradient(g, start: CGPoint(x: 1, y: 0), end: CGPoint(x: 7, y: 0), options: .drawsAfterEndLocation)
        #expect(c.alphas() == [0, 255, 255, 255, 255, 255, 255, 255])
        let r = context(21, 21)
        r.drawRadialGradient(g, startCenter: CGPoint(x: 10.5, y: 10.5), startRadius: 0, endCenter: CGPoint(x: 10.5, y: 10.5), endRadius: 10, options: [])
        #expect(r.pixel(10, 10) == [255, 0, 0, 255] && r.pixel(10, 1) == [0, 0, 255, 255] && r.pixel(1, 1)[3] == 0 && near(r.pixel(10, 5), [128, 0, 128, 255]))
        // Counter-clockwise, from the right.
        CGContextDrawConicGradient(r, CGGradient(colorSpace: space, colorComponents: [1, 0, 0, 1, 0, 0, 1, 1], locations: nil, count: 2)!, CGPoint(x: 10.5, y: 10.5), 0)
        #expect(near(r.pixel(10, 0), [191, 0, 64, 255]) && near(r.pixel(0, 10), [128, 0, 128, 255]) && near(r.pixel(10, 20), [64, 0, 191, 255]))
    }

    @Test func pictures() {
        // Red on top, half of it blue at the bottom.
        let bytes: [UInt8] = [255, 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 255, 0, 0, 0, 0], space = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: 1), provider: CGDataProvider(data: bytes)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        let c = context(8, 8)
        c.draw(image, in: CGRect(x: 1, y: 1, width: 2, height: 2))
        #expect(c.pixel(1, 5) == [255, 0, 0, 255] && c.pixel(1, 6) == [0, 0, 255, 255] && c.pixel(2, 6)[3] == 0 && c.pixel(3, 5)[3] == 0)
        c.interpolationQuality = .none
        c.draw(image, in: CGRect(x: 4, y: 0, width: 4, height: 8))
        #expect(c.pixel(4, 0) == [255, 0, 0, 255] && c.pixel(5, 4) == [0, 0, 255, 255] && c.pixel(6, 4)[3] == 0)
        // Smaller, larger and turned pictures of one colour keep it everywhere.
        let gray = context(64, 64)
        gray.setFillColor(gray: 0.5, alpha: 1); gray.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        for size in [16, 21.5, 90] as [CGFloat] {
            let d = context(100, 100)
            d.draw(gray.makeImage()!, in: CGRect(x: 2, y: 2, width: size, height: size))
            #expect(near(d.pixel(10, 90), [128, 128, 128, 255]) && near(d.pixel(3, 97), [128, 128, 128, 255]))
            d.translateBy(x: 50, y: 0); d.rotate(by: 0.7); d.draw(gray.makeImage()!, in: CGRect(x: 0, y: 0, width: size, height: size))
            #expect(near(d.pixel(50, 90), [128, 128, 128, 255]))
        }
        #expect(image.cropping(to: CGRect(x: 0, y: 1, width: 1, height: 1))!.dataProvider!.data! == [0, 0, 255, 255] && image.cropping(to: CGRect(x: 5, y: 5, width: 1, height: 1)) == nil)
        let tiled = context(8, 8)
        tiled.interpolationQuality = .none; tiled.draw(image, in: CGRect(x: 1, y: 1, width: 2, height: 2), byTiling: true)
        #expect((0..<8).allSatisfy { tiled.pixel($0, 1) == [255, 0, 0, 255] } && tiled.alphas(0) == [0, 255, 0, 255, 0, 255, 0, 255])
    }

    @Test func layouts() {
        for (info, order) in [(UInt32(1), [0, 1, 2, 3]), (2, [3, 0, 1, 2]), (2 | 8192, [2, 1, 0, 3]), (6 | 8192, [2, 1, 0, 3]), (5, [0, 1, 2, 3])] {
            let c = context(4, 1, info)
            c.setFillColor(srgb(1, 0.5, 0, 1)); c.fill(CGRect(x: 0, y: 0, width: 4, height: 1))
            let colors = [255, 128, 0, 255]
            #expect(c.pixel(1) == order.map { colors[$0] } && c.bytesPerRow == 32)
            // There and back.
            let d = context(4)
            d.draw(c.makeImage()!, in: CGRect(x: 0, y: 0, width: 4, height: 1))
            #expect(d.pixel(3) == colors)
        }
        let gray = context(5, 5, 0, CGColorSpace.genericGrayGamma2_2)
        gray.setFillColor(srgb(1, 1, 1)); gray.fill(CGRect(x: 0, y: 0, width: 2, height: 5))
        #expect(gray.data![0..<5] == [255, 255, 0, 0, 0] && gray.bitsPerPixel == 8)
        for info in [0, 3, 4] as [UInt32] { #expect(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) == nil) }
    }

    @Test func layers() {
        let c = context(4)
        c.setAlpha(0.5); c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.setFillColor(srgb(1, 0, 0)); c.fill(CGRect(x: 0, y: 0, width: 3, height: 1)); c.setFillColor(srgb(0, 0, 1)); c.fill(CGRect(x: 1, y: 0, width: 2, height: 1))
        c.endTransparencyLayer()
        #expect(near(c.pixel(0), [128, 0, 0, 128]) && near(c.pixel(1), [0, 0, 128, 128]) && c.pixel(3)[3] == 0)
        c.fill(CGRect(x: 3, y: 0, width: 1, height: 1))
        #expect(near(c.pixel(3), [0, 0, 0, 128]))
        c.beginTransparencyLayer(in: CGRect(x: 3, y: 0, width: 1, height: 1), auxiliaryInfo: nil); c.setBlendMode(.copy); c.fill(CGRect(x: 0, y: 0, width: 4, height: 1)); c.endTransparencyLayer()
        #expect(near(c.pixel(0), [128, 0, 0, 128]) && near(c.pixel(3), [0, 0, 0, 192]) && c.boundingBoxOfClipPath.width == 4)
    }

    /// Whatever numbers come in, nothing goes wrong.
    @Test func nonsense() {
        let c = context(64, 64)
        for v in [CGFloat.nan, .infinity, -.infinity, 1e300, -1e300, 1e-300, 0, -5] {
            c.saveGState()
            c.setLineWidth(v); c.setLineDash(phase: v, lengths: [v, 1]); c.setAlpha(v)
            c.fill(CGRect(x: v, y: 0, width: 10, height: v)); c.stroke(CGRect(x: 1, y: v, width: 10, height: 10)); c.fillEllipse(in: CGRect(x: 0, y: 0, width: v, height: 9))
            c.move(to: .zero); c.addLine(to: CGPoint(x: v, y: 3)); c.addCurve(to: CGPoint(x: 3, y: v), control1: CGPoint(x: v, y: v), control2: .zero); c.addArc(center: .zero, radius: v, startAngle: 0, endAngle: v, clockwise: true)
            c.drawPath(using: .fillStroke)
            c.concatenate(CGAffineTransform(a: v, b: 1, c: 0, d: 1, tx: 0, ty: v)); c.clip(to: CGRect(x: 0, y: 0, width: 5, height: 5)); c.fill(CGRect(x: 0, y: 0, width: 5, height: 5))
            c.draw(c.makeImage()!, in: CGRect(x: 0, y: v, width: 5, height: 5))
            c.drawRadialGradient(CGGradient(colorsSpace: nil, colors: [.white, .black], locations: [v, 1])!, startCenter: .zero, startRadius: v, endCenter: CGPoint(x: 5, y: 5), endRadius: 4, options: .drawsAfterEndLocation)
            c.restoreGState()
        }
    }

    @Test func fonts() {
        #expect(CGFont(CGDataProvider(data: [])!) == nil && CGFont(CGDataProvider(data: [0, 1, 0, 0, 255, 255])!) == nil)
    }
}
