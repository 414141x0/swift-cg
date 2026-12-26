// ImageCodecs/JPEGWriter.swift
// Writes JPEG pictures, with codes that are made for each of them.

import ByteCodecs
public import Raster

extension JPEG {
    private static let zigzag: InlineArray<64, UInt8> = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
    ]
    /// How much of each wave can be left out before it is seen: of the brightness, and of the colour. From the standard.
    private static let steps: InlineArray<2, InlineArray<64, UInt8>> = [
        [16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
         18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99],
        [17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
         99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99],
    ]

    /// Writes a picture as it looks on white, since these have no opacity.
    /// - Parameter quality: From 0 for the smallest file to 1 for the best picture. From 0.9 on, colours are as sharp as the brightness.
    public static func encode(_ image: Bitmap, quality: Double = 0.8, _ info: ImageInfo = ImageInfo()) -> [UInt8] {
        let w = image.width, h = image.height
        guard 1...65535 ~= w, 1...65535 ~= h else { return [] }
        let p = image.pixels.span, isGray = stride(from: 0, to: p.count, by: 4).allSatisfy { p[$0] == p[$0 + 1] && p[$0] == p[$0 + 2] }
        let share = isGray || quality >= 0.9 ? 1 : 2, q = min(max(quality * 100, 1), 100), scale = q < 50 ? 50 / q : 2 - q / 50
        var tables = [[UInt8]](repeating: [], count: 2), factors = [[Float]](repeating: [], count: 2)
        for t in 0..<2 {
            for i in 0..<64 {
                let v = UInt8(min(max(Double(steps[t][i]) * scale + 0.5, 1), 255))
                tables[t].append(v)
                // What the transform leaves to do is done here.
                factors[t].append(1 / (Float(v) * waves[i &>> 3] * waves[i & 7] * 8))
            }
        }

        // Numbers of all blocks, in the order in which they will be written.
        let size = 8 &* share, across = (w &+ size &- 1) / size, down = (h &+ size &- 1) / size, each = isGray ? 1 : share &* share &+ 2
        let bright = factors[0], colored = factors[1]
        var blocks = [Int16](repeating: 0, count: across &* down &* each &* 64)
        do {
            var to = blocks.mutableSpan
            // The rows of one line of blocks, as wide as whole blocks are.
            let full = across &* size, from = p.bytes
            var y = [Float](repeating: 0, count: full &* size), u = isGray ? [0] : y, v = u
            for my in 0..<down {
                do {
                    var ySpan = y.mutableSpan, uSpan = u.mutableSpan, vSpan = v.mutableSpan
                    var ys = ySpan.mutableBytes, us = uSpan.mutableBytes, vs = vSpan.mutableBytes
                    for j in 0..<size {
                        let row = min(my &* size &+ j, h &- 1) &* w
                        for x in stride(from: 0, to: full, by: 8) {
                            var c: SIMD8<UInt32>
                            if x &+ 8 <= w { c = from.load(fromByteOffset: (row &+ x) &* 4, as: SIMD8<UInt32>.self) } else {
                                c = .zero
                                for k in 0..<8 { c[k] = from.load(fromByteOffset: (row &+ min(x &+ k, w &- 1)) &* 4, as: UInt32.self) }
                            }
                            typealias Row = SIMD8<Float>
                            let white = 255 &- c &>> 24, r = Row(SIMD8<Int32>(truncatingIfNeeded: c & 255 &+ white)), g = Row(SIMD8<Int32>(truncatingIfNeeded: c &>> 8 & 255 &+ white)), b = Row(SIMD8<Int32>(truncatingIfNeeded: c &>> 16 & 255 &+ white))
                            let at = (j &* full &+ x) &* 4
                            ys.storeBytes(of: 0.299 * r + 0.587 * g + 0.114 * b - 128, toByteOffset: at, as: Row.self)
                            if isGray { continue }
                            us.storeBytes(of: -0.168736 * r - 0.331264 * g + 0.5 * b, toByteOffset: at, as: Row.self)
                            vs.storeBytes(of: 0.5 * r - 0.418688 * g - 0.081312 * b, toByteOffset: at, as: Row.self)
                        }
                    }
                }
                for mx in 0..<across {
                    var at = (my &* across &+ mx) &* each &* 64
                    for by in 0..<share { for bx in 0..<share { transform(y.span, by &* 8 &* full &+ mx &* size &+ bx &* 8, full, 1, bright.span, &to, at); at &+= 64 } }
                    if !isGray { transform(u.span, mx &* size, full, share, colored.span, &to, at); transform(v.span, mx &* size, full, share, colored.span, &to, at &+ 64) }
                }
            }
        }

        // How often each symbol comes up, and then the same again to write it.
        let count = across &* down &* each, own = each &- 2, blocksSpan = blocks.span
        func table(_ i: Int) -> Int { isGray || i % each < own ? 0 : 1 }
        func forEach(_ sink: inout some Sink) {
            var last = SIMD3<Int32>.zero
            for i in 0..<count {
                let t = table(i), part = t == 0 ? 0 : i % each &- own &+ 1, from = i &* 64, dc = Int32(blocksSpan[from])
                sink.number(dc &- last[part], 0, t)
                last[part] = dc
                var run = 0
                for k in 1..<64 {
                    let v = Int32(blocksSpan[from &+ k])
                    if v == 0 { run &+= 1; continue }
                    while run > 15 { sink.put(t &+ 2, 0xF0, 0, 0); run &-= 16 }
                    sink.number(v, run, t &+ 2)
                    run = 0
                }
                if run > 0 { sink.put(t &+ 2, 0, 0, 0) }
            }
        }
        var counter = Counter()
        forEach(&counter)
        let codes = (0..<4).map { Code(counting: Array(counter.counts[$0 &* 257..<($0 &+ 1) &* 257])) }

        var out = ByteWriter()
        out.u16(0xFFD8)
        let d = info.density ?? SIMD2(72, 72)
        out.u16(0xFFE0); out.u16(16); out.bytes += Array("JFIF".utf8) + [0, 1, 1, 1]; out.u16(Int(d.x.rounded())); out.u16(Int(d.y.rounded())); out.u16(0)
        if info.orientation != 1 || !info.tags.isEmpty {
            let e = Exif.write(info.tags, orientation: info.orientation)
            if e.count < 65000 { out.u16(0xFFE1); out.u16(e.count &+ 8); out.bytes += Array("Exif".utf8) + [0, 0] + e }
        }
        if let profile = info.profile {
            let parts = (profile.count &+ 65518) / 65519
            if parts < 256 {
                for i in 0..<parts {
                    let part = profile[i &* 65519..<min((i &+ 1) &* 65519, profile.count)]
                    out.u16(0xFFE2); out.u16(part.count &+ 16); out.bytes += Array("ICC_PROFILE".utf8) + [0, UInt8(i &+ 1), UInt8(parts)] + part
                }
            }
        }
        let kinds = isGray ? 1 : 2
        for t in 0..<kinds { out.u16(0xFFDB); out.u16(67); out.u8(t); for i in 0..<64 { out.u8(Int(tables[t][Int(zigzag[i])])) } }
        out.u16(0xFFC0); out.u16(isGray ? 11 : 17); out.u8(8); out.u16(h); out.u16(w); out.u8(isGray ? 1 : 3)
        for i in 0..<(isGray ? 1 : 3) { out.bytes += [UInt8(i &+ 1), i == 0 ? UInt8(share &* 17) : 17, i == 0 ? 0 : 1] }
        for t in 0..<kinds { for c in [t, t &+ 2] { out.u16(0xFFC4); out.u16(19 &+ codes[c].symbols.count); out.u8((c &>> 1) &<< 4 | t); out.bytes += codes[c].counts + codes[c].symbols } }
        out.u16(0xFFDA); out.u16(isGray ? 8 : 12); out.u8(isGray ? 1 : 3)
        for i in 0..<(isGray ? 1 : 3) { out.bytes += [UInt8(i &+ 1), i == 0 ? 0 : 0x11] }
        out.bytes += [0, 63, 0]

        var writer = Writer(bytes: out.bytes, codes: codes.flatMap { c in (0..<256).map { UInt32(c.bits[$0]) &<< 8 | UInt32(c.lengths[$0]) } })
        writer.bytes.reserveCapacity(out.count &+ blocks.count / 8)
        forEach(&writer)
        out.bytes = writer.finish()
        out.u16(0xFFD9)
        return out.bytes
    }

    /// Takes the symbols in their order.
    fileprivate protocol Sink {
        /// - Parameters:
        ///   - code: The table of the symbol.
        ///   - bits: What follows it, `size` bits.
        mutating func put(_ code: Int, _ symbol: Int, _ bits: UInt32, _ size: Int)
    }

    private struct Counter: Sink {
        var counts = [Int32](repeating: 0, count: 4 &* 257)
        @inline(__always) mutating func put(_ code: Int, _ symbol: Int, _ bits: UInt32, _ size: Int) { counts[code &* 257 &+ symbol] &+= 1 }
    }

    private struct Writer: Sink {
        var bytes: [UInt8]
        /// The bits of each symbol, and in the lowest eight how many they are.
        let codes: [UInt32]
        private var bits: UInt64 = 0, used = 0
        init(bytes: [UInt8], codes: [UInt32]) { self.bytes = bytes; self.codes = codes }

        @inline(__always) mutating func put(_ code: Int, _ symbol: Int, _ more: UInt32, _ size: Int) {
            let c = codes[code &* 256 &+ symbol], n = Int(c & 255) &+ size
            bits = bits &<< UInt64(n) | UInt64(c &>> 8) &<< UInt64(size) | UInt64(more); used &+= n
            if used >= 32 { flush() }
        }
        private mutating func flush() {
            used &-= 32
            let v = UInt32(truncatingIfNeeded: bits &>> UInt64(used)), all = SIMD4(UInt8(v &>> 24), UInt8(v &>> 16 & 255), UInt8(v &>> 8 & 255), UInt8(v & 255))
            for i in 0..<4 { bytes.append(all[i]); if all[i] == 255 { bytes.append(0) } }
        }
        /// Fills the last byte with ones.
        mutating func finish() -> [UInt8] {
            while used > 0 {
                let byte = UInt8(truncatingIfNeeded: used >= 8 ? bits &>> UInt64(used &- 8) : bits &<< UInt64(8 &- used) | 1 &<< UInt64(8 &- used) &- 1)
                bytes.append(byte)
                if byte == 255 { bytes.append(0) }
                used &-= 8
            }
            return bytes
        }
    }

    /// A prefix code as these files have it: none is made of ones only, and none is longer than 16 bits.
    private struct Code {
        private(set) var symbols: [UInt8] = [], counts = [UInt8](repeating: 0, count: 16), bits = [UInt16](repeating: 0, count: 256), lengths = [UInt8](repeating: 0, count: 256)
        init(counting c: [Int32]) {
            // One more symbol than there are, and the rarest, takes the one of ones only.
            var twice = c.map { min($0, 1 &<< 26) &* 2 }
            twice[256] = 1
            if !twice[..<256].contains(where: { $0 > 0 }) { twice[0] = 2 }
            var all = PrefixCode(twice, limit: 16).lengths
            let longest = all.max()!
            if all[256] < longest, let i = all.firstIndex(of: longest) { all.swapAt(i, 256) }
            var next: UInt32 = 0
            for n in 1...16 {
                for s in 0..<256 where Int(all[s]) == n { symbols.append(UInt8(s)); counts[n &- 1] &+= 1; bits[s] = UInt16(truncatingIfNeeded: next); lengths[s] = UInt8(n); next &+= 1 }
                next &<<= 1
            }
        }
    }

    // MARK: - Waves

    /// By how much the transform below makes each wave too large.
    private static let waves: InlineArray<8, Float> = [1, 1.387039845, 1.306562965, 1.175875602, 1, 0.785694958, 0.541196100, 0.275899379]

    /// One pass of the transform, over eight columns at once, as Arai, Agui and Nakajima arranged it.
    @inline(__always) private static func pass(_ r: inout InlineArray<8, SIMD8<Float>>) {
        let t0 = r[0] + r[7], t7 = r[0] - r[7], t1 = r[1] + r[6], t6 = r[1] - r[6], t2 = r[2] + r[5], t5 = r[2] - r[5], t3 = r[3] + r[4], t4 = r[3] - r[4]
        let a = t0 + t3, d = t0 - t3, b = t1 + t2, c = t1 - t2
        r[0] = a + b; r[4] = a - b
        let z1 = (c + d) * 0.707106781
        r[2] = d + z1; r[6] = d - z1
        let e = t4 + t5, f = t5 + t6, g = t6 + t7
        let z5 = (e - g) * 0.382683433, z2 = e * 0.541196100 + z5, z4 = g * 1.306562965 + z5, z3 = f * 0.707106781
        let z11 = t7 + z3, z13 = t7 - z3
        r[5] = z13 + z2; r[3] = z13 - z2; r[1] = z11 + z4; r[7] = z11 - z4
    }

    /// From colours to waves that have as many steps as `factors` says. Of `share` × `share` colours, the average counts.
    private static func transform(_ from: Span<Float>, _ start: Int, _ stride: Int, _ share: Int, _ factors: Span<Float>, _ to: inout MutableSpan<Int16>, _ at: Int) {
        var r = InlineArray<8, SIMD8<Float>>(repeating: .zero)
        let bytes = from.bytes
        for y in 0..<8 {
            if share == 1 { r[y] = bytes.load(fromByteOffset: (start &+ y &* stride) &* 4, as: SIMD8<Float>.self); continue }
            let k = (start &+ y &* stride &* 2) &* 4
            let both = bytes.load(fromByteOffset: k, as: SIMD16<Float>.self) + bytes.load(fromByteOffset: k &+ stride &* 4, as: SIMD16<Float>.self)
            r[y] = (both.evenHalf + both.oddHalf) * 0.25
        }
        for _ in 0..<2 {
            pass(&r)
            var turned = InlineArray<8, SIMD8<Float>>(repeating: .zero)
            for y in 0..<8 { for x in 0..<8 { turned[x][y] = r[y][x] } }
            r = turned
        }
        for k in 0..<64 {
            let i = Int(zigzag[k])
            to[at &+ k] = Int16(truncatingIfNeeded: Int32((r[i &>> 3][i & 7] * factors[i]).rounded()))
        }
    }
}

extension JPEG.Sink {
    /// The size of a number, and its bits. Those of a negative one are of the number less one.
    @inline(__always) fileprivate mutating func number(_ v: Int32, _ run: Int, _ code: Int) {
        let n = Int32.bitWidth &- v.magnitude.leadingZeroBitCount
        put(code, run &<< 4 | n, UInt32(truncatingIfNeeded: v < 0 ? v &- 1 : v) & (1 &<< UInt32(n) &- 1), n)
    }
}
