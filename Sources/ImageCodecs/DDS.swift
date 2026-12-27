// ImageCodecs/DDS.swift
// Textures as a GPU reads them: squares of 4 × 4 pixels, or plain numbers of any width.

public import ByteCodecs
public import Raster

public enum DDS {
    private enum Kind { case plain, bc1, bc2, bc3, bc4, bc5 }
    private struct Header {
        var info = ImageInfo(), kind = Kind.plain, bits = 0, masks = SIMD4<UInt32>.zero, start = 128, isGray = false
        init(_ b: borrowing ByteView) throws(CodecError) {
            guard b.u32(0) == 0x2053_4444, b.u32(4) == 124 else { throw .damaged }
            let flags = b.u32(80), code = b.u32(84)
            bits = b.u32(88); masks = SIMD4(UInt32(b.u32(92)), UInt32(b.u32(96)), UInt32(b.u32(100)), flags & 3 != 0 ? UInt32(b.u32(104)) : 0)
            isGray = flags & 0x20000 != 0
            if flags & 4 != 0 {
                switch code {
                case 0x3154_5844: kind = .bc1
                case 0x3254_5844, 0x3354_5844: kind = .bc2
                case 0x3454_5844, 0x3554_5844: kind = .bc3
                case 0x3149_5441, 0x5534_4342: kind = .bc4
                case 0x3249_5441, 0x5535_4342: kind = .bc5
                case 0x3031_5844:
                    start = 148
                    let format = b.u32(128)
                    switch format {
                    case 27...29: bits = 32; masks = SIMD4(0xFF, 0xFF00, 0xFF_0000, 0xFF00_0000)
                    case 87, 90, 91: bits = 32; masks = SIMD4(0xFF_0000, 0xFF00, 0xFF, 0xFF00_0000)
                    case 88, 92, 93: bits = 32; masks = SIMD4(0xFF_0000, 0xFF00, 0xFF, 0)
                    case 24: bits = 32; masks = SIMD4(0x3FF, 0xFFC00, 0x3FF0_0000, 0xC000_0000)
                    case 85: bits = 16; masks = SIMD4(0xF800, 0x7E0, 0x1F, 0)
                    case 86: bits = 16; masks = SIMD4(0x7C00, 0x3E0, 0x1F, 0x8000)
                    case 61: bits = 8; masks = SIMD4(0xFF, 0, 0, 0); isGray = true
                    case 65: bits = 8; masks = SIMD4(0, 0, 0, 0xFF)
                    case 115: bits = 16; masks = SIMD4(0xF00, 0xF0, 0xF, 0xF000)
                    case 70...72: kind = .bc1
                    case 73...75: kind = .bc2
                    case 76...78: kind = .bc3
                    case 79, 80: kind = .bc4
                    case 82, 83: kind = .bc5
                    default: throw .unsupported
                    }
                default: throw .unsupported
                }
            }
            guard kind != .plain || [8, 16, 24, 32].contains(bits) else { throw .unsupported }
            info = try ImageInfo(b.u32(16), b.u32(12), hasOpacity: kind == .plain ? masks.w != 0 : kind == .bc1 || kind == .bc2 || kind == .bc3, isGray: isGray || kind == .bc4)
        }
    }
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo { try Header(ByteView(data, isLittle: true)).info }

    /// The largest picture of the first side.
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        let b = ByteView(data, isLittle: true), h = try Header(b), w = h.info.width, height = h.info.height
        if h.kind == .plain {
            let n = h.bits / 8
            guard h.start &+ w &* height &* n <= b.count else { throw .damaged }
            let shifts = SIMD4<UInt32>(truncatingIfNeeded: SIMD4(h.masks.x.trailingZeroBitCount, h.masks.y.trailingZeroBitCount, h.masks.z.trailingZeroBitCount, h.masks.w.trailingZeroBitCount))
            var most = SIMD4<Float>.zero
            for i in 0..<4 { most[i] = h.masks[i] == 0 ? 1 : Float(h.masks[i] &>> shifts[i]) }
            let scale = SIMD4<Float>(repeating: 255) / most
            return picture(w, height) { x, y in
                let at = h.start &+ (y &* w &+ x) &* n, v = UInt32(n == 1 ? b.u8(at) : n == 2 ? b.u16(at) : n == 3 ? b.u16(at) | b.u8(at &+ 2) &<< 16 : b.u32(at))
                let p = (SIMD4(repeating: v) & h.masks) &>> shifts, f = SIMD4<Float>(Float(p.x), Float(p.y), Float(p.z), Float(p.w)) * scale + 0.5
                var c = SIMD4(UInt8(f.x), UInt8(f.y), UInt8(f.z), h.masks.w == 0 ? 255 : UInt8(f.w))
                if h.isGray { c.y = c.x; c.z = c.x }
                return c
            }
        }
        let size = h.kind == .bc1 || h.kind == .bc4 ? 8 : 16, across = (w &+ 3) / 4
        guard h.start &+ across &* ((height &+ 3) / 4) &* size <= b.count else { throw .damaged }
        let isAlways4 = h.kind == .bc2 || h.kind == .bc3
        return picture(w, height) { x, y in
            let at = h.start &+ (y / 4 &* across &+ x / 4) &* size, i = y & 3 &* 4 &+ x & 3
            switch h.kind {
            case .bc1: return color(b, at, i, isAlways4)
            case .bc2: var c = color(b, at &+ 8, i, isAlways4); c.w = UInt8(b.u8(at &+ i / 2) &>> (i & 1 &* 4) & 15 &* 17); return c
            case .bc3: var c = color(b, at &+ 8, i, isAlways4); c.w = one(b, at, i); return c
            case .bc4: let v = one(b, at, i); return SIMD4(v, v, v, 255)
            default: return SIMD4(one(b, at, i), one(b, at &+ 8, i), 0, 255)
            }
        }
    }
    /// Two colours and those between them.
    @inline(__always) private static func color(_ b: borrowing ByteView, _ at: Int, _ i: Int, _ isAlways4: Bool) -> SIMD4<UInt8> {
        let p = b.u16(at), q = b.u16(at &+ 2), k = b.u32(at &+ 4) &>> (i &* 2) & 3
        @inline(__always) func part(_ v: Int, _ c: Int) -> Int { c == 0 ? (v &>> 11) &* 255 : c == 1 ? (v &>> 5 & 63) &* 255 : (v & 31) &* 255 }
        @inline(__always) func mixed(_ c: Int) -> UInt8 {
            let a = part(p, c), d = part(q, c), most = c == 1 ? 63 : 31
            switch k {
            case 0: return UInt8((a &+ most / 2) / most)
            case 1: return UInt8((d &+ most / 2) / most)
            case 2: return p > q || isAlways4 ? UInt8((2 &* a &+ d &+ most &* 3 / 2) / (most &* 3)) : UInt8((a &+ d &+ most) / (most &* 2))
            default: return p > q || isAlways4 ? UInt8((a &+ 2 &* d &+ most &* 3 / 2) / (most &* 3)) : 0
            }
        }
        return SIMD4(mixed(0), mixed(1), mixed(2), k == 3 && p <= q && !isAlways4 ? 0 : 255)
    }
    /// Two numbers and six between them, or four and both ends.
    @inline(__always) private static func one(_ b: borrowing ByteView, _ at: Int, _ i: Int) -> UInt8 {
        let p = b.u8(at), q = b.u8(at &+ 1), k = (b.u16(at &+ 2) | b.u32(at &+ 4) &<< 16) &>> (i &* 3) & 7
        if k == 0 { return UInt8(p) }; if k == 1 { return UInt8(q) }
        if p > q { return UInt8(((8 &- k) &* p &+ (k &- 1) &* q &+ 3) / 7) }
        return k == 6 ? 0 : k == 7 ? 255 : UInt8(((6 &- k) &* p &+ (k &- 1) &* q &+ 2) / 5)
    }
}

/// Light as it is, brighter than any screen: the pictures of Radiance.
public enum HDR {
    private static func open(_ d: Span<UInt8>) throws(CodecError) -> (info: ImageInfo, start: Int, isUp: Bool) {
        guard d.count > 20, d[0] == 35, d[1] == 63 else { throw .damaged }
        var at = 0, isEmpty = false
        // Lines about it until an empty one, and then how large it is.
        while !isEmpty { let s = at; while at < d.count, d[at] != 10 { at &+= 1 }; if at >= d.count { throw .damaged }; isEmpty = at == s; at &+= 1 }
        var numbers: [Int] = [], isUp = false
        while at < d.count, d[at] != 10 {
            if d[at] == 88 || d[at] == 89 { if numbers.count == (d[at] == 89 ? 0 : 1) { if d[at] == 89 { isUp = d[at &- 1] == 43 } else if d[at &- 1] != 43 { throw .unsupported } } else { throw .unsupported } }
            if 48...57 ~= d[at] { var n = 0; while at < d.count, 48...57 ~= d[at] { n = min(n &* 10 &+ Int(d[at] &- 48), 1 &<< 20); at &+= 1 }; numbers.append(n) } else { at &+= 1 }
        }
        guard numbers.count == 2 else { throw .damaged }
        return (try ImageInfo(numbers[1], numbers[0], depth: 16), at &+ 1, isUp)
    }
    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo { try open(data).info }
    /// The numbers are those of sRGB, and go on above 1.
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> DeepBitmap {
        let (i, start, isUp) = try open(data), b = ByteView(data), w = i.width, h = i.height
        guard w &* h / 128 < b.count else { throw .damaged }
        var all = [UInt8](repeating: 0, count: w &* h &* 4), at = start
        for y in 0..<h {
            let row = y &* w &* 4
            if w >= 8, w < 32768, b.u16(at) == 0x0202, b.u16(at &+ 2) == w {
                at &+= 4
                for k in 0..<4 {
                    var x = 0
                    while x < w {
                        guard at < b.count else { throw .damaged }
                        let n = b.u8(at), isRun = n > 128, count = isRun ? n &- 128 : n
                        guard count > 0, count <= w &- x else { throw .damaged }
                        for j in 0..<count { all[row &+ (x &+ j) &* 4 &+ k] = UInt8(b.u8(at &+ 1 &+ (isRun ? 0 : j))) }
                        at &+= isRun ? 2 : 1 &+ count; x &+= count
                    }
                }
            } else {
                // The older way: a pixel of ones says how often the last one is repeated.
                var x = 0, shift = 0
                while x < w {
                    guard at < b.count else { throw .damaged }
                    if b.u8(at) == 1, b.u8(at &+ 1) == 1, b.u8(at &+ 2) == 1, x > 0 || y > 0, shift < 24 {
                        for _ in 0..<min(b.u8(at &+ 3) &<< shift, w &- x) { for k in 0..<4 { all[row &+ x &* 4 &+ k] = all[row &+ x &* 4 &- 4 &+ k] }; x &+= 1 }
                        shift &+= 8
                    } else { for k in 0..<4 { all[row &+ x &* 4 &+ k] = UInt8(b.u8(at &+ k)) }; x &+= 1; shift = 0 }
                    at &+= 4
                }
            }
        }
        let p = all
        return DeepBitmap(width: w, height: h, pixels: [SIMD4<Float>](capacity: w &* h) { out in
            for y in 0..<h { for x in 0..<w {
                let k = ((isUp ? h &- 1 &- y : y) &* w &+ x) &* 4, e = p[k &+ 3], s = e == 0 ? 0 : Float(sign: .plus, exponent: Int(e) &- 136, significand: 1)
                out.append(SIMD4((Float(p[k]) * s).encoded, (Float(p[k &+ 1]) * s).encoded, (Float(p[k &+ 2]) * s).encoded, 1))
            } }
        })
    }
}
extension Float {
    /// The number that sRGB has for so much light, also for more than a screen has.
    var encoded: Float {
        if self <= 0.0031308 { return self * 12.92 }
        // v^(1/2.4) is v^¼ times the square of its third root. A third of the bits is a third of the exponent, and close enough to start from.
        let a = Double(self).squareRoot().squareRoot()
        var c = Double(bitPattern: a.bitPattern / 3 &+ 0x2A9F_7893_7C93_A1D2)
        for _ in 0..<4 { c = (2 * c + a / (c * c)) / 3 }
        return Float(1.055 * a * c * c - 0.055)
    }
}
