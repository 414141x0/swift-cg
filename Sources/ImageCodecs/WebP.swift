// ImageCodecs/WebP.swift
// Reads WebP pictures of every kind (RFC 9649): with loss and without, with opacity, and those that move.

public import ByteCodecs
public import Raster

public struct WebP: Sendable {
    /// One for each picture.
    public let infos: [ImageInfo]
    /// How often a picture that moves starts again, where 0 is for ever.
    public let loopCount: Int?
    public let width: Int, height: Int

    private struct Frame: Sendable {
        var x = 0, y = 0, width = 0, height = 0
        /// Whether it is drawn over what is there, and whether its place is cleared afterwards.
        var isOver = false, isCleared = false
        /// Where the pixels and their opacity are.
        var pixels = 0..<0, opacity: Range<Int>?, isLossless = false
    }
    private let frames: [Frame]

    /// Reads what there is, but no pixels yet.
    public init(_ data: Span<UInt8>) throws(CodecError) {
        let b = ByteView(data, isLittle: true), size = min(data.count, b.u32(4) &+ 8)
        guard data.count > 20, b.u32(0) == 0x4646_4952, b.u32(8) == 0x5042_4557 else { throw .damaged }
        var info = ImageInfo(), all: [Frame] = [], delays: [Double] = [], loops: Int?, w = 0, h = 0
        /// The parts from `from` to `to`, some of which are in others.
        func read(_ from: Int, _ to: Int, _ data: Span<UInt8>, _ frame: inout Frame, _ depth: Int) throws(CodecError) {
            var at = from
            while at &+ 8 <= to {
                let tag = b.u32(at), n = min(b.u32(at &+ 4), to &- at &- 8), p = at &+ 8
                at = p &+ n &+ n & 1
                switch tag {
                case 0x2038_5056 where frame.pixels.isEmpty: // VP8
                    (frame.width, frame.height) = try WebP.size(lossy: data.extracting(p..<p &+ n)); frame.pixels = p..<p &+ n
                case 0x4C38_5056 where frame.pixels.isEmpty: // VP8L
                    guard n > 5, data[p] == 0x2F else { throw .damaged }
                    let v = b.u32(p &+ 1)
                    frame.width = v & 0x3FFF &+ 1; frame.height = (v &>> 14) & 0x3FFF &+ 1; frame.pixels = p..<p &+ n; frame.isLossless = true
                    if v &>> 28 & 1 == 1 { info.hasOpacity = true }
                case 0x4850_4C41: frame.opacity = p..<p &+ n; info.hasOpacity = true // ALPH
                case 0x5838_5056 where depth == 0 && n >= 10: // VP8X
                    w = 1 &+ b.u16(p &+ 4) &+ b.u8(p &+ 6) &<< 16; h = 1 &+ b.u16(p &+ 7) &+ b.u8(p &+ 9) &<< 16
                    if b.u8(p) & 16 != 0 { info.hasOpacity = true }
                case 0x4D49_4E41 where depth == 0 && n >= 6: loops = b.u16(p &+ 4) // ANIM
                case 0x464D_4E41 where depth == 0 && n >= 16: // ANMF
                    var f = Frame()
                    try read(p &+ 16, p &+ n, data, &f, 1)
                    f.x = (b.u16(p) &+ b.u8(p &+ 2) &<< 16) &* 2; f.y = (b.u16(p &+ 3) &+ b.u8(p &+ 5) &<< 16) &* 2
                    guard !f.pixels.isEmpty, f.width == 1 &+ b.u16(p &+ 6) &+ b.u8(p &+ 8) &<< 16, f.height == 1 &+ b.u16(p &+ 9) &+ b.u8(p &+ 11) &<< 16 else { throw .damaged }
                    let flags = b.u8(p &+ 15)
                    f.isOver = flags & 2 == 0; f.isCleared = flags & 1 == 1
                    delays.append(Double(b.u16(p &+ 12) &+ b.u8(p &+ 14) &<< 16) / 1000)
                    all.append(f)
                case 0x5043_4349 where depth == 0: info.profile = [UInt8](capacity: n) { out in for i in p..<p &+ n { out.append(data[i]) } } // ICCP
                case 0x4649_5845 where depth == 0: // EXIF, in front of which some write what JPEG has there
                    let q = n > 6 && b.u32(p) == 0x6669_7845 ? p &+ 6 : p
                    Exif.read(data.extracting(q..<p &+ n), into: &info)
                default: break
                }
            }
        }
        var still = Frame()
        try read(12, size, data, &still, 0)
        if all.isEmpty {
            guard !still.pixels.isEmpty else { throw .damaged }
            all = [still]; w = still.width; h = still.height; loops = nil
        }
        guard 1...16384 ~= w, 1...16384 ~= h, all.allSatisfy({ $0.x &+ $0.width <= w && $0.y &+ $0.height <= h }) else { throw .damaged }
        info.width = w; info.height = h
        width = w; height = h; frames = all; loopCount = loops
        infos = all.indices.map { var i = info; if $0 < delays.count { i.delay = delays[$0] }; return i }
    }

    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap { try WebP(data).frame(0, data) }

    /// What is seen of the whole picture once frame `i` is there.
    public func frame(_ i: Int, _ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        guard frames.indices ~= i else { throw .damaged }
        func isWhole(_ f: Frame) -> Bool { f.width == width && f.height == height }
        if isWhole(frames[i]), !frames[i].isOver || i == 0 { return try pixels(frames[i], data) }
        // Nothing before the last frame that covered everything matters.
        var first = i
        while first > 0, !(isWhole(frames[first]) && !frames[first].isOver), !(isWhole(frames[first &- 1]) && frames[first &- 1].isCleared) { first &-= 1 }
        var out = Bitmap(width: width, height: height, pixels: [UInt8](repeating: 0, count: width &* height &* 4))
        for k in first...i {
            let f = frames[k], part = try pixels(f, data), from = part.pixels.span.bytes
            var s = out.pixels.mutableSpan, to = s.mutableBytes
            for y in 0..<f.height {
                for x in 0..<f.width {
                    let c = from.load(fromByteOffset: (y &* f.width &+ x) &* 4, as: UInt32.self, .littleEndian), o = ((y &+ f.y) &* width &+ x &+ f.x) &* 4, rest = 255 &- c &>> 24
                    if !f.isOver || rest == 0 { to.storeBytes(of: c, toByteOffset: o, as: UInt32.self, .littleEndian); continue }
                    if rest == 255 { continue }
                    // Two bytes at a time, and the parts of 255 to the nearest.
                    let old = to.bytes.load(fromByteOffset: o, as: UInt32.self, .littleEndian)
                    var a = (old & 0x00FF_00FF) &* rest &+ 0x0080_0080, b = (old &>> 8 & 0x00FF_00FF) &* rest &+ 0x0080_0080
                    a = (a &+ (a &>> 8) & 0x00FF_00FF) &>> 8 & 0x00FF_00FF; b = (b &+ (b &>> 8) & 0x00FF_00FF) & 0xFF00_FF00
                    to.storeBytes(of: c &+ (a | b), toByteOffset: o, as: UInt32.self, .littleEndian)
                }
            }
            if f.isCleared, k < i { for y in f.y..<f.y &+ f.height { for x in f.x..<f.x &+ f.width { to.storeBytes(of: 0, toByteOffset: (y &* width &+ x) &* 4, as: UInt32.self) } } }
        }
        return out
    }

    private func pixels(_ f: Frame, _ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        let own = data.extracting(f.pixels)
        // A broken file shouldn't cost memory.
        guard f.width &* f.height <= own.count &* 40_000 else { throw .damaged }
        if !f.isLossless { return Bitmap(width: f.width, height: f.height, pixels: Self.colored(try Self.planes(own), try opacity(f, data))) }
        var reader = try Lossless(own.bytes)
        return Bitmap(width: f.width, height: f.height, pixels: try reader.bytes())
    }
    /// Changes the places of red and blue, and multiplies them by the opacity.
    static func write(_ p: Span<UInt32>, _ to: inout MutableRawSpan, _ at: Int) {
        let from = p.bytes
        var i = 0
        // Eight at a time while they are opaque.
        while i &+ 8 <= p.count {
            let v = from.load(fromByteOffset: i &* 4, as: SIMD8<UInt32>.self), all = v.lowHalf & v.highHalf
            guard (all.x & all.y & all.z & all.w) &>> 24 == 255 else { break }
            to.storeBytes(of: v & 0xFF00_FF00 | (v & 255) &<< 16 | v &>> 16 & 255, toByteOffset: at &+ i &* 4, as: SIMD8<UInt32>.self)
            i &+= 8
        }
        for i in i..<p.count {
            let v = p[i], c = v & 0xFF00_FF00 | (v & 255) &<< 16 | (v &>> 16) & 255
            if v &>> 24 == 255 { to.storeBytes(of: c, toByteOffset: at &+ i &* 4, as: UInt32.self, .littleEndian); continue }
            to.storeBytes(of: multiplied(SIMD4(UInt8(truncatingIfNeeded: c), UInt8(truncatingIfNeeded: c &>> 8), UInt8(truncatingIfNeeded: c &>> 16), UInt8(truncatingIfNeeded: c &>> 24))), toByteOffset: at &+ i &* 4, as: SIMD4<UInt8>.self)
        }
    }

    /// The first picture, with several tasks where that is of use.
    public static func decode(concurrently data: [UInt8]) async throws(CodecError) -> Bitmap {
        let w = try WebP(data.span)
        guard let f = w.frames.first, f.width == w.width, f.height == w.height, f.width &* f.height <= f.pixels.count &* 40_000 else { return try w.frame(0, data.span) }
        if f.isLossless { return Bitmap(width: f.width, height: f.height, pixels: try await Lossless.bytes(concurrently: data, f.pixels)) }
        return Bitmap(width: f.width, height: f.height, pixels: try await pixels(concurrently: data, f.pixels, try w.opacity(f, data.span)))
    }

    /// One byte for each pixel, or none.
    private func opacity(_ f: Frame, _ data: Span<UInt8>) throws(CodecError) -> [UInt8] {
        guard let r = f.opacity, r.count > 1 else { return [] }
        let w = f.width, h = f.height, kind = data[r.lowerBound], body = data.extracting(r.lowerBound &+ 1..<r.upperBound)
        var out: [UInt8]
        switch kind & 3 {
        case 0:
            guard body.count >= w &* h else { throw .damaged }
            out = [UInt8](capacity: w &* h) { out in for i in 0..<w &* h { out.append(body[i]) } }
        case 1:
            var reader = try Lossless(body.bytes, size: (w, h))
            out = try reader.pixels().map { UInt8(truncatingIfNeeded: $0 &>> 8) }
        default: throw .damaged
        }
        let filter = kind &>> 2 & 3
        if filter == 0 { return out }
        var s = out.mutableSpan
        for x in 1..<w { s[x] &+= s[x &- 1] }
        for y in 1..<max(h, 1) {
            let row = y &* w
            s[row] &+= s[row &- w]
            switch filter {
            case 1: for i in row &+ 1..<row &+ w { s[i] &+= s[i &- 1] }
            case 2: for i in row &+ 1..<row &+ w { s[i] &+= s[i &- w] }
            default: for i in row &+ 1..<row &+ w { s[i] &+= UInt8(min(max(Int(s[i &- 1]) &+ Int(s[i &- w]) &- Int(s[i &- w &- 1]), 0), 255)) }
            }
        }
        return out
    }
}
