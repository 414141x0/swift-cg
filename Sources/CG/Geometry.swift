// CG/Geometry.swift
// Points, sizes, rectangles and transforms.

import SIMDKit

public typealias CGFloat = Double

@frozen
public struct CGPoint: Hashable, BitwiseCopyable, Sendable {
    public var x, y: CGFloat
    public static let zero = CGPoint(x: 0, y: 0)
    @inlinable public init() { x = 0; y = 0 }
    @inlinable public init(x: CGFloat, y: CGFloat) { self.x = x; self.y = y }
    @inlinable public init(x: Int, y: Int) { self.x = CGFloat(x); self.y = CGFloat(y) }
    @inlinable public func applying(_ t: CGAffineTransform) -> CGPoint { CGPoint(x: t.a * x + t.c * y + t.tx, y: t.b * x + t.d * y + t.ty) }
}

@frozen
public struct CGVector: Hashable, BitwiseCopyable, Sendable {
    public var dx, dy: CGFloat
    public static let zero = CGVector(dx: 0, dy: 0)
    @inlinable public init() { dx = 0; dy = 0 }
    @inlinable public init(dx: CGFloat, dy: CGFloat) { self.dx = dx; self.dy = dy }
    @inlinable public init(dx: Int, dy: Int) { self.dx = CGFloat(dx); self.dy = CGFloat(dy) }
}

@frozen
public struct CGSize: Hashable, BitwiseCopyable, Sendable {
    public var width, height: CGFloat
    public static let zero = CGSize(width: 0, height: 0)
    @inlinable public init() { width = 0; height = 0 }
    @inlinable public init(width: CGFloat, height: CGFloat) { self.width = width; self.height = height }
    @inlinable public init(width: Int, height: Int) { self.width = CGFloat(width); self.height = CGFloat(height) }
    @inlinable public func applying(_ t: CGAffineTransform) -> CGSize { CGSize(width: t.a * width + t.c * height, height: t.b * width + t.d * height) }
}

@frozen
public enum CGRectEdge: UInt32, Sendable { case minXEdge, minYEdge, maxXEdge, maxYEdge }

/// A width or height may be less than zero. It means the same rectangle as the one with its sides the right way around.
@frozen
public struct CGRect: BitwiseCopyable, Sendable {
    public var origin: CGPoint
    public var size: CGSize
    public static let zero = CGRect(x: 0, y: 0, width: 0, height: 0)
    /// What has nothing in common with anything, not even a place.
    public static let null = CGRect(x: CGFloat.infinity, y: .infinity, width: 0, height: 0)
    public static let infinite = CGRect(x: -CGFloat.greatestFiniteMagnitude / 2, y: -.greatestFiniteMagnitude / 2, width: .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)

    @inlinable public init() { self.init(x: 0, y: 0, width: 0, height: 0) }
    @inlinable public init(origin: CGPoint, size: CGSize) { self.origin = origin; self.size = size }
    @inlinable public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) { origin = CGPoint(x: x, y: y); size = CGSize(width: width, height: height) }
    @inlinable public init(x: Int, y: Int, width: Int, height: Int) { origin = CGPoint(x: x, y: y); size = CGSize(width: width, height: height) }
    @inline(__always) init(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) { self.init(x: x0, y: y0, width: x1 - x0, height: y1 - y0) }

    @inlinable public var minX: CGFloat { min(origin.x, origin.x + size.width) }
    @inlinable public var maxX: CGFloat { max(origin.x, origin.x + size.width) }
    @inlinable public var midX: CGFloat { origin.x + size.width / 2 }
    @inlinable public var minY: CGFloat { min(origin.y, origin.y + size.height) }
    @inlinable public var maxY: CGFloat { max(origin.y, origin.y + size.height) }
    @inlinable public var midY: CGFloat { origin.y + size.height / 2 }
    @inlinable public var width: CGFloat { size.width.magnitude }
    @inlinable public var height: CGFloat { size.height.magnitude }

    @inlinable public var isNull: Bool { origin.x == .infinity || origin.y == .infinity }
    @inlinable public var isEmpty: Bool { isNull || size.width == 0 || size.height == 0 }
    public var isInfinite: Bool { self == .infinite }

    public var standardized: CGRect { isNull ? .null : CGRect(x: minX, y: minY, width: width, height: height) }
    /// The smallest rectangle around this one whose sides are whole numbers.
    public var integral: CGRect {
        if isNull || isInfinite { return self }
        return CGRect(minX.rounded(.down), minY.rounded(.down), maxX.rounded(.up), maxY.rounded(.up))
    }
    public func insetBy(dx: CGFloat, dy: CGFloat) -> CGRect {
        if isNull { return self }
        let r = CGRect(x: minX + dx, y: minY + dy, width: width - 2 * dx, height: height - 2 * dy)
        return r.size.width < 0 || r.size.height < 0 ? .null : r
    }
    public func offsetBy(dx: CGFloat, dy: CGFloat) -> CGRect {
        if isNull { return self }
        let r = standardized
        return CGRect(x: r.origin.x + dx, y: r.origin.y + dy, width: r.size.width, height: r.size.height)
    }
    public func union(_ r: CGRect) -> CGRect {
        if isNull { return r }
        if r.isNull { return self }
        return CGRect(min(minX, r.minX), min(minY, r.minY), max(maxX, r.maxX), max(maxY, r.maxY))
    }
    public func intersection(_ r: CGRect) -> CGRect {
        if isNull || r.isNull { return .null }
        let x0 = max(minX, r.minX), y0 = max(minY, r.minY), x1 = min(maxX, r.maxX), y1 = min(maxY, r.maxY)
        return x1 < x0 || y1 < y0 ? .null : CGRect(x0, y0, x1, y1)
    }
    public func intersects(_ r: CGRect) -> Bool { !intersection(r).isEmpty }
    @inlinable public func contains(_ p: CGPoint) -> Bool { !isEmpty && p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY }
    public func contains(_ r: CGRect) -> Bool { union(r) == self }
    /// Cuts a strip off one side.
    public func divided(atDistance distance: CGFloat, from edge: CGRectEdge) -> (slice: CGRect, remainder: CGRect) {
        if isNull { return (.null, .null) }
        let r = standardized, isAcross = edge == .minXEdge || edge == .maxXEdge
        let d = min(max(distance, 0), isAcross ? r.width : r.height)
        switch edge {
        case .minXEdge: return (CGRect(r.minX, r.minY, r.minX + d, r.maxY), CGRect(r.minX + d, r.minY, r.maxX, r.maxY))
        case .maxXEdge: return (CGRect(r.maxX - d, r.minY, r.maxX, r.maxY), CGRect(r.minX, r.minY, r.maxX - d, r.maxY))
        case .minYEdge: return (CGRect(r.minX, r.minY, r.maxX, r.minY + d), CGRect(r.minX, r.minY + d, r.maxX, r.maxY))
        case .maxYEdge: return (CGRect(r.minX, r.maxY - d, r.maxX, r.maxY), CGRect(r.minX, r.minY, r.maxX, r.maxY - d))
        }
    }
    /// The smallest rectangle around this one after a transform.
    public func applying(_ t: CGAffineTransform) -> CGRect {
        if isNull || isInfinite { return self }
        let p = CGPoint(x: minX, y: minY).applying(t), w = width, h = height
        let x = (min(t.a * w, 0) + min(t.c * h, 0), max(t.a * w, 0) + max(t.c * h, 0)), y = (min(t.b * w, 0) + min(t.d * h, 0), max(t.b * w, 0) + max(t.d * h, 0))
        return CGRect(x: p.x + x.0, y: p.y + y.0, width: x.1 - x.0, height: y.1 - y.0)
    }
}

extension CGRect: Hashable {
    public static func == (a: CGRect, b: CGRect) -> Bool {
        if a.isNull || b.isNull { return a.isNull && b.isNull }
        return a.minX == b.minX && a.minY == b.minY && a.width == b.width && a.height == b.height
    }
    public func hash(into h: inout Hasher) {
        let r = standardized
        h.combine(r.origin); h.combine(r.size)
    }
}

/// Moves a point to `(a * x + c * y + tx, b * x + d * y + ty)`.
@frozen
public struct CGAffineTransform: Hashable, BitwiseCopyable, Sendable {
    public var a, b, c, d, tx, ty: CGFloat
    public static let identity = CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    @inlinable public init() { self.init(a: 0, b: 0, c: 0, d: 0, tx: 0, ty: 0) }
    @inlinable public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) { self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty }
    @inlinable public init(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ tx: CGFloat, _ ty: CGFloat) { self.init(a: a, b: b, c: c, d: d, tx: tx, ty: ty) }
    @inlinable public init(translationX x: CGFloat, y: CGFloat) { self.init(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y) }
    @inlinable public init(scaleX x: CGFloat, y: CGFloat) { self.init(a: x, b: 0, c: 0, d: y, tx: 0, ty: 0) }
    /// Turns counter-clockwise where y points up.
    public init(rotationAngle angle: CGFloat) {
        let (s, c) = Maths.sincos(angle)
        self.init(a: c, b: s, c: -s, d: c, tx: 0, ty: 0)
    }

    @inlinable public var isIdentity: Bool { self == .identity }
    /// Does this first, and then `t`.
    @inlinable public func concatenating(_ t: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(a: a * t.a + b * t.c, b: a * t.b + b * t.d, c: c * t.a + d * t.c, d: c * t.b + d * t.d, tx: tx * t.a + ty * t.c + t.tx, ty: tx * t.b + ty * t.d + t.ty)
    }
    @inlinable public func translatedBy(x: CGFloat, y: CGFloat) -> CGAffineTransform { CGAffineTransform(a: a, b: b, c: c, d: d, tx: a * x + c * y + tx, ty: b * x + d * y + ty) }
    @inlinable public func scaledBy(x: CGFloat, y: CGFloat) -> CGAffineTransform { CGAffineTransform(a: a * x, b: b * x, c: c * y, d: d * y, tx: tx, ty: ty) }
    public func rotated(by angle: CGFloat) -> CGAffineTransform { CGAffineTransform(rotationAngle: angle).concatenating(self) }
    /// This one itself if everything ends up on a line, so that there is no way back.
    public func inverted() -> CGAffineTransform {
        let k = a * d - b * c
        if k == 0 || !k.isFinite { return self }
        return CGAffineTransform(a: d / k, b: -b / k, c: -c / k, d: a / k, tx: (c * ty - d * tx) / k, ty: (b * tx - a * ty) / k)
    }
}

/// What a transform does, one thing after the other: scale, slant, turn and move.
public struct CGAffineTransformComponents: Equatable, Sendable {
    public var scale: CGSize, horizontalShear: CGFloat, rotation: CGFloat, translation: CGVector
    public init(scale: CGSize = CGSize(width: 1, height: 1), horizontalShear: CGFloat = 0, rotation: CGFloat = 0, translation: CGVector = .zero) {
        self.scale = scale; self.horizontalShear = horizontalShear; self.rotation = rotation; self.translation = translation
    }
}
extension CGAffineTransform {
    public init(_ c: CGAffineTransformComponents) {
        let (s, k) = Maths.sincos(c.rotation), x = c.scale.width, y = c.scale.height, h = c.horizontalShear
        self.init(a: x * k, b: x * s, c: y * (h * k - s), d: y * (h * s + k), tx: c.translation.dx, ty: c.translation.dy)
    }
    /// Mirrored ones have a negative width.
    public func decomposed() -> CGAffineTransformComponents {
        let area = a * d - b * c, x = (a * a + b * b).squareRoot() * (area < 0 ? -1 : 1), y = x == 0 ? (c * c + d * d).squareRoot() : area / x
        let turn = x == 0 ? Maths.atan2(-c, d) : Maths.atan2(b / x, a / x)
        return CGAffineTransformComponents(scale: CGSize(width: x, height: y), horizontalShear: area == 0 ? 0 : (a * c + b * d) / area, rotation: turn, translation: CGVector(dx: tx, dy: ty))
    }
}

/// Functions that Embedded Swift leaves to a C library.
enum Maths {
    static func sincos(_ angle: Double) -> (sin: Double, cos: Double) {
        let quarter = (angle * (2 / Double.pi)).rounded()
        guard quarter.magnitude < 1e9 else { return (0, 1) }
        // π/2 is not exactly a number, so what is missing is taken off afterwards.
        let r = angle.addingProduct(-quarter, Double.pi / 2) - quarter * 6.123233995736766e-17, z = r * r
        var s = -1.0 / 1_307_674_368_000, c = 1.0 / 20_922_789_888_000
        for k in [6_227_020_800.0, -39_916_800, 362_880, -5040, 120, -6] { s = s * z + 1 / k }
        for k in [-87_178_291_200.0, 479_001_600, -3_628_800, 40320, -720, 24, -2] { c = c * z + 1 / k }
        s = r + r * z * s; c = 1 + z * c
        switch Int(quarter) & 3 {
        case 0: return (s, c)
        case 1: return (c, -s)
        case 2: return (-s, -c)
        default: return (-c, s)
        }
    }
    static func tan(_ angle: Double) -> Double { let (s, c) = sincos(angle); return s / c }

    /// The angle of a direction, from -π to π.
    static func atan2(_ y: Double, _ x: Double) -> Double {
        let ax = x.magnitude, ay = y.magnitude
        if ax + ay == 0 { return 0 }
        // The slope is halved until a short series is enough.
        var t = min(ax, ay) / max(ax, ay)
        for _ in 0..<3 { t = t / (1 + (1 + t * t).squareRoot()) }
        let z = t * t
        var a = 1.0 / 17
        for k in [-15.0, 13, -11, 9, -7, 5, -3, 1] { a = a * z + 1 / k }
        a *= t * 8
        if ay > ax { a = .pi / 2 - a }
        if x < 0 { a = .pi - a }
        return y < 0 ? -a : a
    }

    /// The logarithm to base 2 of a number that is more than zero.
    static func log2(_ x: Double) -> Double {
        if x <= 0 { return -.infinity }
        var m = x.significand, e = Double(x.exponent)
        if m > 2.0.squareRoot() { m /= 2; e += 1 }
        let t = (m - 1) / (m + 1), z = t * t
        var log = 1.0 / 19
        for k in [17.0, 15, 13, 11, 9, 7, 5, 3, 1] { log = log * z + 1 / k }
        return e + 2 * t * log * 1.4426950408889634
    }
    static func log(_ x: Double) -> Double { log2(x) * 0.6931471805599453 }
    static func exp(_ x: Double) -> Double { exp2(x * 1.4426950408889634) }
    static func exp2(_ all: Double) -> Double {
        if all.isNaN { return all }
        // As a whole number of halvings or doublings, and the rest.
        let whole = all.rounded()
        guard whole.magnitude < 1000 else { return whole > 0 ? .infinity : 0 }
        let r = (all - whole) * 0.6931471805599453
        var v = 1.0
        for k in stride(from: 14.0, to: 0, by: -1) { v = 1 + v * r / k }
        return v * Double(sign: .plus, exponent: Int(whole), significand: 1)
    }
    /// `x` to the power of `p`, for `x` not less than zero.
    static func power(_ x: Double, _ p: Double) -> Double { x <= 0 ? p == 0 ? 1 : 0 : exp2(log2(x) * p) }
}
