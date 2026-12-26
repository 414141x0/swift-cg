// ImageCodecs/JPEG.swift
// Reads JPEG pictures, sequential and progressive, to the same pixels as the reference decoder.

public import ByteCodecs
public import Raster
import SIMDKit

public enum JPEG {
    /// Where a coefficient goes, in the order they are written.
    private static let order: InlineArray<80, UInt8> = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
        // Broken files count too far.
        63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
    ]

    private struct Component {
        var id = 0, h = 1, v = 1, table = 0
        /// Samples there really are, and the blocks around them, up to whole units of the picture.
        var width = 0, height = 0, across = 0, down = 0
        var blocks: [Int16] = []
        var dc = 0, ac = 0, last: Int32 = 0
    }

    /// A Huffman code.
    private struct Code {
        /// For the next nine bits: the length of the code they start with, and what it stands for. 0 for longer ones.
        var short = [UInt16](repeating: 0, count: 512)
        var values: [UInt8] = []
        /// By length: the first code that is too large, moved to 16 bits, and what to add for its place among the values.
        var limit = InlineArray<18, Int32>(repeating: 0), shift = InlineArray<17, Int32>(repeating: 0)

        init() {}
        init?(_ data: Span<UInt8>, at: Int, end: Int) {
            guard at &+ 16 <= end else { return nil }
            var code: Int32 = 0, count: Int32 = 0
            for n in 1...16 {
                let these = Int32(data[at &+ n &- 1])
                shift[n] = count &- code
                if n <= 9 {
                    for i in 0..<these where at &+ 16 &+ Int(count &+ i) < end {
                        let first = Int(code &+ i) &<< (9 &- n), v = UInt16(n) &<< 8 | UInt16(data[at &+ 16 &+ Int(count &+ i)])
                        for k in first..<first &+ 1 &<< (9 &- n) where k < 512 { short[k] = v }
                    }
                }
                code &+= these; count &+= these
                guard code <= 1 &<< Int32(n) else { return nil }
                limit[n] = code &<< Int32(16 &- n)
                code &<<= 1
            }
            limit[17] = .max
            guard count <= 256, at &+ 16 &+ Int(count) <= end else { return nil }
            values.reserveCapacity(Int(count))
            for i in 0..<Int(count) { values.append(data[at &+ 16 &+ i]) }
        }
    }

    /// The bits of a scan. After its end there are only zeros.
    private struct Bits: ~Escapable {
        let data: Span<UInt8>
        var at: Int
        var bits: UInt64 = 0
        var count = 0
        @_lifetime(copy data)
        init(_ data: Span<UInt8>, at: Int) { self.data = data; self.at = at }

        @inline(__always) @_lifetime(self: copy self)
        mutating func fill() {
            while count <= 48 {
                var v: UInt64 = 0
                if at < data.count {
                    v = UInt64(data[at])
                    if v == 0xFF {
                        if at &+ 1 < data.count, data[at &+ 1] == 0 { at &+= 2 } else { v = 0 }
                    } else { at &+= 1 }
                }
                bits |= v &<< UInt64(56 &- count)
                count &+= 8
            }
        }
        @inline(__always) @_lifetime(self: copy self)
        mutating func skip(_ n: Int) { bits &<<= UInt64(n); count &-= n }
        /// `n` bits, at most 16.
        @inline(__always) @_lifetime(self: copy self)
        mutating func take(_ n: Int) -> Int32 {
            if n == 0 { return 0 }
            if count < n { fill() }
            let v = Int32(truncatingIfNeeded: bits &>> UInt64(64 &- n))
            skip(n)
            return v
        }
        /// A number whose first bit tells its sign.
        @inline(__always) @_lifetime(self: copy self)
        mutating func number(_ n: Int) -> Int32 {
            let v = take(n)
            return n > 0 && v < 1 &<< Int32(n &- 1) ? v &- (1 &<< Int32(n)) &+ 1 : v
        }
        @inline(__always) @_lifetime(self: copy self)
        mutating func symbol(_ code: borrowing Code) -> Int {
            if count < 16 { fill() }
            let s = code.short[Int(truncatingIfNeeded: bits &>> 55)]
            if s != 0 { skip(Int(s &>> 8)); return Int(s & 0xFF) }
            let next = Int32(truncatingIfNeeded: bits &>> 48)
            var n = 10
            while n < 17, next >= code.limit[n] { n &+= 1 }
            guard n < 17 else { skip(16); return 0 }
            skip(n)
            let i = Int(next &>> Int32(16 &- n) &+ code.shift[n])
            return i >= 0 && i < code.values.count ? Int(code.values[i]) : 0
        }
        /// Goes on after the next restart marker, if there is one.
        @_lifetime(self: copy self)
        mutating func restart() {
            bits = 0; count = 0
            while at &+ 1 < data.count {
                if data[at] == 0xFF, data[at &+ 1] != 0, data[at &+ 1] != 0xFF {
                    if data[at &+ 1] & 0xF8 == 0xD0 { at &+= 2 }
                    return
                }
                at &+= 1
            }
        }
    }

    private struct Scan { var first = 0, last = 63, high = 0, low = 0, isProgressive = false, runLeft = 0 }

    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        let b = ByteView(data)
        guard data.count > 4, b.u16(0) == 0xFFD8 else { throw .damaged }
        var info = ImageInfo(), profile: [(Int, [UInt8])] = [], density: SIMD2<Double>?, at = 2
        while at &+ 4 <= data.count {
            let marker = b.u16(at), start = at &+ 4
            guard marker > 0xFF01 else { at &+= 1; continue }
            if marker == 0xFFFF { at &+= 1; continue }
            if marker == 0xFFDA || marker == 0xFFD9 { break }
            if marker & 0xFFF8 == 0xFFD0 { at &+= 2; continue }
            let end = min(at &+ 2 &+ max(2, b.u16(at &+ 2)), data.count)
            switch marker {
            case 0xFFC0...0xFFC3, 0xFFC5...0xFFC7, 0xFFC9...0xFFCB, 0xFFCD...0xFFCF:
                info.depth = b.u8(start); info.height = b.u16(start &+ 1); info.width = b.u16(start &+ 3); info.isGray = b.u8(start &+ 5) == 1
            case 0xFFE0: // JFIF
                if b.u32(start) == 0x4A46_4946, b.u8(start &+ 7) > 0 { density = SIMD2(Double(b.u16(start &+ 8)), Double(b.u16(start &+ 10))) * (b.u8(start &+ 7) == 2 ? 2.54 : 1) }
            case 0xFFE1: if b.u32(start) == 0x4578_6966, start &+ 6 <= end { Exif.read(data.extracting(start &+ 6..<end), into: &info) }
            case 0xFFE2: // A profile may be in several parts.
                if b.u32(start) == 0x4943_435F, start &+ 14 <= end { var p: [UInt8] = []; for i in start &+ 14..<end { p.append(data[i]) }; profile.append((b.u8(start &+ 12), p)) }
            default: break
            }
            at = end
        }
        guard info.width > 0, info.height > 0 else { throw .damaged }
        if info.density == nil { info.density = density }
        if !profile.isEmpty { info.profile = profile.sorted { $0.0 < $1.0 }.flatMap { $0.1 } }
        return info
    }

    /// - Parameter isSmall: Whether an eighth of the width and height is enough, which takes much less time.
    public static func decode(_ data: Span<UInt8>, isSmall: Bool = false) throws(CodecError) -> Bitmap {
        let b = ByteView(data)
        guard data.count > 4, b.u16(0) == 0xFFD8 else { throw .damaged }
        var tables = [[Int32]](repeating: [Int32](repeating: 1, count: 64), count: 4)
        var codes = [Code](repeating: Code(), count: 8)
        var parts: [Component] = [], width = 0, height = 0, interval = 0, isProgressive = false, adobe = -1, hasScan = false
        var hMax = 1, vMax = 1

        var at = 2
        while at &+ 4 <= data.count {
            guard data[at] == 0xFF else { at &+= 1; continue }
            let marker = data[at &+ 1]
            if marker == 0xFF { at &+= 1; continue }
            if marker == 0 || marker == 1 || marker & 0xF8 == 0xD0 { at &+= 2; continue }
            if marker == 0xD9 { break }
            let start = at &+ 4, end = min(at &+ 2 &+ max(2, b.u16(at &+ 2)), data.count)
            at = end
            switch marker {
            case 0xDB:
                var p = start
                while p < end {
                    let wide = b.u8(p) &>> 4 != 0, id = b.u8(p) & 3
                    p &+= 1
                    guard p &+ (wide ? 128 : 64) <= end else { break }
                    for i in 0..<64 { tables[id][Int(order[i])] = Int32(wide ? b.u16(p &+ i &* 2) : b.u8(p &+ i)) }
                    p &+= wide ? 128 : 64
                }
            case 0xC4:
                var p = start
                while p &+ 17 <= end {
                    let id = b.u8(p)
                    guard id & 0xEC == 0, let c = Code(data, at: p &+ 1, end: end) else { throw .damaged }
                    codes[(id &>> 4) &* 4 &+ (id & 3)] = c
                    p &+= 17 &+ c.values.count
                }
            case 0xC0, 0xC1, 0xC2:
                guard parts.isEmpty, b.u8(start) == 8 else { throw .damaged }
                height = b.u16(start &+ 1); width = b.u16(start &+ 3); isProgressive = marker == 0xC2
                let n = b.u8(start &+ 5)
                guard 1...16384 ~= width, 1...16384 ~= height, n == 1 || n == 3 || n == 4, start &+ 6 &+ n &* 3 <= end else { throw .damaged }
                for i in 0..<n {
                    let p = start &+ 6 &+ i &* 3
                    var c = Component()
                    c.id = b.u8(p); c.h = b.u8(p &+ 1) &>> 4; c.v = b.u8(p &+ 1) & 15; c.table = b.u8(p &+ 2) & 3
                    guard 1...4 ~= c.h, 1...4 ~= c.v else { throw .damaged }
                    // One component by itself has no units of several blocks.
                    if n == 1 { c.h = 1; c.v = 1 }
                    hMax = max(hMax, c.h); vMax = max(vMax, c.v)
                    parts.append(c)
                }
                let unitsAcross = (width &+ 8 &* hMax &- 1) / (8 &* hMax), unitsDown = (height &+ 8 &* vMax &- 1) / (8 &* vMax)
                var total = 0
                for i in parts.indices {
                    parts[i].width = (width &* parts[i].h &+ hMax &- 1) / hMax; parts[i].height = (height &* parts[i].v &+ vMax &- 1) / vMax
                    parts[i].across = unitsAcross &* parts[i].h; parts[i].down = unitsDown &* parts[i].v
                    total &+= parts[i].across &* parts[i].down
                }
                // Every block takes at least a bit. Broken files shouldn't cost memory.
                guard total <= data.count &* 8 else { throw .damaged }
                for i in parts.indices { parts[i].blocks = [Int16](repeating: 0, count: parts[i].across &* parts[i].down &* 64) }
            case 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF: throw .damaged
            case 0xDD: interval = b.u16(start)
            case 0xEE: if end &- start >= 12, b.u32(start) == 0x4164_6F62 { adobe = b.u8(start &+ 11) }
            case 0xDA:
                guard !parts.isEmpty else { throw .damaged }
                let n = b.u8(start)
                guard 1...4 ~= n, start &+ 1 &+ n &* 2 &+ 3 <= end else { throw .damaged }
                var chosen: [Int] = []
                for i in 0..<n {
                    let id = b.u8(start &+ 1 &+ i &* 2), t = b.u8(start &+ 2 &+ i &* 2)
                    guard let k = parts.firstIndex(where: { $0.id == id }), !chosen.contains(k) else { throw .damaged }
                    parts[k].dc = t &>> 4 & 3; parts[k].ac = t & 3
                    chosen.append(k)
                }
                let p = start &+ 1 &+ n &* 2
                var scan = Scan()
                if isProgressive {
                    scan = Scan(first: b.u8(p), last: b.u8(p &+ 1), high: b.u8(p &+ 2) &>> 4, low: b.u8(p &+ 2) & 15, isProgressive: true)
                    guard scan.first <= scan.last, scan.last < 64, scan.low < 14, scan.first == 0 || n == 1 else { throw .damaged }
                }
                at = read(data, at: end, scan, chosen, &parts, codes, interval: interval, hMax: hMax, vMax: vMax, width: width, height: height)
                hasScan = true
            default: break
            }
        }
        guard hasScan else { throw .damaged }

        let w = isSmall ? (width &+ 7) / 8 : width, h = isSmall ? (height &+ 7) / 8 : height
        var planes: [Plane] = []
        for i in parts.indices {
            let s = isSmall ? averages(parts[i], tables[parts[i].table][0]) : samples(parts[i], tables[parts[i].table]), stride = isSmall ? (parts[i].across &+ 7) & ~7 : parts[i].across &* 8
            parts[i].blocks = []
            if isSmall { parts[i].width = (w &* parts[i].h &+ hMax &- 1) / hMax; parts[i].height = (h &* parts[i].v &+ vMax &- 1) / vMax }
            planes.append(enlarged(Plane(samples: s, stride: stride), parts[i], hMax: hMax, vMax: vMax, width: w, height: h))
        }
        let isRGB = parts.count == 3 && (adobe == 0 || parts[0].id == 0x52 && parts[1].id == 0x47 && parts[2].id == 0x42)
        return Bitmap(width: w, height: h, pixels: colored(planes, w, h, isRGB: isRGB, adobe: adobe))
    }

    // MARK: - Coefficients

    /// Returns where the scan ends.
    private static func read(_ data: Span<UInt8>, at: Int, _ scan: Scan, _ chosen: [Int], _ parts: inout [Component], _ codes: [Code],
                             interval: Int, hMax: Int, vMax: Int, width: Int, height: Int) -> Int {
        var bits = Bits(data, at: at), scan = scan
        for k in chosen { parts[k].last = 0 }
        func unit(_ i: Int) -> Bool { interval > 0 && i > 0 && i % interval == 0 }
        if chosen.count == 1 {
            // Only blocks that hold some of the picture.
            let k = chosen[0], dc = codes[parts[k].dc], ac = codes[4 &+ parts[k].ac], across = parts[k].across
            let w = (parts[k].width &+ 7) / 8, h = (parts[k].height &+ 7) / 8
            var blocks: [Int16] = [], last: Int32 = 0
            swap(&blocks, &parts[k].blocks)
            var m = blocks.mutableSpan
            for i in 0..<w &* h {
                if unit(i) { bits.restart(); last = 0; scan.runLeft = 0 }
                block(&bits, &m, ((i / w) &* across &+ i % w) &* 64, &scan, dc, ac, &last)
            }
            swap(&blocks, &parts[k].blocks)
        } else {
            let w = (width &+ 8 &* hMax &- 1) / (8 &* hMax), h = (height &+ 8 &* vMax &- 1) / (8 &* vMax)
            for i in 0..<w &* h {
                if unit(i) { bits.restart(); scan.runLeft = 0; for k in chosen { parts[k].last = 0 } }
                for k in chosen {
                    var last = parts[k].last
                    let across = parts[k].across, ph = parts[k].h, pv = parts[k].v, dc = parts[k].dc, ac = 4 &+ parts[k].ac
                    var m = parts[k].blocks.mutableSpan
                    for y in 0..<pv {
                        for x in 0..<ph {
                            block(&bits, &m, (((i / w) &* pv &+ y) &* across &+ (i % w) &* ph &+ x) &* 64, &scan, codes[dc], codes[ac], &last)
                        }
                    }
                    parts[k].last = last
                }
            }
        }
        // Bits may have been taken from beyond the end, but never past a marker.
        var end = bits.at
        while end &+ 1 < data.count, data[end] != 0xFF || data[end &+ 1] == 0 || data[end &+ 1] & 0xF8 == 0xD0 { end &+= 1 }
        return end
    }

    @inline(__always)
    private static func block(_ bits: inout Bits, _ out: inout MutableSpan<Int16>, _ at: Int, _ scan: inout Scan, _ dc: borrowing Code, _ ac: borrowing Code, _ last: inout Int32) {
        if !scan.isProgressive {
            last &+= bits.number(min(bits.symbol(dc), 16))
            out[at] = Int16(truncatingIfNeeded: last)
            var k = 1
            while k < 64 {
                let s = bits.symbol(ac), run = s &>> 4, size = s & 15
                if size == 0 { if run == 15 { k &+= 16; continue } else { break } }
                k &+= run
                out[at &+ Int(order[min(k, 79)])] = Int16(truncatingIfNeeded: bits.number(size))
                k &+= 1
            }
            return
        }
        let low = Int32(scan.low)
        if scan.first == 0 {
            if scan.high == 0 {
                last &+= bits.number(min(bits.symbol(dc), 16))
                out[at] = Int16(truncatingIfNeeded: last &<< low)
            } else if bits.take(1) != 0 { out[at] |= 1 &<< Int16(low) }
            return
        }
        var k = scan.first
        if scan.high == 0 {
            if scan.runLeft > 0 { scan.runLeft &-= 1; return }
            while k <= scan.last {
                let s = bits.symbol(ac), run = s &>> 4, size = s & 15
                if size == 0 {
                    if run == 15 { k &+= 16; continue }
                    scan.runLeft = 1 &<< run &- 1 &+ Int(bits.take(run))
                    break
                }
                k &+= run
                out[at &+ Int(order[min(k, 79)])] = Int16(truncatingIfNeeded: bits.number(size) &<< low)
                k &+= 1
            }
            return
        }
        // One more bit for every number that is there already, and new ones in between.
        let bit = Int16(truncatingIfNeeded: 1 &<< low)
        @inline(__always) func refine(_ i: Int, _ bits: inout Bits, _ out: inout MutableSpan<Int16>) {
            if bits.take(1) != 0, out[i] & bit == 0 { out[i] &+= out[i] >= 0 ? bit : 0 &- bit }
        }
        if scan.runLeft == 0 {
            while k <= scan.last {
                let s = bits.symbol(ac), size = s & 15
                var run = s &>> 4, new: Int16 = 0
                if size == 0 {
                    if run < 15 { scan.runLeft = 1 &<< run &+ Int(bits.take(run)); break }
                } else { new = bits.take(1) != 0 ? bit : 0 &- bit }
                while k <= scan.last {
                    let i = at &+ Int(order[k])
                    k &+= 1
                    if out[i] != 0 { refine(i, &bits, &out) }
                    else if run == 0 { if new != 0 { out[i] = new }; break }
                    else { run &-= 1 }
                }
            }
        }
        if scan.runLeft > 0 {
            while k <= scan.last {
                let i = at &+ Int(order[k])
                if out[i] != 0 { refine(i, &bits, &out) }
                k &+= 1
            }
            scan.runLeft &-= 1
        }
    }

    // MARK: - Samples

    private typealias Row = SIMD8<Int32>
    /// Not less than 0 and not more than 255. The signs make the masks, which is faster than comparing.
    @inline(__always) private static func limited(_ v: Row) -> Row { let sign = Row(repeating: 31), low = v & ~(v &>> sign); return (low | (255 &- low) &>> sign) & 255 }

    /// One pass of the inverse transform, over eight columns at once, as Loeffler, Ligtenberg and Moschytz arranged it.
    @inline(__always)
    private static func pass(_ r: inout InlineArray<8, Row>, _ shift: Int32) {
        let round = Row(repeating: 1 &<< (shift &- 1)), shifts = Row(repeating: shift)
        let z1 = (r[2] &+ r[6]) &* 4433
        let t2 = z1 &- r[6] &* 15137, t3 = z1 &+ r[2] &* 6270
        let t0 = (r[0] &+ r[4]) &<< 13, t1 = (r[0] &- r[4]) &<< 13
        let a0 = t0 &+ t3 &+ round, a3 = t0 &- t3 &+ round, a1 = t1 &+ t2 &+ round, a2 = t1 &- t2 &+ round
        let y5 = (r[7] &+ r[3] &+ r[5] &+ r[1]) &* 9633
        let y1 = (r[7] &+ r[1]) &* -7373, y2 = (r[5] &+ r[3]) &* -20995
        let y3 = (r[7] &+ r[3]) &* -16069 &+ y5, y4 = (r[5] &+ r[1]) &* -3196 &+ y5
        let b0 = r[7] &* 2446 &+ y1 &+ y3, b1 = r[5] &* 16819 &+ y2 &+ y4
        let b2 = r[3] &* 25172 &+ y2 &+ y3, b3 = r[1] &* 12299 &+ y1 &+ y4
        r[0] = (a0 &+ b3) &>> shifts; r[7] = (a0 &- b3) &>> shifts
        r[1] = (a1 &+ b2) &>> shifts; r[6] = (a1 &- b2) &>> shifts
        r[2] = (a2 &+ b1) &>> shifts; r[5] = (a2 &- b1) &>> shifts
        r[3] = (a3 &+ b0) &>> shifts; r[4] = (a3 &- b0) &>> shifts
    }

    @inline(__always)
    private static func transpose(_ r: inout InlineArray<8, Row>) {
        @inline(__always) func pairs(_ a: Row, _ b: Row) -> (Row, Row) {
            (Row(a[0], b[0], a[1], b[1], a[2], b[2], a[3], b[3]), Row(a[4], b[4], a[5], b[5], a[6], b[6], a[7], b[7]))
        }
        // Three rounds of shuffling cards.
        for _ in 0..<3 {
            let (a, b) = pairs(r[0], r[4]), (c, d) = pairs(r[1], r[5]), (e, f) = pairs(r[2], r[6]), (g, h) = pairs(r[3], r[7])
            r[0] = a; r[1] = b; r[2] = c; r[3] = d; r[4] = e; r[5] = f; r[6] = g; r[7] = h
        }
    }

    /// The average of each block, a multiple of eight in a row.
    private static func averages(_ c: borrowing Component, _ step: Int32) -> [UInt8] {
        let blocks = c.blocks.span, stride = (c.across &+ 7) & ~7
        var out = [UInt8](repeating: 0, count: stride &* c.down), to = out.mutableSpan
        for y in 0..<c.down { for x in 0..<c.across { to[y &* stride &+ x] = UInt8(truncatingIfNeeded: min(max((Int32(blocks[(y &* c.across &+ x) &* 64]) &* step &+ 4) &>> 3 &+ 128, 0), 255)) } }
        return out
    }
    /// The samples of a component, `across * 8` in a row.
    private static func samples(_ c: borrowing Component, _ table: [Int32]) -> [UInt8] {
        let stride = c.across &* 8
        var out = [UInt8](repeating: 0, count: stride &* c.down &* 8)
        var span = out.mutableSpan, m = span.mutableBytes
        let blocks = c.blocks.span.bytes
        var scale = InlineArray<8, Row>(repeating: .zero)
        for y in 0..<8 { for x in 0..<8 { scale[y][x] = table[y &* 8 &+ x] } }
        for by in 0..<c.down {
            for bx in 0..<c.across {
                let at = (by &* c.across &+ bx) &* 64, to = by &* 8 &* stride &+ bx &* 8
                var r = InlineArray<8, Row>(repeating: .zero), others = SIMD8<Int16>()
                for y in 0..<8 {
                    var v = blocks.load(fromByteOffset: (at &+ y &* 8) &* 2, as: SIMD8<Int16>.self)
                    r[y] = Row(truncatingIfNeeded: v) &* scale[y]
                    if y == 0 { v[0] = 0 }
                    others |= v
                }
                if others == .zero {
                    // Nothing but the average.
                    let v = UInt8(truncatingIfNeeded: min(max((r[0][0] &+ 4) &>> 3 &+ 128, 0), 255))
                    for y in 0..<8 { m.storeBytes(of: SIMD8(repeating: v), toByteOffset: to &+ y &* stride, as: SIMD8<UInt8>.self) }
                    continue
                }
                pass(&r, 11)
                transpose(&r)
                pass(&r, 18)
                transpose(&r)
                for y in 0..<8 {
                    m.storeBytes(of: SIMD8<UInt8>(truncatingIfNeeded: limited(r[y] &+ 128)), toByteOffset: to &+ y &* stride, as: SIMD8<UInt8>.self)
                }
            }
        }
        return out
    }

    /// Samples of one kind, with some more at the end of each row than there are pixels.
    private struct Plane { var samples: [UInt8], stride: Int }

    /// A component in the picture's size. Half as many samples are interpolated, other shares repeated.
    private static func enlarged(_ p: Plane, _ c: borrowing Component, hMax: Int, vMax: Int, width: Int, height: Int) -> Plane {
        let sx = hMax / c.h, sy = vMax / c.v, w = c.width, h = c.height, isExact = hMax % c.h == 0 && vMax % c.v == 0
        if isExact, sx == 1, sy == 1 { return p }
        let stride = p.stride, s = p.samples.span, from = s.bytes, full = (width &+ 31) & ~15
        var out = [UInt8](repeating: 0, count: full &* height), span = out.mutableSpan, to = span.mutableBytes
        guard isExact, sy <= 2, sx == 1 || sx == 2 && w > 2 else {
            for y in 0..<height { for x in 0..<width { to.storeBytes(of: s[min(y &* c.v / vMax, h &- 1) &* stride &+ min(x &* c.h / hMax, w &- 1)], toByteOffset: y &* full &+ x, as: UInt8.self) } }
            return Plane(samples: out, stride: full)
        }
        typealias Words = SIMD8<Int16>
        // Three parts of the nearer row and one of the other. There is room at both ends, so that neighbours are always there.
        var line = [Int16](repeating: 0, count: w &+ 24)
        for y in 0..<height {
            let near = min(y / sy, h &- 1) &* stride, far = sy == 1 ? near : min(max(y / 2 &+ (y & 1 == 0 ? -1 : 1), 0), h &- 1) &* stride, row = y &* full
            if sx == 1 {
                let round = Words(repeating: 1 &+ Int16(y & 1))
                var x = 0
                while x < width {
                    let a = Words(truncatingIfNeeded: from.load(fromByteOffset: min(near &+ x, from.byteCount &- 8), as: SIMD8<UInt8>.self)), b = Words(truncatingIfNeeded: from.load(fromByteOffset: min(far &+ x, from.byteCount &- 8), as: SIMD8<UInt8>.self))
                    to.storeBytes(of: SIMD8<UInt8>(truncatingIfNeeded: (a &* 3 &+ b &+ round) &>> 2), toByteOffset: row &+ x, as: SIMD8<UInt8>.self)
                    x &+= 8
                }
                continue
            }
            var lineSpan = line.mutableSpan, l = lineSpan.mutableBytes
            var x = 0
            while x < w {
                // The last ones may be read twice.
                let k = min(x, stride &- 8), a = Words(truncatingIfNeeded: from.load(fromByteOffset: near &+ k, as: SIMD8<UInt8>.self)), b = Words(truncatingIfNeeded: from.load(fromByteOffset: far &+ k, as: SIMD8<UInt8>.self))
                l.storeBytes(of: sy == 1 ? a : a &* 3 &+ b, toByteOffset: (k &+ 8) &* 2, as: Words.self)
                x &+= 8
            }
            // Beyond the ends, the last one goes on.
            lineSpan[7] = lineSpan[8]; lineSpan[8 &+ w] = lineSpan[7 &+ w]
            let all = lineSpan.span.bytes, shift = Words(repeating: sy == 1 ? 2 : 4), left = Words(repeating: sy == 1 ? 1 : 8), right = Words(repeating: sy == 1 ? 2 : 7)
            x = 0
            while x &* 2 < width {
                let at = (x &+ 8) &* 2, middle = all.load(fromByteOffset: at, as: Words.self) &* 3
                var v = SIMD16<UInt8>()
                v.evenHalf = SIMD8(truncatingIfNeeded: (middle &+ all.load(fromByteOffset: at &- 2, as: Words.self) &+ left) &>> shift)
                v.oddHalf = SIMD8(truncatingIfNeeded: (middle &+ all.load(fromByteOffset: at &+ 2, as: Words.self) &+ right) &>> shift)
                to.storeBytes(of: v, toByteOffset: row &+ x &* 2, as: SIMD16<UInt8>.self)
                x &+= 8
            }
        }
        return Plane(samples: out, stride: full)
    }

    /// Eight pixels.
    @inline(__always)
    private static func colors(_ y: SIMD8<UInt8>, _ u: SIMD8<UInt8>, _ v: SIMD8<UInt8>) -> (Row, Row, Row) {
        let y = Row(truncatingIfNeeded: y), u = Row(truncatingIfNeeded: u) &- 128, v = Row(truncatingIfNeeded: v) &- 128
        return (limited(y &+ (v &* 91881 &+ 32768) &>> 16), limited(y &+ (u &* -22554 &- v &* 46802 &+ 32768) &>> 16), limited(y &+ (u &* 116130 &+ 32768) &>> 16))
    }

    private static func colored(_ planes: [Plane], _ width: Int, _ height: Int, isRGB: Bool, adobe: Int) -> [UInt8] {
        // There may be up to seven pixels too many at the end of a row, which the next one writes over.
        var out = [UInt8](repeating: 255, count: (width &* height &+ 8) &* 4), span = out.mutableSpan, to = span.mutableBytes
        let n = planes.count, p = planes[0], q = planes[n > 1 ? 1 : 0], o = planes[n > 1 ? 2 : 0], k = planes[n > 3 ? 3 : 0]
        let a = p.samples.span.bytes, b = q.samples.span.bytes, c = o.samples.span.bytes, d = k.samples.span.bytes
        for y in 0..<height {
            var x = 0
            while x < width {
                @inline(__always) func eight(_ s: RawSpan, _ stride: Int) -> SIMD8<UInt8> {
                    // A picture with rows of less than eight.
                    let at = y &* stride &+ x
                    if at &+ 8 <= s.byteCount { return s.load(fromByteOffset: at, as: SIMD8<UInt8>.self) }
                    var v = SIMD8<UInt8>()
                    for i in 0..<s.byteCount &- at { v[i] = s.load(fromByteOffset: at &+ i, as: UInt8.self) }
                    return v
                }
                let first = eight(a, p.stride)
                var r = Row(truncatingIfNeeded: first), g = r, l = r
                if n >= 3 {
                    let second = eight(b, q.stride), third = eight(c, o.stride)
                    if n == 3 && !isRGB || adobe == 2 { (r, g, l) = colors(first, second, third) } else { g = Row(truncatingIfNeeded: second); l = Row(truncatingIfNeeded: third) }
                }
                if n == 4 {
                    // Four inks. Adobe writes them the other way round.
                    var black = Row(truncatingIfNeeded: eight(d, k.stride))
                    let most = Row(repeating: 255)
                    if adobe == 2 || adobe < 0 { r = most &- r; g = most &- g; l = most &- l }
                    if adobe < 0 { black = most &- black }
                    @inline(__always) func share(_ v: Row) -> Row { let t = v &* black &+ 127 &+ 1; return (t &+ t &>> 8) &>> 8 }
                    r = share(r); g = share(g); l = share(l)
                }
                let v = SIMD8<UInt32>(truncatingIfNeeded: r | g &<< 8 | l &<< 16) | 0xFF00_0000
                to.storeBytes(of: v, toByteOffset: (y &* width &+ x) &* 4, as: SIMD8<UInt32>.self)
                x &+= 8
            }
        }
        out.removeLast(32)
        return out
    }
}
