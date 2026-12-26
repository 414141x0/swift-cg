// CG/Color.swift
// Colours, and gradients between them.

import Raster

public final class CGColor: Sendable {
    private let space: CGColorSpace
    private let values: [CGFloat]
    public static let white = CGColor(genericGrayGamma2_2Gray: 1, alpha: 1), black = CGColor(genericGrayGamma2_2Gray: 0, alpha: 1), clear = CGColor(genericGrayGamma2_2Gray: 0, alpha: 0)

    /// How much brighter than white the brightest one next to it may be, or 0 if nobody said.
    public let contentHeadroom: Float
    /// What it is painted with, if it isn't the same everywhere.
    public let pattern: CGPattern?

    private init(_ space: CGColorSpace, _ values: [CGFloat], headroom: Float = 0, _ pattern: CGPattern? = nil) { self.space = space; self.values = values; contentHeadroom = headroom; self.pattern = pattern }
    /// A colour that is brighter than white, as far as the space has those.
    public convenience init?(headroom: Float, colorSpace: CGColorSpace, red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        guard colorSpace.model == .rgb, headroom >= 1 || headroom == 0 else { return nil }
        self.init(colorSpace, [red, green, blue, alpha], headroom: headroom)
    }
    /// `components` ends with the opacity. Before it is the colour, for patterns that have none.
    public convenience init?(patternSpace: CGColorSpace, pattern: CGPattern, components: [CGFloat]) {
        guard case .pattern = patternSpace.kind, components.count > patternSpace.numberOfComponents else { return nil }
        self.init(patternSpace, Array(components[...patternSpace.numberOfComponents]), pattern)
    }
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
    public func copy() -> CGColor? { CGColor(space, values, headroom: contentHeadroom, pattern) }
    public func copy(alpha: CGFloat) -> CGColor? { CGColor(space, values.dropLast() + [alpha], headroom: contentHeadroom, pattern) }
    public func converted(to other: CGColorSpace, intent: CGColorRenderingIntent, options: Never?) -> CGColor? {
        pattern == nil ? CGColor(other, space.convert(Array(values.dropLast()), to: other) + [alpha], headroom: contentHeadroom) : nil
    }

    /// As it is in the pixels of a picture: in a grey one, all three are the same.
    func pixel(in other: CGColorSpace) -> RGBA {
        // Of a pattern without colours, it is the one that they are drawn with.
        let space = pattern == nil ? space : space.baseColorSpace ?? .srgb
        if values.count == 1 { return RGBA(0, 0, 0, Float(min(max(alpha, 0), 1))) }
        let v = space.convert(Array(values.dropLast()), to: other)
        let isGray = other.model == .monochrome, isExtended = other.isExtended
        func part(_ i: Int) -> Float { let c = Float(v[isGray ? 0 : i]); return isExtended && c.isFinite ? c : min(max(c, 0), 1) }
        return RGBA(part(0), part(1), part(2), Float(min(max(alpha, 0), 1)))
    }
}
extension CGColor: Equatable {
    public static func == (a: CGColor, b: CGColor) -> Bool { a === b || a.space == b.space && a.values == b.values && a.pattern === b.pattern }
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
        // Between two colours, more are needed if halfway means something else there.
        let steps = space.matches(target) ? 1 : 16
        for i in colors.indices {
            if steps > 1, i > 0, locations[i] > locations[i - 1] {
                let a = colors[i - 1].pixel(in: space), b = colors[i].pixel(in: space)
                for k in 1..<steps {
                    let t = Float(k) / Float(steps)
                    let c = a + (b - a) * t
                    var out = RGBA(space.convert(SIMD4<Double>(c), to: target))
                    if target.numberOfComponents == 1 { out = RGBA(repeating: out.x) }
                    out.w = c.w
                    stops.append(GradientStop(offset: Float(locations[i - 1]) + Float(locations[i] - locations[i - 1]) * t, color: out))
                }
            }
            stops.append(GradientStop(offset: Float(locations[i]), color: colors[i].pixel(in: target)))
        }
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
