// The same source is compiled twice: with Apple's Core Graphics, and with this package.
#if APPLE
import CoreGraphics
import Foundation
#else
import CG
#endif

public struct Scene: Sendable {
    public let name: String, draw: @Sendable (CGContext) -> Void
    init(_ name: String, _ draw: @escaping @Sendable (CGContext) -> Void) { self.name = name; self.draw = draw }
}
/// A kind of pixels.
public enum Kind: String, CaseIterable, Sendable {
    case bytes, blueFirst, words, halves, floats, gray

    var values: (bits: Int, info: UInt32, space: CFString) {
        switch self {
        case .bytes: (8, 1, CGColorSpace.sRGB)
        case .blueFirst: (8, 2 | 0x2000, CGColorSpace.displayP3)
        case .words: (16, 1 | 0x1000, CGColorSpace.sRGB)
        case .halves: (16, 1 | 0x100 | 0x1000, CGColorSpace.extendedLinearDisplayP3)
        case .floats: (32, 1 | 0x100 | 0x2000, CGColorSpace.extendedSRGB)
        case .gray: (8, 0, CGColorSpace.genericGrayGamma2_2)
        }
    }
    /// The bytes of a picture with 120 by 90 pixels.
    public func bytes(_ scene: Scene) -> [UInt8] {
        let v = values, c = CGContext(data: nil, width: 120, height: 90, bitsPerComponent: v.bits, bytesPerRow: 0, space: CGColorSpace(name: v.space)!, bitmapInfo: v.info)!
        // Nothing depends on what is there before.
        c.setFillColor(rgb(1, 1, 1)); c.fill(CGRect(x: 0, y: 0, width: 120, height: 90)); c.setFillColor(rgb(0, 0, 0))
        scene.draw(c)
        let row = 120 * v.bits / 8 * (self == .gray ? 1 : 4), all = content(c.makeImage()!)
        return (0..<90).flatMap { y in all[y * c.bytesPerRow..<y * c.bytesPerRow + row] }
    }
}

// What isn't the same: Apple's functions for C take pointers.
#if APPLE
private func content(_ i: CGImage) -> [UInt8] { [UInt8](i.dataProvider!.data! as Data) }
private func provider(_ b: [UInt8]) -> CGDataProvider { CGDataProvider(data: Data(b) as CFData)! }
private final class Box<T> { let value: T; init(_ v: T) { value = v } }
private func pattern(_ b: CGRect, _ m: CGAffineTransform, _ x: CGFloat, _ y: CGFloat, _ t: CGPatternTiling, _ isColored: Bool, _ draw: @escaping @Sendable (CGContext) -> Void) -> CGPattern {
    var f = CGPatternCallbacks(version: 0, drawPattern: { Unmanaged<Box<@Sendable (CGContext) -> Void>>.fromOpaque($0!).takeUnretainedValue().value($1) }, releaseInfo: nil)
    return CGPattern(info: Unmanaged.passRetained(Box(draw)).toOpaque(), bounds: b, matrix: m, xStep: x, yStep: y, tiling: t, isColored: isColored, callbacks: &f)!
}
/// From red to blue through green, and nearly invisible in the middle.
private func function() -> CGFunction {
    var f = CGFunctionCallbacks(version: 0, evaluate: { _, i, o in let v = rainbow(i[0]); for k in 0..<4 { o[k] = v[k] } }, releaseInfo: nil)
    return CGFunction(info: nil, domainDimension: 1, domain: [0, 1], rangeDimension: 4, range: [0, 1, 0, 1, 0, 1, 0, 1], callbacks: &f)!
}
private func fill(_ c: CGContext, _ p: CGPattern, _ v: [CGFloat]) { c.setFillPattern(p, colorComponents: v) }
private func stroke(_ c: CGContext, _ p: CGPattern, _ v: [CGFloat]) { c.setStrokePattern(p, colorComponents: v) }
#else
typealias CFString = String
private func content(_ i: CGImage) -> [UInt8] { i.dataProvider!.data! }
private func provider(_ b: [UInt8]) -> CGDataProvider { CGDataProvider(data: b)! }
private func pattern(_ b: CGRect, _ m: CGAffineTransform, _ x: CGFloat, _ y: CGFloat, _ t: CGPatternTiling, _ isColored: Bool, _ draw: @escaping @Sendable (CGContext) -> Void) -> CGPattern {
    CGPattern(bounds: b, matrix: m, xStep: x, yStep: y, tiling: t, isColored: isColored, draw: draw)!
}
private func function() -> CGFunction { CGFunction(domain: [0...1], range: [0...1, 0...1, 0...1, 0...1]) { rainbow($0[0]) }! }
private func fill(_ c: CGContext, _ p: CGPattern, _ v: [CGFloat]) { c.setFillPattern(p, colorComponents: v) }
private func stroke(_ c: CGContext, _ p: CGPattern, _ v: [CGFloat]) { c.setStrokePattern(p, colorComponents: v) }
#endif
private func rainbow(_ t: CGFloat) -> [CGFloat] { [max(0, 1 - 2 * t), 1 - abs(2 * t - 1), max(0, 2 * t - 1), 0.2 + 0.8 * abs(2 * t - 1)] }

private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
private let red = rgb(0.9, 0.2, 0.15), blue = rgb(0.1, 0.35, 0.9), green = rgb(0.1, 0.7, 0.35, 0.6), space = CGColorSpace(name: CGColorSpace.sRGB)!
private func star(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat) {
    for (i, p) in [(80, 0), (130, 150), (0, 55), (160, 55), (30, 150)].enumerated() {
        let q = CGPoint(x: x + CGFloat(p.0) * s, y: y + CGFloat(p.1) * s)
        if i == 0 { c.move(to: q) } else { c.addLine(to: q) }
    }
    c.closePath()
}
/// 24 by 16 pixels of each kind.
private func image(_ kind: Kind) -> CGImage {
    let v = kind.values, c = CGContext(data: nil, width: 24, height: 16, bitsPerComponent: v.bits, bytesPerRow: 0, space: CGColorSpace(name: v.space)!, bitmapInfo: v.info)!
    for y in 0..<4 { for x in 0..<6 { c.setFillColor(rgb(CGFloat(x) / 5, CGFloat(y) / 3, 0.5, x == 2 ? 0.5 : 1)); c.fill(CGRect(x: x * 4, y: y * 4, width: 4, height: 4)) } }
    return c.makeImage()!
}
private func shape(turned: Bool = false) -> CGImage {
    CGImage(maskWidth: 16, height: 8, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: 2, provider: provider([0xF0, 0x0F, 0xF0, 0x0F, 0xCC, 0xCC, 0xCC, 0xCC, 0xAA, 0xAA, 0x55, 0x55, 0xFF, 0x00, 0x00, 0xFF]), decode: turned ? [1, 0] : nil, shouldInterpolate: false)!
}
private func ramp(_ w: Int = 16, _ h: Int = 1) -> CGImage {
    CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider((0..<w * h).map { UInt8($0 % w * 255 / (w - 1)) }), decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}
private let dots: @Sendable (CGContext) -> Void = { c in c.setFillColor(red); c.fill(CGRect(x: 0, y: 0, width: 6, height: 4)); c.setFillColor(blue); c.fill(CGRect(x: 3, y: 4, width: 6, height: 5)) }

public let scenes: [Scene] = [
    Scene("shapes") { c in
        c.setFillColor(red); star(c, 10, 5, 0.4); c.fillPath(using: .evenOdd)
        c.setFillColor(green); c.fillEllipse(in: CGRect(x: 40, y: 20, width: 60, height: 50)); c.setStrokeColor(blue); c.setLineWidth(5); c.stroke(CGRect(x: 60, y: 30, width: 50, height: 50))
    },
    Scene("shadow, soft") { c in c.setShadow(offset: CGSize(width: 5, height: -7), blur: 12, color: rgb(0, 0, 0, 0.8)); c.setFillColor(red); c.fill(CGRect(x: 20, y: 25, width: 60, height: 40)) },
    Scene("shadow, sharp and coloured") { c in c.setShadow(offset: CGSize(width: 9, height: 6), blur: 0, color: rgb(0, 0.3, 1, 0.5)); c.setAlpha(0.5); c.setFillColor(red); star(c, 10, 5, 0.4); c.fillPath() },
    Scene("shadow, a little soft") { c in c.setShadow(offset: CGSize(width: 0, height: -3), blur: 3); c.setFillColor(blue); c.fillEllipse(in: CGRect(x: 20, y: 20, width: 60, height: 50)) },
    Scene("shadow, scaled and turned") { c in c.translateBy(x: 60, y: 40); c.rotate(by: 0.5); c.scaleBy(x: 2, y: 1); c.setShadow(offset: CGSize(width: 8, height: 0), blur: 8, color: red); c.setFillColor(blue); c.fill(CGRect(x: -15, y: -12, width: 30, height: 24)) },
    Scene("shadow, clipped") { c in c.clip(to: CGRect(x: 50, y: 10, width: 60, height: 60)); c.setShadow(offset: CGSize(width: 30, height: 0), blur: 10, color: blue); c.setFillColor(red); c.fill(CGRect(x: 10, y: 20, width: 30, height: 40)) },
    Scene("shadow, each by itself") { c in c.setShadow(offset: CGSize(width: 6, height: 6), blur: 6, color: rgb(0, 0, 0)); c.setFillColor(red); c.fill(CGRect(x: 20, y: 20, width: 40, height: 40)); c.setFillColor(green); c.fill(CGRect(x: 40, y: 30, width: 40, height: 40)) },
    Scene("shadow, of a layer") { c in
        c.setShadow(offset: CGSize(width: 6, height: 6), blur: 6, color: rgb(0, 0, 0)); c.setAlpha(0.7); c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.setFillColor(red); c.fill(CGRect(x: 20, y: 20, width: 40, height: 40)); c.setFillColor(blue); c.fill(CGRect(x: 40, y: 30, width: 40, height: 40)); c.endTransparencyLayer()
    },
    Scene("shadow, strokes") { c in c.setShadow(offset: CGSize(width: 4, height: -4), blur: 4, color: blue); c.setStrokeColor(red); c.setLineWidth(4); star(c, 20, 10, 0.4); c.strokePath() },
    Scene("shadow, taken away") { c in c.setShadow(offset: CGSize(width: 4, height: -4), blur: 4, color: blue); c.setShadow(offset: .zero, blur: 0, color: nil); c.setFillColor(red); c.fill(CGRect(x: 20, y: 20, width: 40, height: 40)) },
    Scene("shadow, of a picture") { c in c.setShadow(offset: CGSize(width: 6, height: -6), blur: 5, color: rgb(0, 0, 0)); c.draw(image(.bytes), in: CGRect(x: 20, y: 20, width: 72, height: 48)) },
    Scene("pattern") { c in c.setFillColorSpace(CGColorSpace(patternBaseSpace: nil)!); fill(c, pattern(CGRect(x: 0, y: 0, width: 9, height: 9), .identity, 9, 9, .constantSpacing, true, dots), [1]); c.fillEllipse(in: CGRect(x: 10, y: 10, width: 90, height: 70)) },
    Scene("pattern, moved, half") { c in c.setPatternPhase(CGSize(width: 4, height: 3)); c.setFillColorSpace(CGColorSpace(patternBaseSpace: nil)!); fill(c, pattern(CGRect(x: 0, y: 0, width: 9, height: 9), .identity, 12, 10, .noDistortion, true, dots), [0.5]); c.fill(CGRect(x: 10, y: 10, width: 90, height: 70)) },
    Scene("pattern, scaled") { c in c.setFillColorSpace(CGColorSpace(patternBaseSpace: nil)!); fill(c, pattern(CGRect(x: 0, y: 0, width: 9, height: 9), CGAffineTransform(scaleX: 2, y: 3), 9, 9, .noDistortion, true, dots), [1]); c.fill(CGRect(x: 10, y: 10, width: 90, height: 70)) },
    Scene("pattern, not moved by what is drawn") { c in c.translateBy(x: 13, y: 5); c.setFillColorSpace(CGColorSpace(patternBaseSpace: nil)!); fill(c, pattern(CGRect(x: 0, y: 0, width: 9, height: 9), .identity, 9, 9, .noDistortion, true, dots), [1]); c.fill(CGRect(x: 0, y: 0, width: 90, height: 70)) },
    Scene("pattern, without colours") { c in
        c.setFillColorSpace(CGColorSpace(patternBaseSpace: space)!); fill(c, pattern(CGRect(x: 0, y: 0, width: 8, height: 8), .identity, 8, 8, .noDistortion, false) { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 8)) }, [0.1, 0.35, 0.9, 0.7])
        c.fill(CGRect(x: 10, y: 10, width: 90, height: 70))
    },
    Scene("pattern, stroked") { c in c.setStrokeColorSpace(CGColorSpace(patternBaseSpace: nil)!); stroke(c, pattern(CGRect(x: 0, y: 0, width: 9, height: 9), .identity, 9, 9, .noDistortion, true, dots), [1]); c.setLineWidth(12); c.strokeEllipse(in: CGRect(x: 15, y: 15, width: 90, height: 60)) },
    Scene("pattern with a shadow") { c in
        c.setShadow(offset: CGSize(width: 5, height: 5), blur: 4, color: rgb(0, 0, 0)); c.setFillColorSpace(CGColorSpace(patternBaseSpace: nil)!)
        fill(c, pattern(CGRect(x: 0, y: 0, width: 9, height: 9), .identity, 9, 9, .noDistortion, true, dots), [1]); c.fill(CGRect(x: 20, y: 20, width: 60, height: 40))
    },
    Scene("pattern as a colour") { c in c.setFillColor(CGColor(patternSpace: CGColorSpace(patternBaseSpace: nil)!, pattern: pattern(CGRect(x: 0, y: 0, width: 9, height: 9), .identity, 9, 9, .noDistortion, true, dots), components: [1])!); c.fill(CGRect(x: 10, y: 10, width: 90, height: 70)) },
    Scene("shading along a line") { c in c.drawShading(CGShading(axialSpace: space, start: CGPoint(x: 20, y: 10), end: CGPoint(x: 90, y: 60), function: function(), extendStart: true, extendEnd: false)!) },
    Scene("shading between circles") { c in c.drawShading(CGShading(radialSpace: space, start: CGPoint(x: 50, y: 40), startRadius: 5, end: CGPoint(x: 65, y: 45), endRadius: 40, function: function(), extendStart: false, extendEnd: true)!) },
    Scene("gradients") { c in
        let g = CGGradient(colorsSpace: space, colors: [red, rgb(1, 1, 0, 0.3), blue] as [CGColor] as CFArrayLike, locations: [0, 0.3, 1])!
        c.saveGState(); c.clip(to: CGRect(x: 0, y: 0, width: 60, height: 90)); c.drawLinearGradient(g, start: CGPoint(x: 5, y: 5), end: CGPoint(x: 50, y: 70), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]); c.restoreGState()
        c.drawRadialGradient(g, startCenter: CGPoint(x: 90, y: 45), startRadius: 0, endCenter: CGPoint(x: 90, y: 45), endRadius: 28, options: [])
    },
    Scene("pictures of each kind") { c in for (i, k) in Kind.allCases.enumerated() { c.draw(image(k), in: CGRect(x: 4 + i % 3 * 38, y: 6 + i / 3 * 40, width: 24, height: 16)) } },
    Scene("picture, larger") { c in c.draw(image(.bytes), in: CGRect(x: 10, y: 10, width: 96, height: 64)) },
    Scene("picture, larger, without smoothing") { c in c.interpolationQuality = .none; c.draw(image(.halves), in: CGRect(x: 10, y: 10, width: 96, height: 64)) },
    Scene("masks as shapes") { c in c.interpolationQuality = .none; c.setFillColor(red); c.draw(shape(), in: CGRect(x: 10, y: 10, width: 64, height: 32)); c.setFillColor(green); c.draw(shape(turned: true), in: CGRect(x: 40, y: 45, width: 64, height: 32)) },
    Scene("masked picture") { c in c.interpolationQuality = .none; c.draw(image(.bytes).masking(ramp(24, 16))!, in: CGRect(x: 10, y: 10, width: 72, height: 48)) },
    Scene("clipped by a grey picture") { c in c.clip(to: CGRect(x: 10, y: 10, width: 96, height: 60), mask: ramp()); c.setFillColor(red); c.fill(CGRect(x: 0, y: 0, width: 120, height: 90)) },
    Scene("clipped by a mask") { c in c.interpolationQuality = .none; c.clip(to: CGRect(x: 10, y: 10, width: 96, height: 64), mask: shape()); c.setFillColor(blue); c.fill(CGRect(x: 0, y: 0, width: 120, height: 90)) },
    Scene("layers") { c in
        let l = CGLayer(c, size: CGSize(width: 30, height: 20), auxiliaryInfo: nil)!, d = l.context!
        d.setFillColor(red); d.fillEllipse(in: CGRect(x: 0, y: 0, width: 30, height: 20)); d.setFillColor(green); d.fill(CGRect(x: 10, y: 0, width: 10, height: 20))
        c.draw(l, at: CGPoint(x: 5, y: 5)); c.setAlpha(0.5); c.draw(l, at: CGPoint(x: 45, y: 30)); c.draw(l, in: CGRect(x: 80, y: 50, width: 30, height: 20))
    },
    Scene("ways to blend") { c in
        c.setFillColor(rgb(0.8, 0.4, 0.2)); c.fill(CGRect(x: 0, y: 0, width: 120, height: 45))
        // Apple makes white brighter than it is with number 13, the saturation.
        for i in 0..<28 where i != 13 { c.setBlendMode(CGBlendMode(rawValue: Int32(i))!); c.setFillColor(rgb(0.3, 0.7, 0.9, 0.7)); c.fill(CGRect(x: 2 + i * 4, y: 10, width: 3, height: 70)) }
    },
    Scene("ways to blend, layers") { c in
        c.setFillColor(rgb(0.8, 0.4, 0.2)); c.fill(CGRect(x: 0, y: 0, width: 120, height: 45))
        for (i, m) in [CGBlendMode.multiply, .screen, .difference, .plusLighter, .luminosity].enumerated() {
            c.saveGState(); c.setBlendMode(m); c.setAlpha(0.8); c.beginTransparencyLayer(auxiliaryInfo: nil)
            c.setFillColor(blue); c.fill(CGRect(x: 4 + i * 23, y: 10, width: 15, height: 60)); c.setFillColor(green); c.fill(CGRect(x: 8 + i * 23, y: 30, width: 15, height: 30)); c.endTransparencyLayer(); c.restoreGState()
        }
    },
    Scene("other colours") { c in
        c.setFillColorSpace(CGColorSpace(name: CGColorSpace.displayP3)!); c.setFillColor([1, 0.2, 0.1, 1] as [CGFloat]); c.fill(CGRect(x: 0, y: 0, width: 20, height: 90))
        for (i, n) in [CGColorSpace.adobeRGB1998, CGColorSpace.itur_2020, CGColorSpace.linearSRGB, CGColorSpace.rommrgb].enumerated() { c.setFillColor(CGColor(colorSpace: CGColorSpace(name: n)!, components: [0.3, 0.6, 0.4, 1])!); c.fill(CGRect(x: 25 + 22 * i, y: 0, width: 20, height: 90)) }
    },
]
#if APPLE
private typealias CFArrayLike = CFArray
#else
private typealias CFArrayLike = [CGColor]
#endif

/// Colours of all spaces in some of them.
public func colors() -> [(name: String, values: [Double])] {
    let to = [("sRGB", CGColorSpace.sRGB), ("linear", CGColorSpace.extendedLinearSRGB), ("P3", CGColorSpace.displayP3), ("gray", CGColorSpace.genericGrayGamma2_2), ("Lab", CGColorSpace.genericLab), ("XYZ", CGColorSpace.genericXYZ), ("Adobe", CGColorSpace.adobeRGB1998)]
    let from = [("sRGB", CGColorSpace.sRGB), ("extended", CGColorSpace.extendedSRGB), ("P3", CGColorSpace.displayP3), ("2020", CGColorSpace.itur_2020), ("709", CGColorSpace.itur_709),
                ("video", CGColorSpace.coreMedia709), ("cinema", CGColorSpace.dcip3), ("Adobe", CGColorSpace.adobeRGB1998), ("ROMM", CGColorSpace.rommrgb), ("ACEScg", CGColorSpace.acescgLinear), ("linear", CGColorSpace.genericRGBLinear)]
    var out: [(String, [Double])] = []
    for (n, s) in from { for v in [[0.5, 0.25, 0.75, 1], [0.05, 0.9, 0.3, 0.5], [1, 1, 1, 1]] as [[CGFloat]] {
        let c = CGColor(colorSpace: CGColorSpace(name: s)!, components: v)!
        for (m, t) in to { out.append(("\(n) \(v) in \(m)", c.converted(to: CGColorSpace(name: t)!, intent: .defaultIntent, options: nil)!.components!.map { Double($0) })) }
    } }
    return out
}
