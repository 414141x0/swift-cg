// ImageCodecs/JPEG.swift
// Reads JPEG pictures, sequential and progressive, to the same pixels as the reference decoder.

public import ByteCodecs
public import Raster
import SIMDKit

public enum JPEG {
    /// Where a coefficient goes, in the order they are written.
    static let order: InlineArray<128, UInt8> = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
        // Broken files count too far.
        63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
        63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
        63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
        63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
    ]

    struct Component: Sendable {
        var id = 0, h = 1, v = 1, table = 0
        /// Samples there really are, and the blocks around them, up to whole units of the picture.
        var width = 0, height = 0, across = 0, down = 0
        var blocks: [Int16] = []
        var dc = 0, ac = 0, last: Int32 = 0
        /// Where its samples are, and how far apart the rows of them.
        var start = 0, stride = 0
    }

    struct Scan { var first = 0, last = 63, high = 0, low = 0, isProgressive = false, runLeft = 0 }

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
        var p = Picture()
        _ = try p.read(data, isSmall: isSmall, stopsAtScan: false)
        return p.isLossless ? pixels(p.exact, p, isDeep: false).bitmap : p.bitmap(isSmall: isSmall)
    }
    /// The same, where those with more than 8 bits lose nothing.
    static func pixels(_ data: Span<UInt8>, isSmall: Bool) throws(CodecError) -> ImagePixels {
        var p = Picture()
        _ = try p.read(data, isSmall: isSmall, stopsAtScan: false)
        return p.isLossless ? pixels(p.exact, p, isDeep: true) : .plain(p.bitmap(isSmall: isSmall))
    }

    /// All that is known about a picture before its pixels.
    struct Picture: Sendable {
        var tables = [[Int32]](repeating: [Int32](repeating: 1, count: 64), count: 4)
        var codes = [Huffman](repeating: Huffman(), count: 8)
        var parts: [Component] = [], width = 0, height = 0, hMax = 1, vMax = 1
        /// How many units there are until the numbers start anew, or 0.
        var interval = 0
        /// What Adobe's programs say about the colours, or -1.
        var adobe = -1
        private(set) var isLossless = false, depth = 8, exact: [UInt16] = []
        private var isProgressive = false, hasScan = false, samples: [UInt8] = []

        /// Whether it says itself that it is made of red, green and blue.
        var isRGB: Bool { parts.count == 3 && (adobe == 0 || parts[0].id == 0x52 && parts[1].id == 0x47 && parts[2].id == 0x42) }

        /// Reads everything there is.
        /// - Parameter stopsAtScan: Returns where the numbers start if all of them are in one scan, instead of reading them.
        mutating func read(_ data: Span<UInt8>, isSmall: Bool, stopsAtScan: Bool) throws(CodecError) -> Int? {
            let b = ByteView(data)
            guard data.count > 4, b.u16(0) == 0xFFD8 else { throw .damaged }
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
                        guard id & 0xEC == 0, let c = Huffman(data, at: p &+ 1, end: end) else { throw .damaged }
                        codes[(id &>> 4) &* 4 &+ (id & 3)] = c
                        p &+= 17 &+ c.values.count
                    }
                case 0xC0...0xC3:
                    isLossless = marker == 0xC3; depth = b.u8(start)
                    guard parts.isEmpty, isLossless ? 2...16 ~= depth : depth == 8 else { throw .damaged }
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
                case 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF: throw .damaged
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
                    for i in codes.indices where codes[i].values.isEmpty { codes[i] = Huffman.usual[i] }
                    let p = start &+ 1 &+ n &* 2
                    if isLossless {
                        guard n == parts.count, hMax == 1, vMax == 1, 1...7 ~= b.u8(p), b.u8(p &+ 2) & 15 < depth, !stopsAtScan else { throw .unsupported }
                        (exact, at) = lossless(data, at: end, self, predictor: b.u8(p), low: b.u8(p &+ 2) & 15)
                        hasScan = true
                        continue
                    }
                    var scan = Scan()
                    if isProgressive {
                        scan = Scan(first: b.u8(p), last: b.u8(p &+ 1), high: b.u8(p &+ 2) &>> 4, low: b.u8(p &+ 2) & 15, isProgressive: true)
                        guard scan.first <= scan.last, scan.last < 64, scan.low < 14, scan.first == 0 || n == 1 else { throw .damaged }
                    }
                    if !isProgressive, !hasScan, n == parts.count {
                        // All there is, block by block.
                        if stopsAtScan { return end }
                        parts = chosen.map { parts[$0] }
                        (samples, at) = straight(data, Mark(at: end), self, rows: 0..<parts[0].down / parts[0].v, isSmall: isSmall, &parts)
                        hasScan = true
                        continue
                    }
                    if !samples.isEmpty { continue }
                    for i in parts.indices where parts[i].blocks.isEmpty { parts[i].blocks = [Int16](repeating: 0, count: parts[i].across &* parts[i].down &* 64) }
                    at = JPEG.read(data, at: end, scan, chosen, &parts, codes, interval: interval, hMax: hMax, vMax: vMax, width: width, height: height)
                    hasScan = true
                default: break
                }
            }
            guard hasScan else { throw .damaged }
            return nil
        }

        func bitmap(isSmall: Bool) -> Bitmap {
            var samples = samples, p = self
            if samples.isEmpty {
                samples = [UInt8](repeating: 0, count: place(&p.parts, isSmall: isSmall))
                var span = samples.mutableSpan, m = span.mutableBytes
                for c in p.parts { put(c, c.blocks.span.bytes, tables[c.table], isSmall: isSmall, &m) }
            }
            if isSmall {
                p.width = (width &+ 7) / 8; p.height = (height &+ 7) / 8
                for i in parts.indices { p.parts[i].width = (p.width &* parts[i].h &+ hMax &- 1) / hMax; p.parts[i].height = (p.height &* parts[i].v &+ vMax &- 1) / vMax }
            }
            var pixels = [UInt8](repeating: 0, count: p.width &* p.height &* 4)
            do { var all = pixels.mutableSpan, to = all.mutableBytes; color(samples.span.bytes, p, rows: 0..<p.height, &to) }
            return Bitmap(width: p.width, height: p.height, pixels: pixels)
        }
    }

    // MARK: - Coefficients

    /// Returns where the scan ends.
    fileprivate static func read(_ data: Span<UInt8>, at: Int, _ scan: Scan, _ chosen: [Int], _ parts: inout [Component], _ codes: [Huffman],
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
        return end(data, bits.at)
    }

    /// Where the next marker is. Bits may have been taken from beyond the end, but never past one.
    static func end(_ data: Span<UInt8>, _ from: Int) -> Int {
        var end = from
        while end &+ 1 < data.count, data[end] != 0xFF || data[end &+ 1] == 0 || data[end &+ 1] & 0xF8 == 0xD0 { end &+= 1 }
        return end
    }

    @inline(__always)
    private static func block(_ bits: inout Bits, _ out: inout MutableSpan<Int16>, _ at: Int, _ scan: inout Scan, _ dc: borrowing Huffman, _ ac: borrowing Huffman, _ last: inout Int32) {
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
}
