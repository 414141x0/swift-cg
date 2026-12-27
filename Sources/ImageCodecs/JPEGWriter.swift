// ImageCodecs/JPEGWriter.swift
// Writes JPEG pictures, with codes that are made for each of them.

import PackedBits
import _Concurrency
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
        guard let plan = Plan(image, quality) else { return [] }
        var strips = [Strip(image, plan, 0..<plan.down)]
        let codes = join(&strips)
        return plan.header(info, codes) + strips[0].bytes(codes, after: nil, at: 0, isLast: true) + [0xFF, 0xD9]
    }
    /// The same file, written by all the cores there are.
    public static func encode(concurrently image: Bitmap, quality: Double = 0.8, _ info: ImageInfo = ImageInfo()) async -> [UInt8] {
        guard let plan = Plan(image, quality) else { return [] }
        let n = min(plan.down, 24)
        if n < 4 { return encode(image, quality: quality, info) }
        var strips = await inOrder(n) { Strip(image, plan, plan.down &* $0 / n..<plan.down &* ($0 &+ 1) / n) }
        let codes = join(&strips), all = strips
        var starts = [0]
        for s in all { starts.append((starts.last! &+ s.count(codes)) & 7) }
        let places = starts
        let parts = await inOrder(n) { all[$0].bytes(codes, after: $0 == 0 ? nil : all[$0 &- 1], at: places[$0], isLast: $0 == n &- 1) }
        var out = plan.header(info, codes)
        out.reserveCapacity(out.count &+ parts.reduce(2) { $0 &+ $1.count })
        for p in parts { out += p }
        return out + [0xFF, 0xD9]
    }

    /// What is decided before anything is written.
    private struct Plan: Sendable {
        let width: Int, height: Int, isGray: Bool
        /// How many pixels share a colour in each direction, and how many units of blocks there are.
        let share: Int, across: Int, down: Int
        var tables = InlineArray<2, InlineArray<64, UInt8>>(repeating: InlineArray(repeating: 0))
        /// What the transform leaves to do is done together with the steps.
        var factors = InlineArray<2, InlineArray<8, SIMD8<Float>>>(repeating: InlineArray(repeating: .zero))

        init?(_ image: Bitmap, _ quality: Double) {
            guard 1...65535 ~= image.width, 1...65535 ~= image.height else { return nil }
            let p = image.pixels.span
            width = image.width; height = image.height
            isGray = stride(from: 0, to: p.count, by: 4).allSatisfy { p[$0] == p[$0 + 1] && p[$0] == p[$0 + 2] }
            share = isGray || quality >= 0.9 ? 1 : 2
            across = (width &+ 8 &* share &- 1) / (8 &* share); down = (height &+ 8 &* share &- 1) / (8 &* share)
            let q = min(max(quality * 100, 1), 100), scale = q < 50 ? 50 / q : 2 - q / 50
            for t in 0..<2 {
                for i in 0..<64 {
                    let v = UInt8(min(max(Double(steps[t][i]) * scale + 0.5, 1), 255))
                    tables[t][i] = v
                    factors[t][i &>> 3][i & 7] = 1 / (Float(v) * waves[i &>> 3] * waves[i & 7] * 8)
                }
            }
        }

        func header(_ info: ImageInfo, _ codes: [Code]) -> [UInt8] {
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
            let kinds = isGray ? 1 : 2, n = isGray ? 1 : 3
            for t in 0..<kinds { out.u16(0xFFDB); out.u16(67); out.u8(t); for i in 0..<64 { out.u8(Int(tables[t][Int(zigzag[i])])) } }
            out.u16(0xFFC0); out.u16(8 &+ 3 &* n); out.u8(8); out.u16(height); out.u16(width); out.u8(n)
            for i in 0..<n { out.bytes += [UInt8(i &+ 1), i == 0 ? UInt8(share &* 17) : 17, i == 0 ? 0 : 1] }
            for t in 0..<kinds { for c in [t, t &+ 2] { out.u16(0xFFC4); out.u16(19 &+ codes[c].symbols.count); out.u8((c &>> 1) &<< 4 | t); out.bytes += codes[c].counts + codes[c].symbols } }
            out.u16(0xFFDA); out.u16(6 &+ 2 &* n); out.u8(n)
            for i in 0..<n { out.bytes += [UInt8(i &+ 1), i == 0 ? 0 : 0x11] }
            out.bytes += [0, 63, 0]
            return out.bytes
        }
    }

    /// Lets each strip start where the one before it ends, and makes the codes that suit all of them together.
    private static func join(_ strips: inout [Strip]) -> [Code] {
        for i in 1..<max(strips.count, 1) { strips[i].start(after: strips[i &- 1].last) }
        return (0..<4).map { c in Code(counting: (0..<256).map { s in strips.reduce(0) { $0 &+ $1.counts[c &* 256 &+ s] } } + [0]) }
    }

    /// Some rows of units: every symbol that will be written for them, in its order.
    private struct Strip: Sendable {
        /// The code and the symbol in the lowest ten bits, then how many bits follow it, and from bit 16 on those.
        private var symbols: [UInt32] = []
        /// How often each symbol comes up.
        private(set) var counts = [Int32](repeating: 0, count: 4 &* 256)
        /// The averages of the last blocks, and where the first of each kind are.
        private(set) var last = SIMD3<Int32>.zero
        private var firsts = SIMD3<Int>(repeating: 0)

        init(_ image: Bitmap, _ plan: Plan, _ rows: Range<Int>) {
            let w = plan.width, share = plan.share, size = 8 &* share, full = plan.across &* size, isGray = plan.isGray, from = image.pixels.span.bytes
            var y = [Float](repeating: 0, count: full &* size), u = isGray ? [0] : y, v = u
            var symbols = [UInt32](repeating: 0, count: rows.count &* plan.across &* (isGray ? 1 : share &* share &+ 2) &* 8 &+ 1024)
            var n = 0, last = SIMD3<Int32>.zero
            // For each row of a block, and whichever of its numbers aren't zero: a bit for each where it is written.
            var places = [UInt64](repeating: 0, count: 8 &* 256)
            for k in 0..<64 { let i = Int(zigzag[k]); for v in 0..<256 where v &>> (i & 7) & 1 == 1 { places[(i &>> 3) &* 256 &+ v] |= 1 &<< UInt64(k) } }
            let written = places.span
            var numbers = [Int32](repeating: 0, count: 64)
            for my in rows {
                do {
                    var ySpan = y.mutableSpan, uSpan = u.mutableSpan, vSpan = v.mutableSpan
                    var ys = ySpan.mutableBytes, us = uSpan.mutableBytes, vs = vSpan.mutableBytes
                    for j in 0..<size {
                        let row = min(my &* size &+ j, plan.height &- 1) &* w
                        for x in stride(from: 0, to: full, by: 8) {
                            var c: SIMD8<UInt32>
                            if x &+ 8 <= w { c = from.load(fromByteOffset: (row &+ x) &* 4, as: SIMD8<UInt32>.self) } else {
                                c = .zero
                                for k in 0..<8 { c[k] = from.load(fromByteOffset: (row &+ min(x &+ k, w &- 1)) &* 4, as: UInt32.self) }
                            }
                            let white = 255 &- c &>> 24, r = Row(SIMD8<Int32>(truncatingIfNeeded: c & 255 &+ white)), g = Row(SIMD8<Int32>(truncatingIfNeeded: c &>> 8 & 255 &+ white)), b = Row(SIMD8<Int32>(truncatingIfNeeded: c &>> 16 & 255 &+ white))
                            let at = (j &* full &+ x) &* 4
                            ys.storeBytes(of: 0.299 * r + 0.587 * g + 0.114 * b - 128, toByteOffset: at, as: Row.self)
                            if isGray { continue }
                            us.storeBytes(of: -0.168736 * r - 0.331264 * g + 0.5 * b, toByteOffset: at, as: Row.self)
                            vs.storeBytes(of: 0.5 * r - 0.418688 * g - 0.081312 * b, toByteOffset: at, as: Row.self)
                        }
                    }
                }
                let most = plan.across &* (isGray ? 1 : share &* share &+ 2) &* 64
                if n &+ most > symbols.count { symbols.append(contentsOf: repeatElement(0, count: symbols.count &+ most)) }
                var out = symbols.mutableSpan, own = numbers.mutableSpan, block = own.mutableBytes
                for mx in 0..<plan.across {
                    for by in 0..<share { for bx in 0..<share { analyse(y.span.bytes, by &* 8 &* full &+ mx &* size &+ bx &* 8, full, 1, plan.factors[0], &block); Self.put(0, &last, written, &block, &out, &n) } }
                    if isGray { continue }
                    if my == rows.lowerBound, mx == 0 { firsts.y = n }
                    analyse(u.span.bytes, mx &* size, full, share, plan.factors[1], &block); Self.put(1, &last, written, &block, &out, &n)
                    if my == rows.lowerBound, mx == 0 { firsts.z = n }
                    analyse(v.span.bytes, mx &* size, full, share, plan.factors[1], &block); Self.put(2, &last, written, &block, &out, &n)
                }
            }
            symbols.removeLast(symbols.count &- n)
            self.symbols = symbols; self.last = last
            for s in symbols { counts[Int(s & 1023)] &+= 1 }
        }

        /// The symbols of a block.
        @inline(__always)
        private static func put(_ part: Int, _ last: inout SIMD3<Int32>, _ written: Span<UInt64>, _ block: inout MutableRawSpan, _ out: inout MutableSpan<UInt32>, _ n: inout Int) {
            var ahead: UInt64 = 0
            for y in 0..<8 {
                let v = block.bytes.load(fromByteOffset: y &* 32, as: SIMD8<Int32>.self)
                // A bit for each that isn't zero, and where these are in the order in which they are written.
                let some = (v | (0 &- v)) &>> 31 & SIMD8(1, 2, 4, 8, 16, 32, 64, 128), half = some.lowHalf | some.highHalf, pair = half.lowHalf | half.highHalf
                ahead |= written[y &* 256 &+ Int(pair.x | pair.y)]
            }
            let code: UInt32 = part == 0 ? 0 : 256, dc = block.bytes.load(fromByteOffset: 0, as: Int32.self)
            out[n] = symbol(dc &- last[part], 0) | code; n &+= 1
            last[part] = dc
            ahead &>>= 1
            var k = 0
            while ahead != 0 {
                var run = ahead.trailingZeroBitCount
                k &+= run &+ 1; ahead &>>= UInt64(run); ahead &>>= 1
                while run > 15 { out[n] = 0xF0 | code | 512; n &+= 1; run &-= 16 }
                out[n] = symbol(block.bytes.load(fromByteOffset: Int(zigzag[k]) &* 4, as: Int32.self), UInt32(run)) | code | 512; n &+= 1
            }
            if k < 63 { out[n] = code | 512; n &+= 1 }
        }
        /// How many zeros come before a number, its size, and its bits. Those of a negative one are of the number less one.
        @inline(__always) private static func symbol(_ v: Int32, _ run: UInt32) -> UInt32 {
            let sign = v &>> 31, n = UInt32(32 &- ((v ^ sign) &- sign).leadingZeroBitCount)
            let bits = UInt32(bitPattern: v &+ sign) & (1 &<< n &- 1)
            return run &<< 4 | n &* 1025 | bits &<< 16
        }

        /// The first averages were compared with zero, and should have been with `before`.
        mutating func start(after before: SIMD3<Int32>) {
            for p in 0..<3 where p == 0 || firsts[p] > 0 {
                let s = symbols[firsts[p]], n = s &>> 10 & 15, bits = Int32(s &>> 16), v = n == 0 || bits &>> Int32(n &- 1) != 0 ? bits : bits &- 1 &<< Int32(n) &+ 1
                let new = Self.symbol(v &- before[p], 0) | (p == 0 ? 0 : 256)
                counts[Int(s & 1023)] &-= 1; counts[Int(new & 1023)] &+= 1
                symbols[firsts[p]] = new
            }
        }

        /// How many bits all of this takes.
        func count(_ codes: [Code]) -> Int {
            var n = 0
            for i in counts.indices { n &+= Int(counts[i]) &* (Int(codes[i &>> 8].lengths[i & 255]) &+ i & 15) }
            return n
        }

        /// - Parameters:
        ///   - before: The strip above, whose last bits may share a byte with the first of this one.
        ///   - start: How many those are.
        ///   - isLast: Whether the last byte is filled with ones, instead of being left to the next strip.
        func bytes(_ codes: [Code], after before: Strip?, at start: Int, isLast: Bool) -> [UInt8] {
            var table: [UInt32] = []
            for c in codes { for s in 0..<256 { table.append(UInt32(c.bits[s]) &<< 8 | UInt32(c.lengths[s])) } }
            var bits: UInt64 = 0, used = start, out = [UInt8](repeating: 0, count: count(codes) / 8 &+ 4096), n = 0
            for s in before?.symbols.suffix(8) ?? [] { 
                let c = table[Int(s & 1023)]
                bits = bits &<< UInt64(c & 255) | UInt64(c &>> 8)
                bits = bits &<< UInt64(s &>> 10 & 15) | UInt64(s &>> 16)
            }
            bits &= 1 &<< UInt64(start) &- 1
            let all = symbols.span, code = table.span
            var i = 0
            while i < all.count {
                // For each symbol, there may be four bytes, and as many zeros.
                let end = min(all.count, i &+ (out.count &- n &- 16) / 8)
                if end == i { out.append(contentsOf: repeatElement(0, count: out.count / 8 &+ 4096)); continue }
                var span = out.mutableSpan, to = span.mutableBytes
                while i < end {
                    let s = all[i], c = code[Int(s & 1023)], size = s &>> 10 & 15, more = Int((c & 255) &+ size)
                    i &+= 1
                    bits = bits &<< UInt64(more) | UInt64(c &>> 8) &<< UInt64(size) | UInt64(s &>> 16); used &+= more
                    guard used >= 32 else { continue }
                    used &-= 32
                    let v = UInt32(truncatingIfNeeded: bits &>> UInt64(used))
                    if v & ~(v &+ 0x0101_0101) & 0x8080_8080 == 0 { to.storeBytes(of: v, toByteOffset: n, as: UInt32.self, .bigEndian); n &+= 4; continue }
                    for k in [24, 16, 8, 0] as InlineArray<4, UInt32> {
                        let byte = v &>> k & 255
                        to.storeBytes(of: UInt16(byte), toByteOffset: n, as: UInt16.self, .littleEndian); n &+= byte == 255 ? 2 : 1
                    }
                }
            }
            if isLast, used & 7 > 0 { let k = 8 &- used & 7; bits = bits &<< UInt64(k) | 1 &<< UInt64(k) &- 1; used &+= k }
            out.removeLast(out.count &- n)
            while used >= 8 { used &-= 8; let byte = UInt8(truncatingIfNeeded: bits &>> UInt64(used)); out.append(byte); if byte == 255 { out.append(0) } }
            return out
        }
    }

    /// A prefix code as these files have it: none is made of ones only, and none is longer than 16 bits.
    private struct Code: Sendable {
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

    private typealias Row = SIMD8<Float>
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

    @inline(__always) private static func transpose(_ r: inout InlineArray<8, Row>) {
        @inline(__always) func pairs(_ a: Row, _ b: Row) -> (Row, Row) { (Row(a[0], b[0], a[1], b[1], a[2], b[2], a[3], b[3]), Row(a[4], b[4], a[5], b[5], a[6], b[6], a[7], b[7])) }
        for _ in 0..<3 {
            let (a, b) = pairs(r[0], r[4]), (c, d) = pairs(r[1], r[5]), (e, f) = pairs(r[2], r[6]), (g, h) = pairs(r[3], r[7])
            r[0] = a; r[1] = b; r[2] = c; r[3] = d; r[4] = e; r[5] = f; r[6] = g; r[7] = h
        }
    }

    /// The waves of a block, in the steps of `factors`. Of `share` × `share` colours, the average counts.
    @inline(__always)
    private static func analyse(_ from: RawSpan, _ start: Int, _ stride: Int, _ share: Int, _ factors: borrowing InlineArray<8, Row>, _ block: inout MutableRawSpan) {
        var r = InlineArray<8, Row>(repeating: .zero)
        for y in 0..<8 {
            if share == 1 { r[y] = from.load(fromByteOffset: (start &+ y &* stride) &* 4, as: Row.self); continue }
            let k = (start &+ y &* stride &* 2) &* 4
            let both = from.load(fromByteOffset: k, as: SIMD16<Float>.self) + from.load(fromByteOffset: k &+ stride &* 4, as: SIMD16<Float>.self)
            r[y] = (both.evenHalf + both.oddHalf) * 0.25
        }
        pass(&r); transpose(&r); pass(&r); transpose(&r)
        for y in 0..<8 {
            // Added to so large a number, the lowest bits are what is wanted, rounded.
            block.storeBytes(of: r[y] * factors[y] + 12_582_912, toByteOffset: y &* 32, as: Row.self)
            block.storeBytes(of: block.bytes.load(fromByteOffset: y &* 32, as: SIMD8<Int32>.self) &- 0x4B40_0000, toByteOffset: y &* 32, as: SIMD8<Int32>.self)
        }
    }
}

/// Does all of it at once, and gives back what came out in its order.
func inOrder<T: Sendable>(_ n: Int, _ work: @escaping @Sendable (Int) -> T) async -> [T] {
    await withTaskGroup(of: (Int, T).self) { group in
        for i in 0..<n { group.addTask { (i, work(i)) } }
        var out = [T?](repeating: nil, count: n)
        for await (i, t) in group { out[i] = t }
        return out.compactMap { $0 }
    }
}
