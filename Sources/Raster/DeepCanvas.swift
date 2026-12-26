// Raster/DeepCanvas.swift
// Draws into pixels whose numbers aren't rounded.

import SIMDKit

/// The same as `Canvas`, for pictures with more than 256 steps, or with colours brighter than white. It takes four times the memory and several times as long.
public struct DeepCanvas: PaintSink, Sendable {
    private struct Layer { var rect: PixelRect, pixels: [SIMD4<Float>] }

    public let rect: PixelRect
    private var layers: [Layer], stencil: Stencil
    public var mode = ColorCompositeMode.srcOver, opacity: Float = 1, sampling = Sampling.smooth
    public var isSmooth: Bool { get { stencil.isSmooth } set { stencil.isSmooth = newValue } }

    public init(_ rect: PixelRect, transform: AffineTransform2D = .identity) {
        self.rect = rect
        layers = [Self.blank(rect)]
        stencil = Stencil(rect, transform)
    }
    private static func blank(_ r: PixelRect) -> Layer { Layer(rect: r, pixels: [SIMD4<Float>](repeating: .zero, count: r.width &* r.height)) }
    public func bitmap() -> DeepBitmap { DeepBitmap(width: rect.width, height: rect.height, pixels: layers[0].pixels) }

    public var transform: AffineTransform2D { stencil.transform }
    public mutating func push(_ t: AffineTransform2D) { stencil.push(t) }
    public mutating func popTransform() { stencil.popTransform() }
    public var clipCount: Int { stencil.count }
    public mutating func popClips(to n: Int) { stencil.pop(to: n) }
    public var clipRect: PixelRect { stencil.clip.rect }
    public var clipBounds: Rect2D { stencil.clip.bounds }
    public mutating func pushClip(_ path: Path, _ rule: FillRule) { stencil.push(path, rule) }
    public mutating func pushClip(_ box: Rect2D) { stencil.push(box) }
    public mutating func pushBounds(_ box: Rect2D) { stencil.pushBounds(box) }
    public mutating func pushClip(_ image: Bitmap, _ placement: AffineTransform2D, usesBrightness: Bool = false) { stencil.push(image, placement, usesBrightness: usesBrightness, sampling) }
    public mutating func popClip() { stencil.pop(to: stencil.count &- 1) }

    /// Puts a colour, multiplied by its opacity, on every pixel of a clip.
    @inline(__always) private mutating func blend(_ clip: Stencil.Clip, _ make: (Int, Int) -> SIMD4<Float>) { Self.blend(clip, into: &layers[layers.count &- 1], mode, opacity, make) }
    @inline(__always) private static func blend(_ clip: Stencil.Clip, into layer: inout Layer, _ mode: ColorCompositeMode, _ opacity: Float, _ make: (Int, Int) -> SIMD4<Float>) {
        let r = clip.rect.intersection(layer.rect), l = layer.rect
        var out = layer.pixels.mutableSpan
        for y in r.y..<r.y &+ r.height {
            var at = (y &- l.y) &* l.width &+ r.x &- l.x, k = (y &- clip.rect.y) &* clip.rect.width &+ r.x &- clip.rect.x
            for x in r.x..<r.x &+ r.width {
                let cover = clip.mask.map { Float($0[k]) / 255 } ?? 1
                if cover > 0 {
                    let s = make(x, y) * opacity, below = out[at]
                    out[at] = mode == .srcOver ? s * cover + below * (1 - s.w * cover) : below + (mode.composite(s, over: below, isOpen: true) - below) * cover
                }
                at &+= 1; k &+= 1
            }
        }
    }
    private mutating func apply(_ paint: Paint, _ clip: Stencil.Clip) {
        switch paint {
        case .color(let c): let c = c.premultiplied; blend(clip) { _, _ in c }
        case .gradient(let g): if let shader = GradientShader(g, transform) { blend(clip) { shader.exact(Float($0) + 0.5, Float($1) + 0.5) } }
        }
    }

    public mutating func paint(_ paint: Paint) { apply(paint, stencil.clip) }
    public mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint) { apply(paint, stencil.cover(path, rule, transform)) }
    public mutating func fill(_ box: Rect2D, _ paint: Paint) { fill(Path(box), .nonZero, paint) }
    public mutating func fill(_ mask: Mask, _ paint: Paint) {
        let clip = stencil.clip, r = mask.rect.intersection(clip.rect)
        if r.isEmpty { return }
        var part = Stencil.part(mask.pixels, mask.rect, r)
        if let outer = clip.mask { Stencil.limit(&part, r, outer, clip.rect) }
        apply(paint, Stencil.Clip(rect: r, mask: part))
    }

    public mutating func pushGroup() { layers.append(Self.blank(clipRect)) }
    public mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) {
        let top = layers.removeLast(), area = mode == .srcOver ? Stencil.Clip(rect: top.rect, mask: nil) : stencil.clip, r = top.rect
        Self.blend(area, into: &layers[layers.count &- 1], mode, opacity) { x, y in
            x >= r.x && y >= r.y && x < r.x &+ r.width && y < r.y &+ r.height ? top.pixels[(y &- r.y) &* r.width &+ x &- r.x] : .zero
        }
    }
    /// Takes away the last group without putting it on what is below.
    public mutating func takeGroup() -> (rect: PixelRect, picture: DeepBitmap) {
        let top = layers.removeLast()
        return (top.rect, DeepBitmap(width: top.rect.width, height: top.rect.height, pixels: top.pixels))
    }
    public mutating func popMask(usesBrightness: Bool) {
        if usesBrightness {
            let i = layers.count &- 1
            for k in layers[i].pixels.indices { let c = layers[i].pixels[k]; layers[i].pixels[k] = SIMD4(0, 0, 0, min(max(c.x * 0.2125 + c.y * 0.7154 + c.z * 0.0721, 0), 1)) }
        }
        popGroup(.destIn, opacity: 1)
    }

    public mutating func draw(_ image: Bitmap, _ placement: AffineTransform2D) { draw(DeepBitmap(image), placement) }
    public mutating func draw(_ image: DeepBitmap, _ placement: AffineTransform2D) {
        let t = transform.concatenated(placement), w = image.width, h = image.height
        guard w > 0, h > 0, image.pixels.count >= w &* h else { return }
        // Made smaller first, so that no pixel is skipped.
        if sampling == .smooth, w > 1, h > 1, max(t.xx * t.xx + t.yx * t.yx, t.xy * t.xy + t.yy * t.yy) < 0.25 {
            return draw(image.half, placement.concatenated(.scale(sx: Float(w) / Float((w &+ 1) / 2), sy: Float(h) / Float((h &+ 1) / 2))))
        }
        guard let inverse = t.inverse else { return }
        let clip = stencil.cover(Path(Rect2D(minX: 0, minY: 0, maxX: Float(w), maxY: Float(h))), .nonZero, t), isSmooth = sampling == .smooth
        blend(clip) { x, y in
            let p = inverse.apply(Point2D(x: Float(x) + 0.5, y: Float(y) + 0.5))
            func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> { image.pixels[min(max(y, 0), h &- 1) &* w &+ min(max(x, 0), w &- 1)] }
            func whole(_ v: Float) -> Int { Int(min(max(v.rounded(.down), -2), 1e7)) }
            if !isSmooth { return pixel(whole(p.x), whole(p.y)) }
            let x0 = whole(p.x - 0.5), y0 = whole(p.y - 0.5), u = min(max(p.x - 0.5 - Float(x0), 0), 1), v = min(max(p.y - 0.5 - Float(y0), 0), 1)
            return (pixel(x0, y0) * (1 - u) + pixel(x0 &+ 1, y0) * u) * (1 - v) + (pixel(x0, y0 &+ 1) * (1 - u) + pixel(x0 &+ 1, y0 &+ 1) * u) * v
        }
    }
}

extension DeepBitmap {
    /// Half as wide and high. Each pixel is made of four.
    fileprivate var half: DeepBitmap {
        let w = (width &+ 1) / 2, h = (height &+ 1) / 2
        var out: [SIMD4<Float>] = []
        out.reserveCapacity(w &* h)
        for y in 0..<h {
            let a = y &* 2 &* width, b = min(y &* 2 &+ 1, height &- 1) &* width
            for x in 0..<w { let i = x &* 2, k = min(i &+ 1, width &- 1); out.append((pixels[a &+ i] + pixels[a &+ k] + pixels[b &+ i] + pixels[b &+ k]) * 0.25) }
        }
        return DeepBitmap(width: w, height: h, pixels: out)
    }
}
