// CGImageIO/ImageDestination.swift
// Files of pictures.

import ByteCodecs
public import CG
public import ImageCodecs
import Raster

/// Makes a file of one picture, or of several where the format can have them.
public final class CGImageDestination {
    public let format: ImageFormat
    private let count: Int
    private var pictures: [ImagePixels] = [], infos: [ImageInfo] = [], quality = 0.8
    /// How often a picture that moves starts again, where 0 is for ever.
    public var loopCount: Int? = 0

    /// - Parameter type: Such as `public.png`. `nil` comes back for those that can't be written.
    public init?(type: String, count: Int = 1) {
        guard let f = ImageFormat(type: type), f.canBeWritten, count > 0, count == 1 || f.canHaveMany else { return nil }
        format = f; self.count = count
    }
    /// - Parameters:
    ///   - info: What the file is to say about it. Its size and its colours come from the picture.
    ///   - quality: From 0 for a small file to 1 for the best picture, for JPEG.
    public func add(_ image: CGImage, _ info: ImageInfo = ImageInfo(), quality: Double = 0.8) {
        var info = info, image = image
        info.profile = nil
        if let s = image.colorSpace, s.name != CGColorSpace.sRGB, s.numberOfComponents > 1 || s.name != CGColorSpace.genericGrayGamma2_2 {
            // Colours that can't be described are changed.
            if s.numberOfComponents == 3, let p = s.copyICCData() { info.profile = p } else if let c = image.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!) { image = c }
        }
        self.quality = quality
        pictures.append(image.deepBitmap.map { .deep($0) } ?? .plain(image.bitmap)); infos.append(info)
    }
    /// - Parameter change: What is to be different in what the file says about it.
    public func add(_ source: CGImageSource, at i: Int = 0, quality: Double = 0.8, _ change: (inout ImageInfo) -> Void = { _ in }) {
        guard let image = source.image(at: i), var info = source.info(at: i) else { return }
        change(&info)
        add(image, info, quality: quality)
    }
    /// The file, or `nil` if there aren't as many pictures as were announced.
    public func finalize() -> [UInt8]? {
        guard pictures.count == count else { return nil }
        switch format {
        case .png:
            if pictures.count > 1 { return PNG.encode(pictures.map { $0.bitmap }, infos, loopCount: loopCount ?? 1) }
            if case .deep(let b) = pictures[0] { return PNG.encode(b, infos[0]) } else { return PNG.encode(pictures[0].bitmap, infos[0]) }
        case .jpeg: return JPEG.encode(pictures[0].bitmap, quality: quality, infos[0])
        case .gif: return GIF.encode(pictures.map { $0.bitmap }, infos, loopCount: loopCount)
        case .tiff: return TIFF.encode(pictures, infos)
        case .webp: return WebP.encode(pictures[0].bitmap, infos[0])
        case .bmp: return BMP.encode(pictures[0].bitmap, infos[0])
        case .ico: return ICO.encode(pictures.map { $0.bitmap })
        case .qoi: return QOI.encode(pictures[0].bitmap)
        case .tga: return TGA.encode(pictures[0].bitmap)
        case .pnm: return PNM.encode(pictures[0].bitmap)
        default: return nil
        }
    }
}

extension CGImage {
    /// The same picture, with the numbers that another colour space has for it.
    func converted(to space: CGColorSpace) -> CGImage? {
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: 1) else { return nil }
        c.draw(self, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return c.makeImage()
    }
}
