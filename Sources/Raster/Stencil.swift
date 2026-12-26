// Raster/Stencil.swift
// Where something can be drawn, and how much of each pixel a shape covers. It is the same for all kinds of pixels.

import SIMDKit

struct Stencil: Sendable {
    /// `bounds` is what `rect` would be if pixels could be cut.
    struct Clip: Sendable { var rect: PixelRect, mask: [UInt8]?, bounds = Rect2D.zero }

    private var clips: [Clip], transforms: [AffineTransform2D]
    var builder = CoverageBuilder(), isSmooth = true

    init(_ rect: PixelRect, _ transform: AffineTransform2D) {
        clips = [Clip(rect: rect, mask: nil, bounds: Rect2D(rect))]
        transforms = [transform]
    }
    var transform: AffineTransform2D { transforms[transforms.count &- 1] }
    mutating func push(_ t: AffineTransform2D) { transforms.append(transform.concatenated(t)) }
    mutating func popTransform() { transforms.removeLast() }

    /// The one that counts. All others are in it.
    var clip: Clip { clips[clips.count &- 1] }
    var count: Int { clips.count }
    mutating func pop(to n: Int) { clips.removeLast(clips.count &- n) }
    private mutating func add(_ c: Clip, _ bounds: Rect2D) {
        clips.append(Clip(rect: c.rect, mask: c.mask, bounds: clip.bounds.intersection(bounds)))
    }

    /// The part of a shape that is inside the current clip.
    mutating func cover(_ path: Path, _ rule: FillRule, _ t: AffineTransform2D) -> Clip {
        let clip = clip, all = PixelRect(around: path.bounds(t)), r = clip.rect.intersection(all)
        if r.isEmpty { return Clip(rect: r, mask: nil) }
        builder.begin(r, isInside: r == all)
        builder.draw(path, t)
        var mask = builder.finish(rule).pixels
        if !isSmooth { for i in mask.indices { mask[i] = mask[i] >= 128 ? 255 : 0 } }
        if let outer = clip.mask { Self.limit(&mask, r, outer, clip.rect) }
        return Clip(rect: r, mask: mask)
    }
    static func limit(_ mask: inout [UInt8], _ r: PixelRect, _ outer: [UInt8], _ o: PixelRect) {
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

    mutating func push(_ path: Path, _ rule: FillRule) { add(cover(path, rule, transform), path.bounds(transform)) }
    /// Limits what follows to a box, whose edges may go through pixels if it isn't turned.
    mutating func push(_ box: Rect2D) {
        let t = transform
        if t.isUpright {
            let b = Path(box).bounds(t)
            if b.minX == b.minX.rounded(), b.maxX == b.maxX.rounded(), b.minY == b.minY.rounded(), b.maxY == b.maxY.rounded() { return pushBounds(box) }
        }
        push(Path(box), .nonZero)
    }
    mutating func pushBounds(_ box: Rect2D) {
        let t = transform
        guard t.isUpright else { push(Path(box), .nonZero); return }
        // Half-covered pixels at the edge would weaken shapes that end there too.
        let b = Path(box).bounds(t), outer = clip, r = PixelRect(around: b).intersection(outer.rect)
        guard let mask = outer.mask else { add(Clip(rect: r, mask: nil), b); return }
        add(Clip(rect: r, mask: Self.part(mask, outer.rect, r)), b)
    }
    static func part(_ mask: [UInt8], _ outer: PixelRect, _ r: PixelRect) -> [UInt8] {
        var part: [UInt8] = []
        part.reserveCapacity(r.width &* r.height)
        for y in 0..<r.height {
            let from = (r.y &+ y &- outer.y) &* outer.width &+ r.x &- outer.x
            part.append(contentsOf: mask[from..<from &+ r.width])
        }
        return part
    }
    /// Limits what follows by the opacity of a picture.
    mutating func push(_ image: Bitmap, _ placement: AffineTransform2D, usesBrightness: Bool, _ sampling: Sampling) {
        let r = clip.rect
        var c = Canvas(r)
        c.sampling = sampling
        c.draw(image, transform.concatenated(placement))
        let from = c.bitmap().pixels, n = r.width &* r.height
        var mask = [UInt8](capacity: n) { out in
            for i in 0..<n {
                let p = i &* 4
                if usesBrightness { out.append(UInt8(truncatingIfNeeded: (UInt32(from[p]) &* 54 &+ UInt32(from[p &+ 1]) &* 183 &+ UInt32(from[p &+ 2]) &* 19 &+ 128) &>> 8)) } else { out.append(from[p &+ 3]) }
            }
        }
        let outer = clip
        if let m = outer.mask { Self.limit(&mask, r, m, outer.rect) }
        add(Clip(rect: r, mask: mask), Path(Rect2D(minX: 0, minY: 0, maxX: Float(image.width), maxY: Float(image.height))).bounds(transform.concatenated(placement)))
    }
}
