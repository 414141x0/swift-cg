// Raster/Canvas.swift
// Draws into pixels.

import SIMDKit

/// How pictures are scaled.
public enum Sampling: UInt8, Sendable {
    /// Each pixel is the one that is there.
    case nearest
    /// Between pixels, their colours are mixed. Pictures that get smaller are averaged.
    case smooth
}

/// A rectangle of pixels to draw into. Row numbers grow downwards, so the first transform usually turns y around.
public struct Canvas: PaintSink, Sendable {
    struct Layer { var rect: PixelRect, pixels: [UInt8] }
    /// `bounds` is what `rect` would be if pixels could be cut.
    private struct Clip { var rect: PixelRect, mask: [UInt8]?, bounds = Rect2D.zero }

    public let rect: PixelRect
    private var layers: [Layer]
    private var clips: [Clip]
    private var transforms: [AffineTransform2D]
    private var builder = CoverageBuilder()
    /// Used for one row after another.
    private var row: [UInt8] = []
    /// The coverage of a small shape.
    private var small: [UInt8] = []
    /// How shapes and pictures are put on what is there, and how much of them is seen.
    public var mode = ColorCompositeMode.srcOver
    public var opacity: Float = 1
    public var sampling = Sampling.smooth
    /// Whether pixels at the edge of a shape may be covered in part.
    public var isSmooth = true

    public init(_ rect: PixelRect, transform: AffineTransform2D = .identity) {
        self.rect = rect
        layers = [Layer(rect: rect, pixels: Self.blank(rect))]
        clips = [Clip(rect: rect, mask: nil, bounds: Rect2D(rect))]
        transforms = [transform]
    }
    /// Goes on with a picture.
    public init(_ picture: consuming Bitmap, transform: AffineTransform2D = .identity) {
        let r = PixelRect(x: 0, y: 0, width: picture.width, height: picture.height)
        precondition(picture.pixels.count == r.width &* r.height &* 4)
        rect = r
        layers = [Layer(rect: r, pixels: picture.pixels)]
        clips = [Clip(rect: r, mask: nil, bounds: Rect2D(r))]
        transforms = [transform]
    }
    private static func blank(_ r: PixelRect) -> [UInt8] {
        let n = r.width &* r.height &* 4
        var p: [UInt8] = []
        p.append(addingCapacity: n) { $0.append(repeating: 0, count: n) }
        return p
    }

    /// What has been drawn.
    public func bitmap() -> Bitmap { Bitmap(width: rect.width, height: rect.height, pixels: layers[0].pixels) }

    public var transform: AffineTransform2D { transforms[transforms.count &- 1] }
    public mutating func push(_ t: AffineTransform2D) { transforms.append(transform.concatenated(t)) }
    public mutating func popTransform() { transforms.removeLast() }

    // MARK: - Clips

    /// How many clips there are. Give it to `popClips` later to get back.
    public var clipCount: Int { clips.count }
    public mutating func popClips(to n: Int) { clips.removeLast(clips.count &- n) }
    /// The pixels that can be drawn on.
    public var clipRect: PixelRect { clips[clips.count &- 1].rect }
    /// The same, but it may end in the middle of a pixel.
    public var clipBounds: Rect2D { clips[clips.count &- 1].bounds }
    private mutating func add(_ c: Clip, _ bounds: Rect2D) {
        clips.append(Clip(rect: c.rect, mask: c.mask, bounds: clipBounds.intersection(bounds)))
    }

    /// The part of a shape that is inside the current clip.
    private mutating func cover(_ path: Path, _ rule: FillRule, _ t: AffineTransform2D) -> Clip {
        let clip = clips[clips.count &- 1], all = PixelRect(around: path.bounds(t)), r = clip.rect.intersection(all)
        if r.isEmpty { return Clip(rect: r, mask: nil) }
        builder.begin(r, isInside: r == all)
        builder.draw(path, t)
        var mask = builder.finish(rule).pixels
        if !isSmooth { for i in mask.indices { mask[i] = mask[i] >= 128 ? 255 : 0 } }
        if let outer = clip.mask { Self.limit(&mask, r, outer, clip.rect) }
        return Clip(rect: r, mask: mask)
    }
    private static func limit(_ mask: inout [UInt8], _ r: PixelRect, _ outer: [UInt8], _ o: PixelRect) {
        var m = mask.mutableSpan
        var bytes = m.mutableBytes
        let other = outer.span.bytes
        for y in 0..<r.height {
            var i = y &* r.width, k = (r.y &+ y &- o.y) &* o.width &+ r.x &- o.x
            let end = i &+ r.width
            while i &+ 8 <= end {
                bytes.storeBytes(of: multiplied255(bytes.bytes.load(fromByteOffset: i, as: SIMD8<UInt8>.self), other.load(fromByteOffset: k, as: SIMD8<UInt8>.self)), toByteOffset: i, as: SIMD8<UInt8>.self)
                i &+= 8; k &+= 8
            }
            while i < end {
                bytes.storeBytes(of: multiplied255(bytes.bytes.load(fromByteOffset: i, as: UInt8.self), other.load(fromByteOffset: k, as: UInt8.self)), toByteOffset: i, as: UInt8.self)
                i &+= 1; k &+= 1
            }
        }
    }

    public mutating func pushClip(_ path: Path, _ rule: FillRule) { add(cover(path, rule, transform), path.bounds(transform)) }
    /// Limits what follows to a box, whose edges may go through pixels if it isn't turned.
    public mutating func pushClip(_ box: Rect2D) {
        let t = transform
        if t.isUpright {
            let b = Path(box).bounds(t)
            if b.minX == b.minX.rounded(), b.maxX == b.maxX.rounded(), b.minY == b.minY.rounded(), b.maxY == b.maxY.rounded() { return pushBounds(box) }
        }
        pushClip(Path(box), .nonZero)
    }
    public mutating func pushBounds(_ box: Rect2D) {
        let t = transform
        guard t.isUpright else { pushClip(Path(box), .nonZero); return }
        // Half-covered pixels at the edge would weaken shapes that end there too.
        let b = Path(box).bounds(t), outer = clips[clips.count &- 1], r = PixelRect(around: b).intersection(outer.rect)
        guard let mask = outer.mask else { add(Clip(rect: r, mask: nil), b); return }
        add(Clip(rect: r, mask: Self.part(mask, outer.rect, r)), b)
    }
    private static func part(_ mask: [UInt8], _ outer: PixelRect, _ r: PixelRect) -> [UInt8] {
        var part: [UInt8] = []
        part.reserveCapacity(r.width &* r.height)
        for y in 0..<r.height {
            let from = (r.y &+ y &- outer.y) &* outer.width &+ r.x &- outer.x
            part.append(contentsOf: mask[from..<from &+ r.width])
        }
        return part
    }
    /// Limits what follows by the opacity of a picture.
    public mutating func pushClip(_ image: Bitmap, _ placement: AffineTransform2D, usesBrightness: Bool = false) {
        let r = clipRect
        var c = Canvas(r)
        c.sampling = sampling
        c.draw(image, transform.concatenated(placement))
        let from = c.layers[0].pixels, n = r.width &* r.height
        var mask = [UInt8](capacity: n) { out in
            for i in 0..<n {
                let p = i &* 4
                if usesBrightness { out.append(UInt8(truncatingIfNeeded: (UInt32(from[p]) &* 54 &+ UInt32(from[p &+ 1]) &* 183 &+ UInt32(from[p &+ 2]) &* 19 &+ 128) &>> 8)) } else { out.append(from[p &+ 3]) }
            }
        }
        let outer = clips[clips.count &- 1]
        if let m = outer.mask { Self.limit(&mask, r, m, outer.rect) }
        add(Clip(rect: r, mask: mask), Path(Rect2D(minX: 0, minY: 0, maxX: Float(image.width), maxY: Float(image.height))).bounds(transform.concatenated(placement)))
    }
    public mutating func popClip() { clips.removeLast() }

    // MARK: - Shapes

    public mutating func paint(_ paint: Paint) { apply(paint, clips[clips.count &- 1]) }

    public mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint) {
        let t = transform, clip = clips[clips.count &- 1]
        if case .color(let c) = paint, mode == .srcOver, isSmooth, clip.mask == nil {
            // Straight from the edges to the pixels, without a mask in between.
            let all = PixelRect(around: path.bounds(t)), r = clip.rect.intersection(all)
            if r.isEmpty { return }
            let color = SolidRow(Self.bytes(c, opacity)), isSmall = CoverageBuilder.isSmall(r)
            if !isSmall || r == all {
                builder.begin(r, isInside: r == all)
                builder.draw(path, t)
                if !isSmall { return Self.fill(&builder, rule, color, r, &layers[layers.count &- 1]) }
                builder.finish(rule, into: &small)
                return Self.fill(small, color, r, &layers[layers.count &- 1])
            }
        }
        apply(paint, cover(path, rule, t))
    }
    private static func fill(_ builder: inout CoverageBuilder, _ rule: FillRule, _ color: SolidRow, _ r: PixelRect, _ layer: inout Layer) {
        let l = layer.rect
        var w = SolidWriter(layer.pixels.mutableSpan, ((r.y &- l.y) &* l.width &+ r.x &- l.x) &* 4, l.width &* 4, color)
        builder.finish(rule, into: &w)
    }
    private static func fill(_ mask: [UInt8], _ color: SolidRow, _ r: PixelRect, _ layer: inout Layer) {
        let l = layer.rect, mask = mask.span.bytes
        var pixels = layer.pixels.mutableSpan
        var out = pixels.mutableBytes
        for y in 0..<r.height { color.cover(&out, ((r.y &+ y &- l.y) &* l.width &+ r.x &- l.x) &* 4, mask, y &* r.width, r.width) }
    }
    private struct SolidWriter: ~Copyable, ~Escapable, CoverageSink {
        private var pixels: MutableSpan<UInt8>
        private let start: Int, stride: Int, color: SolidRow
        @_lifetime(copy pixels) init(_ pixels: consuming MutableSpan<UInt8>, _ start: Int, _ stride: Int, _ color: SolidRow) {
            self.pixels = pixels; self.start = start; self.stride = stride; self.color = color
        }
        @inline(__always) @_lifetime(self: copy self) mutating func block(_ x: Int, _ y: Int, _ c: SIMD8<UInt8>) { var out = pixels.mutableBytes; color.cover(&out, start &+ y &* stride &+ x &* 4, c) }
        @inline(__always) @_lifetime(self: copy self) mutating func block(_ x: Int, _ y: Int, _ c: SIMD8<UInt8>, first n: Int) { var out = pixels.mutableBytes; color.cover(&out, start &+ y &* stride &+ x &* 4, c, first: n) }
        @inline(__always) @_lifetime(self: copy self) mutating func run(_ x: Range<Int>, _ y: Int, _ level: UInt8) {
            var out = pixels.mutableBytes
            color.fill(&out, start &+ y &* stride &+ x.lowerBound &* 4, x.count, level: level)
        }
    }

    /// Fills a box, much faster than a path if it isn't turned.
    public mutating func fill(_ box: Rect2D, _ paint: Paint) {
        let t = transform, clip = clips[clips.count &- 1]
        guard case .color(let c) = paint, mode == .srcOver, t.isUpright, clip.mask == nil else { fill(Path(box), .nonZero, paint); return }
        var b = Path(box).bounds(t)
        if !isSmooth { b = Rect2D(minX: b.minX.rounded(), minY: b.minY.rounded(), maxX: b.maxX.rounded(), maxY: b.maxY.rounded()) }
        let r = PixelRect(around: b).intersection(clip.rect)
        if r.isEmpty { return }
        Self.fill(b, r, SolidRow(Self.bytes(c, opacity)), &layers[layers.count &- 1])
    }
    private static func fill(_ b: Rect2D, _ r: PixelRect, _ color: SolidRow, _ layer: inout Layer) {
        let l = layer.rect
        var pixels = layer.pixels.mutableSpan
        var out = pixels.mutableBytes
        // How much of the pixels in a row or column is covered.
        func part(_ i: Int, _ low: Float, _ high: Float) -> Float { max(0, min(high, Float(i &+ 1)) - max(low, Float(i))) }
        let left = part(r.x, b.minX, b.maxX), right = r.width > 1 ? part(r.x &+ r.width &- 1, b.minX, b.maxX) : 1
        let from = left < 1 ? 1 : 0, to = r.width &- (right < 1 ? 1 : 0)
        for y in 0..<r.height {
            let v = part(r.y &+ y, b.minY, b.maxY), at = ((r.y &+ y &- l.y) &* l.width &+ r.x &- l.x) &* 4
            color.fill(&out, at &+ from &* 4, to &- from, level: level(v))
            if left < 1 { color.fill(&out, at, 1, level: level(v * left)) }
            if right < 1 { color.fill(&out, at &+ (r.width &- 1) &* 4, 1, level: level(v * right)) }
        }
    }
    private static func level(_ v: Float) -> UInt8 { UInt8(min(max(v, 0), 1) * 255 + 0.5) }

    /// Fills a mask that was made before with a colour.
    public mutating func fill(_ mask: Mask, _ paint: Paint) {
        let clip = clips[clips.count &- 1], r = mask.rect.intersection(clip.rect)
        if r.isEmpty { return }
        var part = r == mask.rect ? mask.pixels : Self.part(mask.pixels, mask.rect, r)
        if let outer = clip.mask { Self.limit(&part, r, outer, clip.rect) }
        apply(paint, Clip(rect: r, mask: part))
    }

    /// Edges have to be smooth, since coverage is.
    public var pixelTransform: AffineTransform2D? { isSmooth ? transform : nil }
    public mutating func fill(_ coverage: Span<UInt8>, from start: Int, _ rect: PixelRect, _ color: RGBA) {
        let clip = clips[clips.count &- 1], r = rect.intersection(clip.rect)
        if r.isEmpty { return }
        guard mode == .srcOver, clip.mask == nil else {
            var own: [UInt8] = []
            for y in 0..<rect.height { for x in 0..<rect.width { own.append(coverage[start &+ y &* rect.width &+ x]) } }
            fill(Mask(rect: rect, pixels: own), .color(color))
            return
        }
        Self.fill(coverage.bytes, start &+ (r.y &- rect.y) &* rect.width &+ r.x &- rect.x, rect.width, SolidRow(Self.bytes(color, opacity)), r, &layers[layers.count &- 1])
    }
    private static func fill(_ mask: RawSpan, _ start: Int, _ width: Int, _ color: SolidRow, _ r: PixelRect, _ layer: inout Layer) {
        let l = layer.rect
        var pixels = layer.pixels.mutableSpan
        var out = pixels.mutableBytes
        if r.width & 7 == 0 { return color.cover(&out, ((r.y &- l.y) &* l.width &+ r.x &- l.x) &* 4, l.width &* 4, mask, start, width, blocks: r.width &>> 3, r.height) }
        for y in 0..<r.height { color.cover(&out, ((r.y &+ y &- l.y) &* l.width &+ r.x &- l.x) &* 4, mask, start &+ y &* width, r.width) }
    }

    /// Makes a box transparent.
    public mutating func clear(_ box: Rect2D) {
        let old = (mode, opacity)
        mode = .clear; opacity = 1
        fill(Path(box), .nonZero, .color(.zero))
        (mode, opacity) = old
    }

    private static func bytes(_ c: RGBA, _ opacity: Float) -> SIMD4<UInt8> {
        c.opacity(opacity).premultiplied.greater(.zero).lesser(SIMD4(repeating: 1)).unitBytes
    }

    private mutating func apply(_ paint: Paint, _ clip: Clip) {
        switch paint {
        case .color(let c):
            let color = Self.bytes(c, opacity)
            if mode == .srcOver { return Self.fill(clip, SolidRow(color), &layers[layers.count &- 1]) }
            blend(clip) { out, _, _ in SolidRow(color).fill(&out, 0, out.byteCount / 4) }
        case .gradient(let g):
            guard let shader = GradientShader(g, transform) else { return }
            blend(clip) { out, x, y in shader.row(Float(x) + 0.5, Float(y) + 0.5, &out) }
        }
    }

    private static func fill(_ clip: Clip, _ color: SolidRow, _ layer: inout Layer) {
        let r = clip.rect.intersection(layer.rect)
        let l = layer.rect
        var pixels = layer.pixels.mutableSpan
        var out = pixels.mutableBytes
        let mask = clip.mask?.span.bytes
        for y in r.y..<r.y &+ r.height {
            let at = ((y &- l.y) &* l.width &+ r.x &- l.x) &* 4, k = (y &- clip.rect.y) &* clip.rect.width &+ r.x &- clip.rect.x
            if let mask { color.cover(&out, at, mask.extracting(k..<k &+ r.width)) } else { color.fill(&out, at, r.width) }
        }
    }

    /// Paints every pixel inside a clip. `make` makes the colours of a row, which are transparent before, from the pixel (x, y) on.
    @inline(__always)
    private mutating func blend(_ clip: Clip, fades: Bool = true, _ make: (inout MutableRawSpan, Int, Int) -> Void) {
        let isFaded = fades && opacity < 1
        Self.blend(clip, into: &layers[layers.count &- 1], mode, isFaded ? Self.level(opacity) : 255, &row, make)
    }
    @inline(__always)
    private static func blend(_ clip: Clip, into layer: inout Layer, _ mode: ColorCompositeMode, _ opacity: UInt8, _ row: inout [UInt8], _ make: (inout MutableRawSpan, Int, Int) -> Void) {
        let r = clip.rect.intersection(layer.rect), n = r.width &* 4
        if r.isEmpty { return }
        if row.count < n { row.append(contentsOf: repeatElement(0, count: n &- row.count)) }
        let l = layer.rect
        var pixels = layer.pixels.mutableSpan
        var out = pixels.mutableBytes
        var all = row.mutableSpan
        var part = all._mutatingExtracting(0..<n)
        for y in r.y..<r.y &+ r.height {
            do {
                var bytes = part.mutableBytes
                bytes.storeBytes(repeating: 0, count: n, as: UInt8.self)
                make(&bytes, r.x, y)
            }
            if opacity != 255 { multiply(&part, by: opacity) }
            let at = ((y &- l.y) &* l.width &+ r.x &- l.x) &* 4, k = (y &- clip.rect.y) &* clip.rect.width &+ r.x &- clip.rect.x
            if mode == .srcOver {
                if let mask = clip.mask { multiply(&part, by: mask.span.bytes.extracting(k..<k &+ r.width)) }
                putOver(&out, at, part.span.bytes)
            } else if let mask = clip.mask { composite(&out, at, part.span.bytes, mode, mask.span.bytes.extracting(k..<k &+ r.width)) }
            else { composite(&out, at, part.span.bytes, mode, RawSpan()) }
        }
    }

    // MARK: - Groups

    public mutating func pushGroup() {
        // Nothing outside the clip can be drawn, so there is no need for it.
        let r = clipRect
        layers.append(Layer(rect: r, pixels: Self.blank(r)))
    }
    public mutating func popMask(usesBrightness: Bool) {
        if usesBrightness {
            let i = layers.count &- 1
            for p in stride(from: 0, to: layers[i].pixels.count, by: 4) {
                let c = float4(SIMD4(layers[i].pixels[p], layers[i].pixels[p &+ 1], layers[i].pixels[p &+ 2], 0))
                let v = Self.level(c.x * 0.2125 + c.y * 0.7154 + c.z * 0.0721)
                layers[i].pixels[p] = 0; layers[i].pixels[p &+ 1] = 0; layers[i].pixels[p &+ 2] = 0; layers[i].pixels[p &+ 3] = v
            }
        }
        popGroup(.destIn, opacity: 1)
    }
    public mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) {
        let top = layers.removeLast(), clip = clips[clips.count &- 1], from = top.pixels.span.bytes
        // Some modes change what is below even where there is nothing on top, but never outside the clip.
        let area = mode == .srcOver ? Clip(rect: top.rect, mask: nil) : clip
        Self.blend(area, into: &layers[layers.count &- 1], mode, Self.level(opacity), &row) { out, x, y in
            guard y >= top.rect.y, y < top.rect.y &+ top.rect.height else { return }
            let a = max(x, top.rect.x), b = min(x &+ out.byteCount / 4, top.rect.x &+ top.rect.width)
            if a >= b { return }
            Self.copy(from, ((y &- top.rect.y) &* top.rect.width &+ a &- top.rect.x) &* 4, &out, (a &- x) &* 4, (b &- a) &* 4)
        }
    }
    @inline(__always) private static func copy(_ from: RawSpan, _ start: Int, _ to: inout MutableRawSpan, _ at: Int, _ n: Int) {
        var i = 0
        while i &+ 128 <= n {
            to.storeBytes(of: from.load(fromByteOffset: start &+ i, as: SIMD64<UInt16>.self), toByteOffset: at &+ i, as: SIMD64<UInt16>.self)
            i &+= 128
        }
        while i &+ 16 <= n { to.put(from.load(fromByteOffset: start &+ i, as: Pixels.self), at &+ i); i &+= 16 }
        while i < n { to.put(from.load(fromByteOffset: start &+ i, as: SIMD4<UInt8>.self), at &+ i); i &+= 4 }
    }
    /// Takes away the last group without putting it on what is below.
    public mutating func takeGroup() -> (rect: PixelRect, picture: Bitmap) {
        let top = layers.removeLast()
        return (top.rect, Bitmap(width: top.rect.width, height: top.rect.height, pixels: top.pixels))
    }

    // MARK: - Pictures

    public mutating func draw(_ image: Bitmap, _ placement: AffineTransform2D) { draw(image, placement, isOpaque: false) }
    /// Pictures that are known to be opaque are drawn faster.
    public mutating func draw(_ image: Bitmap, _ placement: AffineTransform2D, isOpaque: Bool) {
        guard image.width > 0, image.height > 0, image.pixels.count >= image.width &* image.height &* 4 else { return }
        let t = transform.concatenated(placement)
        if t.xy == 0, t.yx == 0 { drawUpright(image, t, isOpaque); return }
        // Made smaller first, so that no pixel is skipped.
        var source = image, toImage = t
        if sampling == .smooth {
            while max((toImage.xx * toImage.xx + toImage.yx * toImage.yx), (toImage.xy * toImage.xy + toImage.yy * toImage.yy)) < 0.25,
                  source.width > 1, source.height > 1 {
                let w = (source.width &+ 1) / 2, h = (source.height &+ 1) / 2
                source = source.resampled(width: w, height: h, from: Rect2D(minX: 0, minY: 0, maxX: Float(w &* 2), maxY: Float(h &* 2)))
                toImage = toImage.concatenated(.scale(sx: 2, sy: 2))
            }
        }
        guard let inverse = toImage.inverse else { return }
        let clip = cover(Path(Rect2D(minX: 0, minY: 0, maxX: Float(image.width), maxY: Float(image.height))), .nonZero, t)
        let small = source, from = small.pixels.span.bytes, w = small.width, h = small.height
        // Places in 65536ths of a pixel, which add up without rounding.
        func fixed(_ v: Float) -> Int { Int((Double(v) * 65536).rounded()) }
        let stepX = fixed(inverse.xx), stepY = fixed(inverse.yx)
        if sampling == .nearest {
            return blend(clip) { out, x, y in
                let p = inverse.apply(Point2D(x: Float(x) + 0.5, y: Float(y) + 0.5))
                var u = fixed(p.x), v = fixed(p.y)
                for i in 0..<out.byteCount / 4 {
                    out.put(from.load(fromByteOffset: (min(max(v &>> 16, 0), h &- 1) &* w &+ min(max(u &>> 16, 0), w &- 1)) &* 4, as: SIMD4<UInt8>.self), i &* 4)
                    u &+= stepX; v &+= stepY
                }
            }
        }
        blend(clip) { out, x, y in
            // Colours count from the middle of each pixel.
            let p = inverse.apply(Point2D(x: Float(x) + 0.5, y: Float(y) + 0.5))
            var u = fixed(p.x) &- 32768, v = fixed(p.y) &- 32768
            for i in 0..<out.byteCount / 4 {
                let x0 = u &>> 16, y0 = v &>> 16
                let fx = UInt16(truncatingIfNeeded: (u &>> 8) & 255), fy = UInt16(truncatingIfNeeded: (v &>> 8) & 255)
                u &+= stepX; v &+= stepY
                let top: SIMD8<UInt8>, low: SIMD8<UInt8>
                if x0 >= 0, y0 >= 0, x0 &+ 1 < w, y0 &+ 1 < h {
                    let at = (y0 &* w &+ x0) &* 4
                    top = from.load(fromByteOffset: at, as: SIMD8<UInt8>.self); low = from.load(fromByteOffset: at &+ w &* 4, as: SIMD8<UInt8>.self)
                } else {
                    // The mask takes care of the edges, so the colours next to them continue outside. Far away there is nothing to be seen.
                    if x0 < -2 || y0 < -2 || x0 > w || y0 > h { continue }
                    func pixel(_ x: Int, _ y: Int) -> SIMD4<UInt8> { from.load(fromByteOffset: (min(max(y, 0), h &- 1) &* w &+ min(max(x, 0), w &- 1)) &* 4, as: SIMD4<UInt8>.self) }
                    top = SIMD8(lowHalf: pixel(x0, y0), highHalf: pixel(x0 &+ 1, y0)); low = SIMD8(lowHalf: pixel(x0, y0 &+ 1), highHalf: pixel(x0 &+ 1, y0 &+ 1))
                }
                // No colour can be more than its opacity, since all four numbers are rounded down the same way.
                let c = (SIMD8<UInt16>(truncatingIfNeeded: top) &* (256 &- fy) &+ SIMD8<UInt16>(truncatingIfNeeded: low) &* fy) &>> 8
                out.put(SIMD4<UInt8>(truncatingIfNeeded: (c.lowHalf &* (256 &- fx) &+ c.highHalf &* fx &+ 255) &>> 8), i &* 4)
            }
        }
    }

    private static func put(_ from: RawSpan, _ width: Int, _ left: Int, _ top: Int, _ r: PixelRect, _ isOpaque: Bool, _ layer: inout Layer) {
        let l = layer.rect
        var pixels = layer.pixels.mutableSpan
        var out = pixels.mutableBytes
        for y in r.y..<r.y &+ r.height {
            let at = ((y &- top) &* width &+ r.x &- left) &* 4
            let to = ((y &- l.y) &* l.width &+ r.x &- l.x) &* 4
            if isOpaque { copy(from, at, &out, to, r.width &* 4) } else { putOver(&out, to, from.extracting(at..<at &+ r.width &* 4)) }
        }
    }
    private mutating func drawUpright(_ image: Bitmap, _ t: AffineTransform2D, _ isOpaque: Bool) {
        let box = Rect2D(minX: min(t.dx, t.dx + t.xx * Float(image.width)), minY: min(t.dy, t.dy + t.yy * Float(image.height)),
                         maxX: max(t.dx, t.dx + t.xx * Float(image.width)), maxY: max(t.dy, t.dy + t.yy * Float(image.height)))
        let clip = clips[clips.count &- 1], r = PixelRect(around: box).intersection(clip.rect)
        guard !r.isEmpty, let inverse = t.inverse else { return }
        let isSharp = box.minX == box.minX.rounded() && box.minY == box.minY.rounded() && box.maxX == box.maxX.rounded() && box.maxY == box.maxY.rounded()
        let area = !isSharp && isSmooth ? cover(Path(box), .nonZero, .identity)
            : clip.mask.map { Clip(rect: r, mask: r == clip.rect ? $0 : Self.part($0, clip.rect, r)) } ?? Clip(rect: r, mask: nil)
        if t.xx == 1, t.yy == 1, t.dx == t.dx.rounded(), t.dy == t.dy.rounded() {
            // Pixel by pixel.
            let left = Int(t.dx), top = Int(t.dy), from = image.pixels.span.bytes
            if mode == .srcOver, opacity == 1, clip.mask == nil {
                return Self.put(from, image.width, left, top, r, isOpaque, &layers[layers.count &- 1])
            }
            return blend(area) { out, x, y in Self.copy(from, ((y &- top) &* image.width &+ x &- left) &* 4, &out, 0, out.byteCount) }
        }
        if sampling == .nearest {
            let from = image.pixels.span.bytes
            return blend(area) { out, x, y in
                let line = min(max(Int((inverse.yy * (Float(y) + 0.5) + inverse.dy).rounded(.down)), 0), image.height &- 1) &* image.width
                for i in 0..<out.byteCount / 4 {
                    let column = min(max(Int((inverse.xx * (Float(x &+ i) + 0.5) + inverse.dx).rounded(.down)), 0), image.width &- 1)
                    out.put(from.load(fromByteOffset: (line &+ column) &* 4, as: SIMD4<UInt8>.self), i &* 4)
                }
            }
        }
        let a = inverse.apply(Point2D(x: Float(r.x), y: Float(r.y))), b = inverse.apply(Point2D(x: Float(r.x &+ r.width), y: Float(r.y &+ r.height)))
        let scaled = image.resampled(width: r.width, height: r.height, from: Rect2D(minX: a.x, minY: a.y, maxX: b.x, maxY: b.y)), from = scaled.pixels.span.bytes
        blend(area) { out, x, y in Self.copy(from, ((y &- r.y) &* r.width &+ x &- r.x) &* 4, &out, 0, out.byteCount) }
    }
}

extension Rect2D {
    public init(_ r: PixelRect) { self.init(minX: Float(r.x), minY: Float(r.y), maxX: Float(r.x &+ r.width), maxY: Float(r.y &+ r.height)) }
}

extension AffineTransform2D {
    /// Whether boxes stay boxes.
    public var isUpright: Bool { xy == 0 && yx == 0 || xx == 0 && yy == 0 }
}

extension Bitmap {
    /// Whether nothing can be seen through it.
    public var isOpaque: Bool {
        let from = pixels.span.bytes, n = from.byteCount
        var i = 0, all = UInt32.max
        while i &+ 64 <= n {
            let s = from.load(fromByteOffset: i, as: SIMD16<UInt32>.self), a = s.lowHalf & s.highHalf, b = a.lowHalf & a.highHalf
            all &= b[0] & b[1] & b[2] & b[3]
            i &+= 64
        }
        while i &+ 4 <= n { all &= from.load(fromByteOffset: i, as: UInt32.self); i &+= 4 }
        return UInt32(littleEndian: all) >= 0xFF00_0000
    }

    /// For each new pixel, the old ones it is made of and their weights: a triangle as wide as what it stands for. The edges continue outside.
    fileprivate struct Weights {
        var first: [Int] = [], start = [0], weights: [Float] = []
        init(_ count: Int, _ from: Float, _ to: Float, in size: Int) {
            let step = (to - from) / Float(count), radius = max(1, step.magnitude)
            for i in 0..<count {
                let center = from + (Float(i) + 0.5) * step, a = Int((center - radius).rounded(.down)), b = Int((center + radius).rounded(.up)), at = weights.count
                let low = min(max(a, 0), size &- 1)
                var sum: Float = 0
                for k in a..<max(b, a &+ 1) {
                    let v = max(0, 1 - (Float(k) + 0.5 - center).magnitude / radius), place = at &+ min(max(k, 0), size &- 1) &- low
                    if place < weights.count { weights[place] += v } else { weights.append(v) }
                    sum += v
                }
                while weights.count > at &+ 1, weights[weights.count &- 1] == 0 { weights.removeLast() }
                // A little less than 1 in all, so that rounding never gives more.
                for k in at..<weights.count { weights[k] *= 0.999_999 / max(sum, 1e-6) }
                first.append(low); start.append(weights.count)
            }
        }
    }

    /// The part of the picture in `source`, which may be upside down, in another size. Outside of it, its edges continue.
    public func resampled(width w: Int, height h: Int, from source: Rect2D) -> Bitmap {
        if w <= 0 || h <= 0 || width <= 0 || height <= 0 { return Bitmap(width: max(w, 0), height: max(h, 0), pixels: [UInt8](repeating: 0, count: max(w, 0) &* max(h, 0) &* 4)) }
        let columns = Weights(w, source.minX, source.maxX, in: width), rows = Weights(h, source.minY, source.maxY, in: height)
        // Rows that are needed, scaled sideways.
        let top = rows.first.min() ?? 0, bottom = (0..<h).map { rows.first[$0] &+ rows.start[$0 &+ 1] &- rows.start[$0] }.max() ?? 0
        var narrow = [Float](repeating: 0, count: w &* (bottom &- top) &* 4)
        columns.apply(pixels, width, top..<bottom, &narrow)
        // Then each new row is a sum of those. Numbers are from 0 to 1.
        var result = [UInt8](repeating: 0, count: w &* h &* 4), line = [Float](repeating: 0, count: w &* 4)
        for y in 0..<h {
            for k in rows.start[y]..<rows.start[y &+ 1] {
                Self.add(&line, narrow, (rows.first[y] &+ k &- rows.start[y] &- top) &* w &* 16, rows.weights[k], isFirst: k == rows.start[y])
            }
            Self.store(line, &result, y &* w &* 4)
        }
        return Bitmap(width: w, height: h, pixels: result)
    }
    /// Four pixels at a time, and then one by one.
    private static func add(_ line: inout [Float], _ from: [Float], _ start: Int, _ v: Float, isFirst: Bool) {
        var all = line.mutableSpan
        var out = all.mutableBytes
        let from = from.span.bytes, n = out.byteCount
        var i = 0
        while i &+ 64 <= n {
            let s = from.load(fromByteOffset: start &+ i, as: SIMD16<Float>.self) * v
            out.storeBytes(of: isFirst ? s : s + out.bytes.load(fromByteOffset: i, as: SIMD16<Float>.self), toByteOffset: i, as: SIMD16<Float>.self)
            i &+= 64
        }
        while i < n {
            let s = from.load(fromByteOffset: start &+ i, as: SIMD4<Float>.self) * v
            out.storeBytes(of: isFirst ? s : s + out.bytes.load(fromByteOffset: i, as: SIMD4<Float>.self), toByteOffset: i, as: SIMD4<Float>.self)
            i &+= 16
        }
    }
    private static func store(_ line: [Float], _ pixels: inout [UInt8], _ start: Int) {
        var all = pixels.mutableSpan
        var out = all.mutableBytes
        let from = line.span.bytes, n = line.count
        var i = 0
        while i &+ 8 <= n {
            out.storeBytes(of: from.load(fromByteOffset: i &* 4, as: SIMD8<Float>.self).unitBytes, toByteOffset: start &+ i, as: SIMD8<UInt8>.self)
            i &+= 8
        }
        while i < n { out.put(from.load(fromByteOffset: i &* 4, as: SIMD4<Float>.self).unitBytes, start &+ i); i &+= 4 }
    }
}

extension Bitmap.Weights {
    /// Scales rows of pixels sideways.
    fileprivate func apply(_ pixels: [UInt8], _ width: Int, _ rows: Range<Int>, _ narrow: inout [Float]) {
        let old = pixels.span.bytes, first = first.span, start = start.span, share = weights.span, w = first.count
        var all = narrow.mutableSpan
        var out = all.mutableBytes
        for y in rows {
            for x in 0..<w {
                var c = SIMD4<Float>.zero, at = (y &* width &+ first[x]) &* 4
                for k in start[x]..<start[x &+ 1] { c += SIMD4<Float>(SIMD4<UInt32>(truncatingIfNeeded: old.load(fromByteOffset: at, as: SIMD4<UInt8>.self))) * share[k]; at &+= 4 }
                out.storeBytes(of: c * (1 / 255), toByteOffset: ((y &- rows.lowerBound) &* w &+ x) &* 16, as: SIMD4<Float>.self)
            }
        }
    }
}
