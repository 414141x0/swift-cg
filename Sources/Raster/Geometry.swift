// Raster/Geometry.swift

@frozen
public struct Point2D: Hashable, BitwiseCopyable, Sendable {
    public var x, y: Float
    public static let zero = Point2D(x: 0, y: 0)
    @inlinable public init(x: Float, y: Float) { self.x = x; self.y = y }
    @inlinable public static func + (a: Point2D, b: Point2D) -> Point2D { Point2D(x: a.x + b.x, y: a.y + b.y) }
    @inlinable public static func - (a: Point2D, b: Point2D) -> Point2D { Point2D(x: a.x - b.x, y: a.y - b.y) }
    @inlinable public static func * (a: Point2D, k: Float) -> Point2D { Point2D(x: a.x * k, y: a.y * k) }
    @inlinable public func midpoint(to b: Point2D) -> Point2D { (self + b) * 0.5 }
}

@frozen
public struct Rect2D: Hashable, BitwiseCopyable, Sendable {
    public var minX, minY, maxX, maxY: Float
    public static let zero = Rect2D(minX: 0, minY: 0, maxX: 0, maxY: 0)
    /// Holds nothing yet, ready to have points added.
    public static let empty = Rect2D(minX: .greatestFiniteMagnitude, minY: .greatestFiniteMagnitude, maxX: -.greatestFiniteMagnitude, maxY: -.greatestFiniteMagnitude)
    @inlinable public init(minX: Float, minY: Float, maxX: Float, maxY: Float) { self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY }
    @inlinable public var isEmpty: Bool { minX > maxX || minY > maxY }
    @inlinable public var width: Float { isEmpty ? 0 : maxX - minX }
    @inlinable public var height: Float { isEmpty ? 0 : maxY - minY }
    @inlinable public mutating func include(_ p: Point2D) {
        minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
    }
    @inlinable public mutating func include(_ r: Rect2D) {
        if r.isEmpty { return }
        minX = min(minX, r.minX); minY = min(minY, r.minY); maxX = max(maxX, r.maxX); maxY = max(maxY, r.maxY)
    }
}

/// Moves a point to `(xx * x + xy * y + dx, yx * x + yy * y + dy)`.
@frozen
public struct AffineTransform2D: Hashable, BitwiseCopyable, Sendable {
    public var xx, yx, xy, yy, dx, dy: Float
    public static let identity = AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: 1, dx: 0, dy: 0)
    @inlinable public init(xx: Float, yx: Float, xy: Float, yy: Float, dx: Float, dy: Float) {
        self.xx = xx; self.yx = yx; self.xy = xy; self.yy = yy; self.dx = dx; self.dy = dy
    }
    @inlinable public static func translation(dx: Float, dy: Float) -> Self { Self(xx: 1, yx: 0, xy: 0, yy: 1, dx: dx, dy: dy) }
    @inlinable public static func scale(sx: Float, sy: Float) -> Self { Self(xx: sx, yx: 0, xy: 0, yy: sy, dx: 0, dy: 0) }
    @inlinable public func apply(_ p: Point2D) -> Point2D { Point2D(x: xx * p.x + xy * p.y + dx, y: yx * p.x + yy * p.y + dy) }
    /// Does `t` first, and then this.
    @inlinable public func concatenated(_ t: Self) -> Self {
        Self(xx: xx * t.xx + xy * t.yx, yx: yx * t.xx + yy * t.yx, xy: xx * t.xy + xy * t.yy, yy: yx * t.xy + yy * t.yy,
             dx: xx * t.dx + xy * t.dy + dx, dy: yx * t.dx + yy * t.dy + dy)
    }
    /// Turns counter-clockwise where y points up.
    public static func rotation(_ angle: Float) -> AffineTransform2D {
        let (s, c) = FloatMath.sincos(angle)
        return AffineTransform2D(xx: c, yx: s, xy: -s, yy: c, dx: 0, dy: 0)
    }
    public var determinant: Float { xx * yy - xy * yx }
    /// `nil` if everything ends up on a line.
    public var inverse: AffineTransform2D? {
        let d = Double(xx) * Double(yy) - Double(xy) * Double(yx)
        guard d.magnitude > 1e-18, d.isFinite else { return nil }
        let a = Double(yy) / d, b = -Double(yx) / d, c = -Double(xy) / d, e = Double(xx) / d
        return AffineTransform2D(xx: Float(a), yx: Float(b), xy: Float(c), yy: Float(e),
                                 dx: Float(-(a * Double(dx) + c * Double(dy))), dy: Float(-(b * Double(dx) + e * Double(dy))))
    }
    /// This one, but done around another point than the origin.
    public func around(_ p: Point2D) -> AffineTransform2D {
        AffineTransform2D.translation(dx: p.x, dy: p.y).concatenated(self).concatenated(.translation(dx: -p.x, dy: -p.y))
    }
}

/// Not multiplied by its opacity.
@frozen
public struct ColorRGBA: Hashable, BitwiseCopyable, Sendable {
    public var r, g, b, a: UInt8
    public static let black = ColorRGBA(r: 0, g: 0, b: 0), clear = ColorRGBA(r: 0, g: 0, b: 0, a: 0)
    @inlinable public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) { self.r = r; self.g = g; self.b = b; self.a = a }
    @inlinable public var float4: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), Float(a)) * (1 / 255) }
}

/// The few functions we need that Embedded Swift leaves to a C library. Good to about 1e-7, plenty for drawing.
public enum FloatMath {
    /// The logarithm to base 2 of a positive number, to about six digits.
    public static func log2(_ v: Float) -> Float {
        var e = Float(v.exponent), m = v.significand
        if m > 1.4142135 { m /= 2; e += 1 }
        let t = (m - 1) / (m + 1), s = t * t
        return e + t * (2.8853901 + s * (0.9617967 + s * (0.5770780 + s * 0.4121986)))
    }
    /// Sine and cosine of an angle in radians.
    public static func sincos(_ angle: Float) -> (sin: Float, cos: Float) {
        let x = Double(angle), quarter = (x * 2 / Double.pi).rounded()
        guard quarter.magnitude < 1e9 else { return (0, 1) }
        let r = x - quarter * (Double.pi / 2), z = r * r
        let s = r * (1 + z * (-1.0 / 6 + z * (1.0 / 120 + z * (-1.0 / 5040 + z * (1.0 / 362_880 - z / 39_916_800)))))
        let c = 1 + z * (-1.0 / 2 + z * (1.0 / 24 + z * (-1.0 / 720 + z * (1.0 / 40320 - z / 3_628_800))))
        switch Int(quarter) & 3 {
        case 0: return (Float(s), Float(c))
        case 1: return (Float(c), Float(-s))
        case 2: return (Float(-s), Float(-c))
        default: return (Float(-c), Float(s))
        }
    }

    public static func tan(_ angle: Float) -> Float { let (s, c) = sincos(angle); return s / c }

    /// The angle of a direction, from -π to π.
    public static func atan2(_ y: Float, _ x: Float) -> Float {
        let ax = Double(x.magnitude), ay = Double(y.magnitude)
        guard ax + ay > 0 else { return 0 }
        // Bring the slope below tan(π/8), where the series converges fast.
        var t = min(ax, ay) / max(ax, ay), a = 0.0
        if t > 0.414_213_562_373_095 { t = (t - 1) / (t + 1); a = Double.pi / 4 }
        let z = t * t
        a += t * (1 + z * (-1.0 / 3 + z * (1.0 / 5 + z * (-1.0 / 7 + z * (1.0 / 9 + z * (-1.0 / 11 + z * (1.0 / 13 - z / 15)))))))
        if ay > ax { a = Double.pi / 2 - a }
        if x < 0 { a = Double.pi - a }
        return Float(y < 0 ? -a : a)
    }

    public static func acos(_ x: Float) -> Float { atan2(max(0, 1 - x * x).squareRoot(), x) }
}
