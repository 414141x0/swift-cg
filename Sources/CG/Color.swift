// CG/Color.swift
// Colours, what their numbers mean, and gradients between them.

import Raster

public enum CGColorSpaceModel: Int32, Sendable { case unknown = -1, monochrome, rgb, cmyk, lab, deviceN, indexed, pattern, XYZ }
public enum CGColorRenderingIntent: Int32, Sendable { case defaultIntent, absoluteColorimetric, relativeColorimetric, perceptual, saturation }

public final class CGColorSpace: Sendable {
    public static let sRGB = "kCGColorSpaceSRGB", linearSRGB = "kCGColorSpaceLinearSRGB", displayP3 = "kCGColorSpaceDisplayP3"
    public static let genericRGBLinear = "kCGColorSpaceGenericRGBLinear", genericGrayGamma2_2 = "kCGColorSpaceGenericGrayGamma2_2", linearGray = "kCGColorSpaceLinearGray"
    public static let genericCMYK = "kCGColorSpaceGenericCMYK"

    enum Curve: UInt8, Sendable { case sRGB, linear, gamma1_8, gamma2_2 }
    enum Primaries: UInt8, Sendable { case sRGB, displayP3, generic }
    let curve: Curve, primaries: Primaries
    public let name: String?
    public let model: CGColorSpaceModel
    public var numberOfComponents: Int { model == .monochrome ? 1 : model == .cmyk ? 4 : 3 }

    init(_ name: String?, _ model: CGColorSpaceModel, _ curve: Curve, _ primaries: Primaries = .sRGB) { self.name = name; self.model = model; self.curve = curve; self.primaries = primaries }

    static let srgb = CGColorSpace(sRGB, .rgb, .sRGB), p3 = CGColorSpace(displayP3, .rgb, .sRGB, .displayP3), linear = CGColorSpace(linearSRGB, .rgb, .linear)
    static let gray = CGColorSpace(genericGrayGamma2_2, .monochrome, .gamma2_2), oldGray = CGColorSpace(nil, .monochrome, .gamma1_8), flatGray = CGColorSpace(linearGray, .monochrome, .linear)
    static let generic = CGColorSpace("kCGColorSpaceGenericRGB", .rgb, .gamma1_8, .generic), flatGeneric = CGColorSpace(genericRGBLinear, .rgb, .linear, .generic)
    static let cmyk = CGColorSpace(genericCMYK, .cmyk, .sRGB)
    static let deviceRGB = CGColorSpace("kCGColorSpaceDeviceRGB", .rgb, .sRGB), deviceGray = CGColorSpace("kCGColorSpaceDeviceGray", .monochrome, .gamma2_2)
    static let deviceCMYK = CGColorSpace("kCGColorSpaceDeviceCMYK", .cmyk, .sRGB)

    /// One of the spaces that have a name. `nil` for others.
    public convenience init?(name: String) {
        for s in [Self.srgb, Self.p3, Self.linear, Self.gray, Self.flatGray, Self.flatGeneric, Self.cmyk, Self.generic, Self.deviceRGB, Self.deviceGray, Self.deviceCMYK] where s.name == name {
            self.init(s.name, s.model, s.curve, s.primaries)
            return
        }
        return nil
    }

    /// Whether numbers mean the same in both.
    func matches(_ o: CGColorSpace) -> Bool { self === o || model == o.model && curve == o.curve && primaries == o.primaries }

    // MARK: Conversions

    private func decoded(_ v: Double) -> Double {
        switch curve {
        case .linear: v
        case .sRGB: v <= 0.04045 ? v / 12.92 : Trigonometry.power((v + 0.055) / 1.055, 2.4)
        case .gamma1_8: Trigonometry.power(v, 1.8007813)
        case .gamma2_2: Trigonometry.power(v, 2.2)
        }
    }
    private func encoded(_ v: Double) -> Double {
        let v = min(max(v, 0), 1)
        return switch curve {
        case .linear: v
        case .sRGB: v <= 0.0031308 ? v * 12.92 : 1.055 * Trigonometry.power(v, 1 / 2.4) - 0.055
        case .gamma1_8: Trigonometry.power(v, 1 / 1.8007813)
        case .gamma2_2: Trigonometry.power(v, 1 / 2.2)
        }
    }
    /// The XYZ values of red, green and blue under D50.
    private var columns: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        switch primaries {
        case .sRGB: (SIMD3(0.43607, 0.22249, 0.01392), SIMD3(0.38515, 0.71687, 0.09708), SIMD3(0.14307, 0.06061, 0.71410))
        case .displayP3: (SIMD3(0.51512, 0.24120, -0.00105), SIMD3(0.29198, 0.69225, 0.04189), SIMD3(0.15710, 0.06657, 0.78407))
        case .generic: (SIMD3(0.45430, 0.24191, 0.01489), SIMD3(0.35335, 0.67363, 0.09064), SIMD3(0.15665, 0.08446, 0.71957))
        }
    }
    /// The same colour in another space. `c` has no opacity.
    func convert(_ c: [CGFloat], to o: CGColorSpace) -> [CGFloat] {
        if matches(o) { return c }
        if model == .cmyk { return Self.srgb.convert([(1 - c[0]) * (1 - c[3]), (1 - c[1]) * (1 - c[3]), (1 - c[2]) * (1 - c[3])], to: o) }
        if o.model == .cmyk {
            let v = convert(c, to: Self.srgb), k = 1 - max(v[0], v[1], v[2])
            return k >= 1 ? [0, 0, 0, 1] : [1 - v[0] / (1 - k), 1 - v[1] / (1 - k), 1 - v[2] / (1 - k), k]
        }
        // Grey is the same amount of everything.
        if model == .monochrome { let v = o.encoded(decoded(c[0])); return o.model == .monochrome ? [v] : [v, v, v] }
        let r = decoded(c[0]), g = decoded(c[1]), b = decoded(c[2])
        let k = columns, xyz = k.0 * r + k.1 * g + k.2 * b
        if o.model == .monochrome { return [o.encoded(xyz.y)] }
        if primaries == o.primaries { return [o.encoded(r), o.encoded(g), o.encoded(b)] }
        // Solved by determinants.
        let (x, y, z) = o.columns
        func triple(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double {
            a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x) + a.z * (b.x * c.y - b.y * c.x)
        }
        let d = triple(x, y, z)
        return [o.encoded(triple(xyz, y, z) / d), o.encoded(triple(x, xyz, z) / d), o.encoded(triple(x, y, xyz) / d)]
    }
    /// Every pixel of a picture, from one space to another.
    func convert(_ image: Bitmap, to o: CGColorSpace) -> Bitmap {
        if matches(o) { return image }
        var out = image, lastFrom = SIMD4<UInt8>.zero, lastTo = lastFrom
        for i in stride(from: 0, to: image.pixels.count, by: 4) {
            let p = SIMD4(image.pixels[i], image.pixels[i + 1], image.pixels[i + 2], image.pixels[i + 3])
            if p != lastFrom {
                let a = Double(max(p.w, 1)), c = [Double(p.x) / a, Double(p.y) / a, Double(p.z) / a]
                let v = convert(model == .monochrome ? [c[0]] : c, to: o), last = v.count - 1
                lastFrom = p
                lastTo = SIMD4(UInt8(v[0] * a + 0.5), UInt8(v[min(1, last)] * a + 0.5), UInt8(v[min(2, last)] * a + 0.5), p.w)
            }
            for k in 0..<4 { out.pixels[i + k] = lastTo[k] }
        }
        return out
    }
}

public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { .deviceRGB }
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { .deviceGray }
public func CGColorSpaceCreateDeviceCMYK() -> CGColorSpace { .deviceCMYK }

extension CGColorSpace: Equatable {
    public static func == (a: CGColorSpace, b: CGColorSpace) -> Bool { a.name == b.name && a.matches(b) }
}

public final class CGColor: Sendable {
    private let space: CGColorSpace
    private let values: [CGFloat]
    public static let white = CGColor(genericGrayGamma2_2Gray: 1, alpha: 1), black = CGColor(genericGrayGamma2_2Gray: 0, alpha: 1), clear = CGColor(genericGrayGamma2_2Gray: 0, alpha: 0)

    private init(_ space: CGColorSpace, _ values: [CGFloat]) { self.space = space; self.values = values }
    /// `components` ends with the opacity. `nil` if there aren't enough.
    public convenience init?(colorSpace: CGColorSpace, components: [CGFloat]) {
        guard components.count > colorSpace.numberOfComponents else { return nil }
        self.init(colorSpace, Array(components[...colorSpace.numberOfComponents]))
    }
    public convenience init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { self.init(.generic, [red, green, blue, alpha]) }
    public convenience init(gray: CGFloat, alpha: CGFloat) { self.init(.oldGray, [gray, alpha]) }
    public convenience init(srgbRed: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { self.init(.srgb, [srgbRed, green, blue, alpha]) }
    public convenience init(genericGrayGamma2_2Gray gray: CGFloat, alpha: CGFloat) { self.init(.gray, [gray, alpha]) }
    public convenience init(genericCMYKCyan cyan: CGFloat, magenta: CGFloat, yellow: CGFloat, black: CGFloat, alpha: CGFloat) { self.init(.cmyk, [cyan, magenta, yellow, black, alpha]) }

    public var colorSpace: CGColorSpace? { space }
    /// The opacity comes last.
    public var components: [CGFloat]? { values }
    public var numberOfComponents: Int { values.count }
    public var alpha: CGFloat { values[values.count - 1] }
    public func copy() -> CGColor? { CGColor(space, values) }
    public func copy(alpha: CGFloat) -> CGColor? { CGColor(space, values.dropLast() + [alpha]) }
    public func converted(to other: CGColorSpace, intent: CGColorRenderingIntent, options: Never?) -> CGColor? {
        CGColor(other, space.convert(Array(values.dropLast()), to: other) + [alpha])
    }

    /// As it is in the pixels of a picture: in a grey one, all three are the same.
    func pixel(in other: CGColorSpace) -> RGBA {
        let v = space.matches(other) ? values : space.convert(Array(values.dropLast()), to: other)
        let isGray = other.model == .monochrome
        @inline(__always) func part(_ i: Int) -> Float { Float(min(max(v[isGray ? 0 : i], 0), 1)) }
        return RGBA(part(0), part(1), part(2), Float(min(max(alpha, 0), 1)))
    }
}
extension CGColor: Equatable {
    public static func == (a: CGColor, b: CGColor) -> Bool { a === b || a.space == b.space && a.values == b.values }
}

public struct CGGradientDrawingOptions: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let drawsBeforeStartLocation = Self(rawValue: 1), drawsAfterEndLocation = Self(rawValue: 2)
}

public final class CGGradient: Sendable {
    let colors: [CGColor], locations: [CGFloat], space: CGColorSpace

    /// Without locations, the colours are the same distance apart. Colours are mixed in `space`, which is sRGB if there is none.
    public init?(colorsSpace space: CGColorSpace?, colors: [CGColor], locations: [CGFloat]?) {
        let n = colors.count
        if n == 0 || locations.map({ $0.count < n }) ?? false { return nil }
        self.space = space ?? .srgb; self.colors = colors
        self.locations = locations.map { Array($0[..<n]) } ?? (0..<n).map { n == 1 ? 0 : CGFloat($0) / CGFloat(n - 1) }
    }
    /// `components` has all numbers of all colours, each with its opacity.
    public convenience init?(colorSpace space: CGColorSpace, colorComponents components: [CGFloat], locations: [CGFloat]?, count: Int) {
        let n = space.numberOfComponents + 1
        if count < 0 || components.count < n * count { return nil }
        var colors: [CGColor] = []
        for i in 0..<count { if let c = CGColor(colorSpace: space, components: Array(components[i * n..<(i + 1) * n])) { colors.append(c) } }
        self.init(colorsSpace: space, colors: colors, locations: locations)
    }

    func raster(_ shape: Gradient.Shape, _ options: CGGradientDrawingOptions, _ t: AffineTransform2D, in target: CGColorSpace) -> Gradient {
        var stops: [GradientStop] = []
        for i in colors.indices { stops.append(GradientStop(offset: Float(locations[i]), color: colors[i].pixel(in: target))) }
        var g = Gradient(shape, stops: stops, transform: t, mixesPremultiplied: false)
        if case .sweep = shape {
            // There is no before and after in a circle.
            g.extend = .repeat
            if let a = g.stops.first, let b = g.stops.last { g.stops.insert(GradientStop(offset: 0, color: a.color), at: 0); g.stops.append(GradientStop(offset: 1, color: b.color)) }
        }
        g.isCutBefore = !options.contains(.drawsBeforeStartLocation); g.isCutAfter = !options.contains(.drawsAfterEndLocation)
        return g
    }
}
