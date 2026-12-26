// CG/Image.swift
// Pictures, and the ways to write their pixels as bytes.

import Raster

public enum CGImageAlphaInfo: UInt32, Sendable { case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly }
public enum CGInterpolationQuality: Int32, Sendable { case `default`, none, low, high, medium }
public enum CGImageByteOrderInfo: UInt32, Sendable {
    case orderDefault = 0, order16Little = 0x1000, order32Little = 0x2000, order16Big = 0x3000, order32Big = 0x4000
}

public struct CGBitmapInfo: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let alphaInfoMask = Self(rawValue: 0x1F), byteOrderMask = Self(rawValue: 0x7000), floatComponents = Self(rawValue: 0x100)
    public static let byteOrder16Little = Self(rawValue: 0x1000), byteOrder32Little = Self(rawValue: 0x2000), byteOrder16Big = Self(rawValue: 0x3000), byteOrder32Big = Self(rawValue: 0x4000)
}

/// Bytes for a picture or a font.
public final class CGDataProvider: Sendable {
    public let data: [UInt8]?
    public init?(data: [UInt8]) { self.data = data }
}

/// How pixels are laid out.
struct PixelLayout: Equatable, Sendable {
    let info: UInt32, isGray: Bool, bits: Int
    var alpha: CGImageAlphaInfo { CGImageAlphaInfo(rawValue: info & 0x1F) ?? .none }
    /// How many numbers a pixel has, and how many bytes.
    var components: Int { alpha == .alphaOnly ? 1 : isGray ? alpha == .none ? 1 : 2 : alpha == .none ? 3 : 4 }
    var bytes: Int { components * bits / 8 }
    var isFloat: Bool { info & 0x100 != 0 }
    var isDeep: Bool { bits > 8 }
    static let standard = PixelLayout(info: 1, isGray: false, bits: 8)

    /// `nil` if it isn't one that we can read and write.
    init?(_ info: UInt32, _ space: CGColorSpace?, bits: Int, bitsPerPixel: Int? = nil) {
        self.init(info: info, isGray: space.map { $0.numberOfComponents == 1 } ?? false, bits: bits)
        guard bits == 8 || bits == 16 || bits == 32, isFloat ? bits > 8 : bits < 32, info & 0x1F <= 7, info & 0xE00 == 0, bitsPerPixel.map({ $0 == bytes * 8 }) ?? true else { return nil }
        let order = info & 0x7000, little: UInt32 = bits == 16 ? 0x1000 : 0x2000, big: UInt32 = bits == 16 ? 0x3000 : 0x4000
        guard order == 0 || (bits > 8 || components == 4) && (order == little || order == big) else { return nil }
        if let s = space { switch s.kind { case .rgb, .gray: break; case .indexed: if bits > 8 || alpha != .none { return nil }; case .xyz, .lab, .cmyk, .pattern: return nil } } else if alpha != .alphaOnly { return nil }
    }
    private init(info: UInt32, isGray: Bool, bits: Int) { self.info = info; self.isGray = isGray; self.bits = bits }
    /// The same with colours multiplied by the opacity, to draw into.
    var drawable: UInt32 { info & ~0x1F | (isGray || alpha == .alphaOnly ? alpha.rawValue : alpha == .last || alpha == .none ? 1 : alpha == .first ? 2 : alpha == .noneSkipLast ? 1 : alpha == .noneSkipFirst ? 2 : alpha.rawValue) }

    /// Where red, green, blue and opacity are within a pixel, counted in numbers.
    private var places: SIMD4<Int> {
        let isFirst = alpha == .premultipliedFirst || alpha == .first || alpha == .noneSkipFirst
        if isGray { return isFirst ? SIMD4(1, 1, 1, 0) : SIMD4(0, 0, 0, 1) }
        let p = isFirst ? SIMD4(1, 2, 3, 0) : SIMD4(0, 1, 2, 3)
        return bits == 8 && info & 0x7000 == 0x2000 ? 3 &- p : p
    }
    var hasOpacity: Bool { alpha != .none && alpha != .noneSkipLast && alpha != .noneSkipFirst }
    private var isPlain: Bool { alpha == .last || alpha == .first }

    func encode(_ from: Board.Pixels, bytesPerRow: Int) -> [UInt8] {
        let w = from.width, h = from.height, n = components
        if self == .standard, bytesPerRow == w * 4 { return from.bitmap.pixels }
        var out = [UInt8](repeating: 0, count: bytesPerRow * h), to = out.mutableSpan
        let p = places
        if isDeep {
            let pixels = from.deepBitmap.pixels, size = bits / 8, isLittle = info & 0x7000 == (bits == 16 ? 0x1000 : 0x2000)
            func put(_ v: Float, _ at: Int, _ to: inout MutableSpan<UInt8>) {
                let word: UInt32 = !isFloat ? UInt32(min(max(v, 0), 1) * 65535 + 0.5) : bits == 16 ? UInt32(Half.bits(v)) : v.bitPattern
                for k in 0..<size { to[at &+ (isLittle ? k : size &- 1 &- k)] = UInt8(truncatingIfNeeded: word &>> UInt32(k &* 8)) }
            }
            for y in 0..<h { for x in 0..<w {
                var c = pixels[y &* w &+ x]
                let at = y &* bytesPerRow &+ x &* n &* size
                if alpha == .alphaOnly { put(c.w, at, &to); continue }
                if isPlain, c.w > 0 { c = SIMD4(c.x / c.w, c.y / c.w, c.z / c.w, c.w) }
                if isGray { put(c.x, at &+ p.x &* size, &to) } else { put(c.x, at &+ p.x &* size, &to); put(c.y, at &+ p.y &* size, &to); put(c.z, at &+ p.z &* size, &to) }
                if n == 4 || n == 2 { put(hasOpacity ? c.w : 1, at &+ p.w &* size, &to) }
            } }
            return out
        }
        let pixels = from.bitmap.pixels.span, only = isGray ? 0 : 3
        for y in 0..<h {
            for x in 0..<w {
                let i = (y &* w &+ x) &* 4, k = y &* bytesPerRow &+ x &* n
                if n == 1 { to[k] = pixels[i &+ only]; continue }
                let a = Int(pixels[i &+ 3])
                @inline(__always) func part(_ v: UInt8) -> UInt8 { isPlain && a != 255 && a != 0 ? UInt8(min((Int(v) &* 255 &+ a / 2) / a, 255)) : v }
                to[k &+ p.x] = part(pixels[i])
                if !isGray { to[k &+ p.y] = part(pixels[i &+ 1]); to[k &+ p.z] = part(pixels[i &+ 2]) }
                if n != 3 { to[k &+ p.w] = pixels[i &+ 3] }
            }
        }
        return out
    }

    /// `nil` if there are too few bytes.
    /// - Parameter table: The colours that the numbers stand for, if they aren't colours themselves.
    func decode(_ bytes: [UInt8], _ width: Int, _ height: Int, bytesPerRow: Int, _ table: [SIMD4<UInt8>]? = nil) -> Board.Pixels? {
        let n = components
        guard width > 0, height > 0, width < 1 << 24, height < 1 << 24, bytesPerRow >= width * self.bytes, bytes.count >= bytesPerRow * (height - 1) + width * self.bytes else { return nil }
        if self == .standard, bytesPerRow == width * 4, bytes.count == bytesPerRow * height { return .plain(Bitmap(width: width, height: height, pixels: bytes)) }
        let from = bytes.span, p = places
        if isDeep {
            let size = bits / 8, isLittle = info & 0x7000 == (bits == 16 ? 0x1000 : 0x2000)
            func number(_ at: Int) -> Float {
                var word: UInt32 = 0
                for k in 0..<size { word |= UInt32(from[at &+ (isLittle ? k : size &- 1 &- k)]) &<< UInt32(k &* 8) }
                let v = !isFloat ? Float(word) / 65535 : bits == 16 ? Half.number(UInt16(truncatingIfNeeded: word)) : Float(bitPattern: word)
                return v.isFinite ? v : 0
            }
            var out: [SIMD4<Float>] = []
            out.reserveCapacity(width * height)
            for y in 0..<height { for x in 0..<width {
                let at = y &* bytesPerRow &+ x &* n &* size
                if alpha == .alphaOnly { out.append(SIMD4(0, 0, 0, min(max(number(at), 0), 1))); continue }
                let a = hasOpacity ? min(max(number(at &+ p.w &* size), 0), 1) : 1, r = number(at &+ p.x &* size)
                let c = isGray ? SIMD4(r, r, r, a) : SIMD4(r, number(at &+ p.y &* size), number(at &+ p.z &* size), a)
                out.append(isPlain ? c.premultiplied : c)
            } }
            return .deep(DeepBitmap(width: width, height: height, pixels: out))
        }
        var out = Bitmap(width: width, height: height, pixels: [UInt8](repeating: 255, count: width * height * 4)), to = out.pixels.mutableSpan
        for y in 0..<height {
            for x in 0..<width {
                let i = y &* bytesPerRow &+ x &* n, k = (y &* width &+ x) &* 4
                if n == 1 {
                    let v = from[i]
                    if let table { let c = table[min(Int(v), table.count &- 1)]; for j in 0..<4 { to[k &+ j] = c[j] } }
                    else if isGray { to[k] = v; to[k &+ 1] = v; to[k &+ 2] = v } else { to[k] = 0; to[k &+ 1] = 0; to[k &+ 2] = 0; to[k &+ 3] = v }
                    continue
                }
                let a = hasOpacity ? from[i &+ p.w] : 255
                @inline(__always) func part(_ v: UInt8) -> UInt8 { isPlain && a != 255 ? UInt8(truncatingIfNeeded: (Int(v) &* Int(a) &+ 127) / 255) : v }
                to[k] = part(from[i &+ p.x]); to[k &+ 1] = part(from[i &+ p.y]); to[k &+ 2] = part(from[i &+ p.z]); to[k &+ 3] = a
            }
        }
        return .plain(out)
    }
    /// Pictures without opacity cover everything.
    func opaque(_ b: Board.Pixels) -> Board.Pixels {
        if hasOpacity { return b }
        switch b {
        case .plain(var b):
            for i in stride(from: 3, to: b.pixels.count, by: 4) where b.pixels[i] != 255 { b.pixels[i] = 255 }
            return .plain(b)
        case .deep(var b):
            for i in b.pixels.indices { b.pixels[i].w = 1 }
            return .deep(b)
        }
    }
}

/// Floating-point numbers of 16 bits, which not every processor has.
enum Half {
    static func number(_ b: UInt16) -> Float {
        let sign = UInt32(b & 0x8000) << 16, e = UInt32(b >> 10 & 31), m = UInt32(b & 1023)
        if e == 0 { return Float(bitPattern: sign | (Float(m) * 0x1p-24).bitPattern) }
        return Float(bitPattern: sign | (e == 31 ? 255 : e + 112) << 23 | m << 13)
    }
    static func bits(_ v: Float) -> UInt16 {
        let sign = UInt16(truncatingIfNeeded: v.bitPattern >> 16) & 0x8000, a = v.magnitude
        if a.isNaN { return 0x7E00 }
        if a >= 65520 { return sign | 0x7C00 }
        if a < 0x1p-14 { return sign | UInt16((a * 0x1p24).rounded(.toNearestOrEven)) }
        // Rounded to the nearest, and to an even one between two. It may go over into the exponent.
        let b = a.bitPattern - 112 << 23, low = b & 0x1FFF, whole = b >> 13
        return sign | UInt16(truncatingIfNeeded: whole + (low > 0x1000 || low == 0x1000 && whole & 1 == 1 ? 1 : 0))
    }
}

public final class CGImage: Sendable {
    let picture: Board.Pixels
    private let layout: PixelLayout
    public let colorSpace: CGColorSpace?
    public let bytesPerRow: Int
    public let shouldInterpolate: Bool
    public let renderingIntent: CGColorRenderingIntent
    /// Whether it is only a shape, to be filled with a colour.
    public let isMask: Bool
    /// How much brighter than white its brightest pixels are meant to be, or 0 if it doesn't say.
    public let contentHeadroom: Float

    /// The picture in another size and with other colours.
    func drawn(in space: CGColorSpace, width w: Int, height h: Int, isDeep: Bool) -> (pixels: Board.Pixels, isOpaque: Bool) {
        if isDeep || picture.isDeep {
            let p = picture.deepBitmap, c = colorSpace.map { $0.convert(p, to: space) } ?? p
            if isDeep { return (.deep(c), false) }
            return size(c.bitmap, w, h)
        }
        return size(colorSpace.map { $0.convert(picture.bitmap, to: space) } ?? picture.bitmap, w, h)
    }
    private func size(_ p: Bitmap, _ w: Int, _ h: Int) -> (Board.Pixels, Bool) {
        let b = w == width && h == height ? p : p.resampled(width: w, height: h, from: Rect2D(minX: 0, minY: 0, maxX: Float(width), maxY: Float(height)))
        return (.plain(b), !layout.hasOpacity || b.isOpaque)
    }

    init(_ picture: Board.Pixels, _ layout: PixelLayout, _ space: CGColorSpace?, bytesPerRow: Int, interpolates: Bool = true, _ intent: CGColorRenderingIntent = .defaultIntent, isMask: Bool = false, headroom: Float = 0) {
        self.picture = picture; self.layout = layout; colorSpace = space; self.bytesPerRow = bytesPerRow; shouldInterpolate = interpolates; renderingIntent = intent; self.isMask = isMask; contentHeadroom = headroom
    }
    private func with(_ picture: Board.Pixels, _ layout: PixelLayout? = nil, bytesPerRow: Int? = nil) -> CGImage {
        CGImage(picture, layout ?? self.layout, colorSpace, bytesPerRow: bytesPerRow ?? self.bytesPerRow, interpolates: shouldInterpolate, renderingIntent, isMask: isMask, headroom: contentHeadroom)
    }
    /// Pixels that somebody has read already, one after the other from the top left, with colours multiplied by the opacity.
    package convenience init(_ b: Bitmap, _ space: CGColorSpace, isOpaque: Bool) {
        let isGray = space.numberOfComponents == 1, l = PixelLayout(isOpaque ? isGray ? 0 : 5 : 1, space, bits: 8)!
        self.init(.plain(b), l, space, bytesPerRow: b.width * l.bytes)
    }
    package convenience init(_ b: DeepBitmap, _ space: CGColorSpace, isOpaque: Bool) {
        let isGray = space.numberOfComponents == 1, l = PixelLayout(0x1000 | (isOpaque ? isGray ? 0 : 5 : 1), space, bits: 16)!
        self.init(.deep(b), l, space, bytesPerRow: b.width * l.bytes)
    }
    /// What it is made of. A picture with 8 bits has no deep one.
    package var bitmap: Bitmap { picture.bitmap }
    package var deepBitmap: DeepBitmap? { if case .deep(let b) = picture { b } else { nil } }

    /// Pixels have 8 or 16 bits for each number, or are floating-point numbers of 16 or 32 bits. `nil` for others, and if there are too few bytes.
    /// - Parameter decode: What the least and the most that each number can be stand for, usually 0 and 1. Only for pixels with 8 bits.
    public convenience init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: CGBitmapInfo, provider: CGDataProvider,
                             decode: [CGFloat]?, shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        guard let layout = PixelLayout(bitmapInfo.rawValue, space, bits: bitsPerComponent, bitsPerPixel: bitsPerPixel), var data = provider.data else { return nil }
        if let d = decode, bitsPerComponent == 8, d.count >= space.numberOfComponents * 2 {
            let n = layout.components, colors = space.numberOfComponents
            for i in data.indices { let k = i % bytesPerRow % n; if k < colors { let v = d[k * 2] + CGFloat(data[i]) / 255 * (d[k * 2 + 1] - d[k * 2]); data[i] = UInt8(min(max(v, 0), 1) * 255 + 0.5) } }
        }
        if let base = space.baseColorSpace, let table = space.colorTable {
            // Numbers in a table become colours of its own space.
            let n = base.numberOfComponents, shown = base.model == .rgb || base.model == .monochrome ? base : CGColorSpace.srgb
            let colors = (0..<table.count / n).map { i in
                let c = base.convert((0..<n).map { CGFloat(table[i * n + $0]) / 255 }, to: shown).map { UInt8($0 * 255 + 0.5) }
                return SIMD4(c[0], c[min(1, c.count - 1)], c[min(2, c.count - 1)], 255)
            }
            guard let picture = layout.decode(data, width, height, bytesPerRow: bytesPerRow, colors) else { return nil }
            self.init(picture, .standard, shown.model == .rgb ? shown : .srgb, bytesPerRow: width * 4, interpolates: shouldInterpolate, intent)
            return
        }
        guard let picture = layout.decode(data, width, height, bytesPerRow: bytesPerRow) else { return nil }
        self.init(picture, layout, space, bytesPerRow: bytesPerRow, interpolates: shouldInterpolate, intent)
    }
    /// A shape. Where a number is 0 it is filled, and where it is as large as can be, nothing is, unless `decode` says it the other way around.
    /// - Parameter bitsPerComponent: 1 or 8, the same as `bitsPerPixel`.
    public convenience init?(maskWidth width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, provider: CGDataProvider, decode: [CGFloat]?, shouldInterpolate: Bool) {
        guard let data = provider.data, width > 0, height > 0, bitsPerComponent == bitsPerPixel, bitsPerPixel == 1 || bitsPerPixel == 8, bytesPerRow >= (width * bitsPerPixel + 7) / 8, data.count >= bytesPerRow * (height - 1) + (width * bitsPerPixel + 7) / 8 else { return nil }
        let isTurned = decode.map { $0.count > 1 && $0[0] > $0[1] } ?? false
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let v = bitsPerPixel == 8 ? data[y * bytesPerRow + x] : data[y * bytesPerRow + x / 8] >> UInt8(7 - x & 7) & 1 != 0 ? 255 : 0
            out[(y * width + x) * 4 + 3] = isTurned ? v : 255 - v
        } }
        self.init(.plain(Bitmap(width: width, height: height, pixels: out)), PixelLayout(7, nil, bits: 8)!, nil, bytesPerRow: width, interpolates: shouldInterpolate, isMask: true)
    }

    public var width: Int { picture.width }
    public var height: Int { picture.height }
    public var bitsPerComponent: Int { layout.bits }
    public var bitsPerPixel: Int { layout.bytes * 8 }
    public var alphaInfo: CGImageAlphaInfo { layout.alpha }
    public var bitmapInfo: CGBitmapInfo { CGBitmapInfo(rawValue: layout.info) }
    public var byteOrderInfo: CGImageByteOrderInfo { CGImageByteOrderInfo(rawValue: layout.info & 0x7000) ?? .orderDefault }
    /// The pixels as bytes, in the order that `bitmapInfo` says.
    public var dataProvider: CGDataProvider? { CGDataProvider(data: layout.encode(picture, bytesPerRow: bytesPerRow)) }

    public func copy() -> CGImage? { with(picture) }
    /// The numbers stay and mean something else.
    public func copy(colorSpace space: CGColorSpace) -> CGImage? {
        guard space.model == colorSpace?.model else { return nil }
        return CGImage(picture, layout, space, bytesPerRow: bytesPerRow, interpolates: shouldInterpolate, renderingIntent, headroom: contentHeadroom)
    }
    /// The part inside a rectangle, which counts from the top left.
    public func cropping(to rect: CGRect) -> CGImage? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        if r.isEmpty { return nil }
        let x = Int(r.minX), y = Int(r.minY), w = Int(r.width), h = Int(r.height)
        func cut<T>(_ all: [T], _ n: Int) -> [T] {
            var part: [T] = []
            part.reserveCapacity(w * h * n)
            for row in y..<y + h { let i = (row * width + x) * n; part.append(contentsOf: all[i..<i + w * n]) }
            return part
        }
        let part: Board.Pixels = switch picture { case .plain(let b): .plain(Bitmap(width: w, height: h, pixels: cut(b.pixels, 4))); case .deep(let b): .deep(DeepBitmap(width: w, height: h, pixels: cut(b.pixels, 1))) }
        return with(part, bytesPerRow: w * layout.bytes)
    }
    /// The picture where `mask` lets it be seen: where it would be filled if it is a mask, and where it is white if it is a grey picture. The mask is made as large as the picture.
    public func masking(_ mask: CGImage) -> CGImage? {
        guard mask.isMask || mask.colorSpace?.model == .monochrome, !isMask else { return nil }
        let m = mask.picture.bitmap, s = m.width == width && m.height == height ? m : m.resampled(width: width, height: height, from: Rect2D(minX: 0, minY: 0, maxX: Float(m.width), maxY: Float(m.height))), k = mask.isMask ? 3 : 0
        return shown { i in Float(s.pixels[i * 4 + k]) / 255 }
    }
    /// The picture without pixels of some colours. `components` has the least and the most, from 0 to 255, of each number of such a colour.
    public func copy(maskingColorComponents c: [CGFloat]) -> CGImage? {
        guard !isMask, !layout.hasOpacity, let n = colorSpace?.numberOfComponents, c.count >= n * 2 else { return nil }
        let p = picture.bitmap.pixels
        return shown { i in (0..<n).allSatisfy { CGFloat(p[i * 4 + $0]) >= c[$0 * 2] && CGFloat(p[i * 4 + $0]) <= c[$0 * 2 + 1] } ? 0 : 1 }
    }
    private func shown(_ share: (Int) -> Float) -> CGImage {
        let info = layout.info & 0x100 | 1 | (layout.isDeep ? layout.info & 0x7000 : 0)
        let out: Board.Pixels
        switch picture {
        case .plain(var b):
            for i in 0..<width * height { let v = share(i); if v < 1 { for k in 0..<4 { b.pixels[i * 4 + k] = UInt8(Float(b.pixels[i * 4 + k]) * v + 0.5) } } }
            out = .plain(b)
        case .deep(var b):
            for i in b.pixels.indices { b.pixels[i] *= share(i) }
            out = .deep(b)
        }
        let l = PixelLayout(info, colorSpace, bits: layout.bits) ?? layout
        return with(out, l, bytesPerRow: width * l.bytes)
    }
    /// The picture with another idea of how bright its brightest pixels are.
    public func copy(contentHeadroom: Float) -> CGImage? {
        guard contentHeadroom >= 1 || contentHeadroom == 0 else { return nil }
        return CGImage(picture, layout, colorSpace, bytesPerRow: bytesPerRow, interpolates: shouldInterpolate, renderingIntent, isMask: isMask, headroom: contentHeadroom)
    }
    /// The brightest pixel, where 1 is white.
    public var calculatedContentHeadroom: Float {
        guard let s = colorSpace else { return 1 }
        let p = picture.deepBitmap.pixels
        var most: Float = 1
        for c in p where c.w > 0 && max(c.x, c.y, c.z) > (s.isHDR() ? 0 : 1) {
            let v = s.convert(SIMD4<Double>(c) / Double(c.w), to: .flat)
            most = max(most, Float(max(v.x, v.y, v.z)))
        }
        return most
    }
}
extension Board.Pixels { var isDeep: Bool { if case .deep = self { true } else { false } } }
