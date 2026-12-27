// ImageCodecs/Small.swift
// What the small formats have in common, and those that are hardly more than their pixels: QOI, PNM, PAM, farbfeld and Targa.

public import ByteCodecs
public import Raster

/// Makes a picture from left to right and from the top down.
@inline(__always)
func picture(_ w: Int, _ h: Int, _ color: (Int, Int) -> SIMD4<UInt8>) -> Bitmap {
    var out = [UInt8](repeating: 0, count: w &* h &* 4)
    do {
        var s = out.mutableSpan, to = s.mutableBytes, o = 0
        for y in 0..<h { for x in 0..<w { to.storeBytes(of: multiplied(color(x, y)), toByteOffset: o, as: SIMD4<UInt8>.self); o &+= 4 } }
    }
    return Bitmap(width: w, height: h, pixels: out)
}
/// The same with 16 bits.
@inline(__always)
func deepPicture(_ w: Int, _ h: Int, _ color: (Int, Int) -> SIMD4<UInt16>) -> DeepBitmap {
    DeepBitmap(width: w, height: h, pixels: [SIMD4<Float>](capacity: w &* h) { out in
        for y in 0..<h { for x in 0..<w { let c = color(x, y); out.append(SIMD4(Float(c.x), Float(c.y), Float(c.z), 65535) * (Float(c.w) / (65535 * 65535))) } }
    })
}
extension ImageInfo {
    init(_ w: Int, _ h: Int, depth: Int = 8, hasOpacity: Bool = false, isGray: Bool = false) throws(CodecError) {
        guard 1...16384 ~= w, 1...16384 ~= h else { throw .damaged }
        width = w; height = h; self.depth = depth; self.hasOpacity = hasOpacity; self.isGray = isGray
    }
}

/// Small and very fast, for pictures with few surprises.
public enum QOI {
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        let b = ByteView(data)
        guard b.u32(0) == 0x716F_6966, b.count >= 22 else { throw .damaged }
        return try ImageInfo(b.u32(4), b.u32(8), hasOpacity: b.u8(12) == 4)
    }
    /// The place of a colour among those seen before.
    @inline(__always) private static func place(_ v: UInt32) -> Int { Int((v & 255) &* 3 &+ (v &>> 8 & 255) &* 5 &+ (v &>> 16 & 255) &* 7 &+ (v &>> 24) &* 11) & 63 }
    @inline(__always) private static func plus(_ v: UInt32, _ r: Int, _ g: Int, _ b: Int) -> UInt32 {
        v & 0xFF00_0000 | UInt32(truncatingIfNeeded: (Int(v) &+ r) & 255 | ((Int(v &>> 8) &+ g) & 255) &<< 8 | ((Int(v &>> 16) &+ b) & 255) &<< 16)
    }

    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        let i = try info(data), b = data.bytes, n = i.width &* i.height &* 4, end = b.byteCount
        var out = [UInt8](repeating: 0, count: n)
        do {
            var s = out.mutableSpan, to = s.mutableBytes, seen = InlineArray<64, UInt32>(repeating: 0), v: UInt32 = 0xFF00_0000, at = 14, o = 0
            @inline(__always) func next() -> Int { defer { at &+= 1 }; return at < end ? Int(b.load(fromByteOffset: at, as: UInt8.self)) : 0 }
            @inline(__always) func put(_ v: UInt32, _ to: inout MutableRawSpan) {
                if v &>> 24 == 255 { to.storeBytes(of: v, toByteOffset: o, as: UInt32.self) } else { to.storeBytes(of: multiplied(SIMD4(truncatingIfNeeded: SIMD4<UInt32>(v, v &>> 8, v &>> 16, v &>> 24))), toByteOffset: o, as: SIMD4<UInt8>.self) }
                o &+= 4
            }
            while o < n {
                guard at < end else { throw .damaged }
                let k = next()
                if k == 0xFE || k == 0xFF {
                    let r = next(), g = next(), b = next(), a = k == 0xFF ? next() : Int(v &>> 24)
                    v = UInt32(truncatingIfNeeded: r | g &<< 8 | b &<< 16 | a &<< 24)
                } else {
                    switch k &>> 6 {
                    case 0: v = seen[k]
                    case 1: v = plus(v, (k &>> 4 & 3) &- 2, (k &>> 2 & 3) &- 2, (k & 3) &- 2)
                    case 2: let m = next(), g = (k & 63) &- 32; v = plus(v, g &- 8 &+ m &>> 4, g, g &- 8 &+ m & 15)
                    default: for _ in 0..<min(k & 63, (n &- o) / 4 &- 1) { put(v, &to) }
                    }
                }
                seen[place(v)] = v
                put(v, &to)
            }
        }
        return Bitmap(width: i.width, height: i.height, pixels: out)
    }

    public static func encode(_ image: Bitmap, _ info: ImageInfo = ImageInfo()) -> [UInt8] {
        let p = image.pixels.span, count = image.width &* image.height, isOpaque = image.isOpaque
        var out = ByteWriter()
        out.bytes.reserveCapacity(count &* 2)
        out.u32(0x716F_6966); out.u32(image.width); out.u32(image.height); out.u8(isOpaque ? 3 : 4); out.u8(0)
        var seen = InlineArray<64, UInt32>(repeating: 0), last: UInt32 = 0xFF00_0000, run = 0
        for i in 0..<count {
            let c = plain(p, i &* 4), v = UInt32(c.x) | UInt32(c.y) &<< 8 | UInt32(c.z) &<< 16 | UInt32(c.w) &<< 24
            if v == last { run &+= 1; if run == 62 { out.u8(0xC0 | 61); run = 0 }; continue }
            if run > 0 { out.u8(0xC0 | (run &- 1)); run = 0 }
            let k = place(v)
            if seen[k] == v { out.u8(k) } else {
                seen[k] = v
                @inline(__always) func change(_ s: UInt32) -> Int { Int(Int8(truncatingIfNeeded: (v &>> s) &- (last &>> s))) }
                let r = change(0), g = change(8), b = change(16)
                if v &>> 24 != last &>> 24 { out.u8(0xFF); out.u8(Int(c.x)); out.u8(Int(c.y)); out.u8(Int(c.z)); out.u8(Int(c.w)) }
                else if -2...1 ~= r, -2...1 ~= g, -2...1 ~= b { out.u8(0x40 | (r &+ 2) &<< 4 | (g &+ 2) &<< 2 | (b &+ 2)) }
                else if -32...31 ~= g, -8...7 ~= r &- g, -8...7 ~= b &- g { out.u8(0x80 | (g &+ 32)); out.u8((r &- g &+ 8) &<< 4 | (b &- g &+ 8)) }
                else { out.u8(0xFE); out.u8(Int(c.x)); out.u8(Int(c.y)); out.u8(Int(c.z)) }
            }
            last = v
        }
        if run > 0 { out.u8(0xC0 | (run &- 1)) }
        out.u32(0); out.u32(1)
        return out.bytes
    }
}

/// PBM, PGM, PPM and PAM: a few words and then all numbers, as text or as they are.
public enum PNM {
    private struct Header {
        var info = ImageInfo(), kind = 0, most = 1, channels = 1, start = 0
        init(_ d: Span<UInt8>) throws(CodecError) {
            guard d.count > 6, d[0] == 0x50, 0x31...0x37 ~= d[1] else { throw .damaged }
            var r = Words(at: 2), w = 0, h = 0
            kind = Int(d[1]) &- 0x30
            if kind == 7 {
                var opacity = false
                while true {
                    let name = r.word(d)
                    if name.isEmpty { throw .damaged }
                    if name == Array("ENDHDR".utf8) { r.at &+= 1; break }
                    if name == Array("TUPLTYPE".utf8) { let k = r.word(d); opacity = k.count > 6 && Array(k.suffix(6)) == Array("_ALPHA".utf8); continue }
                    let n = r.number(d)
                    switch name { case Array("WIDTH".utf8): w = n; case Array("HEIGHT".utf8): h = n; case Array("DEPTH".utf8): channels = n; case Array("MAXVAL".utf8): most = n; default: break }
                }
                info = try ImageInfo(w, h, hasOpacity: opacity || channels == 2 || channels == 4, isGray: channels < 3)
            } else {
                w = r.number(d); h = r.number(d)
                if kind != 1, kind != 4 { most = r.number(d) }
                channels = kind == 3 || kind == 6 ? 3 : 1
                if kind > 3 { r.at &+= 1 }
                info = try ImageInfo(w, h, isGray: channels == 1)
            }
            guard 1...65535 ~= most, 1...4 ~= channels else { throw .damaged }
            info.depth = most > 255 ? 16 : most == 1 ? 1 : 8
            start = r.at
        }
    }
    /// What spaces and remarks are between.
    private struct Words {
        var at: Int
        mutating func skip(_ d: Span<UInt8>) { while at < d.count, d[at] <= 32 || d[at] == 35 { if d[at] == 35 { while at < d.count, d[at] != 10 { at &+= 1 } } else { at &+= 1 } } }
        mutating func number(_ d: Span<UInt8>) -> Int { skip(d); var n = 0; while at < d.count, 48...57 ~= d[at] { n = min(n &* 10 &+ Int(d[at] &- 48), 1 &<< 30); at &+= 1 }; return n }
        mutating func word(_ d: Span<UInt8>) -> [UInt8] { skip(d); var w: [UInt8] = []; while at < d.count, d[at] > 32 { w.append(d[at]); at &+= 1 }; return w }
    }
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo { try Header(data).info }
    public static func pixels(_ data: Span<UInt8>) throws(CodecError) -> ImagePixels {
        let h = try Header(data), w = h.info.width, n = h.channels, b = ByteView(data), k = h.info.isGray ? 0 : 1, opacity = h.info.hasOpacity ? n &- 1 : -1
        if h.kind == 4 {
            let row = (w &+ 7) / 8
            guard h.start &+ row &* h.info.height <= b.count else { throw .damaged }
            return .plain(picture(w, h.info.height) { x, y in let v: UInt8 = b.u8(h.start &+ y &* row &+ x &>> 3) &>> (7 &- x & 7) & 1 == 0 ? 255 : 0; return SIMD4(v, v, v, 255) })
        }
        let count = w &* h.info.height &* n
        if h.kind < 4 {
            var r = Words(at: h.start), all: [UInt16] = []
            all.reserveCapacity(min(count, data.count))
            while all.count < count {
                r.skip(data)
                guard r.at < data.count, 48...57 ~= data[r.at] else { throw .damaged }
                // Bits may stand next to each other.
                if h.kind == 1 { all.append(data[r.at] == 48 ? 65535 : 0); r.at &+= 1 } else { all.append(UInt16(min(r.number(data), h.most) &* 65535 / h.most)) }
            }
            let numbers = all
            return .plain(picture(w, h.info.height) { x, y in let i = (y &* w &+ x) &* n; return SIMD4(UInt8(numbers[i] &>> 8), UInt8(numbers[i &+ k] &>> 8), UInt8(numbers[i &+ 2 &* k] &>> 8), 255) })
        }
        guard h.start &+ count &* (h.most > 255 ? 2 : 1) <= b.count else { throw .damaged }
        if h.most > 255 {
            @inline(__always) func part(_ i: Int) -> UInt16 { let v = b.u16(h.start &+ i &* 2); return UInt16(h.most == 65535 ? v : min(v, h.most) &* 65535 / h.most) }
            return .deep(deepPicture(w, h.info.height) { x, y in let i = (y &* w &+ x) &* n; return SIMD4(part(i), part(i &+ k), part(i &+ 2 &* k), opacity < 0 ? 65535 : part(i &+ opacity)) })
        }
        @inline(__always) func part(_ i: Int) -> UInt8 { let v = b.u8(h.start &+ i); return UInt8(h.most == 255 ? v : (min(v, h.most) &* 255 &+ h.most / 2) / h.most) }
        return .plain(picture(w, h.info.height) { x, y in let i = (y &* w &+ x) &* n; return SIMD4(part(i), part(i &+ k), part(i &+ 2 &* k), opacity < 0 ? 255 : part(i &+ opacity)) })
    }
    /// Writes a PPM, or a PAM if something can be seen through.
    public static func encode(_ image: Bitmap, _ info: ImageInfo = ImageInfo()) -> [UInt8] {
        let isOpaque = image.isOpaque, p = image.pixels.span
        var out = Array((isOpaque ? "P6\n\(image.width) \(image.height)\n255\n" : "P7\nWIDTH \(image.width)\nHEIGHT \(image.height)\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n").utf8)
        out.reserveCapacity(out.count &+ p.count)
        for i in 0..<image.width &* image.height { let c = plain(p, i &* 4); out.append(c.x); out.append(c.y); out.append(c.z); if !isOpaque { out.append(c.w) } }
        return out
    }
}

/// Four numbers of 16 bits for each pixel.
public enum Farbfeld {
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        let b = ByteView(data)
        guard b.u32(0) == 0x6661_7262, b.u32(4) == 0x6665_6C64 else { throw .damaged }
        return try ImageInfo(b.u32(8), b.u32(12), depth: 16, hasOpacity: true)
    }
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> DeepBitmap {
        let i = try info(data), b = ByteView(data), w = i.width
        guard 16 &+ w &* i.height &* 8 <= b.count else { throw .damaged }
        return deepPicture(w, i.height) { x, y in let at = 16 &+ (y &* w &+ x) &* 8; return SIMD4(UInt16(b.u16(at)), UInt16(b.u16(at &+ 2)), UInt16(b.u16(at &+ 4)), UInt16(b.u16(at &+ 6))) }
    }
}

/// Targa, which games like.
public enum TGA {
    private struct Header {
        var info = ImageInfo(), kind = 0, bits = 0, first = 0, colors = 0, colorBits = 0, table = 0, start = 0, flags = 0
        init(_ b: borrowing ByteView) throws(CodecError) {
            kind = b.u8(2); bits = b.u8(16); flags = b.u8(17)
            first = b.u16(3); colors = b.u8(1) == 1 ? b.u16(5) : 0; colorBits = b.u8(7)
            table = 18 &+ b.u8(0); start = table &+ colors &* ((colorBits &+ 7) / 8)
            let isIndexed = kind & 7 == 1, isGray = kind & 7 == 3
            guard b.count > 18, b.u8(1) < 2, [1, 2, 3, 9, 10, 11].contains(kind), !isIndexed || colors > 0 && [15, 16, 24, 32].contains(colorBits),
                  isIndexed ? bits == 8 || bits == 16 : isGray ? bits == 8 || bits == 16 : [15, 16, 24, 32].contains(bits) else { throw .damaged }
            let n = isIndexed ? colorBits : bits
            // Newer files say behind the picture what the bits that could be opacity are.
            let more = b.u32(b.count &- 18) == 0x4556_5254 ? b.u32(b.count &- 26) : 0
            let isMeant = more == 0 || more &+ 495 > b.count || b.u8(more &+ 494) > 2
            info = try ImageInfo(b.u16(12), b.u16(14), hasOpacity: isMeant && (isGray ? bits == 16 : n == 32 || n == 16 && flags & 15 == 1), isGray: isGray)
        }
    }
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo { try Header(ByteView(data, isLittle: true)).info }

    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        let b = ByteView(data, isLittle: true), h = try Header(b), w = h.info.width, height = h.info.height, n = (h.bits &+ 7) / 8, count = w &* height &* n
        @inline(__always) func color(_ v: ByteView, _ at: Int, _ bits: Int) -> SIMD4<UInt8> {
            if bits >= 24 { return SIMD4(UInt8(v.u8(at &+ 2)), UInt8(v.u8(at &+ 1)), UInt8(v.u8(at)), bits == 32 && h.info.hasOpacity ? UInt8(v.u8(at &+ 3)) : 255) }
            let c = v.u16(at)
            @inline(__always) func five(_ s: Int) -> UInt8 { let x = c &>> s & 31; return UInt8(x &<< 3 | x &>> 2) }
            return SIMD4(five(10), five(5), five(0), h.info.hasOpacity && c & 0x8000 == 0 ? 0 : 255)
        }
        func draw(_ all: ByteView, _ from: Int) -> Bitmap {
            let fromRight = h.flags & 16 != 0, fromTop = h.flags & 32 != 0
            return picture(w, height) { x, y in
                let i = from &+ ((fromTop ? y : height &- 1 &- y) &* w &+ (fromRight ? w &- 1 &- x : x)) &* n
                if h.kind & 7 == 2 { return color(all, i, h.bits) }
                if h.kind & 7 == 3 { let v = UInt8(all.u8(i)); return SIMD4(v, v, v, h.info.hasOpacity ? UInt8(all.u8(i &+ 1)) : 255) }
                let k = (n == 1 ? all.u8(i) : all.u16(i)) &- h.first
                return 0..<h.colors ~= k ? color(b, h.table &+ k &* ((h.colorBits &+ 7) / 8), h.colorBits) : SIMD4(0, 0, 0, 255)
            }
        }
        if h.kind > 8 { let own = try unpacked(b, h.start, count, n); return draw(ByteView(own.span, isLittle: true), 0) }
        guard h.start &+ count <= b.count else { throw .damaged }
        return draw(b, h.start)
    }
    /// Repeats and what is as it is, both up to 128 pixels.
    private static func unpacked(_ b: ByteView, _ start: Int, _ count: Int, _ n: Int) throws(CodecError) -> [UInt8] {
        var out: [UInt8] = [], at = start
        guard count / 129 < b.count else { throw .damaged }
        out.reserveCapacity(count)
        while out.count < count {
            guard at < b.count else { throw .damaged }
            let k = b.u8(at), some = min((k & 127 &+ 1) &* n, count &- out.count)
            at &+= 1
            for i in 0..<some { out.append(UInt8(b.u8(at &+ (k > 127 ? i % n : i)))) }
            at &+= k > 127 ? n : some
        }
        return out
    }

    public static func encode(_ image: Bitmap, _ info: ImageInfo = ImageInfo()) -> [UInt8] {
        let isOpaque = image.isOpaque, p = image.pixels.span, w = image.width
        var out = ByteWriter(isLittle: true)
        out.bytes = [0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        out.u16(w); out.u16(image.height); out.u8(isOpaque ? 24 : 32); out.u8(isOpaque ? 32 : 40)
        func put(_ c: SIMD4<UInt8>) { out.bytes.append(c.z); out.bytes.append(c.y); out.bytes.append(c.x); if !isOpaque { out.bytes.append(c.w) } }
        for y in 0..<image.height {
            @inline(__always) func color(_ x: Int) -> SIMD4<UInt8> { plain(p, (y &* w &+ x) &* 4) }
            var x = 0
            while x < w {
                let c = color(x)
                var n = 1
                while n < 128, x &+ n < w, color(x &+ n) == c { n &+= 1 }
                if n > 1 { out.u8(127 &+ n); put(c); x &+= n; continue }
                while n < 128, x &+ n < w, x &+ n &+ 1 == w || color(x &+ n) != color(x &+ n &+ 1) { n &+= 1 }
                out.u8(n &- 1)
                for k in 0..<n { put(color(x &+ k)) }
                x &+= n
            }
        }
        return out.bytes
    }
}
