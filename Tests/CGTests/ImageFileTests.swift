import ByteCodecs
import CG
import CGImageIO
import CoreGraphics
import Foundation
import ImageCodecs
import ImageIO
import Raster
import Testing

private typealias Source = CGImageIO.CGImageSource
private typealias Destination = CGImageIO.CGImageDestination
private typealias OwnImage = CG.CGImage

/// Files that Apple's framework writes are read as it reads them itself, and it reads those that we write.
@Suite struct ImageFileTests {
    /// Soft and hard edges, all colours, and some that can be seen through.
    static func drawing(_ w: Int = 67, _ h: Int = 45, isOpaque: Bool = false) -> Bitmap {
        var p: [UInt8] = []
        for y in 0..<h { for x in 0..<w {
            let a = isOpaque ? 255 : x < 8 ? 0 : x < 20 ? 128 : 255
            for c in [x * 255 / w, y * 255 / h, (x / 8 + y / 8) % 2 * 200] { p.append(UInt8(c * a / 255)) }
            p.append(UInt8(a))
        } }
        return Bitmap(width: w, height: h, pixels: p)
    }
    static func apple(_ b: Bitmap, isOpaque: Bool = false) -> CoreGraphics.CGImage {
        CoreGraphics.CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4, space: CoreGraphics.CGColorSpace(name: CoreGraphics.CGColorSpace.sRGB)!,
                             bitmapInfo: .init(rawValue: isOpaque ? 5 : 1), provider: CoreGraphics.CGDataProvider(data: Data(b.pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    static func pixels(_ i: CoreGraphics.CGImage) -> Bitmap {
        let c = unsafe CoreGraphics.CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CoreGraphics.CGColorSpace(name: CoreGraphics.CGColorSpace.sRGB)!, bitmapInfo: 1)!
        c.setBlendMode(.copy); c.draw(i, in: .init(x: 0, y: 0, width: i.width, height: i.height))
        return Bitmap(width: i.width, height: i.height, pixels: Array(c.makeImage()!.dataProvider!.data! as Data))
    }
    static func write(_ i: [CoreGraphics.CGImage], _ type: String, _ properties: [CFString: Any] = [:]) -> [UInt8] {
        let d = NSMutableData(), to = ImageIO.CGImageDestinationCreateWithData(d, type as CFString, i.count, nil)!
        for i in i { ImageIO.CGImageDestinationAddImage(to, i, properties as CFDictionary) }
        ImageIO.CGImageDestinationFinalize(to)
        return Array(d as Data)
    }
    static func read(_ d: [UInt8], _ i: Int = 0) -> CoreGraphics.CGImage? { CGImageSourceCreateWithData(Data(d) as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, i, nil) } }
    /// The mean and the largest difference.
    static func far(_ a: Bitmap, _ b: Bitmap) -> (Double, Int) {
        guard a.width == b.width, a.height == b.height else { return (255, 255) }
        let d = zip(a.pixels, b.pixels).map { abs(Int($0) - Int($1)) }
        return (Double(d.reduce(0, +)) / Double(d.count), d.max()!)
    }

    @Test(arguments: ["public.png", "public.jpeg", "public.tiff", "com.microsoft.bmp", "com.compuserve.gif"]) func `files of others are read`(_ type: String) throws {
        let isOpaque = type != "public.png" && type != "public.tiff", d = Self.write([Self.apple(Self.drawing(isOpaque: isOpaque), isOpaque: isOpaque)], type)
        let ours = try Bitmap(decoding: d.span), (mean, most) = Self.far(ours, Self.pixels(try #require(Self.read(d))))
        // Where a JPEG has fewer colours than pixels, Apple's repeats them, and we go smoothly from one to the next.
        #expect(type == "public.jpeg" ? mean < 3 : mean < 0.3 && most <= 2, "\(mean) \(most)")
        let s = try #require(Source(data: d)), i = try #require(s.image())
        #expect(s.type == type && s.count == 1 && s.status == .complete && i.width == 67 && i.height == 45)
    }
    /// Something like a photo, for which a PNG uses all of its filters.
    @Test(arguments: ["public.png", "public.tiff", "com.microsoft.bmp"]) func `photos are read`(_ type: String) throws {
        var seed: UInt64 = 5
        for hasOpacity in [false, true] {
            var p: [UInt8] = []
            for y in 0..<240 { for x in 0..<320 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n = Int(seed >> 60), a = hasOpacity && type != "com.microsoft.bmp" ? 255 - (x / 40) * 20 : 255
                for c in [(x * y / 200 + n) & 255, (x + y * 3 / 2) & 255, y < 100 ? 40 + n : (x * 5 + n) & 255] { p.append(UInt8(c * a / 255)) }
                p.append(UInt8(a))
            } }
            let d = Self.write([Self.apple(Bitmap(width: 320, height: 240, pixels: p), isOpaque: !hasOpacity)], type)
            let (mean, most) = Self.far(try Bitmap(decoding: d.span), Self.pixels(try #require(Self.read(d))))
            #expect(mean < 0.3 && most <= 1, "\(mean) \(most)")
            let own = Bitmap(width: 320, height: 240, pixels: p)
            #expect(Self.far(Self.pixels(try #require(Self.read(PNG.encode(own)))), try Bitmap(decoding: PNG.encode(own).span)).1 <= 1)
        }
    }
    /// Kinds that are rarer: interlaced, progressive, packed in other ways, grey and with four inks.
    @Test func `rare kinds are read`() throws {
        let rgb = Self.apple(Self.drawing(131, 77, isOpaque: true), isOpaque: true)
        func turned(_ space: CFString, _ info: UInt32) -> CoreGraphics.CGImage {
            let c = unsafe CoreGraphics.CGContext(data: nil, width: 131, height: 77, bitsPerComponent: 8, bytesPerRow: 0, space: CoreGraphics.CGColorSpace(name: space)!, bitmapInfo: info)!
            c.draw(rgb, in: .init(x: 0, y: 0, width: 131, height: 77))
            return c.makeImage()!
        }
        let gray = turned(CoreGraphics.CGColorSpace.genericGrayGamma2_2, 0), ink = turned(CoreGraphics.CGColorSpace.genericCMYK, 0)
        var files: [(String, [UInt8], Double)] = [
            ("interlaced", Self.write([rgb], "public.png", [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGInterlaceType: 1]]), 0.1),
            ("progressive", Self.write([rgb], "public.jpeg", [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]]), 3),
            ("gray PNG", Self.write([gray], "public.png"), 0.1), ("gray JPEG", Self.write([gray], "public.jpeg"), 0.5), ("gray TIFF", Self.write([gray], "public.tiff"), 0.1),
        ]
        for c in [5, 32773, 8] { files.append(("TIFF \(c)", Self.write([rgb], "public.tiff", [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: c]]), 0.1)) }
        #expect(files[0].1[28] == 1 && files[1].1.indices.contains { files[1].1[$0] == 0xFF && $0 + 1 < files[1].1.count && files[1].1[$0 + 1] == 0xC2 })
        for (name, d, limit) in files {
            // Without what a grey one becomes in the colours of a screen.
            let i = try #require(Self.read(d)), c = i.colorSpace?.model == .monochrome ? i.copy(colorSpace: CoreGraphics.CGColorSpace(name: CoreGraphics.CGColorSpace.genericGrayGamma2_2)!)! : i
            let (mean, _) = Self.far(try Bitmap(decoding: d.span), Self.pixels(c))
            #expect(mean < (name.hasPrefix("gray") ? 3 : limit), "\(name) \(mean)")
        }
        // How inks look is a matter of taste.
        for type in ["public.jpeg", "public.tiff"] {
            let d = Self.write([ink], type), (mean, _) = Self.far(try Bitmap(decoding: d.span), Self.pixels(try #require(Self.read(d))))
            #expect(mean < 45, "\(type) \(mean)")
        }
    }
    @Test(arguments: ImageFormat.allCases.filter { $0.canBeWritten && $0 != .qoi }) func `others read our files`(_ format: ImageFormat) throws {
        let isOpaque = format == .jpeg || format == .gif, b = Self.drawing(isOpaque: isOpaque)
        let image = try #require(OwnImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4, space: CG.CGColorSpace(name: CG.CGColorSpace.sRGB)!, bitmapInfo: .init(rawValue: 1),
                                            provider: CG.CGDataProvider(data: b.pixels)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
        let to = try #require(Destination(type: format.type))
        var info = ImageInfo()
        info.orientation = 6; info.density = SIMD2(144, 144); info.tags = [.init(.exif, 0x829A, .numbers([0.01])), .init(.image, 0x010F, .text("Loom"))]
        to.add(image, info, quality: 0.95)
        let d = try #require(to.finalize()), theirs = Self.pixels(try #require(Self.read(d))), (mean, _) = Self.far(theirs, b), (same, most) = Self.far(theirs, try Bitmap(decoding: d.span))
        // 256 colours aren't enough for this picture.
        #expect(mean < (format == .jpeg ? 3 : format == .gif ? 9 : 0.3) && same < 0.3 && most <= 4, "\(format) \(mean) \(same) \(most)")
        let p = try #require(CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(Data(d) as CFData, nil)!, 0, nil) as? [String: Any])
        if format == .png || format == .jpeg {
            #expect(p["Orientation"] as? Int == 6 && ((p["{Exif}"] as? [String: Any])?["ExposureTime"] as? Double) == 0.01 && (p["{TIFF}"] as? [String: Any])?["Make"] as? String == "Loom")
        }
        if [.png, .jpeg, .tiff, .bmp].contains(format) { #expect(((p["DPIWidth"] as? Double ?? 0) - 144).magnitude < 0.1) }
        let own = try ImageFile(d).infos[0]
        if format == .png || format == .jpeg { #expect(own.orientation == 6 && own.tags[.exif, 0x829A] == .numbers([0.01]) && own.tags[.image, 0x010F] == .text("Loom")) }
    }
    @Test func `what a camera says is read`() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"]
        let d = Self.write([Self.apple(Self.drawing(isOpaque: true), isOpaque: true)], "public.jpeg", [kCGImagePropertyOrientation: 8, kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"], kCGImagePropertyGPSDictionary: gps])
        let i = try JPEG.info(d.span)
        #expect(i.orientation == 8 && i.density == SIMD2(300, 300) && i.tags[.exif, 0x829D] == .numbers([1.8]) && i.tags[.exif, 0x9003] == .text("2026:01:02 03:04:05") && i.tags[.gps, 1] == .text("N"))
        if case .numbers(let n)? = i.tags[.gps, 2] { #expect(n.first == 12 && n[1] == 30) } else { Issue.record() }
    }
    @Test func `16 bits and wide colours survive`() throws {
        var p: [UInt16] = []
        for i in 0..<64 * 8 { p += [UInt16(i * 128), UInt16(65535 - i * 128), UInt16(i % 7 * 9000), 65535] }
        let bytes = p.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }, space = CG.CGColorSpace(name: CG.CGColorSpace.displayP3)!
        let image = try #require(OwnImage(width: 64, height: 8, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: 512, space: space, bitmapInfo: .init(rawValue: 0x1000 | 5), provider: CG.CGDataProvider(data: bytes)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
        for type in ["public.png", "public.tiff"] {
            let to = Destination(type: type)!
            to.add(image)
            let d = try #require(to.finalize()), theirs = try #require(Self.read(d)), back = try #require(Source(data: d)?.image())
            #expect(theirs.bitsPerComponent == 16 && theirs.colorSpace?.model == .rgb && back.bitsPerComponent == 16 && back.dataProvider?.data == bytes, "\(type)")
            // Seen in the usual colours, both are the same.
            let c = CG.CGContext(data: nil, width: 64, height: 8, bitsPerComponent: 8, bytesPerRow: 256, space: CG.CGColorSpace(name: CG.CGColorSpace.sRGB)!, bitmapInfo: 1)!
            c.draw(back, in: CG.CGRect(x: 0, y: 0, width: 64, height: 8))
            let (mean, most) = Self.far(Bitmap(width: 64, height: 8, pixels: c.data!), Self.pixels(theirs))
            #expect(mean < 0.6 && most <= 3, "\(type) \(mean) \(most)")
        }
    }
    @Test func `pictures move`() throws {
        let frames = (0..<4).map { k in var b = Self.drawing(40, 30); for y in 0..<30 { for x in k * 8..<k * 8 + 8 { b.pixels.replaceSubrange((y * 40 + x) * 4..<(y * 40 + x) * 4 + 4, with: [255, 0, 0, 255]) } }; return b }
        var infos: [ImageInfo] = []
        for k in 0..<4 { var i = ImageInfo(); i.delay = Double(k + 1) / 10; infos.append(i) }
        let ours = GIF.encode(frames, infos, loopCount: 3), theirs = Self.write(frames.map { Self.apple($0) }, "com.compuserve.gif", [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]])
        for (d, delay) in [(ours, 0.4), (theirs, 0.2)] {
            let s = try #require(Source(data: d)), other = CGImageSourceCreateWithData(Data(d) as CFData, nil)!
            #expect(s.count == 4 && CGImageSourceGetCount(other) == 4 && s.info(at: 3)?.delay == delay)
            for k in 0..<4 {
                let (mean, most) = Self.far(try GIF(d.span).frame(k, d.span), Self.pixels(try #require(CGImageSourceCreateImageAtIndex(other, k, nil))))
                #expect(mean < 0.1 && most <= 1, "\(k): \(mean) \(most)")
            }
        }
        #expect(Source(data: ours)?.loopCount == 3)
    }
    @Test func `several pages`() throws {
        let d = Self.write([Self.apple(Self.drawing(20, 10)), Self.apple(Self.drawing(30, 40))], "public.tiff"), to = Destination(type: "public.tiff", count: 2)!, s = try #require(Source(data: d))
        #expect(s.count == 2 && s.image(at: 1)?.width == 30)
        to.add(s, at: 0)
        #expect(to.finalize() == nil)
        to.add(s, at: 1) { $0.orientation = 3 }
        let e = try #require(to.finalize()), other = CGImageSourceCreateWithData(Data(e) as CFData, nil)!
        #expect(CGImageSourceGetCount(other) == 2 && CGImageSourceCreateImageAtIndex(other, 1, nil)?.height == 40 && Source(data: e)?.info(at: 1)?.orientation == 3)
        #expect(Destination(type: "public.jpeg", count: 2) == nil && Destination(type: "public.heic") == nil)
    }
    @Test(arguments: 1...8) func `small pictures stand upright`(_ o: Int) throws {
        let b = Self.drawing(480, 320, isOpaque: true), d = Self.write([Self.apple(b, isOpaque: true)], "public.jpeg", [kCGImagePropertyOrientation: o, kCGImageDestinationLossyCompressionQuality: 1])
        for size in [100, 24] {
            let ours = try #require(Source(data: d)?.thumbnail(size: size))
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size]
            let theirs = try #require(CGImageSourceCreateThumbnailAtIndex(CGImageSourceCreateWithData(Data(d) as CFData, nil)!, 0, options as CFDictionary))
            let rows = ours.dataProvider!.data!
            var p = (0..<ours.height).flatMap { rows[$0 * ours.bytesPerRow..<$0 * ours.bytesPerRow + ours.width * 4] }
            for i in stride(from: 3, to: p.count, by: 4) { p[i] = 255 }
            let (mean, _) = Self.far(Bitmap(width: ours.width, height: ours.height, pixels: p), Self.pixels(theirs))
            #expect(mean < 10, "\(size): \(ours.width) × \(ours.height), \(theirs.width) × \(theirs.height), \(mean)")
        }
    }
    @Test func `bytes come back`() throws {
        var seed: UInt64 = 7
        func next() -> UInt8 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: seed >> 40) }
        let words = Array("the cat and the dog and the bird sat on the mat ".utf8)
        for n in [0, 1, 3, 4, 100, 70_000, 600_000] {
            for text in [(0..<n).map { _ in next() }, (0..<n).map { words[($0 + $0 / 997) % words.count] }, [UInt8](repeating: 5, count: n)] {
                for e in [Deflate.Effort.quick, .most] where n < 100_000 || e == .quick { #expect(try Inflate.zlib(Deflate.zlib(text, e).span, expecting: n) == text) }
            }
        }
        #expect(Checksum.crc32(Array("123456789".utf8).span) == 0xCBF4_3926 && Checksum.adler32(Array("Wikipedia".utf8)) == 0x11E6_0398)
    }
    @Test(arguments: [1, 5, 9, 33, 130]) func `narrow pictures`(_ w: Int) throws {
        let b = Self.drawing(w, 40, isOpaque: true)
        for q in [0.5, 1] {
            let d = JPEG.encode(b, quality: q), i = try JPEG.decode(d.span), s = try JPEG.decode(d.span, isSmall: true), (mean, _) = Self.far(i, Self.pixels(try #require(Self.read(d))))
            #expect(i.width == w && s.width == (w + 7) / 8 && s.height == 5 && mean < 8, "\(q) \(mean)")
        }
        for d in [PNG.encode(b), GIF.encode([b]), BMP.encode(b), TIFF.encode([.plain(b)])] { let i = try Bitmap(decoding: d.span); #expect(Self.far(i, b).0 < 9) }
    }
    /// Whatever comes, nothing traps.
    @Test func `broken files are no danger`() throws {
        var seed: UInt64 = 99
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        let b = Self.drawing(24, 20), opaque = Self.drawing(24, 20, isOpaque: true)
        var files = [PNG.encode(b), JPEG.encode(opaque), GIF.encode([b, opaque]), TIFF.encode([.plain(b), .plain(opaque)]), BMP.encode(b), BMP.encode(opaque)]
        for t in ["public.png", "public.jpeg", "public.tiff", "com.microsoft.bmp", "com.compuserve.gif"] { files.append(Self.write([Self.apple(b)], t)) }
        for f in files {
            for _ in 0..<400 {
                var d = f
                for _ in 0...next(4) { d[next(d.count)] = UInt8(next(256)) }
                if next(4) == 0 { d.removeLast(next(d.count)) }
                guard let file = try? ImageFile(d) else { continue }
                for i in file.infos.indices.prefix(3) { _ = try? file.pixels(at: i, isSmall: next(2) == 0) }
            }
        }
    }
}
