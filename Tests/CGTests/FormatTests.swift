import ByteCodecs
import CGImageIO
import CoreGraphics
import Foundation
import ImageCodecs
import ImageIO
import Raster
import Testing

/// Formats that Apple's framework can't write, and those with a way for several cores.
@Suite struct FormatTests {
    typealias Files = ImageFileTests
    /// Made with the usual tool: colours with loss, and opacity without.
    static let webp = [UInt8](Data(base64Encoded: """
        UklGRiwBAABXRUJQVlA4WAoAAAAQAAAALwAAJwAAQUxQSBUAAAABUNu2DePT83nve4CImACElPLBfwoAVlA4IPAAAABwCACdASowACgAPp1Clkg/v6IhNVqoA/ATiWwBOADkDpF8p/GL9nf870kOuP \
        eT9jADMqnzraieIRxhs44LV+K8uWtHBMrn8k94kB9gAP75ERfO7zCVbQfI5mn3qyEFMeoiUybXs4xDdc6reCn7Jfx6fL4ocWZEo7dX4wWo/aV+yX70/FCSF2Ev2dWDmQ+gXPBfEptKoRq/Pz9nrNcn \
        xfJDm8gzNpuayJ314f5f66/aH3sf4OIkHxcTURbRk3EXohrkxZm/mO6Q3nX/dcVt3ZQ4HFx4LerOi9ZISJj1NTXd1semNZJgYpt8yiA9xNAAAAA=
        """, options: .ignoreUnknownCharacters)!)
    static func noisy(_ w: Int, _ h: Int) -> Bitmap {
        var b = Files.drawing(w, h, isOpaque: true), seed: UInt64 = 3
        for i in b.pixels.indices where i & 3 != 3 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; b.pixels[i] = UInt8(clamping: Int(b.pixels[i]) + Int(seed >> 60) - 8) }
        return b
    }
    static func words(_ w: [Int], _ size: Int = 4, isLittle: Bool = true) -> [UInt8] { w.flatMap { v in (0..<size).map { UInt8(truncatingIfNeeded: v >> ((isLittle ? $0 : size - 1 - $0) * 8)) } } }

    @Test func `several cores make the same`() async throws {
        let b = Self.noisy(900, 700), one = JPEG.encode(b, quality: 0.8)
        #expect(await JPEG.encode(concurrently: b, quality: 0.8) == one)
        #expect(try await JPEG.decode(concurrently: one).pixels == JPEG.decode(one.span).pixels)
        #expect(try PNG.decode(await PNG.encode(concurrently: b).span) == b && PNG.decode(PNG.encode(b).span) == b)
        // Others start anew every now and then.
        let theirs = Files.write([Files.apple(b, isOpaque: true)], "public.jpeg")
        #expect(try await JPEG.decode(concurrently: theirs).pixels == JPEG.decode(theirs.span).pixels)
        for f in [WebP.encode(b), WebP.encode(Files.drawing(300, 700, isOpaque: false)), Self.webp] { #expect(try await WebP.decode(concurrently: f) == WebP.decode(f.span)) }
        #expect(try WebP.decode(WebP.encode(b).span) == b)
        for i in stride(from: 40, to: Self.webp.count, by: 5) {
            var d = Self.webp
            d[i] ^= 0x5A
            #expect(await (try? WebP.decode(concurrently: d)) == (try? WebP.decode(d.span)))
        }
        // What is broken is broken in the same way, or at least no danger.
        for i in stride(from: 700, to: one.count, by: one.count / 9) { var d = one; d[i] ^= 0x5A; _ = try? await JPEG.decode(concurrently: d); _ = try? await JPEG.decode(concurrently: Array(d[..<i])) }
    }

    /// Grey, and each pixel only as what is different from what its neighbours say.
    static func lossless(_ p: [UInt8], _ w: Int, _ h: Int, _ kind: Int) -> [UInt8] {
        // Every length of 0 to 8 has a code of four bits.
        var out: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC3, 0, 11, 8] + words([h, w], 2, isLittle: false) + [1, 1, 0x11, 0, 0xFF, 0xC4, 0, 28, 0, 0, 0, 0, 9] + [UInt8](repeating: 0, count: 12) + (0...8).map { UInt8($0) }
        out += [0xFF, 0xDA, 0, 8, 1, 1, 0, UInt8(kind), 0, 0]
        var bits = 0, n = 0
        func put(_ v: Int, _ k: Int) { bits = bits << k | v; n += k; while n >= 8 { let b = UInt8(truncatingIfNeeded: bits >> (n - 8)); out.append(b); if b == 255 { out.append(0) }; n -= 8; bits &= 1 << n - 1 } }
        for y in 0..<h { for x in 0..<w {
            func at(_ dx: Int, _ dy: Int) -> Int { Int(p[(y - dy) * w + x - dx]) }
            let guess = x == 0 && y == 0 ? 128 : y == 0 ? at(1, 0) : x == 0 ? at(0, 1)
                : [at(1, 0), at(0, 1), at(1, 1), at(1, 0) + at(0, 1) - at(1, 1), at(1, 0) + (at(0, 1) - at(1, 1)) >> 1, at(0, 1) + (at(1, 0) - at(1, 1)) >> 1, (at(1, 0) + at(0, 1)) / 2][kind - 1]
            let d = Int(p[y * w + x]) - guess, k = Int.bitWidth - d.magnitude.leadingZeroBitCount
            put(k, 4); put(d < 0 ? d + 1 << k - 1 : d, k)
        } }
        if n > 0 { put(1 << (8 - n) - 1, 8 - n) }
        return out + [0xFF, 0xD9]
    }
    @Test(arguments: 1...7) func `JPEG without loss`(_ kind: Int) throws {
        let w = 37, h = 23, p = (0..<w * h).map { UInt8(($0 % w * 5 + $0 / w * 3 + $0 * $0 % 11) % 120) }
        #expect(try JPEG.decode(Self.lossless(p, w, h, kind).span).pixels == p.flatMap { [$0, $0, $0, 255] })
    }

    @Test func `PNG moves`() throws {
        var frames = [Files.drawing(40, 30)], infos: [ImageInfo] = []
        for k in 1..<4 { var b = frames[k - 1]; for y in 5..<9 { for x in k * 8..<k * 8 + 5 { b.pixels.replaceSubrange((y * 40 + x) * 4..<(y * 40 + x) * 4 + 4, with: [0, UInt8(k * 60), 0, 255]) } }; frames.append(b) }
        frames.append(frames[3])
        for k in 0..<5 { var i = ImageInfo(); i.delay = Double(k + 1) / 10; infos.append(i) }
        let d = PNG.encode(frames, infos, loopCount: 3), f = try ImageFile(d), theirs = try #require(CGImageSourceCreateWithData(Data(d) as CFData, nil))
        #expect(f.infos.count == 5 && f.loopCount == 3 && f.infos[2].delay == 0.3 && CGImageSourceGetCount(theirs) == 5)
        for k in 0..<5 {
            #expect(Files.far(try f.pixels(at: k).bitmap, frames[k]).1 <= 1)
            #expect(Files.far(Files.pixels(try #require(CGImageSourceCreateImageAtIndex(theirs, k, nil))), frames[k]).1 <= 2)
        }
    }

    @Test func `WebP is read as others read it`() throws {
        let ours = try WebP(Self.webp.span).frame(0, Self.webp.span), theirs = Files.pixels(try #require(Files.read(Self.webp)))
        #expect(ours.width == 48 && ours.height == 40 && Files.far(ours, theirs).1 <= 1)
    }
    @Test func `WebP without loss`() throws {
        var few = Files.drawing(50, 33, isOpaque: true)
        for i in stride(from: 0, to: few.pixels.count, by: 4) { let v = UInt8(i / 4 / 7 % 3 * 90); few.pixels.replaceSubrange(i..<i + 3, with: [v, 255 - v, v / 2]) }
        let one = Bitmap(width: 1, height: 1, pixels: [9, 8, 7, 255]), same = Bitmap(width: 300, height: 200, pixels: (0..<60_000).flatMap { _ in [1, 2, 3, 255] as [UInt8] })
        for b in [Files.drawing(), Files.drawing(3, 90), Files.drawing(301, 5, isOpaque: true), Self.noisy(200, 150), few, one, same] {
            let d = WebP.encode(b)
            #expect(try WebP(d.span).frame(0, d.span) == b)
            #expect(Files.far(Files.pixels(try #require(Files.read(d))), b).1 <= 1)
        }
    }

    @Test(arguments: ImageFormat.allCases.filter { $0.canBeWritten && $0 != .jpeg && $0 != .gif }) func `what is written is read`(_ f: ImageFormat) throws {
        for b in [Files.drawing(61, 44), Files.drawing(130, 9, isOpaque: true), Self.noisy(33, 70)] {
            let d: [UInt8] = switch f { case .png: PNG.encode(b); case .tiff: TIFF.encode([.plain(b)]); case .bmp: BMP.encode(b); case .webp: WebP.encode(b); case .ico: ICO.encode([b]); case .qoi: QOI.encode(b); case .tga: TGA.encode(b); default: PNM.encode(b) }
            let i = try ImageFile(d)
            #expect(i.format == f && i.infos[0].width == b.width && i.infos[0].height == b.height)
            #expect(Files.far(try i.pixels(at: 0).bitmap, b).1 <= 1)
        }
    }

    /// Two by two pixels or a little more of what nobody writes any more, and what they are.
    static let old: [(name: ImageFormat, data: [UInt8], pixels: [UInt8])] = {
        let red: [UInt8] = [255, 0, 0, 255], green: [UInt8] = [0, 255, 0, 255], black: [UInt8] = [0, 0, 0, 255], white: [UInt8] = [255, 255, 255, 255]
        var all: [(ImageFormat, [UInt8], [UInt8])] = []
        all.append((.pnm, Array("P3 # so\n2 1\n15\n15 0 0 0 15 0".utf8), red + green))
        all.append((.pnm, Array("P4\n2 2\n".utf8) + [0x40, 0x80], white + black + black + white))
        all.append((.farbfeld, Array("farbfeld".utf8) + words([2, 1], isLittle: false) + words([65535, 0, 0, 65535, 0, 65535, 0, 65535], 2), red + green))
        all.append((.hdr, Array("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 2\n".utf8) + [128, 0, 0, 129, 0, 128, 0, 129], red + green))
        all.append((.pcx, [10, 5, 1, 8] + words([0, 0, 1, 0, 72, 72], 2) + [UInt8](repeating: 0, count: 49) + [3] + words([2], 2) + [UInt8](repeating: 0, count: 60) + [0xC1, 255, 0, 0, 0xC1, 255, 0, 0], red + green))
        for isPacked in [false, true] {
            let head = words([474], 2, isLittle: false) + [isPacked ? 1 : 0, 1] + words([3, 2, 1, 3], 2, isLittle: false) + [UInt8](repeating: 0, count: 500)
            all.append((.sgi, head + (isPacked ? words([536, 540, 544, 4, 4, 3], isLittle: false) + [0x82, 255, 0, 0, 0x82, 0, 255, 0, 2, 0, 0] : [255, 0, 0, 255, 0, 0]), red + green))
        }
        all.append((.phone, [0, 0, 2, 2, 0x40, 0x80], black + white + white + black))
        all.append((.xpixmap, Array("#define a_width 2\n#define a_height 2\nstatic char a_bits[] = { 0x01, 0x02 };".utf8), black + white + white + black))
        all.append((.xpixmap, Array("/* XPM */ static char *a[] = { \"2 2 3 1\", \"a c #F00\", \"b c lime green\", /* no */ \"  c None\", \"ab\", \" a\" };".utf8), red + [50, 205, 50, 255, 0, 0, 0, 0] + red))
        // A square of a texture: red, green and two between them.
        let bc = words([0x2053_4444, 124, 0x1007, 4, 4] + [Int](repeating: 0, count: 14) + [32, 4, 0x3154_5844] + [Int](repeating: 0, count: 10)), rows = words([0xF800, 0x07E0], 2) + [0b1110_0100, 0, 0, 0]
        all.append((.dds, bc + rows, red + green + [170, 85, 0, 255, 85, 170, 0, 255] + [[UInt8]](repeating: red, count: 12).flatMap { $0 }))
        let runs = (0..<3).flatMap { c in [255, c == 0 ? 255 : 0, 251, c == 0 ? 255 : 0] as [UInt8] }
        all.append((.icns, Array("icns".utf8) + words([8 + 8 + runs.count], isLittle: false) + Array("is32".utf8) + words([8 + runs.count], isLittle: false) + runs, [[UInt8]](repeating: red, count: 256).flatMap { $0 }))
        return all
    }()
    @Test func `old and rare files are read`() throws {
        for (name, d, p) in Self.old {
            let f = try ImageFile(d)
            #expect(f.format == name)
            #expect(try f.pixels(at: 0).bitmap.pixels == p, "\(name)")
        }
    }

    @Test func `TIFF of faxes and of fractions`() throws {
        // Text, as faxes like it.
        let w = 200, h = 120, c = unsafe CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: 0)!
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h)); c.setFillColor(gray: 0, alpha: 1); c.setShouldAntialias(false)
        for i in 0..<9 { c.fillEllipse(in: CGRect(x: i * 21, y: i * 11, width: 30 + i, height: 17)); c.fill(CGRect(x: 190 - i * 20, y: i * 12, width: 7, height: 3)) }
        let gray = c.makeImage()!, all = Array(gray.dataProvider!.data! as Data), step = gray.bytesPerRow
        var bits = [UInt8](repeating: 0, count: 25 * h)
        for y in 0..<h { for x in 0..<w where all[y * step + x] > 127 { bits[y * 25 + x / 8] |= 0x80 >> UInt8(x % 8) } }
        let mono = CGImage(width: w, height: h, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: 25, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: [], provider: CGDataProvider(data: Data(bits) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        for kind in [3, 4] {
            let d = Files.write([mono], "public.tiff", [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: kind]]), p = try TIFF.decode(d.span)
            #expect(p.width == w && (0..<w * h).allSatisfy { (p.pixels[$0 * 4] > 127) == (all[$0 / w * step + $0 % w] > 127) }, "\(kind)")
        }
        // A file by hand: two pixels of three fractions each.
        let numbers = words([1, 0, 0, 0, 1, 0].map { Int(Float($0).bitPattern) }), fields = [(256, 3, 1, 2), (257, 3, 1, 1), (258, 3, 1, 32), (262, 3, 1, 2), (273, 4, 1, 8), (277, 3, 1, 3), (278, 3, 1, 1), (279, 4, 1, 24), (339, 3, 1, 3)]
        let file = words([0x002A_4949, 32]) + numbers + words([fields.count], 2) + fields.flatMap { Self.words([$0.0, $0.1], 2) + Self.words([$0.2, $0.3]) } + words([0])
        #expect(try TIFF.pixels(file.span).bitmap.pixels == [255, 0, 0, 255, 0, 255, 0, 255])
    }
    private func words(_ w: [Int], _ size: Int = 4) -> [UInt8] { Self.words(w, size) }

    /// Whatever comes, nothing traps.
    @Test func `broken files of these are no danger`() throws {
        var seed: UInt64 = 5
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        let b = Files.drawing(24, 20)
        var files = Self.old.map { $0.data } + [Self.webp, WebP.encode(b), QOI.encode(b), TGA.encode(b), PNM.encode(b), ICO.encode([b, b]), PNG.encode([b, Files.drawing(24, 20, isOpaque: true)], []), Self.lossless([UInt8](repeating: 9, count: 480), 24, 20, 4)]
        files.append(WebP.encode(Self.noisy(40, 40)))
        for f in files {
            for _ in 0..<1500 {
                var d = f
                for _ in 0...next(4) { d[next(d.count)] = UInt8(next(256)) }
                if next(4) == 0 { d.removeLast(next(d.count)) }
                guard let file = try? ImageFile(d) else { continue }
                for i in file.infos.indices.prefix(3) where file.infos[i].width * file.infos[i].height < 1 << 22 { _ = try? file.pixels(at: i) }
            }
        }
    }
}
