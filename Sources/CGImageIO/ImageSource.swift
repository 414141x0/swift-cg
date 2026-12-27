// CGImageIO/ImageSource.swift
// Pictures from files.

import ByteCodecs
public import CG
public import ImageCodecs
import Raster

/// Reads a file with pictures. It looks at the pixels of one only when that is asked for.
public final class CGImageSource {
    public enum Status: Int32, Sendable { case unexpectedEOF = -5, invalidData, unknownType, readingHeader, incomplete, complete }
    public private(set) var status = Status.readingHeader
    private var data: [UInt8] = [], file: ImageFile?

    /// Gets its bytes later, from ``update(_:isFinal:)``.
    public init() {}
    public convenience init?(data: [UInt8]) {
        self.init()
        update(data, isFinal: true)
        if file == nil { return nil }
    }
    /// All bytes that there are so far. A picture can be made as soon as its size is known, of what is there of it.
    public func update(_ data: [UInt8], isFinal: Bool) {
        self.data = data
        do {
            file = try ImageFile(data)
            status = isFinal ? .complete : .incomplete
        } catch {
            file = nil
            status = !isFinal ? .readingHeader : error == .unsupported ? .unknownType : data.count < 16 ? .unexpectedEOF : .invalidData
        }
    }

    /// Such as `public.png`.
    public var type: String? { file?.format.type }
    public var count: Int { file?.infos.count ?? 0 }
    /// How often it starts again if it moves, where 0 is for ever.
    public var loopCount: Int? { file?.loopCount }
    /// What the file says about a picture.
    public func info(at i: Int = 0) -> ImageInfo? { file.flatMap { $0.infos.indices ~= i ? $0.infos[i] : nil } }

    /// A picture as it is in the file, without being turned.
    public func image(at i: Int = 0) -> CGImage? {
        guard let file, let info = info(at: i) else { return nil }
        do { return CGImage(try file.pixels(at: i), info) } catch { return nil }
    }
    /// A small picture, whose longer side has `size` pixels at most.
    /// - Parameter isUpright: Whether it is turned as its orientation says.
    public func thumbnail(at i: Int = 0, size: Int, isUpright: Bool = true) -> CGImage? {
        guard let file, let info = info(at: i), size > 0, info.width > 0, info.height > 0 else { return nil }
        let long = max(info.width, info.height), o = isUpright ? info.orientation : 1
        var whole: CGImage?
        // An eighth of the size is still twice of what is needed.
        do { whole = CGImage(try file.pixels(at: i, isSmall: long >= size * 16), info) } catch { return nil }
        guard let whole else { return nil }
        if long <= size, o == 1 { return whole }
        let k = min(1, Double(size) / Double(long)), w = max(1, (Double(info.width) * k).rounded()), h = max(1, (Double(info.height) * k).rounded()), isTurned = o > 4
        let space = whole.colorSpace?.model == .rgb ? whole.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: Int(isTurned ? h : w), height: Int(isTurned ? w : h), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info.hasOpacity ? 1 : 5) else { return nil }
        c.interpolationQuality = .high
        c.concatenate(CGImagePropertyOrientation(rawValue: UInt32(o))!.transform(width: w, height: h))
        c.draw(whole, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }
}

/// Where the first row and the first column of a picture are when it is looked at.
public enum CGImagePropertyOrientation: UInt32, Sendable {
    case up = 1, upMirrored, down, downMirrored, leftMirrored, right, rightMirrored, left

    /// Turns a picture of this size, whose lower left corner is at 0, in a context where y points up.
    public func transform(width w: CGFloat, height h: CGFloat) -> CGAffineTransform {
        switch self {
        case .up: .identity
        case .upMirrored: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case .down: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case .downMirrored: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case .leftMirrored: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case .right: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case .rightMirrored: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .left: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        }
    }
}

extension CGImage {
    convenience init(_ p: ImagePixels, _ info: ImageInfo) {
        let own = info.profile.flatMap { CGColorSpace(iccData: $0) }, usual = CGColorSpace(name: info.isGray ? CGColorSpace.genericGrayGamma2_2 : CGColorSpace.sRGB)!
        // A profile for something else than these pixels, such as inks, has done its work.
        let space = own.flatMap { $0.model == usual.model ? $0 : nil } ?? usual
        switch p {
        case .plain(let b): self.init(b, space, isOpaque: !info.hasOpacity)
        case .deep(let b): self.init(b, space, isOpaque: !info.hasOpacity)
        }
    }
}

extension ImageFormat {
    public var type: String {
        switch self {
        case .png: "public.png"
        case .jpeg: "public.jpeg"
        case .gif: "com.compuserve.gif"
        case .tiff: "public.tiff"
        case .bmp: "com.microsoft.bmp"
        case .webp: "org.webmproject.webp"
        case .ico: "com.microsoft.ico"
        case .icns: "com.apple.icns"
        case .qoi: "org.qoiformat.qoi"
        case .tga: "com.truevision.tga-image"
        case .pnm: "public.pbm"
        case .farbfeld: "org.suckless.farbfeld"
        case .hdr: "public.radiance"
        case .dds: "com.microsoft.dds"
        case .pcx: "com.zsoft.pcx"
        case .sgi: "com.sgi.sgi-image"
        case .phone: "org.wapforum.wbmp"
        case .ora: "org.openraster.ora"
        case .xpixmap: "org.x.pixmap"
        }
    }
    public init?(type: String) {
        guard let f = Self.allCases.first(where: { $0.type == type }) else { return nil }
        self = f
    }
}
