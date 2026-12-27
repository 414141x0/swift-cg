// ImageCodecs/WebPWriter.swift
// Writes WebP pictures that lose nothing. They are a good deal smaller than PNG.

import PackedBits
import ByteCodecs
public import Raster

extension WebP {
    /// Writes a picture as it is. The colours of pixels that can't be seen are gone, as they are in the bitmap already.
    public static func encode(_ image: Bitmap, _ info: ImageInfo = ImageInfo()) -> [UInt8] {
        let w = image.width, h = image.height
        guard 1...16384 ~= w, 1...16384 ~= h else { return [] }
        let p = image.pixels.span
        var isOpaque = true
        let pixels = [UInt32](capacity: w &* h) { out in
            for i in 0..<w &* h {
                let c = plain(p, i &* 4)
                if c.w < 255 { isOpaque = false }
                out.append(UInt32(c.w) &<< 24 | UInt32(c.x) &<< 16 | UInt32(c.y) &<< 8 | UInt32(c.z))
            }
        }
        let body = write(pixels, w, h, isOpaque: isOpaque)
        var out = ByteWriter()
        out.isLittle = true
        func chunk(_ tag: Int, _ b: [UInt8]) { out.u32(tag); out.u32(b.count); out.bytes += b; if b.count & 1 == 1 { out.u8(0) } }
        let exif = info.orientation != 1 || !info.tags.isEmpty ? Exif.write(info.tags, orientation: info.orientation) : []
        out.u32(0x4646_4952); out.u32(0); out.u32(0x5042_4557)
        if info.profile != nil || !exif.isEmpty {
            var head = ByteWriter()
            head.isLittle = true
            head.u32((info.profile != nil ? 32 : 0) | (isOpaque ? 0 : 16) | (exif.isEmpty ? 0 : 8))
            for n in [w &- 1, h &- 1] { head.u16(n); head.u8(n &>> 16) }
            chunk(0x5838_5056, head.bytes)
        }
        if let profile = info.profile { chunk(0x5043_4349, profile) }
        chunk(0x4C38_5056, body)
        if !exif.isEmpty { chunk(0x4649_5845, exif) }
        var size = out.count &- 8
        for i in 4..<8 { out.bytes[i] = UInt8(truncatingIfNeeded: size); size &>>= 8 }
        return out.bytes
    }

    private static func write(_ pixels: [UInt32], _ w: Int, _ h: Int, isOpaque: Bool) -> [UInt8] {
        var out = BitSink()
        out.put(0x2F, 8); out.put(w &- 1, 14); out.put(h &- 1, 14); out.put(isOpaque ? 0 : 1, 1); out.put(0, 3)
        if let colors = palette(pixels) {
            // Numbers of colours, several of them in a pixel if there are few.
            out.put(1, 1); out.put(3, 2); out.put(colors.count &- 1, 8)
            write(colors.indices.map { $0 == 0 ? colors[0] : colors[$0].minus(colors[$0 &- 1]) }, colors.count, isMain: false, &out)
            out.put(0, 1)
            let n = colors.count > 16 ? 0 : colors.count > 4 ? 1 : colors.count > 2 ? 2 : 3, across = (w &+ 1 &<< n &- 1) &>> n
            var packed = [UInt32](repeating: 0xFF00_0000, count: across &* h), last = pixels[0], number = UInt32(colors.firstIndex(of: last) ?? 0)
            for y in 0..<h {
                for x in 0..<w {
                    let c = pixels[y &* w &+ x]
                    if c != last { last = c; number = UInt32(colors.partition(before: c)) }
                    packed[y &* across &+ x &>> n] |= number &<< UInt32(8 &+ (x & (1 &<< n &- 1)) &* (8 &>> n))
                }
            }
            write(packed, across, isMain: true, &out)
            return out.finish()
        }
        out.put(1, 1); out.put(2, 2)
        let green = pixels.map { v in v & 0xFF00_FF00 | (((v & 0x00FF_00FF) | 0xFF00_FF00) &- (v &>> 8 & 255) &* 0x0001_0001) & 0x00FF_00FF }
        let (rest, modes) = guessed(green, w, h)
        out.put(1, 1); out.put(0, 2); out.put(tile &- 2, 3)
        write(modes, (w &+ 1 &<< tile &- 1) &>> tile, isMain: false, &out)
        out.put(0, 1)
        write(rest, w, isMain: true, &out)
        return out.finish()
    }

    /// All colours in their order, if there are 256 at most.
    private static func palette(_ pixels: [UInt32]) -> [UInt32]? {
        var table = [UInt32](repeating: 0, count: 1024), isUsed = [Bool](repeating: false, count: 1024), colors: [UInt32] = [], last = ~pixels[0]
        for c in pixels where c != last {
            last = c
            var i = Int((c &* 0x9E37_79B1) &>> 22)
            while isUsed[i], table[i] != c { i = (i &+ 1) & 1023 }
            if isUsed[i] { continue }
            if colors.count == 256 { return nil }
            isUsed[i] = true; table[i] = c; colors.append(c)
        }
        return colors.sorted()
    }

    // MARK: - Guesses

    /// The squares that share a guess are 2⁴ pixels wide and high.
    private static let tile = 4

    /// What is left of each pixel after the best guess, and which one that is for each square.
    private static func guessed(_ p: [UInt32], _ w: Int, _ h: Int) -> ([UInt32], [UInt32]) {
        let across = (w &+ 15) &>> tile, down = (h &+ 15) &>> tile, s = p.span
        // About how many bits a difference takes.
        let bits = (0..<256).map { v in let d = min(v, 256 - v); return Int32(d == 0 ? 0 : 2 + 2 * (Int.bitWidth - (d - 1).leadingZeroBitCount)) }
        var modes = [UInt32](repeating: 0xFF00_0000, count: across &* down), out = p, last = 11
        let price = bits.span
        var o = out.mutableSpan
        @inline(__always) func guess(_ mode: Int, _ i: Int) -> UInt32 {
            let l = s[i &- 1], t = s[i &- w], tl = s[i &- w &- 1]
            return switch mode {
            case 1: l
            case 2: t
            case 5: l.middle(s[i &- w &+ 1]).middle(t)
            case 7: l.middle(t)
            case 10: l.middle(tl).middle(t.middle(s[i &- w &+ 1]))
            case 11: l.nearer(t, tl)
            case 12: l.leaning(t, tl)
            default: l.middle(t).leaningHalf(tl)
            }
        }
        for ty in 0..<down {
            for tx in 0..<across {
                let xs = max(1, tx &<< tile)..<max(1, min(w, (tx &+ 1) &<< tile)), ys = max(1, ty &<< tile)..<max(1, min(h, (ty &+ 1) &<< tile))
                var best = Int32.max, chosen = last
                // The one that was best next door is likely to be again, and then the others end early.
                for mode in [last, 11, 12, 13, 7, 5, 10, 1, 2] as InlineArray<9, Int> {
                    var sum: Int32 = mode == last ? -8 : 0, y = ys.lowerBound
                    while y < ys.upperBound, sum < best {
                        for x in xs {
                            let d = s[y &* w &+ x].minus(guess(mode, y &* w &+ x))
                            sum &+= price[Int(d & 255)] &+ price[Int(d &>> 8 & 255)] &+ price[Int(d &>> 16 & 255)] &+ price[Int(d &>> 24)]
                        }
                        y &+= 2
                    }
                    if sum < best { best = sum; chosen = mode }
                }
                last = chosen
                modes[ty &* across &+ tx] = 0xFF00_0000 | UInt32(chosen) &<< 8
                for y in ys { for x in xs { let i = y &* w &+ x; o[i] = s[i].minus(guess(chosen, i)) } }
            }
        }
        for x in stride(from: w &- 1, to: 0, by: -1) { o[x] = s[x].minus(s[x &- 1]) }
        for y in stride(from: h &- 1, to: 0, by: -1) { o[y &* w] = s[y &* w].minus(s[y &* w &- w]) }
        o[0] = s[0].minus(0xFF00_0000)
        return (out, modes)
    }

    // MARK: - Repeats and codes

    /// A pixel as it is if `length` is 1, or a repeat.
    private struct Step: BitwiseCopyable { var length: UInt32, distance: UInt32 }

    /// A length or a distance as a symbol, how many bits follow, and those.
    @inline(__always) private static func parts(_ v: Int) -> (symbol: Int, count: Int, bits: Int) {
        if v <= 4 { return (v &- 1, 0, 0) }
        let d = v &- 1, high = Int.bitWidth &- 1 &- d.leadingZeroBitCount, n = high &- 1
        return (2 &* high &+ (d &>> n) & 1, n, d & (1 &<< n &- 1))
    }

    private static func steps(_ p: [UInt32], _ w: Int) -> [Step] {
        // The short names of pixels nearby, by how far across and up they are.
        var names = [UInt32](repeating: 0, count: 17 &* 8)
        for i in 0..<120 { names[Int(near[i].y) &* 17 &+ Int(near[i].x) &+ 8] = UInt32(i &+ 1) }
        func name(_ d: Int) -> UInt32 {
            let y = d / w, x = d &- y &* w
            if y < 8, x <= 8, names[y &* 17 &+ x &+ 8] > 0 { return names[y &* 17 &+ x &+ 8] }
            if y < 7, w &- x <= 8, names[(y &+ 1) &* 17 &+ 8 &- (w &- x)] > 0 { return names[(y &+ 1) &* 17 &+ 8 &- (w &- x)] }
            return UInt32(d &+ 120)
        }
        let n = p.count, s = p.span
        var out: [Step] = [], heads = [Int32](repeating: -1, count: 1 &<< 16), before = [Int32](repeating: -1, count: n), i = 0, misses = 0
        out.reserveCapacity(n / 4)
        @inline(__always) func hash(_ i: Int) -> Int { Int((((s[i] &* 0x9E37_79B1) ^ (s[i &+ 1] &* 0x85EB_CA6B)) &* 0xC2B2_AE35) &>> 16) }
        @inline(__always) func length(_ a: Int, _ b: Int) -> Int { var k = 0; let most = min(4096, n &- b); while k < most, s[a &+ k] == s[b &+ k] { k &+= 1 }; return k }
        while i < n {
            guard i &+ 1 < n else { out.append(Step(length: 1, distance: 0)); i &+= 1; continue }
            let h = hash(i)
            var c = Int(heads[h]), best = 1, from = 0, tries = 12
            before[i] = heads[h]; heads[h] = Int32(truncatingIfNeeded: i)
            // The pixel above and the one to the left say the most for the least.
            for d in [1, w] as InlineArray<2, Int> where d <= i { let l = length(i &- d, i); if l > best { best = l; from = d } }
            while c >= 0, tries > 0, best < 4096, i &- c < 1 &<< 20 &- 120 {
                if i &+ best < n, s[c &+ best] == s[i &+ best] { let l = length(c, i); if l > best &+ 1 { best = l; from = i &- c } }
                c = Int(before[c]); tries &-= 1
            }
            if best < 2 || best == 2 && from > w {
                out.append(Step(length: 1, distance: 0)); i &+= 1; misses &+= 1
                // Where nothing repeats, it isn't looked for everywhere.
                for _ in 0..<min(misses &>> 6, n &- i, 16) { out.append(Step(length: 1, distance: 0)); i &+= 1 }
                continue
            }
            misses = 0
            out.append(Step(length: UInt32(best), distance: name(from)))
            let end = i &+ best
            i &+= 1
            while i < end { if i &+ 1 < n, best < 32 || i & 7 == 0 { let h = hash(i); before[i] = heads[h]; heads[h] = Int32(truncatingIfNeeded: i) }; i &+= 1 }
        }
        return out
    }

    /// Writes pixels with one set of codes for all of them.
    private static func write(_ p: [UInt32], _ w: Int, isMain: Bool, _ out: inout BitSink) {
        // No memory for colours seen lately, and no codes of their own for parts of the picture.
        out.put(0, isMain ? 2 : 1)
        let steps = steps(p, w)
        var counts = [[Int32]](repeating: [Int32](repeating: 0, count: 256), count: 5), i = 0
        counts[0] = [Int32](repeating: 0, count: 280); counts[4] = [Int32](repeating: 0, count: 40)
        for s in steps {
            if s.length == 1 { let v = p[i]; counts[0][Int(v &>> 8 & 255)] &+= 1; counts[1][Int(v &>> 16 & 255)] &+= 1; counts[2][Int(v & 255)] &+= 1; counts[3][Int(v &>> 24)] &+= 1 }
            else { counts[0][256 &+ parts(Int(s.length)).symbol] &+= 1; counts[4][parts(Int(s.distance)).symbol] &+= 1 }
            i &+= Int(s.length)
        }
        let codes = counts.map { PrefixCode($0) }
        for k in 0..<5 { write(codes[k], counts[k], &out) }
        i = 0
        let green = codes[0], red = codes[1], blue = codes[2], opacity = codes[3], distance = codes[4]
        for s in steps {
            if s.length == 1 {
                let v = p[i]
                green.put(Int(v &>> 8 & 255), &out); red.put(Int(v &>> 16 & 255), &out); blue.put(Int(v & 255), &out); opacity.put(Int(v &>> 24), &out)
            } else {
                let l = parts(Int(s.length)), d = parts(Int(s.distance))
                green.put(256 &+ l.symbol, &out); out.put(l.bits, l.count)
                distance.put(d.symbol, &out); out.put(d.bits, d.count)
            }
            i &+= Int(s.length)
        }
    }

    /// Says what a code is like.
    private static func write(_ code: PrefixCode, _ counts: [Int32], _ out: inout BitSink) {
        let used = counts.indices.filter { counts[$0] > 0 }
        if used.count < 3, used.allSatisfy({ $0 < 256 }) {
            // One symbol, which takes no bits, or two.
            let first = used.first ?? 0
            out.put(1, 1); out.put(used.count == 2 ? 1 : 0, 1)
            if first < 2 { out.put(0, 1); out.put(first, 1) } else { out.put(1, 1); out.put(first, 8) }
            if used.count == 2 { out.put(used[1], 8) }
            return
        }
        out.put(0, 1)
        var lengths = code.lengths
        // A single symbol that has no short name still needs a length, and then takes no bits.
        if used.count == 1 { lengths[used[0]] = 1 }
        var tokens: [(symbol: Int, extra: Int, bits: Int)] = [], i = 0, last: UInt8 = 8
        while i < lengths.count {
            let v = lengths[i]
            var n = 1
            while i &+ n < lengths.count, lengths[i &+ n] == v { n &+= 1 }
            i &+= n
            if v != 0, v != last { tokens.append((Int(v), 0, 0)); n &-= 1; last = v }
            while n >= 3 {
                let k = min(n, v != 0 ? 6 : 138)
                tokens.append(v != 0 ? (16, k &- 3, 2) : k < 11 ? (17, k &- 3, 3) : (18, k &- 11, 7))
                n &-= k
            }
            for _ in 0..<n { tokens.append((Int(v), 0, 0)) }
        }
        var own = [Int32](repeating: 0, count: 19)
        for t in tokens { own[t.symbol] &+= 1 }
        // With only one symbol there would be no bits at all, which not everybody understands here.
        if own.count(where: { $0 > 0 }) < 2 { own[own[0] > 0 ? 1 : 0] = 1 }
        let small = PrefixCode(own, limit: 7), order: InlineArray<19, Int> = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
        var most = 19
        while most > 4, small.lengths[order[most &- 1]] == 0 { most &-= 1 }
        out.put(most &- 4, 4)
        for k in 0..<most { out.put(Int(small.lengths[order[k]]), 3) }
        out.put(0, 1)
        for t in tokens { small.put(t.symbol, &out); out.put(t.extra, t.bits) }
    }
}

extension [UInt32] {
    /// Where something is in what is sorted.
    fileprivate func partition(before v: UInt32) -> Int {
        var low = 0, high = count
        while low < high { let m = (low &+ high) &>> 1; if self[m] < v { low = m &+ 1 } else { high = m } }
        return low
    }
}
