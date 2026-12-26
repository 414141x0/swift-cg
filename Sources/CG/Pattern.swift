// CG/Pattern.swift
// What is drawn again and again, colours that somebody works out, and drawings to use more than once.

import Raster

public enum CGPatternTiling: Int32, Sendable {
    /// Every cell is exactly where it belongs, and looks a little different if that is between pixels.
    case noDistortion
    /// Cells look the same, since each begins with a whole pixel.
    case constantSpacingMinimalDistortion, constantSpacing
}

/// A cell that is repeated in both directions.
///
///     let dots = CGPattern(bounds: CGRect(x: 0, y: 0, width: 8, height: 8), matrix: .identity, xStep: 8, yStep: 8, tiling: .constantSpacing, isColored: true) { c in
///         c.setFillColor(red); c.fillEllipse(in: CGRect(x: 2, y: 2, width: 4, height: 4))
///     }
public final class CGPattern: Sendable {
    let bounds: CGRect, matrix: CGAffineTransform, xStep: CGFloat, yStep: CGFloat, tiling: CGPatternTiling, isColored: Bool
    let draw: @Sendable (CGContext) -> Void
    /// - Parameters:
    ///   - matrix: From the cell to the picture as it was before anything was scaled or turned.
    ///   - isColored: Whether it brings its own colours. If not, it is only a shape, and what it sets doesn't count.
    public init?(bounds: CGRect, matrix: CGAffineTransform, xStep: CGFloat, yStep: CGFloat, tiling: CGPatternTiling, isColored: Bool, draw: @escaping @Sendable (CGContext) -> Void) {
        guard xStep != 0, yStep != 0, xStep.isFinite, yStep.isFinite, !bounds.isEmpty else { return nil }
        self.bounds = bounds; self.matrix = matrix; self.xStep = xStep; self.yStep = yStep; self.tiling = tiling; self.isColored = isColored; self.draw = draw
    }
}

/// From numbers to numbers.
public final class CGFunction: Sendable {
    let domain: [ClosedRange<CGFloat>], range: [ClosedRange<CGFloat>]?
    let evaluate: @Sendable ([CGFloat]) -> [CGFloat]
    /// What goes in and comes out is kept within `domain` and `range`.
    public init?(domain: [ClosedRange<CGFloat>], range: [ClosedRange<CGFloat>]?, evaluate: @escaping @Sendable ([CGFloat]) -> [CGFloat]) {
        if domain.isEmpty { return nil }
        self.domain = domain; self.range = range; self.evaluate = evaluate
    }
    func callAsFunction(_ v: CGFloat) -> [CGFloat] {
        let out = evaluate([min(max(v, domain[0].lowerBound), domain[0].upperBound)])
        guard let range else { return out }
        return zip(out, range).map { min(max($0, $1.lowerBound), $1.upperBound) }
    }
}

/// Colours along a line or between two circles that a function works out.
public final class CGShading: Sendable {
    let shape: Gradient.Shape, gradient: CGGradient, options: CGGradientDrawingOptions
    private init?(_ shape: Gradient.Shape, _ space: CGColorSpace, _ f: CGFunction, _ before: Bool, _ after: Bool) {
        // As many steps as there are shades.
        let d = f.domain[0], n = 256
        var colors: [CGColor] = []
        for i in 0...n { if let c = CGColor(colorSpace: space, components: f(d.lowerBound + (d.upperBound - d.lowerBound) * CGFloat(i) / CGFloat(n))) { colors.append(c) } }
        guard colors.count == n + 1, let g = CGGradient(colorsSpace: space, colors: colors, locations: nil) else { return nil }
        self.shape = shape; gradient = g
        options = CGGradientDrawingOptions(rawValue: (before ? CGGradientDrawingOptions.drawsBeforeStartLocation.rawValue : 0) | (after ? CGGradientDrawingOptions.drawsAfterEndLocation.rawValue : 0))
    }
    /// - Parameter function: From 0 to 1, or over its domain, to as many numbers as the space has and the opacity.
    public convenience init?(axialSpace space: CGColorSpace, start: CGPoint, end: CGPoint, function: CGFunction, extendStart: Bool, extendEnd: Bool) {
        self.init(.linear(start.raster, end.raster), space, function, extendStart, extendEnd)
    }
    public convenience init?(radialSpace space: CGColorSpace, start: CGPoint, startRadius: CGFloat, end: CGPoint, endRadius: CGFloat, function: CGFunction, extendStart: Bool, extendEnd: Bool) {
        self.init(.radial(start.raster, Float(startRadius), end.raster, Float(endRadius)), space, function, extendStart, extendEnd)
    }
}

/// Something that is drawn once and used many times. Its pixels are as small as those of the context it is for.
public final class CGLayer {
    public let context: CGContext?, size: CGSize
    public init?(_ c: CGContext, size: CGSize, auxiliaryInfo: Never?) {
        let t = c.ctm, sx = (t.a * t.a + t.b * t.b).squareRoot(), sy = (t.c * t.c + t.d * t.d).squareRoot()
        guard size.width > 0, size.height > 0, size.width * sx < 32768, size.height * sy < 32768, let own = c.similar(width: Int((size.width * sx).rounded(.up)), height: Int((size.height * sy).rounded(.up))) else { return nil }
        own.scaleBy(x: CGFloat(own.width) / size.width, y: CGFloat(own.height) / size.height)
        context = own; self.size = size
    }
}
