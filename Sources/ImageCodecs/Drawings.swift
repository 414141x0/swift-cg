// ImageCodecs/Drawings.swift
// Small pictures of old programs and devices: PCX, SGI, WBMP, OTB, XBM and XPM.

public import ByteCodecs
public import Raster

/// What PC Paintbrush wrote.
public enum PCX {
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        let b = ByteView(data, isLittle: true), bits = b.u8(3) &* b.u8(65)
        guard b.count > 128, b.u8(0) == 10, b.u8(2) < 2, [1, 2, 3, 4, 8, 24, 32].contains(bits), [1, 2, 4, 8].contains(b.u8(3)) else { throw .damaged }
        var i = try ImageInfo(b.u16(8) &- b.u16(4) &+ 1, b.u16(10) &- b.u16(6) &+ 1, depth: min(bits, 8))
        guard b.u16(66) &* 8 >= i.width &* b.u8(3) else { throw .damaged }
        if b.u16(12) > 0, b.u16(14) > 0 { i.density = SIMD2(Double(b.u16(12)), Double(b.u16(14))) }
        return i
    }
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        let i = try info(data), b = ByteView(data, isLittle: true), bits = b.u8(3), planes = b.u8(65), row = b.u16(66), total = row &* planes &* i.height
        var own: [UInt8] = [], at = 128
        guard total / 64 < b.count else { throw .damaged }
        own.reserveCapacity(total)
        while own.count < total, at < b.count {
            let v = b.u8(at)
            at &+= 1
            if b.u8(2) == 1, v >= 0xC0 { for _ in 0..<min(v & 63, total &- own.count) { own.append(UInt8(b.u8(at))) }; at &+= 1 } else { own.append(UInt8(v)) }
        }
        // What is missing at the end is black.
        own.append(contentsOf: repeatElement(0, count: total &- own.count))
        let all = own, table = bits == 8 && planes == 1 && b.u8(b.count &- 769) == 12 ? b.count &- 768 : 16
        return picture(i.width, i.height) { x, y in
            @inline(__always) func part(_ p: Int) -> UInt8 { all[(y &* planes &+ p) &* row &+ x] }
            if bits == 8, planes > 1 { return SIMD4(part(0), part(1), part(2), 255) }
            var n = 0
            for p in 0..<planes { let bit = x &* bits; n |= (Int(all[(y &* planes &+ p) &* row &+ bit &>> 3]) &>> (8 &- bits &- bit & 7) & (1 &<< bits &- 1)) &<< (p &* bits) }
            if bits == 1, planes == 1 { return n == 0 ? SIMD4(0, 0, 0, 255) : SIMD4(repeating: 255) }
            if bits == 8, table == 16 { return SIMD4(UInt8(n), UInt8(n), UInt8(n), 255) }
            return SIMD4(UInt8(b.u8(table &+ n &* 3)), UInt8(b.u8(table &+ n &* 3 &+ 1)), UInt8(b.u8(table &+ n &* 3 &+ 2)), 255)
        }
    }
}

/// The pictures of Silicon Graphics, one colour after the other.
public enum SGI {
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        let b = ByteView(data), n = b.u16(4) > 2 ? b.u16(10) : 1
        guard b.count > 512, b.u16(0) == 474, b.u8(2) < 2, 1...2 ~= b.u8(3), 1...3 ~= b.u16(4), 1...4 ~= n, b.u32(104) == 0 else { throw .damaged }
        return try ImageInfo(b.u16(6), b.u16(4) > 1 ? b.u16(8) : 1, depth: b.u8(3) &* 8, hasOpacity: n & 1 == 0, isGray: n < 3)
    }
    public static func pixels(_ data: Span<UInt8>) throws(CodecError) -> ImagePixels {
        let i = try info(data), b = ByteView(data), w = i.width, h = i.height, n = (i.isGray ? 1 : 3) &+ (i.hasOpacity ? 1 : 0), size = i.depth / 8
        func draw(_ all: ByteView, _ start: Int) -> ImagePixels {
            let k = i.isGray ? 0 : 1
            @inline(__always) func at(_ x: Int, _ y: Int, _ p: Int) -> Int { start &+ ((p &* h &+ h &- 1 &- y) &* w &+ x) &* size }
            if size == 2 { return .deep(deepPicture(w, h) { x, y in SIMD4(UInt16(all.u16(at(x, y, 0))), UInt16(all.u16(at(x, y, k))), UInt16(all.u16(at(x, y, 2 &* k))), i.hasOpacity ? UInt16(all.u16(at(x, y, n &- 1))) : 65535) }) }
            return .plain(picture(w, h) { x, y in SIMD4(UInt8(all.u8(at(x, y, 0))), UInt8(all.u8(at(x, y, k))), UInt8(all.u8(at(x, y, 2 &* k))), i.hasOpacity ? UInt8(all.u8(at(x, y, n &- 1))) : 255) })
        }
        if b.u8(2) == 0 {
            guard 512 &+ w &* h &* n &* size <= b.count else { throw .damaged }
            return draw(b, 512)
        }
        // Every row stands somewhere of its own.
        guard w &* h &* n / 127 < b.count else { throw .damaged }
        var own = [UInt8](repeating: 0, count: w &* h &* n &* size)
        do {
            var o = own.mutableSpan
            @inline(__always) func copy(_ from: Int, _ to: Int, _ o: inout MutableSpan<UInt8>) { for k in 0..<size { o[to &+ k] = UInt8(b.u8(from &+ k)) } }
            for row in 0..<h &* n {
                var at = b.u32(512 &+ row &* 4), x = 0
                while x < w {
                    let v = size == 1 ? b.u8(at) : b.u16(at), k = min(v & 127, w &- x)
                    at &+= size
                    if v & 127 == 0 { break }
                    for j in 0..<k { copy(at &+ (v & 128 != 0 ? j &* size : 0), (row &* w &+ x &+ j) &* size, &o) }
                    at &+= v & 128 != 0 ? k &* size : size; x &+= k
                }
            }
        }
        return draw(ByteView(own.span), 0)
    }
}

/// Black and white, for phones that had nothing else: WBMP and OTB.
public enum PhoneBitmap {
    private static func open(_ b: borrowing ByteView) throws(CodecError) -> (info: ImageInfo, start: Int, isWhite: Bool) {
        var at = 2
        if b.u8(0) == 0, b.u8(1) == 0 {
            func number() -> Int { var v = 0; for _ in 0..<4 { let c = b.u8(at); at &+= 1; v = v &<< 7 | c & 127; if c < 128 { break } }; return v }
            let w = number(), h = number()
            if 1...16384 ~= w, 1...16384 ~= h, at &+ (w &+ 7) / 8 &* h == b.count { return (try ImageInfo(w, h, depth: 1, isGray: true), at, true) }
        }
        let isWide = b.u8(0) & 16 != 0, w = isWide ? b.u16(1) : b.u8(1), h = isWide ? b.u16(3) : b.u8(2)
        at = isWide ? 6 : 4
        guard b.u8(0) & 0xEF == 0, b.u8(at &- 1) == 1, at &+ (w &* h &+ 7) / 8 <= b.count, at &+ (w &+ 7) / 8 &* h &+ 16 >= b.count else { throw .damaged }
        return (try ImageInfo(w, h, depth: 1, isGray: true), at, false)
    }
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo { try open(ByteView(data)).info }
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        let b = ByteView(data), (i, start, isWhite) = try open(b), w = i.width, row = (w &+ 7) / 8
        // Rows of the one start with a new byte. Those of the other only if the file is long enough for it.
        let bits = isWhite || start &+ row &* i.height <= b.count ? row &* 8 : w
        return picture(w, i.height) { x, y in let bit = y &* bits &+ x, v: UInt8 = (b.u8(start &+ bit &>> 3) &>> (7 &- bit & 7) & 1 == 1) == isWhite ? 255 : 0; return SIMD4(v, v, v, 255) }
    }
}

/// Pictures that are pieces of C: XBM and XPM.
public enum XPixmap {
    /// Looks for what is in the text, and leaves out remarks.
    private struct Text: ~Escapable {
        let d: Span<UInt8>
        var at = 0
        @_lifetime(copy d) init(_ d: Span<UInt8>) { self.d = d }
        @_lifetime(self: copy self) mutating func skip() {
            while at < d.count {
                if d[at] == 47, at &+ 1 < d.count, d[at &+ 1] == 42 { at &+= 2; while at &+ 1 < d.count, !(d[at] == 42 && d[at &+ 1] == 47) { at &+= 1 }; at &+= 2 } else if d[at] <= 32 { at &+= 1 } else { return }
            }
        }
        /// What is between the next quotation marks.
        @_lifetime(self: copy self) mutating func string() -> Range<Int>? {
            while true { skip(); guard at < d.count else { return nil }; if d[at] == 34 { break }; at &+= 1 }
            let start = at &+ 1
            at = start
            while at < d.count, d[at] != 34 { at &+= 1 }
            defer { at &+= 1 }
            return at < d.count ? start..<at : nil
        }
        /// The next word or number, or one other character.
        @_lifetime(self: copy self) mutating func word() -> Range<Int>? {
            skip()
            guard at < d.count else { return nil }
            let start = at
            while at < d.count, 48...57 ~= d[at] || 65...90 ~= d[at] || 97...122 ~= d[at] || d[at] == 95 { at &+= 1 }
            if at == start { at &+= 1 }
            return start..<at
        }
    }
    private static func ends(_ d: Span<UInt8>, _ r: Range<Int>, _ s: StaticName) -> Bool {
        let s = s.bytes
        return r.count >= s.count && s.indices.allSatisfy { d[r.upperBound &- s.count &+ $0] == s[$0] }
    }
    private enum StaticName { case width, height; var bytes: [UInt8] { Array((self == .width ? "width" : "height").utf8) } }
    private static func number(_ d: Span<UInt8>, _ r: Range<Int>) -> Int? {
        var i = r.lowerBound, base = 10, v = 0
        if r.count > 2, d[i] == 48, d[i &+ 1] | 32 == 120 { base = 16; i &+= 2 }
        while i < r.upperBound { guard let n = digit(d[i]), n < base, v < 1 &<< 24 else { return nil }; v = v &* base &+ n; i &+= 1 }
        return v
    }
    private static func digit(_ c: UInt8) -> Int? { switch c { case 48...57: Int(c) &- 48; case 65...70: Int(c) &- 55; case 97...102: Int(c) &- 87; default: nil } }

    static func isXPM(_ d: Span<UInt8>) -> Bool { d.count > 9 && d[0] == 47 && (0..<min(d.count &- 3, 24)).contains { d[$0] == 88 && d[$0 &+ 1] == 80 && d[$0 &+ 2] == 77 } }
    static func isXBM(_ d: Span<UInt8>) -> Bool { let s = Array("#define ".utf8); return d.count > 30 && (0..<min(d.count &- 8, 2000)).contains { i in s.indices.allSatisfy { d[i &+ $0] == s[$0] } } && (try? bits(d)) != nil }

    // MARK: - XBM

    private static func bits(_ d: Span<UInt8>) throws(CodecError) -> (info: ImageInfo, start: Int, isWide: Bool) {
        var t = Text(d), w = 0, h = 0, isWide = false, last: Range<Int>?
        while let r = t.word() {
            if d[r.lowerBound] == 123 { return (try ImageInfo(w, h, depth: 1, isGray: true), t.at, isWide) }
            if let l = last, let n = number(d, r) { if ends(d, l, .width) { w = n } else if ends(d, l, .height) { h = n } }
            if r.count == 5, ends(d, r, .width) == false, Array("short".utf8).enumerated().allSatisfy({ d[r.lowerBound &+ $0.offset] == $0.element }) { isWide = true }
            last = r
        }
        throw .damaged
    }
    // MARK: - XPM

    private struct Head { var info: ImageInfo, colors: Int, letters: Int }
    @_lifetime(t: copy t)
    private static func head(_ t: inout Text) throws(CodecError) -> Head {
        guard let r = t.string() else { throw .damaged }
        let n = words(t.d, r).prefix(4).compactMap { number(t.d, $0) }
        guard n.count == 4, 1...65536 ~= n[2], 1...8 ~= n[3] else { throw .damaged }
        return Head(info: try ImageInfo(n[0], n[1], hasOpacity: true), colors: n[2], letters: n[3])
    }
    private static func words(_ d: Span<UInt8>, _ r: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = [], i = r.lowerBound
        while i < r.upperBound {
            while i < r.upperBound, d[i] <= 32 { i &+= 1 }
            let s = i
            while i < r.upperBound, d[i] > 32 { i &+= 1 }
            if i > s { out.append(s..<i) }
        }
        return out
    }

    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        if !isXPM(data) { return try bits(data).info }
        var t = Text(data)
        return try head(&t).info
    }
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        var t = Text(data)
        if !isXPM(data) {
            let (i, start, isWide) = try bits(data), size = isWide ? 16 : 8, row = (i.width &+ size &- 1) / size
            t.at = start
            var all: [UInt16] = []
            while all.count < row &* i.height { guard let r = t.word() else { throw .damaged }; if let n = number(data, r) { all.append(UInt16(truncatingIfNeeded: n)) } else if data[r.lowerBound] != 44 { throw .damaged } }
            let bits = all
            return picture(i.width, i.height) { x, y in let v: UInt8 = bits[y &* row &+ x / size] &>> UInt16(x % size) & 1 == 1 ? 0 : 255; return SIMD4(v, v, v, 255) }
        }
        let h = try head(&t), names = Self.names
        @inline(__always) func key(_ at: Int) -> UInt64 { var k: UInt64 = 0; for i in 0..<h.letters { k = k &<< 8 | UInt64(data[at &+ i]) }; return k }
        var colors: [UInt64: SIMD4<UInt8>] = [:]
        for _ in 0..<h.colors {
            guard let r = t.string(), r.count > h.letters else { throw .damaged }
            // Pairs of what it is for and the colour, which may be several words.
            var found: [(UInt8, [UInt8])] = [], isKey = false
            for w in words(data, r.lowerBound &+ h.letters..<r.upperBound) {
                let s = (w.lowerBound..<w.upperBound).map { 65...90 ~= data[$0] ? data[$0] | 32 : data[$0] }
                if !isKey, s == [99] || s == [103] || s == [109] || s == [115] || s == [103, 52] { found.append((s.count == 2 ? 52 : s[0], [])); isKey = true; continue }
                isKey = false
                if !found.isEmpty { found[found.count &- 1].1 += s }
            }
            guard let best = [99, 103, 52, 109].lazy.compactMap({ (k: UInt8) in found.first { $0.0 == k } }).first, let c = color(best.1, names) else { throw .damaged }
            colors[key(r.lowerBound)] = c
        }
        var all: [SIMD4<UInt8>] = [], last: UInt64 = 0, color: SIMD4<UInt8>?
        for _ in 0..<h.info.height {
            guard let r = t.string(), r.count >= h.info.width &* h.letters else { throw .damaged }
            for x in 0..<h.info.width { let k = key(r.lowerBound &+ x &* h.letters); if k != last || color == nil { color = colors[k]; last = k }; guard let color else { throw .damaged }; all.append(color) }
        }
        let pixels = all
        return picture(h.info.width, h.info.height) { x, y in pixels[y &* h.info.width &+ x] }
    }

    /// A colour by its name, which has no capitals and no spaces, or by its numbers.
    private static func color(_ s: [UInt8], _ names: [[UInt8]: UInt32]) -> SIMD4<UInt8>? {
        if s.first == 35 {
            let d = s.dropFirst().compactMap(digit), n = d.count / 3
            guard d.count &+ 1 == s.count, 1...4 ~= n, d.count % 3 == 0 else { return nil }
            func part(_ i: Int) -> UInt8 { UInt8(n == 1 ? d[i] &* 17 : d[i &* n] &<< 4 | d[i &* n &+ 1]) }
            return SIMD4(part(0), part(1), part(2), 255)
        }
        if s == Array("none".utf8) { return .zero }
        // Both ways to write it.
        var s = s
        for i in s.indices.dropFirst(3) where s[i] == 121 && s[i &- 1] == 101 && s[i &- 2] == 114 && s[i &- 3] == 103 { s[i &- 1] = 97 }
        @inline(__always) func whole(_ v: UInt32) -> SIMD4<UInt8> { SIMD4(UInt8(v &>> 16 & 255), UInt8(v &>> 8 & 255), UInt8(v & 255), 255) }
        if let v = names[s] { return whole(v) }
        // Greys by how light they are, and four shades of many others.
        let digits = s.reversed().prefix { 48...57 ~= $0 }.count
        let stem = Array(s.dropLast(digits)), n = s.suffix(digits).reduce(0) { min($0 &* 10 &+ Int($1 &- 48), 1000) }
        guard digits > 0 else { return nil }
        if stem == Array("gray".utf8), n <= 100 { let v = UInt8((n &* 255 &+ 50) / 100); return SIMD4(v, v, v, 255) }
        guard 1...4 ~= n, let v = names[stem + [49]] ?? names[stem] else { return nil }
        let c = SIMD3<Float>(Float(v &>> 16 & 255), Float(v &>> 8 & 255), Float(v & 255)), most = names[stem + [49]] == nil ? max(c.x, c.y, c.z, 1) : 255
        let f = c * (([1, 0.932, 0.804, 0.545] as InlineArray<4, Float>)[n &- 1] * 255 / most) + 0.5
        return SIMD4(UInt8(f.x), UInt8(f.y), UInt8(f.z), 255)
    }
    /// The colours of X11, and the first shade where it isn't just the lightest one of its kind.
    private static var names: [[UInt8]: UInt32] {
        var out: [[UInt8]: UInt32] = [:], name: [UInt8] = []
        for (i, w) in Array(table.utf8).split(separator: 32).enumerated() { if i & 1 == 0 { name = Array(w) } else { out[name] = w.reduce(0) { $0 &<< 4 | UInt32(digit($1) ?? 0) } } }
        return out
    }
    private static var table: String { """
        aliceblue F0F8FF antiquewhite FAEBD7 aquamarine 7FFFD4 azure F0FFFF beige F5F5DC bisque FFE4C4 black 000000 blanchedalmond FFEBCD blue 0000FF \
        blueviolet 8A2BE2 brown A52A2A burlywood DEB887 cadetblue 5F9EA0 chartreuse 7FFF00 chocolate D2691E coral FF7F50 cornflowerblue 6495ED cornsilk FFF8DC \
        cyan 00FFFF darkblue 00008B darkcyan 008B8B darkgoldenrod B8860B darkgray A9A9A9 darkgreen 006400 darkkhaki BDB76B darkmagenta 8B008B darkolivegreen \
        556B2F darkorange FF8C00 darkorchid 9932CC darkred 8B0000 darksalmon E9967A darkseagreen 8FBC8F darkslateblue 483D8B darkslategray 2F4F4F \
        darkturquoise 00CED1 darkviolet 9400D3 deeppink FF1493 deepskyblue 00BFFF dimgray 696969 dodgerblue 1E90FF firebrick B22222 floralwhite FFFAF0 \
        forestgreen 228B22 gainsboro DCDCDC ghostwhite F8F8FF gold FFD700 goldenrod DAA520 gray BEBEBE green 00FF00 greenyellow ADFF2F honeydew F0FFF0 hotpink \
        FF69B4 indianred CD5C5C ivory FFFFF0 khaki F0E68C lavender E6E6FA lavenderblush FFF0F5 lawngreen 7CFC00 lemonchiffon FFFACD lightblue ADD8E6 \
        lightcoral F08080 lightcyan E0FFFF lightgoldenrod EEDD82 lightgoldenrodyellow FAFAD2 lightgray D3D3D3 lightgreen 90EE90 lightpink FFB6C1 lightsalmon \
        FFA07A lightseagreen 20B2AA lightskyblue 87CEFA lightslateblue 8470FF lightslategray 778899 lightsteelblue B0C4DE lightyellow FFFFE0 limegreen 32CD32 \
        linen FAF0E6 magenta FF00FF maroon B03060 mediumaquamarine 66CDAA mediumblue 0000CD mediumorchid BA55D3 mediumpurple 9370DB mediumseagreen 3CB371 \
        mediumslateblue 7B68EE mediumspringgreen 00FA9A mediumturquoise 48D1CC mediumvioletred C71585 midnightblue 191970 mintcream F5FFFA mistyrose FFE4E1 \
        moccasin FFE4B5 navajowhite FFDEAD navy 000080 navyblue 000080 oldlace FDF5E6 olivedrab 6B8E23 orange FFA500 orangered FF4500 orchid DA70D6 \
        palegoldenrod EEE8AA palegreen 98FB98 paleturquoise AFEEEE palevioletred DB7093 papayawhip FFEFD5 peachpuff FFDAB9 peru CD853F pink FFC0CB plum DDA0DD \
        powderblue B0E0E6 purple A020F0 red FF0000 rosybrown BC8F8F royalblue 4169E1 saddlebrown 8B4513 salmon FA8072 sandybrown F4A460 seagreen 2E8B57 \
        seashell FFF5EE sienna A0522D skyblue 87CEEB slateblue 6A5ACD slategray 708090 snow FFFAFA springgreen 00FF7F steelblue 4682B4 tan D2B48C thistle \
        D8BFD8 tomato FF6347 turquoise 40E0D0 violet EE82EE violetred D02090 wheat F5DEB3 white FFFFFF whitesmoke F5F5F5 yellow FFFF00 yellowgreen 9ACD32 \
        cadetblue1 98F5FF coral1 FF7256 darkorange1 FF7F00 hotpink1 FF6EB4 indianred1 FF6A6A khaki1 FFF68F lightpink1 FFAEB9 lightskyblue1 B0E2FF maroon1 \
        FF34B3 pink1 FFB5C5 purple1 9B30FF salmon1 FF8C69 skyblue1 87CEFF tan1 FFA54F turquoise1 00F5FF violetred1 FF3E96
        """ }
}
