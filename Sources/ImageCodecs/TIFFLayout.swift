// ImageCodecs/TIFFLayout.swift
// The kinds of TIFF files that scientists and cameras like: numbers of any width, fractions, and brightness apart from colour.

import ByteCodecs
import Raster

extension TIFF {
    /// How the numbers of a picture lie in its strips or tiles.
    struct Layout {
        let width: Int, height: Int, depth: Int, channels: Int, colors: Int, kind: Int, extra: Int
        /// 1 for whole numbers, 2 for those with a sign, 3 for fractions.
        let format: Int, predictor: Int, isLittle: Bool, isPlanar: Bool
        let tw: Int, th: Int, isTiled: Bool
        /// How many pixels, across and down, have one colour together.
        let share: (x: Int, y: Int), palette: [Int]
        /// How much red and blue there is in brightness.
        let weights: SIMD2<Float>

        private var inside: Int { isPlanar ? 1 : channels }
        private var isShared: Bool { kind == 6 && (share.x > 1 || share.y > 1) && !isPlanar }
        /// How many bytes a row has, or one of squares that share a colour.
        var stride: Int { isShared ? (tw &+ share.x &- 1) / share.x &* (share.x &* share.y &+ 2) &* depth / 8 : (tw &* inside &* depth &+ 7) / 8 }
        func rows(_ n: Int) -> Int { isShared ? (n &+ share.y &- 1) / share.y : n }

        /// Reads the numbers of one strip or tile, each from 0 to 1.
        func read(_ bytes: consuming [UInt8], _ tx: Int, _ ty: Int, _ layer: Int, _ rows: Int, _ out: inout [Float]) throws(CodecError) {
            var bytes = bytes, isLittle = isLittle
            guard bytes.count >= stride &* self.rows(rows), 1...4 ~= share.x, 1...4 ~= share.y, format < 4, format != 3 || [16, 24, 32, 64].contains(depth), depth <= 32 || format == 3 else { throw .damaged }
            if predictor == 2, !isShared, depth & 7 == 0 { try add(&bytes, rows) }
            if predictor == 3 {
                guard format == 3 else { throw .damaged }
                // The bytes of a row stand apart, first all of the highest ones, and each says how it differs from the one before.
                let size = depth / 8, n = tw &* inside
                for y in 0..<rows {
                    let at = y &* stride
                    for k in inside..<max(inside, stride) { bytes[at &+ k] &+= bytes[at &+ k &- inside] }
                    let row = Array(bytes[at..<at &+ stride])
                    for x in 0..<n { for k in 0..<size { bytes[at &+ x &* size &+ k] = row[k &* n &+ x] } }
                }
                isLittle = false
            } else if predictor > 3 { throw .damaged }
            let left = tx &* tw, top = ty &* th, b = ByteView(bytes.span, isLittle: isLittle), most = depth < 64 ? Float(1 &<< depth &- 1) : 1
            // Where numbers don't end with a byte, they are put together one by one.
            var last = InlineArray<16, Int>(repeating: 0)
            let isAdded = predictor == 2 && !isShared && depth & 7 != 0
            @inline(__always) func number(_ row: Int, _ k: Int) -> Float {
                if format == 3 {
                    let at = row &+ k &* depth / 8
                    switch depth {
                    case 16: return Self.half(b.u16(at))
                    case 24:
                        let v = isLittle ? b.u16(at) | b.u8(at &+ 2) &<< 16 : b.u16(at) &<< 8 | b.u8(at &+ 2), e = v &>> 16 & 127
                        return Float(bitPattern: UInt32(v &>> 23) &<< 31 | (e == 0 ? 0 : UInt32(e == 127 ? 255 : e &+ 64) &<< 23 | UInt32(v & 0xFFFF) &<< 7))
                    case 32: return Float(bitPattern: UInt32(b.u32(at)))
                    default: let p = UInt64(b.u32(at)), q = UInt64(b.u32(at &+ 4)); return Float(Double(bitPattern: isLittle ? q &<< 32 | p : p &<< 32 | q))
                    }
                }
                var v: Int
                switch depth {
                case 8: v = b.u8(row &+ k)
                case 16: v = b.u16(row &+ k &* 2)
                case 24: let at = row &+ k &* 3; v = isLittle ? b.u16(at) | b.u8(at &+ 2) &<< 16 : b.u16(at) &<< 8 | b.u8(at &+ 2)
                case 32: v = b.u32(row &+ k &* 4)
                default:
                    v = 0
                    let bit = k &* depth, at = row &+ bit &>> 3
                    for i in 0..<5 { v = v &<< 8 | b.u8(at &+ i) }
                    v = v &>> (40 &- depth &- bit & 7) & (1 &<< depth &- 1)
                }
                if isAdded { let c = k % inside; v = (v &+ (k < inside ? 0 : last[c])) & (1 &<< depth &- 1); last[c] = v }
                if format == 2 { v ^= 1 &<< (depth &- 1) }
                return Float(v) / most
            }
            for y in 0..<min(rows, height &- top) {
                for x in 0..<min(tw, width &- left) {
                    let o = ((top &+ y) &* width &+ left &+ x) &* channels &+ layer
                    if isShared {
                        let square = x / share.x &* (share.x &* share.y &+ 2), row = y / share.y &* stride
                        out[o] = number(row, square &+ y % share.y &* share.x &+ x % share.x)
                        out[o &+ 1] = number(row, square &+ share.x &* share.y); out[o &+ 2] = number(row, square &+ share.x &* share.y &+ 1)
                    } else { for c in 0..<inside { out[o &+ c] = number(y &* stride, x &* inside &+ c) } }
                }
            }
        }
        /// Makes numbers of what they were more than the ones before.
        private func add(_ bytes: inout [UInt8], _ rows: Int) throws(CodecError) {
            let size = depth / 8
            guard depth & 7 == 0, [1, 2, 3, 4, 8].contains(size) else { throw .damaged }
            for y in 0..<rows {
                for x in inside..<max(inside, tw &* inside) {
                    let at = y &* stride &+ x &* size
                    var carry = 0
                    for k in 0..<size {
                        let i = at &+ (isLittle ? k : size &- 1 &- k), v = Int(bytes[i]) &+ Int(bytes[i &- inside &* size]) &+ carry
                        bytes[i] = UInt8(truncatingIfNeeded: v); carry = v &>> 8
                    }
                }
            }
        }
        private static func half(_ v: Int) -> Float {
            let e = v &>> 10 & 31, m = v & 1023, sign = UInt32(v &>> 15) &<< 31
            if e == 0 { let f = Float(m) / 16_777_216; return sign == 0 ? f : -f }
            return Float(bitPattern: sign | UInt32(e == 31 ? 255 : e &+ 112) &<< 23 | UInt32(m) &<< 13)
        }

        func picture(_ s: [Float]) -> DeepBitmap {
            DeepBitmap(width: width, height: height, pixels: [SIMD4<Float>](capacity: width &* height) { out in
                for i in 0..<width &* height {
                    let at = i &* channels
                    @inline(__always) func clean(_ v: Float) -> Float { v.isFinite ? v : 0 }
                    var c: SIMD3<Float>
                    switch kind {
                    case 2: c = SIMD3(clean(s[at]), clean(s[at &+ 1]), clean(s[at &+ 2]))
                    case 3: let n = 1 &<< depth, v = Int(clean(s[at]) * Float(n &- 1) + 0.5); c = SIMD3(Float(palette[v]), Float(palette[n &+ v]), Float(palette[2 &* n &+ v])) / 65535
                    case 5: let k = 1 - clean(s[at &+ 3]); c = (1 - SIMD3(clean(s[at]), clean(s[at &+ 1]), clean(s[at &+ 2]))) * k
                    case 6:
                        let y = clean(s[at]), cb = clean(s[at &+ 1]) - 128 / 255, cr = clean(s[at &+ 2]) - 128 / 255
                        let r = y + (2 - 2 * weights.x) * cr, b = y + (2 - 2 * weights.y) * cb
                        c = SIMD3(r, (y - weights.x * r - weights.y * b) / (1 - weights.x - weights.y), b).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1))
                    default: let v = clean(s[at]); c = SIMD3(repeating: kind == 0 ? 1 - v : v)
                    }
                    let a = extra == 1 || extra == 2 ? min(max(clean(s[at &+ colors]), 0), 1) : 1
                    // Fractions are light as it is.
                    if format == 3 { c = SIMD3(c.x.encoded, c.y.encoded, c.z.encoded) }
                    if extra == 2 { c *= a }
                    out.append(SIMD4(c, a))
                }
            })
        }
    }
}
