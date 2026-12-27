// ImageCodecs/BMP.swift
// The pictures of Windows.

public import ByteCodecs
public import Raster

public enum BMP {
    private struct Header {
        var width = 0, height = 0, isTopDown = false, bits = 0, packing = 0, pixels = 0, table = 0, colors = 0, colorSize = 4, hasOpacity = false
        /// Which bits are red, green, blue and opacity.
        var masks = SIMD4<UInt32>(0xFF0000, 0xFF00, 0xFF, 0), density: SIMD2<Double>?
        init(_ b: borrowing ByteView) throws(CodecError) {
            let size = b.u32(14)
            guard b.count > 26, b.u16(0) == 0x4D42, size == 12 || size >= 40 else { throw .damaged }
            pixels = b.u32(10); table = 14 &+ size
            if size == 12 { width = b.u16(18); height = b.u16(20); bits = b.u16(24); colorSize = 3 } else {
                let h = Int(Int32(truncatingIfNeeded: b.u32(22)))
                width = b.u32(18); height = abs(h); isTopDown = h < 0; bits = b.u16(28); packing = b.u32(30); colors = b.u32(46)
                if b.u32(38) > 0, b.u32(42) > 0 { density = SIMD2(Double(b.u32(38)), Double(b.u32(42))) * 0.0254 }
            }
            guard 1...16384 ~= width, 1...16384 ~= height else { throw .damaged }
            guard [1, 2, 4, 8, 16, 24, 32].contains(bits), packing <= 3 || packing == 6, packing != 2 || bits == 4, packing != 1 || bits == 8 else { throw .unsupported }
            if packing == 3 || packing == 6 {
                masks = SIMD4(UInt32(b.u32(54)), UInt32(b.u32(58)), UInt32(b.u32(62)), size >= 56 || packing == 6 ? UInt32(b.u32(66)) : 0)
                if size == 40 { table &+= packing == 6 ? 16 : 12 }
            } else if bits == 16 { masks = SIMD4(0x7C00, 0x3E0, 0x1F, 0) }
            hasOpacity = masks.w != 0
            if bits <= 8 { colors = b.fit(colors == 0 ? 1 &<< bits : min(colors, 256), table, colorSize) }
        }
    }

    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        let h = try Header(ByteView(data, isLittle: true))
        var info = ImageInfo()
        info.width = h.width; info.height = h.height; info.depth = h.bits == 16 ? 5 : 8; info.hasOpacity = h.hasOpacity; info.density = h.density
        return info
    }

    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        let b = ByteView(data, isLittle: true), h = try Header(b), w = h.width
        var out = [UInt8](repeating: 0, count: w &* h.height &* 4), to = out.mutableSpan
        @inline(__always) func put(_ x: Int, _ y: Int, _ c: SIMD4<UInt8>, _ to: inout MutableSpan<UInt8>) {
            let o = ((h.isTopDown ? y : h.height &- 1 &- y) &* w &+ x) &* 4
            to[o] = c.x; to[o &+ 1] = c.y; to[o &+ 2] = c.z; to[o &+ 3] = c.w
        }
        var colors = [SIMD4<UInt8>](repeating: SIMD4(0, 0, 0, 255), count: 256)
        if h.bits <= 8 { for i in 0..<h.colors { let at = h.table &+ i &* h.colorSize; colors[i] = SIMD4(UInt8(b.u8(at &+ 2)), UInt8(b.u8(at &+ 1)), UInt8(b.u8(at)), 255) } }
        if h.packing == 1 || h.packing == 2 {
            // Pairs of how often and what. 0 stands for something else.
            var at = h.pixels, x = 0, y = 0
            for i in 0..<w &* h.height { to[i &* 4 &+ 3] = 255; let c = colors[0]; to[i &* 4] = c.x; to[i &* 4 &+ 1] = c.y; to[i &* 4 &+ 2] = c.z }
            func color(_ v: Int, _ k: Int) -> SIMD4<UInt8> { colors[h.packing == 1 ? v : k & 1 == 0 ? v &>> 4 : v & 15] }
            while at &+ 1 < b.count, y < h.height {
                let n = b.u8(at), v = b.u8(at &+ 1)
                at &+= 2
                if n > 0 { for k in 0..<n where x < w { put(x, y, color(v, k), &to); x &+= 1 }; continue }
                switch v {
                case 0: x = 0; y &+= 1
                case 1: y = h.height
                case 2: x &+= b.u8(at); y &+= b.u8(at &+ 1); at &+= 2
                default:
                    for k in 0..<v where x < w { put(x, y, color(b.u8(at &+ (h.packing == 1 ? k : k / 2)), k), &to); x &+= 1 }
                    let size = h.packing == 1 ? v : (v &+ 1) / 2
                    at &+= size &+ size & 1
                }
            }
            return Bitmap(width: w, height: h.height, pixels: out)
        }
        let stride = (w &* h.bits &+ 31) / 32 &* 4
        guard h.pixels >= 14, h.pixels &+ stride &* (h.height &- 1) < b.count else { throw .damaged }
        let shifts = SIMD4<UInt32>(truncatingIfNeeded: SIMD4(h.masks.x.trailingZeroBitCount, h.masks.y.trailingZeroBitCount, h.masks.z.trailingZeroBitCount, h.masks.w.trailingZeroBitCount))
        let most = SIMD4<Float>(h.masks &>> shifts), scale = SIMD4<Float>(repeating: 255) / most.replacing(with: 1, where: most .== 0)
        let isUsual = h.masks == SIMD4(0xFF0000, 0xFF00, 0xFF, 0) || h.masks == SIMD4(0xFF0000, 0xFF00, 0xFF, 0xFF00_0000)
        for y in 0..<h.height {
            let row = h.pixels &+ y &* stride
            switch h.bits {
            case 24: for x in 0..<w { let i = row &+ x &* 3; put(x, y, SIMD4(UInt8(b.u8(i &+ 2)), UInt8(b.u8(i &+ 1)), UInt8(b.u8(i)), 255), &to) }
            case 16, 32:
                for x in 0..<w {
                    let v = UInt32(h.bits == 16 ? b.u16(row &+ x &* 2) : b.u32(row &+ x &* 4))
                    var c: SIMD4<UInt8>
                    if isUsual { c = SIMD4(UInt8(v &>> 16 & 255), UInt8(v &>> 8 & 255), UInt8(v & 255), UInt8(v &>> 24)) }
                    else { c = SIMD4(truncatingIfNeeded: SIMD4<UInt32>(SIMD4<Float>((SIMD4(repeating: v) & h.masks) &>> shifts) * scale + 0.5)) }
                    if !h.hasOpacity { c.w = 255 }
                    put(x, y, multiplied(c), &to)
                }
            default: for x in 0..<w { let bit = x &* h.bits; put(x, y, colors[b.u8(row &+ bit / 8) &>> (8 &- h.bits &- bit % 8) & (1 &<< h.bits &- 1)], &to) }
            }
        }
        return Bitmap(width: w, height: h.height, pixels: out)
    }

    public static func encode(_ image: Bitmap, _ info: ImageInfo = ImageInfo()) -> [UInt8] {
        let p = image.pixels.span, w = image.width, isOpaque = image.isOpaque, n = isOpaque ? 3 : 4, stride = (w &* n &+ 3) / 4 &* 4, head = isOpaque ? 40 : 108
        var out = ByteWriter(isLittle: true)
        out.u16(0x4D42); out.u32(14 &+ head &+ stride &* image.height); out.u32(0); out.u32(14 &+ head)
        out.u32(head); out.u32(w); out.u32(image.height); out.u16(1); out.u16(n &* 8); out.u32(isOpaque ? 0 : 3); out.u32(stride &* image.height)
        let d = info.density ?? SIMD2(72, 72)
        out.u32(Int((d.x / 0.0254).rounded())); out.u32(Int((d.y / 0.0254).rounded())); out.u32(0); out.u32(0)
        if !isOpaque {
            for m in [0xFF0000, 0xFF00, 0xFF, 0xFF00_0000, 0x7352_4742] { out.u32(m) }
            for _ in 0..<12 { out.u32(0) }
        }
        out.bytes.reserveCapacity(out.count &+ stride &* image.height)
        for y in 0..<image.height {
            for x in 0..<w {
                let c = plain(p, ((image.height &- 1 &- y) &* w &+ x) &* 4)
                out.bytes.append(c.z); out.bytes.append(c.y); out.bytes.append(c.x)
                if !isOpaque { out.bytes.append(c.w) }
            }
            for _ in w &* n..<stride { out.u8(0) }
        }
        return out.bytes
    }
}
