// CG/Board.swift
// What a context draws on: pixels with 256 steps for each number, or with as many as there are.

import Raster

struct Board {
    /// Has no pixels if there are deep ones.
    var plain: Canvas, deep: DeepCanvas?

    init(_ rect: PixelRect, isDeep: Bool, transform: AffineTransform2D = .identity) {
        plain = Canvas(isDeep ? .zero : rect, transform: transform)
        deep = isDeep ? DeepCanvas(rect, transform: transform) : nil
    }
    enum Pixels: Sendable {
        case plain(Bitmap), deep(DeepBitmap)
        var opacities: [UInt8] { switch self { case .plain(let b): b.opacities; case .deep(let b): b.opacities } }
        var width: Int { switch self { case .plain(let b): b.width; case .deep(let b): b.width } }
        var height: Int { switch self { case .plain(let b): b.height; case .deep(let b): b.height } }
        /// With 256 steps, whatever it was.
        var bitmap: Bitmap { switch self { case .plain(let b): b; case .deep(let b): b.bitmap } }
        var deepBitmap: DeepBitmap { switch self { case .plain(let b): DeepBitmap(b); case .deep(let b): b } }
    }
    var picture: Pixels { deep.map { .deep($0.bitmap()) } ?? .plain(plain.bitmap()) }
    var rect: PixelRect { deep?.rect ?? plain.rect }

    var mode: ColorCompositeMode { get { deep?.mode ?? plain.mode } set { if deep != nil { deep!.mode = newValue } else { plain.mode = newValue } } }
    var opacity: Float { get { deep?.opacity ?? plain.opacity } set { if deep != nil { deep!.opacity = newValue } else { plain.opacity = newValue } } }
    var sampling: Sampling { get { deep?.sampling ?? plain.sampling } set { if deep != nil { deep!.sampling = newValue } else { plain.sampling = newValue } } }
    var isSmooth: Bool { get { deep?.isSmooth ?? plain.isSmooth } set { if deep != nil { deep!.isSmooth = newValue } else { plain.isSmooth = newValue } } }

    var transform: AffineTransform2D { deep?.transform ?? plain.transform }
    var clipCount: Int { deep?.clipCount ?? plain.clipCount }
    var clipRect: PixelRect { deep?.clipRect ?? plain.clipRect }
    var clipBounds: Rect2D { deep?.clipBounds ?? plain.clipBounds }
    mutating func popClips(to n: Int) { if deep != nil { deep!.popClips(to: n) } else { plain.popClips(to: n) } }
    mutating func pushClip(_ p: Path, _ rule: FillRule) { if deep != nil { deep!.pushClip(p, rule) } else { plain.pushClip(p, rule) } }
    mutating func pushClip(_ r: Rect2D) { if deep != nil { deep!.pushClip(r) } else { plain.pushClip(r) } }
    mutating func pushClip(_ image: Bitmap, _ t: AffineTransform2D, usesBrightness: Bool) {
        if deep != nil { deep!.pushClip(image, t, usesBrightness: usesBrightness) } else { plain.pushClip(image, t, usesBrightness: usesBrightness) }
    }
    mutating func paint(_ p: Paint) { if deep != nil { deep!.paint(p) } else { plain.paint(p) } }
    mutating func fill(_ path: Path, _ rule: FillRule, _ p: Paint) { if deep != nil { deep!.fill(path, rule, p) } else { plain.fill(path, rule, p) } }
    mutating func fill(_ box: Rect2D, _ p: Paint) { if deep != nil { deep!.fill(box, p) } else { plain.fill(box, p) } }
    mutating func fill(_ mask: Mask, _ p: Paint) { if deep != nil { deep!.fill(mask, p) } else { plain.fill(mask, p) } }
    mutating func pushGroup() { if deep != nil { deep!.pushGroup() } else { plain.pushGroup() } }
    mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) { if deep != nil { deep!.popGroup(mode, opacity: opacity) } else { plain.popGroup(mode, opacity: opacity) } }
    /// Takes away the last group without putting it on what is below.
    mutating func takeGroup() -> (rect: PixelRect, picture: Pixels) {
        if deep != nil { let g = deep!.takeGroup(); return (g.rect, .deep(g.picture)) }
        let g = plain.takeGroup()
        return (g.rect, .plain(g.picture))
    }
    mutating func draw(_ image: Pixels, _ t: AffineTransform2D, isOpaque: Bool = false) {
        if deep != nil { deep!.draw(image.deepBitmap, t); return }
        plain.draw(image.bitmap, t, isOpaque: isOpaque)
    }
}
