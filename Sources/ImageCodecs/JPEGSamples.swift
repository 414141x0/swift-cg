// ImageCodecs/JPEGSamples.swift
// From the numbers of a JPEG picture to its pixels: the same ones as those of the reference decoder.

import ByteCodecs
import SIMDKit

extension JPEG {
    /// Gives every component its place, and returns how much there has to be for all.
    static func place(_ parts: inout [Component], isSmall: Bool) -> Int {
        var n = 0
        for i in parts.indices {
            parts[i].start = n
            parts[i].stride = isSmall ? (parts[i].across &+ 7) & ~7 : parts[i].across &* 8
            // Whoever reads eight at once may read some from behind the end.
            n &+= parts[i].stride &* parts[i].down &* (isSmall ? 1 : 8) &+ 16
        }
        return n
    }

    // MARK: - One scan with everything

    /// Reads some rows of units of a picture whose blocks are all there is about them, and makes their samples at once.
    /// - Parameters:
    ///   - start: Where the first of these units starts.
    ///   - parts: Are told where the samples of these rows are.
    /// - Returns: The samples, and where the scan ends.
    static func straight(_ data: Span<UInt8>, _ start: Mark, _ picture: borrowing Picture, rows: Range<Int>, isSmall: Bool, _ parts: inout [Component]) -> ([UInt8], Int) {
        let w = parts[0].across / parts[0].h, size = isSmall ? 1 : 8
        for i in parts.indices { parts[i].down = rows.count &* parts[i].v }
        var samples = [UInt8](repeating: 0, count: place(&parts, isSmall: isSmall))
        let steps = steps(parts, size)
        var bits = Bits(data, start), block = [Int16](repeating: 0, count: 64), last = start.last
        let scales = picture.tables.map(Scale.init), interval = picture.interval > 0 ? picture.interval : .max
        var span = samples.mutableSpan, out = span.mutableBytes, left = start.left < 0 ? interval : start.left
        for y in 0..<rows.count {
            for x in 0..<w {
                if left == 0 { bits.restart(); last = InlineArray(repeating: 0); left = interval }
                left &-= 1
                for i in steps.indices {
                    let s = steps[i]
                    var m = block.mutableSpan
                    let end = bits.block(&m, picture.codes[s.dc], picture.codes[s.ac], &last[s.component], isKept: !isSmall)
                    let to = s.start &+ y &* s.down &+ x &* s.across
                    if isSmall { out.storeBytes(of: average(Int32(m[0]) &* scales[s.table].first), toByteOffset: to, as: UInt8.self); continue }
                    var b = m.mutableBytes
                    transform(&b, end, scales[s.table], &out, to, s.stride)
                }
            }
        }
        for i in parts.indices { parts[i].start &-= rows.lowerBound &* parts[i].v &* size &* parts[i].stride }
        return (samples, end(data, bits.at))
    }
    /// The blocks of a unit. Each knows where it goes.
    static func steps(_ parts: [Component], _ size: Int) -> [Step] {
        parts.enumerated().flatMap { k, c in
            (0..<c.v &* c.h).map { i in
                Step(component: k, dc: c.dc, ac: 4 &+ c.ac, table: c.table, start: c.start &+ (i / c.h &* c.stride &+ i % c.h) &* size, across: c.h &* size, down: c.v &* size &* c.stride, stride: c.stride)
            }
        }
    }
    struct Step: BitwiseCopyable { var component: Int, dc: Int, ac: Int, table: Int, start: Int, across: Int, down: Int, stride: Int }

    // MARK: - Samples

    private typealias Row = SIMD8<Int32>
    private typealias Words = SIMD8<Int16>
    /// What the numbers of a block have to be multiplied by.
    struct Scale {
        fileprivate var rows = InlineArray<8, SIMD8<Int16>>(repeating: .zero)
        var first: Int32 = 1
        init(_ table: [Int32]) {
            for y in 0..<8 { for x in 0..<8 { rows[y][x] = Int16(truncatingIfNeeded: table[y &* 8 &+ x]) } }
            first = table[0]
        }
    }

    @inline(__always) private static func average(_ v: Int32) -> UInt8 { UInt8(truncatingIfNeeded: min(max((v &+ 4) &>> 3 &+ 128, 0), 255)) }

    /// One pass of the inverse transform, over eight columns at once, as Loeffler, Ligtenberg and Moschytz arranged it.
    /// - Parameter isHalf: Whether the lower four rows are zero.
    @inline(__always)
    private static func pass(_ r: inout InlineArray<8, Words>, _ shift: Int32, isHalf: Bool) {
        @inline(__always) func wide(_ i: Int) -> Row { Row(r[i]) }
        let round = Row(repeating: 1 &<< (shift &- 1)), shifts = Row(repeating: shift), zero = Row.zero
        let r0 = wide(0), r1 = wide(1), r2 = wide(2), r3 = wide(3), r4 = isHalf ? zero : wide(4), r5 = isHalf ? zero : wide(5), r6 = isHalf ? zero : wide(6), r7 = isHalf ? zero : wide(7)
        let t2 = isHalf ? r2 &* 4433 : (r2 &+ r6) &* 4433 &- r6 &* 15137, t3 = isHalf ? r2 &* 10703 : (r2 &+ r6) &* 4433 &+ r2 &* 6270
        let t0 = (r0 &+ r4) &<< 13, t1 = (r0 &- r4) &<< 13
        let a0 = t0 &+ t3 &+ round, a3 = t0 &- t3 &+ round, a1 = t1 &+ t2 &+ round, a2 = t1 &- t2 &+ round
        let y5 = (r7 &+ r3 &+ r5 &+ r1) &* 9633
        let y1 = (r7 &+ r1) &* -7373, y2 = (r5 &+ r3) &* -20995
        let y3 = (r7 &+ r3) &* -16069 &+ y5, y4 = (r5 &+ r1) &* -3196 &+ y5
        let b0 = isHalf ? y1 &+ y3 : r7 &* 2446 &+ y1 &+ y3, b1 = isHalf ? y2 &+ y4 : r5 &* 16819 &+ y2 &+ y4
        let b2 = r3 &* 25172 &+ y2 &+ y3, b3 = r1 &* 12299 &+ y1 &+ y4
        @inline(__always) func narrow(_ v: Row) -> Words { Words(low: v &>> shifts) }
        r[0] = narrow(a0 &+ b3); r[7] = narrow(a0 &- b3)
        r[1] = narrow(a1 &+ b2); r[6] = narrow(a1 &- b2)
        r[2] = narrow(a2 &+ b1); r[5] = narrow(a2 &- b1)
        r[3] = narrow(a3 &+ b0); r[4] = narrow(a3 &- b0)
    }

    /// Makes the samples of a block whose numbers go up to `end`, and clears it.
    @inline(__always)
    private static func transform(_ block: inout MutableRawSpan, _ end: Int, _ scale: borrowing Scale, _ out: inout MutableRawSpan, _ to: Int, _ stride: Int) {
        if end == 1 {
            // Nothing but the average.
            let v = SIMD8(repeating: average(Int32(block.bytes.load(fromByteOffset: 0, as: Int16.self)) &* scale.first))
            for y in 0..<8 { out.storeBytes(of: v, toByteOffset: to &+ y &* stride, as: SIMD8<UInt8>.self) }
            return
        }
        // The first ten, as they are written, are all in the first four rows and columns.
        if end <= 10 { transform(&block, scale, &out, to, stride, isHalf: true) } else { transform(&block, scale, &out, to, stride, isHalf: false) }
        for y in 0..<4 { block.storeBytes(of: SIMD16<Int16>(), toByteOffset: y &* 32, as: SIMD16<Int16>.self) }
    }
    @inline(__always)
    private static func transform(_ block: inout MutableRawSpan, _ scale: borrowing Scale, _ out: inout MutableRawSpan, _ to: Int, _ stride: Int, isHalf: Bool) {
        var r = InlineArray<8, Words>(repeating: .zero)
        for y in 0..<(isHalf ? 4 : 8) { r[y] = block.bytes.load(fromByteOffset: y &* 16, as: Words.self) &* scale.rows[y] }
        pass(&r, 11, isHalf: isHalf)
        r.transpose()
        pass(&r, 18, isHalf: isHalf)
        r.transpose()
        for y in 0..<8 {
            let v = r[y] &+ 128, sign = v &>> 15, low = v & ~sign, high = (255 &- low) &>> 15
            out.storeBytes(of: SIMD8<UInt8>(low: low | high), toByteOffset: to &+ y &* stride, as: SIMD8<UInt8>.self)
        }
    }

    /// The samples of a component whose numbers came in several scans.
    static func put(_ c: borrowing Component, _ blocks: RawSpan, _ table: [Int32], isSmall: Bool, _ out: inout MutableRawSpan) {
        let scale = Scale(table)
        var block = [Int16](repeating: 0, count: 64), span = block.mutableSpan, b = span.mutableBytes
        for y in 0..<c.down {
            for x in 0..<c.across {
                let from = (y &* c.across &+ x) &* 128
                if isSmall { out.storeBytes(of: average(Int32(blocks.load(fromByteOffset: from, as: Int16.self)) &* scale.first), toByteOffset: c.start &+ y &* c.stride &+ x, as: UInt8.self); continue }
                var all = SIMD16<Int16>()
                for k in 0..<4 {
                    var v = blocks.load(fromByteOffset: from &+ k &* 32, as: SIMD16<Int16>.self)
                    b.storeBytes(of: v, toByteOffset: k &* 32, as: SIMD16<Int16>.self)
                    if k == 0 { v[0] = 0 }
                    all |= v
                }
                transform(&b, all == .zero ? 1 : 64, scale, &out, c.start &+ (y &* c.stride &+ x) &* 8, c.stride)
            }
        }
    }

    // MARK: - Pixels

    /// Row `y` of a component in the picture's size. Half as many samples are interpolated, other shares repeated. `line` is for what is in between.
    @inline(__always)
    private static func enlarge(_ c: borrowing Component, _ from: RawSpan, _ y: Int, _ width: Int, hMax: Int, vMax: Int, _ line: inout [Int16], _ to: inout MutableRawSpan) {
        let isExact = hMax % c.h == 0 && vMax % c.v == 0, sx = hMax / c.h, sy = vMax / c.v, w = c.width, h = c.height
        guard isExact, sy <= 2, sx == 1 || sx == 2 && w > 2 else {
            let row = c.start &+ min(y &* c.v / vMax, h &- 1) &* c.stride
            for x in 0..<width { to.storeBytes(of: from.load(fromByteOffset: row &+ min(x &* c.h / hMax, w &- 1), as: UInt8.self), toByteOffset: x, as: UInt8.self) }
            return
        }
        // Three parts of the nearer row and one of the other.
        let near = c.start &+ min(y / sy, h &- 1) &* c.stride, far = sy == 1 ? near : c.start &+ min(max(y / 2 &+ (y & 1 == 0 ? -1 : 1), 0), h &- 1) &* c.stride
        @inline(__always) func load(_ at: Int) -> Words { Words(from.load(fromByteOffset: at, as: SIMD8<UInt8>.self)) }
        var x = 0
        if sx == 1 {
            let round = Words(repeating: 1 &+ Int16(y & 1))
            while x < width { to.storeBytes(of: SIMD8<UInt8>(low: (load(near &+ x) &* 3 &+ load(far &+ x) &+ round) &>> 2), toByteOffset: x, as: SIMD8<UInt8>.self); x &+= 8 }
            return
        }
        // There is room at both ends, so that neighbours are always there.
        var span = line.mutableSpan
        do {
            var l = span.mutableBytes
            while x < w { l.storeBytes(of: sy == 1 ? load(near &+ x) : load(near &+ x) &* 3 &+ load(far &+ x), toByteOffset: (x &+ 8) &* 2, as: Words.self); x &+= 8 }
        }
        span[7] = span[8]; span[8 &+ w] = span[7 &+ w]
        let all = span.span.bytes, shift = Words(repeating: sy == 1 ? 2 : 4), left = Words(repeating: sy == 1 ? 1 : 8), right = Words(repeating: sy == 1 ? 2 : 7)
        x = 0
        while x &* 2 < width {
            let at = (x &+ 8) &* 2, middle = all.load(fromByteOffset: at, as: Words.self) &* 3
            let a = (middle &+ all.load(fromByteOffset: at &- 2, as: Words.self) &+ left) &>> shift, b = (middle &+ all.load(fromByteOffset: at &+ 2, as: Words.self) &+ right) &>> shift
            // Both are less than 256.
            to.storeBytes(of: a | b &<< 8, toByteOffset: x &* 2, as: Words.self)
            x &+= 8
        }
    }

    /// Eight pixels, exactly as with numbers of any size.
    @inline(__always)
    private static func colors(_ y: SIMD8<UInt8>, _ u: SIMD8<UInt8>, _ v: SIMD8<UInt8>) -> (Words, Words, Words) {
        let y = Words(y), u = Words(u) &- 128, v = Words(v) &- 128
        let wu = Row(u), wv = Row(v)
        @inline(__always) func high(_ v: Row) -> Words { Words(low: (v &+ 32768) &>> 16) }
        // What is more than a whole has been taken out, so that everything fits.
        return ((y &+ v &+ high(wv &* 26345)).limited, (y &- v &+ high(wu &* -22554 &+ wv &* 18734)).limited, (y &+ u &+ u &+ high(wu &* -14942)).limited)
    }

    /// Writes some rows of pixels.
    static func color(_ samples: RawSpan, _ picture: borrowing Picture, rows: Range<Int>, _ to: inout MutableRawSpan) {
        let width = picture.width, hMax = picture.hMax, vMax = picture.vMax, isRGB = picture.isRGB, adobe = picture.adobe, parts = picture.parts
        let n = parts.count, full = (width &+ 31) & ~15
        // Each has a row to be made larger in, unless it is as large as the picture already.
        var wide = [UInt8](repeating: 0, count: full &* n), line = [Int16](repeating: 0, count: width &+ 48)
        for y in rows {
            var at = InlineArray<4, Int>(repeating: 0), isMade = InlineArray<4, Bool>(repeating: false)
            for i in 0..<n {
                if parts[i].h == hMax, parts[i].v == vMax { at[i] = parts[i].start &+ y &* parts[i].stride; continue }
                at[i] = i &* full; isMade[i] = true
                var s = wide.mutableSpan, all = s.mutableBytes, own = all._mutatingExtracting(i &* full..<(i &+ 1) &* full)
                enlarge(parts[i], samples, y, width, hMax: hMax, vMax: vMax, &line, &own)
            }
            let made = wide.span.bytes
            var x = 0
            @inline(__always) func eight(_ i: Int) -> SIMD8<UInt8> { isMade[i] ? made.load(fromByteOffset: at[i] &+ x, as: SIMD8<UInt8>.self) : samples.load(fromByteOffset: at[i] &+ x, as: SIMD8<UInt8>.self) }
            while x < width {
                let first = eight(0)
                var r = Words(first), g = r, l = r
                if n >= 3 {
                    let second = eight(1), third = eight(2)
                    if n == 3 && !isRGB || adobe == 2 { (r, g, l) = colors(first, second, third) } else { g = Words(second); l = Words(third) }
                }
                if n == 4 {
                    // Four inks. Adobe writes them the other way round.
                    var black = SIMD8<UInt16>(truncatingIfNeeded: eight(3))
                    if adobe == 2 || adobe < 0 { r = 255 &- r; g = 255 &- g; l = 255 &- l }
                    if adobe < 0 { black = 255 &- black }
                    @inline(__always) func share(_ v: Words) -> Words { let t = SIMD8<UInt16>(truncatingIfNeeded: v) &* black &+ 128; return Words(truncatingIfNeeded: (t &+ t &>> 8) &>> 8) }
                    r = share(r); g = share(g); l = share(l)
                }
                let rg = SIMD8<UInt16>(truncatingIfNeeded: r | g &<< 8), la = SIMD8<UInt16>(truncatingIfNeeded: l) | 0xFF00
                let eight = SIMD16<UInt16>(rg[0], la[0], rg[1], la[1], rg[2], la[2], rg[3], la[3], rg[4], la[4], rg[5], la[5], rg[6], la[6], rg[7], la[7])
                // There may be up to seven pixels too many at the end of a row, which the next one writes over, if there is one.
                let place = ((y &- rows.lowerBound) &* width &+ x) &* 4
                if place &+ 32 <= to.byteCount { to.storeBytes(of: eight, toByteOffset: place, as: SIMD16<UInt16>.self) }
                else { for i in 0..<(to.byteCount &- place) / 2 { to.storeBytes(of: eight[i], toByteOffset: place &+ i &* 2, as: UInt16.self) } }
                x &+= 8
            }
        }
    }
}
