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

/// How pixels are laid out. Each number has eight bits.
struct PixelLayout: Equatable, Sendable {
    let info: UInt32, isGray: Bool
    var alpha: CGImageAlphaInfo { CGImageAlphaInfo(rawValue: info & 0x1F) ?? .none }
    var bytes: Int { isGray || alpha == .alphaOnly ? 1 : alpha == .none ? 3 : 4 }
    static let standard = PixelLayout(info: 1, isGray: false)

    /// `nil` if it isn't one that we can read and write.
    init?(_ info: UInt32, _ space: CGColorSpace?, bits: Int, bitsPerPixel: Int? = nil) {
        self.init(info: info, isGray: space?.model == .monochrome)
        guard bits == 8, info & 0x1F <= 7, info & 0xF00 == 0, bitsPerPixel.map({ $0 == bytes * 8 }) ?? true else { return nil }
        let order = info & 0x7000
        guard order == 0 || bytes == 4 && (order == 0x2000 || order == 0x4000), space.map({ $0.model == .rgb || $0.model == .monochrome }) ?? (alpha == .alphaOnly) else { return nil }
        if isGray, alpha != .none, alpha != .alphaOnly { return nil }
    }
    private init(info: UInt32, isGray: Bool) { self.info = info; self.isGray = isGray }

    /// Where red, green, blue and opacity are within a pixel.
    private var places: SIMD4<Int> {
        let isFirst = alpha == .premultipliedFirst || alpha == .first || alpha == .noneSkipFirst
        let p = isFirst ? SIMD4(1, 2, 3, 0) : SIMD4(0, 1, 2, 3)
        return info & 0x7000 == 0x2000 ? 3 &- p : p
    }
    private var hasOpacity: Bool { alpha != .none && alpha != .noneSkipLast && alpha != .noneSkipFirst }

    func encode(_ from: Bitmap, bytesPerRow: Int) -> [UInt8] {
        let w = from.width, n = bytes
        if self == .standard, bytesPerRow == w * 4 { return from.pixels }
        var out = [UInt8](repeating: 0, count: bytesPerRow * from.height), to = out.mutableSpan
        let pixels = from.pixels.span, p = places, only = isGray ? 0 : 3
        for y in 0..<from.height {
            for x in 0..<w {
                let i = (y &* w &+ x) &* 4, k = y &* bytesPerRow &+ x &* n
                if n == 1 { to[k] = pixels[i &+ only]; continue }
                to[k &+ p.x] = pixels[i]; to[k &+ p.y] = pixels[i &+ 1]; to[k &+ p.z] = pixels[i &+ 2]
                if n == 4 { to[k &+ p.w] = pixels[i &+ 3] }
            }
        }
        return out
    }

    /// `nil` if there are too few bytes.
    func decode(_ bytes: [UInt8], _ width: Int, _ height: Int, bytesPerRow: Int) -> Bitmap? {
        let n = self.bytes
        guard width > 0, height > 0, bytesPerRow >= width * n, bytes.count >= bytesPerRow * (height - 1) + width * n else { return nil }
        if self == .standard, bytesPerRow == width * 4, bytes.count == bytesPerRow * height { return Bitmap(width: width, height: height, pixels: bytes) }
        var out = Bitmap(width: width, height: height, pixels: [UInt8](repeating: 255, count: width * height * 4)), to = out.pixels.mutableSpan
        let from = bytes.span, p = places, isPlain = alpha == .last || alpha == .first
        for y in 0..<height {
            for x in 0..<width {
                let i = y &* bytesPerRow &+ x &* n, k = (y &* width &+ x) &* 4
                if n == 1 {
                    let v = from[i]
                    if isGray { to[k] = v; to[k &+ 1] = v; to[k &+ 2] = v } else { to[k] = 0; to[k &+ 1] = 0; to[k &+ 2] = 0; to[k &+ 3] = v }
                    continue
                }
                let a = hasOpacity ? from[i &+ p.w] : 255
                @inline(__always) func part(_ v: UInt8) -> UInt8 { isPlain && a != 255 ? UInt8(truncatingIfNeeded: (Int(v) &* Int(a) &+ 127) / 255) : v }
                to[k] = part(from[i &+ p.x]); to[k &+ 1] = part(from[i &+ p.y]); to[k &+ 2] = part(from[i &+ p.z]); to[k &+ 3] = a
            }
        }
        return out
    }
    /// Pictures without opacity cover everything.
    func opaque(_ b: Bitmap) -> Bitmap {
        if hasOpacity { return b }
        var b = b
        for i in stride(from: 3, to: b.pixels.count, by: 4) where b.pixels[i] != 255 { b.pixels[i] = 255 }
        return b
    }
}

public final class CGImage: Sendable {
    let picture: Bitmap
    private let layout: PixelLayout
    public let colorSpace: CGColorSpace?
    public let bytesPerRow: Int
    public let shouldInterpolate: Bool
    public let renderingIntent: CGColorRenderingIntent

    /// The picture in another size and with other colours.
    func drawn(in space: CGColorSpace, width w: Int, height h: Int) -> Bitmap {
        let p = colorSpace.map { $0.convert(picture, to: space) } ?? picture
        if w == width, h == height { return p }
        return p.resampled(width: w, height: h, from: Rect2D(minX: 0, minY: 0, maxX: Float(width), maxY: Float(height)))
    }

    init(_ picture: Bitmap, _ layout: PixelLayout, _ space: CGColorSpace?, bytesPerRow: Int, interpolates: Bool = true, _ intent: CGColorRenderingIntent = .defaultIntent) {
        self.picture = picture; self.layout = layout; colorSpace = space; self.bytesPerRow = bytesPerRow; shouldInterpolate = interpolates; renderingIntent = intent
    }
    /// `nil` if there are too few bytes, or if they aren't pixels of eight bits per number.
    public convenience init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: CGBitmapInfo, provider: CGDataProvider,
                             decode: Never?, shouldInterpolate: Bool, intent: CGColorRenderingIntent) {
        guard let layout = PixelLayout(bitmapInfo.rawValue, space, bits: bitsPerComponent, bitsPerPixel: bitsPerPixel), let data = provider.data,
              let picture = layout.decode(data, width, height, bytesPerRow: bytesPerRow) else { return nil }
        self.init(picture, layout, space, bytesPerRow: bytesPerRow, interpolates: shouldInterpolate, intent)
    }

    public var width: Int { picture.width }
    public var height: Int { picture.height }
    public var bitsPerComponent: Int { 8 }
    public var bitsPerPixel: Int { layout.bytes * 8 }
    public var alphaInfo: CGImageAlphaInfo { layout.alpha }
    public var bitmapInfo: CGBitmapInfo { CGBitmapInfo(rawValue: layout.info) }
    public var byteOrderInfo: CGImageByteOrderInfo { CGImageByteOrderInfo(rawValue: layout.info & 0x7000) ?? .orderDefault }
    /// The pixels as bytes, in the order that `bitmapInfo` says.
    public var dataProvider: CGDataProvider? { CGDataProvider(data: layout.encode(picture, bytesPerRow: bytesPerRow)) }

    public func copy() -> CGImage? { CGImage(picture, layout, colorSpace, bytesPerRow: bytesPerRow, interpolates: shouldInterpolate, renderingIntent) }
    /// The numbers stay and mean something else.
    public func copy(colorSpace space: CGColorSpace) -> CGImage? {
        guard space.model == colorSpace?.model else { return nil }
        return CGImage(picture, layout, space, bytesPerRow: bytesPerRow, interpolates: shouldInterpolate, renderingIntent)
    }
    /// The part inside a rectangle, which counts from the top left.
    public func cropping(to rect: CGRect) -> CGImage? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        if r.isEmpty { return nil }
        let x = Int(r.minX), y = Int(r.minY), w = Int(r.width), h = Int(r.height)
        var part: [UInt8] = []
        part.reserveCapacity(w * h * 4)
        for row in y..<y + h { let i = (row * width + x) * 4; part.append(contentsOf: picture.pixels[i..<i + w * 4]) }
        return CGImage(Bitmap(width: w, height: h, pixels: part), layout, colorSpace, bytesPerRow: w * layout.bytes, interpolates: shouldInterpolate, renderingIntent)
    }
}
