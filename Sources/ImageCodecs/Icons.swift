// ImageCodecs/Icons.swift
// Files with the same picture in several sizes: ICO, CUR and ICNS.

public import ByteCodecs
public import Raster

/// The icons and pointers of Windows.
public enum ICO {
    /// Where each picture is, the best one first.
    private static func places(_ b: borrowing ByteView) throws(CodecError) -> [(at: Int, size: Int, bits: Int, width: Int)] {
        guard b.u16(0) == 0, 1...2 ~= b.u16(2), 1...256 ~= b.u16(4) else { throw .damaged }
        var out: [(at: Int, size: Int, bits: Int, width: Int)] = []
        for i in 0..<b.fit(b.u16(4), 6, 16) {
            let e = 6 &+ i &* 16, at = b.u32(e &+ 12), size = b.u32(e &+ 8)
            guard at >= 22, at < b.count, size > 40 else { continue }
            let isPNG = b.u32(at) == 0x474E_5089
            out.append((at, min(size, b.count &- at), isPNG ? 32 : b.u16(at &+ 14), isPNG ? b.u8(e) == 0 ? 256 : b.u8(e) : b.u32(at &+ 4)))
        }
        if out.isEmpty { throw .damaged }
        return out.enumerated().sorted { ($1.element.width, $1.element.bits, $0.offset) < ($0.element.width, $0.element.bits, $1.offset) }.map { $0.element }
    }
    public static func infos(_ data: Span<UInt8>) throws(CodecError) -> [ImageInfo] {
        let b = ByteView(data, isLittle: true)
        var out: [ImageInfo] = []
        for p in try places(b) { out.append(b.u32(p.at) == 0x474E_5089 ? try PNG.info(data.extracting(p.at..<p.at &+ p.size)) : try ImageInfo(b.u32(p.at &+ 4), b.u32(p.at &+ 8) / 2, hasOpacity: true)) }
        return out
    }
    public static func decode(_ data: Span<UInt8>, at i: Int = 0) throws(CodecError) -> Bitmap {
        let b = ByteView(data, isLittle: true), all = try places(b)
        guard all.indices ~= i else { throw .damaged }
        let p = all[i]
        if b.u32(p.at) == 0x474E_5089 { return try PNG.decode(data.extracting(p.at..<p.at &+ p.size)) }
        // A bitmap without its first bytes, and twice as high: below is what can't be seen.
        let head = b.u32(p.at), w = b.u32(p.at &+ 4), h = b.u32(p.at &+ 8) / 2, bits = b.u16(p.at &+ 14)
        _ = try ImageInfo(w, h)
        guard 40...124 ~= head, [1, 4, 8, 16, 24, 32].contains(bits), b.u32(p.at &+ 16) == 0 else { throw .unsupported }
        let colors = bits > 8 ? 0 : b.u32(p.at &+ 32) == 0 ? 1 &<< bits : min(b.u32(p.at &+ 32), 256), start = p.at &+ head &+ colors &* 4
        let row = (w &* bits &+ 31) / 32 &* 4, mask = start &+ row &* h, maskRow = (w &+ 31) / 32 &* 4
        guard mask <= b.count else { throw .damaged }
        let hasOpacity = bits == 32 && (0..<w &* h).contains { b.u8(start &+ $0 &* 4 &+ 3) != 0 }
        return picture(w, h) { x, y in
            let up = h &- 1 &- y, from = start &+ up &* row
            // What isn't there hides nothing.
            let isSeen = hasOpacity || b.u8(mask &+ up &* maskRow &+ x &>> 3) &>> (7 &- x & 7) & 1 == 0
            if !isSeen { return .zero }
            if bits >= 24 { let k = from &+ x &* bits / 8; return SIMD4(UInt8(b.u8(k &+ 2)), UInt8(b.u8(k &+ 1)), UInt8(b.u8(k)), hasOpacity ? UInt8(b.u8(k &+ 3)) : 255) }
            if bits == 16 { let v = b.u16(from &+ x &* 2); @inline(__always) func five(_ s: Int) -> UInt8 { let c = v &>> s & 31; return UInt8(c &<< 3 | c &>> 2) }; return SIMD4(five(10), five(5), five(0), 255) }
            let bit = x &* bits, k = p.at &+ head &+ min(b.u8(from &+ bit &>> 3) &>> (8 &- bits &- bit & 7) & (1 &<< bits &- 1), colors &- 1) &* 4
            return SIMD4(UInt8(b.u8(k &+ 2)), UInt8(b.u8(k &+ 1)), UInt8(b.u8(k)), 255)
        }
    }
    /// Writes an icon of pictures up to 256 pixels wide and high.
    public static func encode(_ images: [Bitmap]) -> [UInt8] {
        let images = images.filter { $0.width <= 256 && $0.height <= 256 }, files = images.map { PNG.encode($0) }
        var out = ByteWriter(isLittle: true), at = 6 &+ images.count &* 16
        out.u16(0); out.u16(1); out.u16(images.count)
        for (i, f) in zip(images, files) { out.u8(i.width); out.u8(i.height); out.u16(0); out.u16(1); out.u16(32); out.u32(f.count); out.u32(at); at &+= f.count }
        for f in files { out.bytes += f }
        return out.bytes
    }
}

/// The icons of the Mac.
public enum ICNS {
    private struct Entry { var tag: Int, at: Int, end: Int, width: Int }
    /// Those that can be read, the largest first.
    private static func entries(_ b: borrowing ByteView) throws(CodecError) -> [Entry] {
        guard b.u32(0) == 0x6963_6E73 else { throw .damaged }
        var out: [Entry] = [], at = 8
        while at &+ 8 < b.count {
            let n = b.u32(at &+ 4), tag = b.u32(at), from = at &+ 8
            guard n >= 8 else { break }
            let end = min(at &+ n, b.count)
            switch tag {
            case 0x6973_3332: out.append(Entry(tag: tag, at: from, end: end, width: 16)) // is32
            case 0x696C_3332: out.append(Entry(tag: tag, at: from, end: end, width: 32)) // il32
            case 0x6968_3332: out.append(Entry(tag: tag, at: from, end: end, width: 48)) // ih32
            case 0x6974_3332: out.append(Entry(tag: tag, at: from &+ 4, end: end, width: 128)) // it32
            case 0x6963_3034, 0x6963_3035, 0x6963_7362: // ic04, ic05, icsb
                if b.u32(from) == 0x4152_4742 { out.append(Entry(tag: 0, at: from &+ 4, end: end, width: tag == 0x6963_3034 ? 16 : tag == 0x6963_3035 ? 32 : 18)); break }
                fallthrough
            default: if b.u32(from) == 0x8950_4E47 { out.append(Entry(tag: 1, at: from, end: end, width: b.u32(from &+ 16))) }
            }
            at &+= n
        }
        if out.isEmpty { throw .unsupported }
        return out.sorted { $0.width > $1.width }
    }
    public static func infos(_ data: Span<UInt8>) throws(CodecError) -> [ImageInfo] {
        var out: [ImageInfo] = []
        for e in try entries(ByteView(data)) { out.append(e.tag == 1 ? try PNG.info(data.extracting(e.at..<e.end)) : try ImageInfo(e.width, e.width, hasOpacity: true)) }
        return out
    }
    public static func decode(_ data: Span<UInt8>, at i: Int = 0) throws(CodecError) -> Bitmap {
        let b = ByteView(data), all = try entries(b)
        guard all.indices ~= i else { throw .damaged }
        let e = all[i], w = e.width, count = w &* w
        if e.tag == 1 { return try PNG.decode(data.extracting(e.at..<e.end)) }
        // One colour after the other, with repeats.
        let n = e.tag == 0 ? 4 : 3
        var own: [UInt8] = [], at = e.at
        own.reserveCapacity(count &* n)
        while own.count < count &* n {
            guard at < e.end else { throw .damaged }
            let k = b.u8(at)
            at &+= 1
            if k < 128 { for j in 0...k { own.append(UInt8(b.u8(at &+ j))) }; at &+= k &+ 1 } else { for _ in 0..<k &- 125 { own.append(UInt8(b.u8(at))) }; at &+= 1 }
        }
        // How much can be seen is somewhere else in older ones.
        var mask = -1
        if e.tag != 0 {
            let tag = switch w { case 16: 0x7338_6D6B; case 32: 0x6C38_6D6B; case 48: 0x6838_6D6B; default: 0x7438_6D6B }
            var at = 8
            while at &+ 8 < b.count, b.u32(at &+ 4) >= 8 { if b.u32(at) == tag, at &+ 8 &+ count <= b.count { mask = at &+ 8 }; at &+= b.u32(at &+ 4) }
        }
        let p = own, s = n &- 3
        return picture(w, w) { x, y in let k = y &* w &+ x; return SIMD4(p[s &* count &+ k], p[(s &+ 1) &* count &+ k], p[(s &+ 2) &* count &+ k], s == 1 ? p[k] : mask < 0 ? 255 : UInt8(b.u8(mask &+ k))) }
    }
}

/// Drawings of many layers, which have the finished picture in them as well.
public enum OpenRaster {
    private static func whole(_ data: Span<UInt8>) throws(CodecError) -> [UInt8] {
        let a = try Archive(data)
        guard let e = a.entries.first(where: { $0.name == "mergedimage.png" }) else { throw .unsupported }
        return try a.read(e, data)
    }
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo { let f = try whole(data); return try PNG.info(f.span) }
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap { let f = try whole(data); return try PNG.decode(f.span) }
}
