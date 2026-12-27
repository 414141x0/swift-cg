// ImageCodecs/ImageFile.swift
// A file with pictures in it, of whatever kind.

public import ByteCodecs
public import Raster

public enum ImageFormat: Sendable, CaseIterable {
    case png, jpeg, gif, tiff, bmp, webp
    // Those of games, old programs and small devices.
    case ico, icns, qoi, tga, pnm, farbfeld, hdr, dds, pcx, sgi, phone, xpixmap, ora

    /// Whether there is a writer, too.
    public var canBeWritten: Bool { switch self { case .png, .jpeg, .gif, .tiff, .bmp, .webp, .ico, .qoi, .tga, .pnm: true; default: false } }
    /// Whether a file can have several pictures when it is written.
    public var canHaveMany: Bool { switch self { case .png, .gif, .tiff, .ico: true; default: false } }
}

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
        case .png: let p = try PNG(data.span); infos = p.infos; loopCount = p.loopCount
        case .jpeg: infos = [try JPEG.info(data.span)]; loopCount = nil
        case .gif: let g = try GIF(data.span); infos = g.infos; loopCount = g.loopCount
        case .tiff: infos = try TIFF.infos(data.span); loopCount = nil
        case .bmp: infos = [try BMP.info(data.span)]; loopCount = nil
        case .webp: let w = try WebP(data.span); infos = w.infos; loopCount = w.loopCount
        case .ico: infos = try ICO.infos(data.span); loopCount = nil
        case .icns: infos = try ICNS.infos(data.span); loopCount = nil
        case .qoi: infos = [try QOI.info(data.span)]; loopCount = nil
        case .tga: infos = [try TGA.info(data.span)]; loopCount = nil
        case .pnm: infos = [try PNM.info(data.span)]; loopCount = nil
        case .farbfeld: infos = [try Farbfeld.info(data.span)]; loopCount = nil
        case .hdr: infos = [try HDR.info(data.span)]; loopCount = nil
        case .dds: infos = [try DDS.info(data.span)]; loopCount = nil
        case .pcx: infos = [try PCX.info(data.span)]; loopCount = nil
        case .sgi: infos = [try SGI.info(data.span)]; loopCount = nil
        case .phone: infos = [try PhoneBitmap.info(data.span)]; loopCount = nil
        case .ora: infos = [try OpenRaster.info(data.span)]; loopCount = nil
        case .xpixmap: infos = [try XPixmap.info(data.span)]; loopCount = nil
        }
    }
    /// - Parameter isSmall: Whether an eighth of the width and height is enough. Only some formats can save time with that, and others don't care.
    public func pixels(at i: Int = 0, isSmall: Bool = false) throws(CodecError) -> ImagePixels {
        guard infos.indices ~= i else { throw .damaged }
        switch format {
        case .png: return try PNG(data.span).pixels(at: i, data.span)
        case .jpeg: return try JPEG.pixels(data.span, isSmall: isSmall)
        case .gif: return .plain(try GIF(data.span).frame(i, data.span))
        case .tiff: return try TIFF.pixels(data.span, at: i)
        case .bmp: return .plain(try BMP.decode(data.span))
        case .webp: return .plain(try WebP(data.span).frame(i, data.span))
        case .ico: return .plain(try ICO.decode(data.span, at: i))
        case .icns: return .plain(try ICNS.decode(data.span, at: i))
        case .qoi: return .plain(try QOI.decode(data.span))
        case .tga: return .plain(try TGA.decode(data.span))
        case .pnm: return try PNM.pixels(data.span)
        case .farbfeld: return .deep(try Farbfeld.decode(data.span))
        case .hdr: return .deep(try HDR.decode(data.span))
        case .dds: return .plain(try DDS.decode(data.span))
        case .pcx: return .plain(try PCX.decode(data.span))
        case .sgi: return try SGI.pixels(data.span)
        case .phone: return .plain(try PhoneBitmap.decode(data.span))
        case .ora: return .plain(try OpenRaster.decode(data.span))
        case .xpixmap: return .plain(try XPixmap.decode(data.span))
        }
    }

    /// The same with several cores, where a picture is large and its format allows it.
    public func pixels(concurrentlyAt i: Int) async throws(CodecError) -> ImagePixels {
        switch format {
        case .jpeg where i == 0 && infos[0].depth == 8: .plain(try await JPEG.decode(concurrently: data))
        case .webp where i == 0: .plain(try await WebP.decode(concurrently: data))
        default: try pixels(at: i)
        }
    }

    public static func format(of data: Span<UInt8>) -> ImageFormat? {
        let b = ByteView(data)
        switch b.u32(0) {
        case 0x8950_4E47: return .png
        case 0x4749_4638: return .gif
        case 0x5249_4646 where b.u32(8) == 0x5745_4250: return .webp
        case 0x4949_2A00, 0x4D4D_002A, 0x4949_2B00, 0x4D4D_002B: return .tiff
        case 0x716F_6966: return .qoi
        case 0x6963_6E73: return .icns
        case 0x4444_5320: return .dds
        case 0x504B_0304 where (try? OpenRaster.info(data)) != nil: return .ora
        case 0x6661_7262: return .farbfeld
        case 0x0000_0100: return .ico
        // A Targa may start like that, too.
        case 0x0000_0200 where (try? ICO.infos(data)) != nil: return .ico
        default: break
        }
        switch b.u16(0) {
        case 0xFFD8: return .jpeg
        case 0x424D: return .bmp
        case 0x233F: return .hdr
        case 474: return .sgi
        case 0x5031...0x5037: return .pnm
        default: break
        }
        if (try? PCX.info(data)) != nil { return .pcx }
        if XPixmap.isXPM(data) || XPixmap.isXBM(data) { return .xpixmap }
        // These have no name of their own, but all has to fit.
        if (try? PhoneBitmap.info(data)) != nil { return .phone }
        return (try? TGA.info(data)) != nil ? .tga : nil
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
        case .webp: self = try WebP(data).frame(0, data)
        case .ico: self = try ICO.decode(data)
        case .icns: self = try ICNS.decode(data)
        case .qoi: self = try QOI.decode(data)
        case .tga: self = try TGA.decode(data)
        case .pnm: self = try PNM.pixels(data).bitmap
        case .farbfeld: self = try Farbfeld.decode(data).bitmap
        case .hdr: self = try HDR.decode(data).bitmap
        case .dds: self = try DDS.decode(data)
        case .pcx: self = try PCX.decode(data)
        case .sgi: self = try SGI.pixels(data).bitmap
        case .phone: self = try PhoneBitmap.decode(data)
        case .ora: self = try OpenRaster.decode(data)
        case .xpixmap: self = try XPixmap.decode(data)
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
