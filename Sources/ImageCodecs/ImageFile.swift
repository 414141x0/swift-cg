// ImageCodecs/ImageFile.swift
// A file with pictures in it, of whatever kind.

public import ByteCodecs
public import Raster

public enum ImageFormat: Sendable, CaseIterable { case png, jpeg, gif, tiff, bmp }

/// What a file says about one of its pictures.
public struct ImageInfo: Sendable {
    public var width = 0, height = 0
    /// How many bits a number has in the file.
    public var depth = 8
    public var hasOpacity = false, isGray = false
    /// How it has to be turned to be seen as it was meant, from 1 for not at all to 8, as Exif counts.
    public var orientation = 1
    /// Pixels per inch, across and down.
    public var density: SIMD2<Double>?
    /// An ICC profile, which says what the colours are.
    public var profile: [UInt8]?
    /// How long it is shown if it moves, in seconds.
    public var delay: Double?
    /// What the camera or a program has written down.
    public var tags: [ImageTag] = []
    public init() {}
}

/// The pixels of a picture. Those with 16 bits lose nothing.
public enum ImagePixels: Sendable {
    case plain(Bitmap), deep(DeepBitmap)
    public var bitmap: Bitmap { switch self { case .plain(let b): b; case .deep(let b): b.bitmap } }
    public var width: Int { switch self { case .plain(let b): b.width; case .deep(let b): b.width } }
    public var height: Int { switch self { case .plain(let b): b.height; case .deep(let b): b.height } }
}

public struct ImageFile: Sendable {
    public let format: ImageFormat, data: [UInt8]
    /// One for each picture.
    public let infos: [ImageInfo]
    /// How often a picture that moves starts again, where 0 is for ever.
    public let loopCount: Int?

    /// Reads what there is, but no pixels yet.
    public init(_ data: [UInt8]) throws(CodecError) {
        guard let f = Self.format(of: data.span) else { throw .unsupported }
        format = f; self.data = data
        switch f {
        case .png: infos = [try PNG.info(data.span)]; loopCount = nil
        case .jpeg: infos = [try JPEG.info(data.span)]; loopCount = nil
        case .gif: let g = try GIF(data.span); infos = g.infos; loopCount = g.loopCount
        case .tiff: infos = try TIFF.infos(data.span); loopCount = nil
        case .bmp: infos = [try BMP.info(data.span)]; loopCount = nil
        }
    }
    /// - Parameter isSmall: Whether an eighth of the width and height is enough. Only some formats can save time with that, and others don't care.
    public func pixels(at i: Int = 0, isSmall: Bool = false) throws(CodecError) -> ImagePixels {
        guard infos.indices ~= i else { throw .damaged }
        switch format {
        case .png: return try PNG.pixels(data.span)
        case .jpeg: return .plain(try JPEG.decode(data.span, isSmall: isSmall))
        case .gif: return .plain(try GIF(data.span).frame(i, data.span))
        case .tiff: return try TIFF.pixels(data.span, at: i)
        case .bmp: return .plain(try BMP.decode(data.span))
        }
    }

    public static func format(of data: Span<UInt8>) -> ImageFormat? {
        let b = ByteView(data)
        switch b.u32(0) {
        case 0x8950_4E47: return .png
        case 0x4749_4638: return .gif
        case 0x4949_2A00, 0x4D4D_002A: return .tiff
        default: return b.u16(0) == 0xFFD8 ? .jpeg : b.u16(0) == 0x424D ? .bmp : nil
        }
    }
}

extension Bitmap {
    /// Reads the first picture of a file.
    public init(decoding data: Span<UInt8>) throws(CodecError) {
        switch ImageFile.format(of: data) {
        case .png: self = try PNG.decode(data)
        case .jpeg: self = try JPEG.decode(data)
        case .tiff: self = try TIFF.decode(data)
        case .gif: self = try GIF(data).frame(0, data)
        case .bmp: self = try BMP.decode(data)
        case nil: throw .unsupported
        }
    }
}

/// Puts files together.
struct ByteWriter {
    var bytes: [UInt8] = []
    var isLittle = false
    var count: Int { bytes.count }
    mutating func u8(_ v: Int) { bytes.append(UInt8(truncatingIfNeeded: v)) }
    mutating func u16(_ v: Int) { if isLittle { u8(v); u8(v &>> 8) } else { u8(v &>> 8); u8(v) } }
    mutating func u32(_ v: Int) { if isLittle { u16(v); u16(v &>> 16) } else { u16(v &>> 16); u16(v) } }
}

/// Colours that aren't multiplied by the opacity, as files want them.
@inline(__always) func plain(_ p: borrowing Span<UInt8>, _ i: Int) -> SIMD4<UInt8> {
    let a = Int(p[i &+ 3])
    if a == 255 { return SIMD4(p[i], p[i &+ 1], p[i &+ 2], 255) }
    if a == 0 { return .zero }
    @inline(__always) func part(_ v: UInt8) -> UInt8 { UInt8(min(255, (Int(v) &* 255 &+ a / 2) / a)) }
    return SIMD4(part(p[i]), part(p[i &+ 1]), part(p[i &+ 2]), UInt8(a))
}
/// And the other way around.
@inline(__always) func multiplied(_ c: SIMD4<UInt8>) -> SIMD4<UInt8> {
    if c.w == 255 { return c }
    @inline(__always) func times(_ v: UInt8) -> UInt8 { UInt8((Int(v) &* Int(c.w) &+ 127) / 255) }
    return SIMD4(times(c.x), times(c.y), times(c.z), c.w)
}
