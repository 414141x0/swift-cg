// Raster/Paint.swift
// What coloured glyphs are drawn with, whatever format they come in, and whatever they are drawn into.

import SIMDKit

/// Red, green, blue and opacity from 0 to 1, in sRGB and not multiplied by the opacity.
public typealias RGBA = SIMD4<Float>

extension RGBA {
    public init(_ c: ColorRGBA) { self = c.float4 }
    public func opacity(_ a: Float) -> RGBA { RGBA(x, y, z, w * a) }
    public var premultiplied: RGBA { RGBA(x * w, y * w, z * w, w) }
}

public struct GradientStop: Equatable, BitwiseCopyable, Sendable {
    public var offset: Float
    public var color: RGBA
    public init(offset: Float, color: RGBA) { self.offset = offset; self.color = color }
}

public struct Gradient: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        /// Colours change from one point to the other.
        case linear(Point2D, Point2D)
        /// Colours change from one circle to the other.
        case radial(Point2D, Float, Point2D, Float)
        /// Colours change around a point, between two angles counted from the x towards the y axis.
        case sweep(Point2D, from: Float, to: Float)
    }
    public var shape: Shape
    /// Sorted by offset.
    public var stops: [GradientStop]
    public var extend: ColorExtendMode
    /// From the gradient's own coordinates to those of what is drawn.
    public var transform: AffineTransform2D
    /// Whether halfway between two colours their opacity counts, as in `COLR` but not in SVG.
    public var mixesPremultiplied: Bool
    /// Whether there is nothing before offset 0 and after offset 1.
    public var isCutBefore = false, isCutAfter = false

    public init(_ shape: Shape, stops: [GradientStop], extend: ColorExtendMode = .pad, transform: AffineTransform2D = .identity,
                mixesPremultiplied: Bool = true) {
        self.shape = shape; self.extend = extend; self.transform = transform; self.mixesPremultiplied = mixesPremultiplied
        self.stops = stops
        // Stops with the same offset stay in order. There are few of them.
        for i in self.stops.indices.dropFirst() {
            var k = i
            while k > 0, self.stops[k &- 1].offset > self.stops[k].offset { self.stops.swapAt(k, k &- 1); k &-= 1 }
        }
    }
}

public enum Paint: Equatable, Sendable {
    case color(RGBA)
    case gradient(Gradient)
}

/// A picture. The first row is at the top.
public struct Bitmap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// Red, green, blue and opacity, with the colours multiplied by the opacity.
    public var pixels: [UInt8]
    public init(width: Int, height: Int, pixels: [UInt8]) { self.width = width; self.height = height; self.pixels = pixels }
}

/// A picture whose numbers aren't rounded, and can be more than 1 where it is brighter than white.
public struct DeepBitmap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// Red, green, blue and opacity, with the colours multiplied by the opacity.
    public var pixels: [SIMD4<Float>]
    public init(width: Int, height: Int, pixels: [SIMD4<Float>]) { self.width = width; self.height = height; self.pixels = pixels }
    public init(_ b: Bitmap) { self.init(width: b.width, height: b.height, pixels: (0..<b.width &* b.height).map { i in float4(SIMD4(b.pixels[i &* 4], b.pixels[i &* 4 &+ 1], b.pixels[i &* 4 &+ 2], b.pixels[i &* 4 &+ 3])) }) }
    /// The same with 256 steps for each number.
    public var bitmap: Bitmap {
        var out = Bitmap(width: width, height: height, pixels: [UInt8](repeating: 0, count: pixels.count &* 4)), to = out.pixels.mutableSpan
        for i in pixels.indices { let c = pixels[i].greater(.zero).lesser(SIMD4(repeating: 1)).unitBytes; for k in 0..<4 { to[i &* 4 &+ k] = c[k] } }
        return out
    }
}

/// Something that glyphs can be drawn into: pixels, a document, or a program that wants to know what is in them.
///
/// Coordinates go through the transforms pushed so far, the last one first.
public protocol PaintSink {
    mutating func push(_ transform: AffineTransform2D)
    mutating func popTransform()
    /// Limits what follows to the inside of a shape.
    mutating func pushClip(_ path: Path, _ rule: FillRule)
    mutating func popClip()
    /// Like `pushClip`, for a box that is only meant to say where something will be. It may leave a little more uncovered.
    mutating func pushBounds(_ box: Rect2D)
    /// Paints everything inside the clip.
    mutating func paint(_ paint: Paint)
    /// Paints a shape. Same as painting with the shape as a clip.
    mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint)
    /// Collects what follows apart from what is there already, until it is put on top of it.
    mutating func pushGroup()
    mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float)
    /// Ends a group that isn't shown: it says how much of the group below it is left, by its brightness or its opacity alone.
    mutating func popMask(usesBrightness: Bool)
    /// Draws a picture. `transform` takes its pixels, counted from the top left, to where they go.
    mutating func draw(_ image: Bitmap, _ transform: AffineTransform2D)
    /// Takes what is drawn to whole pixels, for those who bring their own pixels to `fill(_:from:_:_:)`. `nil` if there are no pixels.
    var pixelTransform: AffineTransform2D? { get }
    /// Fills pixels as far as `coverage` says, from its byte `start` on, row by row.
    mutating func fill(_ coverage: Span<UInt8>, from start: Int, _ rect: PixelRect, _ color: RGBA)
}

extension PaintSink {
    public var pixelTransform: AffineTransform2D? { nil }
    public mutating func fill(_ coverage: Span<UInt8>, from start: Int, _ rect: PixelRect, _ color: RGBA) {}
    public mutating func popMask(usesBrightness: Bool) { popGroup(.destIn, opacity: 1) }
    public mutating func pushBounds(_ box: Rect2D) { pushClip(Path(box), .nonZero) }
    public mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint) {
        pushClip(path, rule)
        self.paint(paint)
        popClip()
    }
}

/// Finds out where something will draw.
public struct PaintBounds: PaintSink {
    public private(set) var bounds = Rect2D.empty
    private var transforms: [AffineTransform2D]
    private var clips: [Rect2D?] = [nil]
    /// Whether paint without a clip has been seen. There is no telling how far it reaches.
    public private(set) var isUnbounded = false

    public init(_ transform: AffineTransform2D = .identity) { transforms = [transform] }

    public mutating func push(_ t: AffineTransform2D) { transforms.append(transforms[transforms.count &- 1].concatenated(t)) }
    public mutating func popTransform() { transforms.removeLast() }
    public mutating func pushClip(_ path: Path, _ rule: FillRule) {
        let box = path.bounds(transforms[transforms.count &- 1])
        clips.append(clips[clips.count &- 1].map { $0.intersection(box) } ?? box)
    }
    public mutating func popClip() { clips.removeLast() }
    public mutating func paint(_ paint: Paint) {
        guard let box = clips[clips.count &- 1] else { isUnbounded = true; return }
        if !box.isEmpty { bounds.include(Point2D(x: box.minX, y: box.minY)); bounds.include(Point2D(x: box.maxX, y: box.maxY)) }
    }
    public mutating func pushGroup() {}
    public mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) {}
    public mutating func draw(_ image: Bitmap, _ transform: AffineTransform2D) {
        push(transform)
        pushClip(Path(Rect2D(minX: 0, minY: 0, maxX: Float(image.width), maxY: Float(image.height))), .nonZero)
        paint(.color(.zero))
        popClip(); popTransform()
    }
}

extension Rect2D {
    func intersection(_ o: Rect2D) -> Rect2D {
        Rect2D(minX: max(minX, o.minX), minY: max(minY, o.minY), maxX: min(maxX, o.maxX), maxY: min(maxY, o.maxY))
    }
}

// MARK: - Colours of a gradient

/// A gradient ready to be asked for the colour of any pixel.
public struct GradientShader: Sendable {
    private enum Kind { case linear, radial, sweep }
    private let kind: Kind
    private let toGradient: AffineTransform2D
    /// What the shapes need, worked out in advance.
    private var c = SIMD8<Float>()
    private var offsets: [Float]
    private var colors: [RGBA]
    private let extend: ColorExtendMode
    private let first: Float, last: Float
    private let isPremultiplied: Bool
    /// Between which offsets there is anything at all.
    private let from: Float, to: Float

    /// `nil` if nothing is to be painted.
    public init?(_ g: Gradient, _ transform: AffineTransform2D) {
        guard let s = g.stops.first, let e = g.stops.last, let inverse = transform.concatenated(g.transform).inverse else { return nil }
        toGradient = inverse
        offsets = g.stops.map { $0.offset }
        // For opaque colours it makes no difference.
        isPremultiplied = g.mixesPremultiplied || !g.stops.contains { $0.color.w != 1 }
        let isPremultiplied = isPremultiplied
        colors = g.stops.map { isPremultiplied ? $0.color.premultiplied : $0.color }
        extend = g.extend; first = s.offset; last = e.offset
        from = g.isCutBefore ? 0 : -.infinity; to = g.isCutAfter ? 1 : .infinity
        if first == last, extend != .pad { return nil }
        switch g.shape {
        case .linear(let a, let b):
            kind = .linear
            let d = b - a, length = d.x * d.x + d.y * d.y
            guard length > 0 else { return nil }
            c[0] = d.x / length; c[1] = d.y / length
            c[2] = -(a.x * d.x + a.y * d.y) / length
        case .radial(let a, let r0, let b, let r1):
            kind = .radial
            let d = b - a, dr = r1 - r0
            guard d.x != 0 || d.y != 0 || dr != 0 else { return nil }
            c = SIMD8(a.x, a.y, r0, d.x, d.y, dr, d.x * d.x + d.y * d.y - dr * dr, 0)
        case .sweep(let p, let from, let to):
            kind = .sweep
            if from == to, extend != .pad { return nil }
            c[0] = p.x; c[1] = p.y; c[2] = from; c[3] = to - from
        }
    }

    /// The colour of one pixel, multiplied by its opacity.
    public func color(_ x: Float, _ y: Float) -> RGBA {
        var pixel: InlineArray<4, UInt8> = [0, 0, 0, 0]
        var all = pixel.mutableSpan
        var out = all.mutableBytes
        row(x, y, &out)
        return float4(out.one(0))
    }

    /// The colour of one pixel, multiplied by its opacity, without being rounded.
    func exact(_ x: Float, _ y: Float) -> RGBA {
        let p = toGradient.apply(Point2D(x: x, y: y))
        var t: Float
        switch kind {
        case .linear: t = p.x * c[0] + p.y * c[1] + c[2]
        case .sweep:
            let angle = Self.turns(SIMD4(repeating: p.y - c[1]), SIMD4(repeating: p.x - c[0]))[0], whole = angle < 0 ? angle + 1 : angle
            t = c[3] == 0 ? whole * (2 * .pi) < c[2] ? -1 : 2 : whole * 2 * .pi / c[3] - c[2] / c[3]
        case .radial:
            let q = p - Point2D(x: c[0], y: c[1]), a = c[6], b = q.x * c[3] + q.y * c[4] + c[2] * c[5], e = q.x * q.x + q.y * q.y - c[2] * c[2]
            if a.magnitude < 1e-6 * (c[3] * c[3] + c[4] * c[4] + c[5] * c[5]) { if b == 0 { return .zero }; t = e / (2 * b) }
            else {
                let d = b * b - a * e
                if d < 0 { return .zero }
                let root = d.squareRoot(), t0 = (b + root) / a, t1 = (b - root) / a
                t = max(t0, t1)
                if c[2] + t * c[5] < 0 || t > to { t = min(t0, t1) }
            }
            if c[2] + t * c[5] < 0 { return .zero }
        }
        var s = Segment()
        return exact(at: t, &s)
    }

    /// The colours of a row of pixels, the first of which has its centre at (x, y). They are worked out four at a time.
    @inline(never) @_lifetime(out: copy out)
    func row(_ x: Float, _ y: Float, _ out: inout MutableRawSpan) {
        let n = out.byteCount / 4, p = toGradient.apply(Point2D(x: x, y: y)), step = SIMD2(toGradient.xx, toGradient.yx)
        var segment = Segment()
        let mixes = !isPremultiplied
        let k = c, none = SIMD4<Float>(repeating: .nan), one = SIMD4<Float>(0, 1, 2, 3)
        var i = 0
        if kind == .linear {
            let t = p.x * k[0] + p.y * k[1] + k[2], d = step.x * k[0] + step.y * k[1]
            if d == 0 { return SolidRow(color(at: t, &segment)).fill(&out, 0, n) }
            while i < n { put(&out, i, n, t + (one + Float(i)) * d, &segment, mixes); i &+= 4 }
            return
        }
        if kind == .sweep {
            // Which part of a turn it is, from -½ to ½, counted from the start.
            let turn = 2 * Float.pi / k[3], from = k[2] / k[3]
            while i < n {
                let at = one + Float(i), angle = Self.turns(p.y - k[1] + at * step.y, p.x - k[0] + at * step.x)
                let whole = angle.replacing(with: angle + 1, where: angle .< 0)
                put(&out, i, n, k[3] == 0 ? SIMD4(repeating: 2).replacing(with: -1, where: whole * (2 * .pi) .< k[2]) : whole * turn - from, &segment, mixes)
                i &+= 4
            }
            return
        }
        // The largest t whose circle, somewhere between or beyond the two, goes through the point.
        let a = k[6], isFlat = a.magnitude < 1e-6 * (k[3] * k[3] + k[4] * k[4] + k[5] * k[5]), inverse = 1 / a
        while i < n {
            let at = one + Float(i), px = p.x - k[0] + at * step.x, py = p.y - k[1] + at * step.y
            let b = px * k[3] + py * k[4] + k[2] * k[5], e = px * px + py * py - k[2] * k[2]
            var t: SIMD4<Float>
            if isFlat { t = (e / (2 * b)).replacing(with: none, where: b .== 0) }
            else {
                let d = b * b - a * e, across = d.greater(SIMD4(d[2], d[3], d[0], d[1]))
                if across[0] < 0, across[1] < 0 { i &+= 4; continue }
                let root = d.greater(.zero).squareRoot(), t0 = (b + root) * inverse, t1 = (b - root) * inverse
                t = t0.greater(t1)
                t.replace(with: t0.lesser(t1), where: k[2] + t * k[5] .< 0 .| t .> to)
                t.replace(with: none, where: d .< 0)
            }
            t.replace(with: none, where: k[2] + t * k[5] .< 0)
            put(&out, i, n, t, &segment, mixes)
            i &+= 4
        }
    }

    /// The angles of four directions, from -½ to ½ turns.
    @inline(__always)
    private static func turns(_ y: SIMD4<Float>, _ x: SIMD4<Float>) -> SIMD4<Float> {
        let ax = x.replacing(with: -x, where: x .< 0), ay = y.replacing(with: -y, where: y .< 0)
        let t = ax.lesser(ay) / ax.greater(ay).greater(SIMD4(repeating: 1e-30)), z = t * t
        // The arc tangent up to 1, as a polynomial that is off by at most 1e-7.
        var a = SIMD4<Float>(repeating: 0.002_866_226) * z - 0.016_165_737
        a = a * z + 0.042_909_614; a = a * z - 0.075_289_64; a = a * z + 0.106_562_64
        a = a * z - 0.142_088_99; a = a * z + 0.199_935_51; a = a * z - 0.333_331_45
        a = (a * z * t + t) * (0.5 / .pi)
        a.replace(with: 0.25 - a, where: ay .> ax)
        a.replace(with: 0.5 - a, where: x .< 0)
        return a.replacing(with: -a, where: y .< 0)
    }

    /// The colours between two neighbouring stops. The next one is mostly found there too.
    private struct Segment: BitwiseCopyable {
        /// Where it is, and where there is anything at all.
        var low: Float = 1, high: Float = 0
        var base = SIMD8<Float>(), slope = SIMD8<Float>()
    }

    /// Four colours for pixels `i` to `i + 3`, as far as they are less than `n`. What isn't a number is left out.
    @inline(__always) @_lifetime(out: copy out)
    private func put(_ out: inout MutableRawSpan, _ i: Int, _ n: Int, _ t: SIMD4<Float>, _ s: inout Segment, _ mixes: Bool) {
        let turned = SIMD4(t[2], t[3], t[0], t[1]), least = t.lesser(turned), most = t.greater(turned)
        if min(least[0], least[1]) >= s.low, max(most[0], most[1]) < s.high, i &+ 4 <= n {
            var u = s.base + s.slope * SIMD8(t[0], t[0], t[0], t[0], t[1], t[1], t[1], t[1]), v = s.base + s.slope * SIMD8(t[2], t[2], t[2], t[2], t[3], t[3], t[3], t[3])
            if mixes {
                u *= SIMD8(u[3], u[3], u[3], 1, u[7], u[7], u[7], 1); v *= SIMD8(v[3], v[3], v[3], 1, v[7], v[7], v[7], 1)
            }
            out.put(SIMD16(lowHalf: u.unitBytes, highHalf: v.unitBytes), i &* 4)
        } else {
            // Where there is nothing at all, there is nothing to do.
            let seen = SIMD4<Float>.zero.replacing(with: 1, where: t .>= from .& t .<= to), two = seen + SIMD4(seen[2], seen[3], seen[0], seen[1])
            if two[0] + two[1] > 0 { few(&out, i, n, t, &s) }
        }
    }
    @inline(never) @_lifetime(out: copy out)
    private func few(_ out: inout MutableRawSpan, _ i: Int, _ n: Int, _ t: SIMD4<Float>, _ s: inout Segment) {
        for j in 0..<min(4, n &- i) where !t[j].isNaN { out.put(color(at: t[j], &s), (i &+ j) &* 4) }
    }

    private func color(at position: Float, _ s: inout Segment) -> SIMD4<UInt8> { exact(at: position, &s).unitBytes }
    private func exact(at position: Float, _ s: inout Segment) -> RGBA {
        var t = position
        if t < from || t > to { return .zero }
        if t < first || t > last, extend != .pad {
            let all = last - first, u = (t - first) / all
            if extend == .repeat { t = first + (u - u.rounded(.down)) * all }
            else { let half = u * 0.5, v = (half - half.rounded(.down)) * 2; t = first + (v > 1 ? 2 - v : v) * all }
        }
        if !(t >= s.low && t < s.high) { find(t, &s) }
        let c = s.base.lowHalf + t * s.slope.lowHalf
        return isPremultiplied ? c : c.premultiplied
    }
    private func find(_ t: Float, _ s: inout Segment) {
        let n = offsets.count
        var k = 0
        while k < n, offsets[k] <= t { k &+= 1 }
        s.low = k == 0 ? -.infinity : offsets[k &- 1]; s.high = k == n ? .infinity : offsets[k]
        var base = colors[k == 0 ? 0 : k &- 1], slope = SIMD4<Float>.zero
        if k > 0, k < n { slope = (colors[k] - base) / (s.high - s.low); base -= s.low * slope }
        s.base = SIMD8(lowHalf: base, highHalf: base); s.slope = SIMD8(lowHalf: slope, highHalf: slope)
        // What is outside is only found one by one.
        if extend != .pad || from == 0 { s.low = max(s.low, extend == .pad ? from : max(from, first)) }
        if extend != .pad || to == 1 { s.high = min(s.high, extend == .pad ? to : min(to, last)) }
    }
}
