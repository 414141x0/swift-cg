// ImageCodecs/PNG.swift
// Reads PNG pictures of every kind, also those that move, and writes them.

public import ByteCodecs
import Parallel
public import Raster
import SIMDKit

public struct PNG: Sendable {
    /// Largest width or height we are willing to read.
    private static let limit = 1 << 14

    /// How the pixels are written.
    private struct Kind {
        var number = 0, depth = 0, channels = 0, isInterlaced = false
        /// The colours, where a pixel is the number of one.
        var palette: [SIMD4<UInt8>] = []
        /// The one colour that isn't seen.
        var transparent = SIMD3<Int>(repeating: -1)
        var bits: Int { channels &* depth }
        func stride(_ width: Int) -> Int { (width &* bits &+ 7) / 8 }
    }
    private struct Frame {
        var x = 0, y = 0, width = 0, height = 0
        /// What becomes of its part of the picture when the next one comes: nothing, cleared (1), or as it was before (2).
        var disposal = 0
        /// Whether it lies over what is there, instead of taking its place.
        var isOver = false
        /// Where its bytes are.
        var pieces: [Range<Int>] = []
    }

    private var kind = Kind(), frames: [Frame] = []
    public private(set) var infos: [ImageInfo] = []
    public private(set) var loopCount: Int?
    private let width: Int, height: Int

    /// Finds everything, but unpacks no pixels.
    public init(_ data: Span<UInt8>) throws(CodecError) {
        let b = ByteView(data)
        guard b.count > 45, b.u32(0) == 0x8950_4E47, b.u32(4) == 0x0D0A_1A0A, b.u32(12) == 0x4948_4452 else { throw .damaged }
        width = b.u32(16); height = b.u32(20)
        kind.depth = b.u8(24); kind.number = b.u8(25); kind.isInterlaced = b.u8(28) == 1
        guard 1...Self.limit ~= width, 1...Self.limit ~= height, b.u8(26) == 0, b.u8(27) == 0 else { throw .damaged }
        switch (kind.number, kind.depth) {
        case (0, 1), (0, 2), (0, 4), (0, 8), (0, 16), (3, 1), (3, 2), (3, 4), (3, 8): kind.channels = 1
        case (2, 8), (2, 16): kind.channels = 3
        case (4, 8), (4, 16): kind.channels = 2
        case (6, 8), (6, 16): kind.channels = 4
        default: throw .damaged
        }

        var info = ImageInfo(), delays: [Double] = [], still: [Range<Int>] = [], moves = false, at = 8
        info.width = width; info.height = height; info.depth = kind.depth; info.isGray = kind.number == 0 || kind.number == 4; info.hasOpacity = kind.number >= 4
        while at &+ 12 <= b.count {
            let n = b.u32(at), tag = b.u32(at &+ 4), from = at &+ 8
            guard n <= b.count &- at &- 12 else { break }
            at &+= n &+ 12
            switch tag {
            case 0x504C_5445: // PLTE
                kind.palette = (0..<min(n / 3, 256)).map { SIMD4(UInt8(b.u8(from &+ $0 &* 3)), UInt8(b.u8(from &+ $0 &* 3 &+ 1)), UInt8(b.u8(from &+ $0 &* 3 &+ 2)), 255) }
            case 0x7452_4E53: // tRNS
                info.hasOpacity = true
                if kind.number == 3 { for i in 0..<min(n, kind.palette.count) { kind.palette[i].w = UInt8(b.u8(from &+ i)); kind.palette[i] = multiplied(kind.palette[i]) } }
                else if kind.number == 0, n >= 2 { kind.transparent = SIMD3(repeating: b.u16(from)) }
                else if kind.number == 2, n >= 6 { kind.transparent = SIMD3(b.u16(from), b.u16(from &+ 2), b.u16(from &+ 4)) }
            case 0x7048_5973: if n >= 9, b.u8(from &+ 8) == 1 { info.density = SIMD2(Double(b.u32(from)), Double(b.u32(from &+ 4))) * 0.0254 } // pHYs
            case 0x6558_4966: Exif.read(data.extracting(from..<from &+ n), into: &info) // eXIf
            case 0x6943_4350: // iCCP
                var p = from
                while p < from &+ n, b.u8(p) != 0 { p &+= 1 }
                if p &+ 2 <= from &+ n { do { info.profile = try Inflate.zlib(data.extracting(p &+ 2..<from &+ n)) } catch {} }
            case 0x6163_544C: if n >= 8, still.isEmpty { moves = true; loopCount = b.u32(from &+ 4) } // acTL
            case 0x6663_544C where moves && n >= 26: // fcTL
                var f = Frame()
                f.width = b.u32(from &+ 4); f.height = b.u32(from &+ 8); f.x = b.u32(from &+ 12); f.y = b.u32(from &+ 16)
                guard f.width > 0, f.height > 0, f.width <= width, f.height <= height, f.x <= width &- f.width, f.y <= height &- f.height else { throw .damaged }
                let parts = b.u16(from &+ 22)
                delays.append(Double(b.u16(from &+ 20)) / Double(parts == 0 ? 100 : parts))
                f.disposal = b.u8(from &+ 24); f.isOver = b.u8(from &+ 25) == 1
                frames.append(f)
            case 0x4944_4154: // IDAT, which may be the first frame, or only for those who don't know of any others
                still.append(from..<from &+ n)
                if !frames.isEmpty { frames[0].pieces.append(from..<from &+ n) }
            case 0x6664_4154: if n >= 4, !frames.isEmpty { frames[frames.count &- 1].pieces.append(from &+ 4..<from &+ n) } // fdAT
            case 0x4945_4E44: at = b.count // IEND
            default: break
            }
        }
        while frames.last?.pieces.isEmpty == true { frames.removeLast() }
        if frames.isEmpty {
            guard !still.isEmpty else { throw .damaged }
            loopCount = nil
            frames = [Frame(width: width, height: height, pieces: still)]
        }
        infos = frames.indices.map { var i = info; if moves, $0 < delays.count { i.delay = delays[$0] }; return i }
    }

    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo { try PNG(data).infos[0] }
    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap { try PNG(data).pixels(at: 0, data, isDeep: false).bitmap }

    /// What is seen of the whole picture once frame `i` is there.
    /// - Parameter isDeep: Whether pictures with 16 bits stay as they are, if they don't move.
    public func pixels(at i: Int = 0, _ data: Span<UInt8>, isDeep: Bool = true) throws(CodecError) -> ImagePixels {
        guard frames.indices ~= i else { throw .damaged }
        @inline(__always) func isWhole(_ f: Frame) -> Bool { f.width == width && f.height == height }
        if isWhole(frames[i]), !frames[i].isOver || i == 0 { return try unpacked(frames[i], data, isDeep: isDeep && frames.count == 1) }
        // Nothing before the last frame that covered everything matters.
        var first = i, before = Bitmap(width: 0, height: 0, pixels: [])
        while first > 0, !isWhole(frames[first]) || frames[first].isOver { first &-= 1 }
        var out = Bitmap(width: width, height: height, pixels: [UInt8](repeating: 0, count: width &* height &* 4))
        for k in first...i {
            let f = frames[k], part = try unpacked(f, data, isDeep: false).bitmap
            if f.disposal == 2, k < i { before = out }
            let from = part.pixels.span
            do {
                var to = out.pixels.mutableSpan
                for y in 0..<f.height {
                    for x in 0..<f.width {
                        let p = (y &* f.width &+ x) &* 4, q = ((y &+ f.y) &* width &+ x &+ f.x) &* 4, rest = f.isOver ? 255 &- Int(from[p &+ 3]) : 0
                        for c in 0..<4 { to[q &+ c] = from[p &+ c] &+ (rest == 0 ? 0 : UInt8(truncatingIfNeeded: (Int(to[q &+ c]) &* rest &+ 127) / 255)) }
                    }
                }
            }
            if k == i { break }
            if f.disposal == 2 { swap(&out, &before) }
            if f.disposal == 1 { for y in f.y..<f.y &+ f.height { for j in (y &* width &+ f.x) &* 4..<(y &* width &+ f.x &+ f.width) &* 4 { out.pixels[j] = 0 } } }
        }
        return .plain(out)
    }

    // MARK: - Unpacking

    private func unpacked(_ f: Frame, _ data: Span<UInt8>, isDeep: Bool) throws(CodecError) -> ImagePixels {
        // Many writers cut their bytes into pieces, but most of the time there is one.
        if f.pieces.count == 1 { return try unpacked(f, data.extracting(f.pieces[0]).bytes, isDeep: isDeep) }
        var joined = [UInt8](repeating: 0, count: f.pieces.reduce(0) { $0 &+ $1.count }), at = 0
        do { var to = joined.mutableSpan; for p in f.pieces { for i in p { to[at] = data[i]; at &+= 1 } } }
        return try unpacked(f, joined.span.bytes, isDeep: isDeep)
    }
    private func unpacked(_ f: Frame, _ packed: RawSpan, isDeep: Bool) throws(CodecError) -> ImagePixels {
        if isDeep, kind.depth == 16 {
            var out = [SIMD4<Float>](repeating: .zero, count: f.width &* f.height)
            try forEachRow(packed, f) { row, w, at, step in
                var to = out.mutableSpan
                for x in 0..<w { let c = SIMD4<Float>(word(row, x)) * (1 / 65535); to[at &+ x &* step] = SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, c.w) }
            }
            return .deep(DeepBitmap(width: f.width, height: f.height, pixels: out))
        }
        var out = [UInt8](repeating: 0, count: f.width &* f.height &* 4)
        try forEachRow(packed, f) { row, w, at, step in
            var span = out.mutableSpan, to = span.mutableBytes
            put(row, w, at, step, &to)
        }
        return .plain(Bitmap(width: f.width, height: f.height, pixels: out))
    }

    /// Four numbers of 16 bits.
    @inline(__always) private func word(_ row: RawSpan, _ x: Int) -> SIMD4<UInt16> {
        let i = x &* kind.channels &* 2
        @inline(__always) func w(_ k: Int) -> UInt16 { row.load(fromByteOffset: i &+ k &* 2, as: UInt16.self, .bigEndian) }
        let r = w(0), isGray = kind.channels < 3, g = isGray ? r : w(1), b = isGray ? r : w(2)
        let isHidden = kind.transparent.x >= 0 && SIMD3(Int(r), Int(g), Int(b)) == kind.transparent
        return SIMD4(r, g, b, kind.channels & 1 == 0 ? w(kind.channels &- 1) : isHidden ? 0 : 65535)
    }

    /// Writes a row as pixels of four bytes, the first at `at` and each `step` further.
    private func put(_ row: RawSpan, _ w: Int, _ at: Int, _ step: Int, _ to: inout MutableRawSpan) {
        @inline(__always) func put(_ x: Int, _ c: SIMD4<UInt8>, _ to: inout MutableRawSpan) { to.storeBytes(of: c, toByteOffset: (at &+ x &* step) &* 4, as: SIMD4<UInt8>.self) }
        @inline(__always) func byte(_ i: Int) -> UInt8 { row.load(fromByteOffset: i, as: UInt8.self) }
        let transparent = kind.transparent, depth = kind.depth
        switch (kind.number, depth) {
        case (6, 8):
            var x = 0
            if step == 1 {
                // Most pictures are opaque nearly everywhere.
                while x &+ 4 <= w {
                    let v = row.load(fromByteOffset: x &* 4, as: SIMD4<UInt32>.self)
                    if v & 0xFF00_0000 == SIMD4(repeating: 0xFF00_0000) { to.storeBytes(of: v, toByteOffset: (at &+ x) &* 4, as: SIMD4<UInt32>.self) }
                    else {
                        let c = SIMD16<UInt16>(truncatingIfNeeded: row.load(fromByteOffset: x &* 4, as: SIMD16<UInt8>.self))
                        var a = SIMD16<UInt16>()
                        for k in 0..<16 { a[k] = k & 3 == 3 ? 255 : c[k | 3] }
                        // The same as dividing by 255 and rounding.
                        let t = c &* a &+ 128
                        to.storeBytes(of: SIMD16<UInt8>(truncatingIfNeeded: (t &+ t &>> 8) &>> 8), toByteOffset: (at &+ x) &* 4, as: SIMD16<UInt8>.self)
                    }
                    x &+= 4
                }
            }
            while x < w { put(x, multiplied(row.load(fromByteOffset: x &* 4, as: SIMD4<UInt8>.self)), &to); x &+= 1 }
        case (2, 8):
            // There are some bytes more than the row has.
            if transparent.x < 0 { for x in 0..<w { to.storeBytes(of: row.load(fromByteOffset: x &* 3, as: UInt32.self, .littleEndian) | 0xFF00_0000, toByteOffset: (at &+ x &* step) &* 4, as: UInt32.self, .littleEndian) }; return }
            for x in 0..<w {
                let i = x &* 3, c = SIMD4(byte(i), byte(i &+ 1), byte(i &+ 2), 255)
                put(x, SIMD3(Int(c.x), Int(c.y), Int(c.z)) == transparent ? .zero : c, &to)
            }
        case (3, _):
            let palette = kind.palette.span
            for x in 0..<w {
                let bit = x &* depth, v = Int(byte(bit / 8)) &>> (8 &- depth &- bit % 8) & (1 &<< depth &- 1)
                put(x, v < palette.count ? palette[v] : SIMD4(0, 0, 0, 255), &to)
            }
        case (4, 8): for x in 0..<w { let v = byte(x &* 2); put(x, multiplied(SIMD4(v, v, v, byte(x &* 2 &+ 1))), &to) }
        case (_, 16): for x in 0..<w { put(x, multiplied(SIMD4(truncatingIfNeeded: word(row, x) &>> 8)), &to) }
        default:
            let most = 1 &<< depth &- 1
            for x in 0..<w {
                let bit = x &* depth, v = Int(byte(bit / 8)) &>> (8 &- depth &- bit % 8) & most, g = UInt8(truncatingIfNeeded: depth == 8 ? v : v &* 255 / most)
                put(x, v == transparent.x ? .zero : SIMD4(g, g, g, 255), &to)
            }
        }
    }

    /// Unpacks row after row, so that never more than a small part of the picture is there twice.
    private func forEachRow(_ packed: RawSpan, _ f: Frame, _ body: (_ row: RawSpan, _ width: Int, _ at: Int, _ step: Int) -> Void) throws(CodecError) {
        // Interlaced pictures are seven small ones that fill in each other's gaps.
        let passes: [(x: Int, y: Int, dx: Int, dy: Int)] = kind.isInterlaced
            ? [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)] : [(0, 0, 1, 1)]
        let window = 1 << 15, longest = kind.stride(f.width) &+ 1, size = max(1, kind.bits / 8)
        var stream = try InflateStream(zlib: packed), isDone = false
        var bytes = [UInt8](repeating: 0, count: window &+ max(1 << 17, longest) &+ InflateStream.room), at = 0, end = 0
        var row = [UInt8](repeating: 0, count: longest &+ 16), above = row
        for p in passes {
            let w = (f.width &- p.x &+ p.dx &- 1) / p.dx, h = (f.height &- p.y &+ p.dy &- 1) / p.dy
            guard w > 0, h > 0 else { continue }
            let stride = kind.stride(w)
            for i in above.indices { above[i] = 0 }
            for y in 0..<h {
                var span = bytes.mutableSpan, b = span.mutableBytes
                while end &- at <= stride {
                    guard !isDone else { throw .damaged }
                    // What came last may be repeated.
                    let first = min(at, max(0, end &- window))
                    if first > 0 {
                        var i = 0
                        while i < end &- first { b.storeBytes(of: b.bytes.load(fromByteOffset: first &+ i, as: SIMD16<UInt8>.self), toByteOffset: i, as: SIMD16<UInt8>.self); i &+= 16 }
                        end &-= first; at &-= first
                    }
                    isDone = try stream.read(into: &b, at: &end)
                }
                do {
                    var s = row.mutableSpan, r = s.mutableBytes
                    Self.unfilter(b.bytes, at &+ 1, stride, above.span.bytes, &r, size, filter: b.bytes.load(fromByteOffset: at, as: UInt8.self))
                }
                at &+= stride &+ 1
                body(row.span.bytes, w, (p.y &+ y &* p.dy) &* f.width &+ p.x, p.dx)
                swap(&row, &above)
            }
        }
    }

    /// Whichever of the three is closest to where a straight line through them would go: the one to the left, above, and to the left of that.
    @inline(__always) private static func likeliest(_ a: Int32, _ b: Int32, _ c: Int32) -> Int32 {
        let low = min(a, b), high = max(a, b), t = c &* 3 &- a &- b
        let other = high <= t ? low : c
        return t <= low ? high : other
    }

    /// Adds what was taken away from each byte: the one to the left, the one above, their average, or whichever of the neighbours is likeliest.
    private static func unfilter(_ from: RawSpan, _ start: Int, _ stride: Int, _ above: RawSpan, _ row: inout MutableRawSpan, _ n: Int, filter: UInt8) {
        @inline(__always) func left(_ x: Int, _ row: borrowing MutableRawSpan) -> UInt8 { x >= n ? row.bytes.load(fromByteOffset: x &- n, as: UInt8.self) : 0 }
        switch filter {
        case 1 where n == 3 || n == 4:
            var a = SIMD4<UInt8>(), x = 0
            while x < stride { a &+= from.load(fromByteOffset: start &+ x, as: SIMD4<UInt8>.self); row.storeBytes(of: a, toByteOffset: x, as: SIMD4<UInt8>.self); x &+= n }
        case 1: for x in 0..<stride { row.storeBytes(of: from.load(fromByteOffset: start &+ x, as: UInt8.self) &+ left(x, row), toByteOffset: x, as: UInt8.self) }
        case 3 where n >= 3, 4 where n >= 3:
            // A pixel has to wait for the one before. Its numbers don't wait for each other, and one by one they are quicker than all at once:
            // comparing and choosing takes twice as long in the wide registers.
            @inline(__always) func go<let count: Int>(_ zero: InlineArray<count, Int32>, _ row: inout MutableRawSpan) {
                var a = zero, c = zero, x = 0
                while x < stride {
                    for k in 0..<count {
                        let b = Int32(above.load(fromByteOffset: x &+ k, as: UInt8.self)), v = Int32(from.load(fromByteOffset: start &+ x &+ k, as: UInt8.self))
                        a[k] = (v &+ (filter == 3 ? (a[k] &+ b) &>> 1 : likeliest(a[k], b, c[k]))) & 255
                        c[k] = b
                        row.storeBytes(of: UInt8(truncatingIfNeeded: a[k]), toByteOffset: x &+ k, as: UInt8.self)
                    }
                    x &+= count
                }
            }
            switch n {
            case 3: go([0, 0, 0], &row)
            case 4: go([0, 0, 0, 0], &row)
            case 6: go([0, 0, 0, 0, 0, 0], &row)
            default: go([0, 0, 0, 0, 0, 0, 0, 0], &row)
            }
        case 3: for x in 0..<stride { row.storeBytes(of: from.load(fromByteOffset: start &+ x, as: UInt8.self) &+ UInt8((Int(left(x, row)) &+ Int(above.load(fromByteOffset: x, as: UInt8.self))) / 2), toByteOffset: x, as: UInt8.self) }
        case 4:
            for x in 0..<stride {
                let v = likeliest(Int32(left(x, row)), Int32(above.load(fromByteOffset: x, as: UInt8.self)), x >= n ? Int32(above.load(fromByteOffset: x &- n, as: UInt8.self)) : 0)
                row.storeBytes(of: from.load(fromByteOffset: start &+ x, as: UInt8.self) &+ UInt8(truncatingIfNeeded: v), toByteOffset: x, as: UInt8.self)
            }
        default:
            var x = 0
            while x < stride {
                var v = from.load(fromByteOffset: start &+ x, as: SIMD16<UInt8>.self)
                if filter == 2 { v &+= above.load(fromByteOffset: x, as: SIMD16<UInt8>.self) }
                row.storeBytes(of: v, toByteOffset: x, as: SIMD16<UInt8>.self)
                x &+= 16
            }
        }
    }

    // MARK: - Writing

    /// Writes a picture with as few numbers for a pixel as it needs. What `info` says about its size and kind doesn't matter.
    public static func encode(_ image: Bitmap, _ info: ImageInfo = ImageInfo(), effort: Deflate.Effort = .quick) -> [UInt8] { lines(image).file(info, effort) }
    /// The same picture, written by all the cores there are.
    public static func encode(concurrently image: Bitmap, _ info: ImageInfo = ImageInfo(), effort: Deflate.Effort = .quick) async -> [UInt8] { await lines(image).file(concurrently: info, effort) }

    /// Writes a picture that moves. What stays the same from one to the next is written once. All have to be as large as the first.
    /// - Parameter loopCount: How often it is shown, where 0 is for ever.
    public static func encode(_ images: [Bitmap], _ infos: [ImageInfo], loopCount: Int = 0, effort: Deflate.Effort = .quick) -> [UInt8] {
        guard let first = images.first else { return [] }
        let info = infos.first ?? ImageInfo()
        if images.count == 1 { return encode(first, info, effort: effort) }
        // One kind of pixel for all of them.
        var isOpaque = true, isGray = true
        for i in images { let k = kind(i); isOpaque = isOpaque && k.isOpaque; isGray = isGray && k.isGray }
        let n = channels(isOpaque, isGray), whole = lines(first, n)
        var head = ByteWriter(), body: [UInt8] = [], number = 0
        head.u32(images.count); head.u32(loopCount)
        body += chunk(0x6163_544C, head.bytes)
        for (k, image) in images.enumerated() where image.width == first.width && image.height == first.height {
            let place = k == 0 ? (x: 0, y: 0, width: first.width, height: first.height) : changed(images[k &- 1], image)
            var frame = ByteWriter()
            frame.u32(number); frame.u32(place.width); frame.u32(place.height); frame.u32(place.x); frame.u32(place.y)
            frame.u16(Int((max(0, min(infos.indices ~= k ? infos[k].delay ?? 0.1 : 0.1, 65)) * 1000).rounded())); frame.u16(1000)
            // It stays, and the next one is written over it.
            frame.u8(0); frame.u8(0)
            body += chunk(0x6663_544C, frame.bytes); number &+= 1
            if k == 0 { body += chunk(0x4944_4154, whole.packed(effort)); continue }
            var data = ByteWriter()
            data.u32(number); number &+= 1
            data.bytes += lines(image, n).part(place.x, place.y, place.width, place.height).packed(effort)
            body += chunk(0x6664_4154, data.bytes)
        }
        return whole.file(info, body)
    }
    /// The smallest part that has all that is different. There is always something.
    private static func changed(_ a: Bitmap, _ b: Bitmap) -> (x: Int, y: Int, width: Int, height: Int) {
        let w = b.width, p = a.pixels.span.bytes, q = b.pixels.span.bytes
        var left = w, right = -1, top = b.height, bottom = -1
        for y in 0..<b.height {
            func differs(_ x: Int) -> Bool { let i = (y &* w &+ x) &* 4; return p.load(fromByteOffset: i, as: UInt32.self) != q.load(fromByteOffset: i, as: UInt32.self) }
            guard let l = (0..<w).first(where: differs) else { continue }
            var r = w &- 1
            while !differs(r) { r &-= 1 }
            left = min(left, l); right = max(right, r); top = min(top, y); bottom = y
        }
        return right < 0 ? (0, 0, 1, 1) : (left, top, right &- left &+ 1, bottom &- top &+ 1)
    }

    private static func chunk(_ tag: Int, _ body: [UInt8]) -> [UInt8] {
        var out = ByteWriter()
        out.bytes.reserveCapacity(body.count &+ 12)
        out.u32(body.count); out.u32(tag); out.bytes += body
        out.u32(Int(Checksum.crc32(out.bytes.span.extracting(4...))))
        return out.bytes
    }

    /// What all pixels have in common: that they are opaque, and that their numbers are the same.
    private static func kind(_ image: Bitmap) -> (isOpaque: Bool, isGray: Bool) {
        let p = image.pixels.span
        var all = SIMD8<UInt32>(repeating: .max), differs = SIMD8<UInt32>.zero, i = 0
        while i &+ 32 <= p.count { let v = p.bytes.load(fromByteOffset: i, as: SIMD8<UInt32>.self); all &= v; differs |= v ^ (v &>> 8); i &+= 32 }
        while i < p.count { let v = p.bytes.load(fromByteOffset: i, as: UInt32.self); all[0] &= v; differs[0] |= v ^ (v &>> 8); i &+= 4 }
        return ((0..<8).allSatisfy { all[$0] &>> 24 == 255 }, (0..<8).allSatisfy { differs[$0] & 0xFFFF == 0 })
    }
    private static func channels(_ isOpaque: Bool, _ isGray: Bool) -> Int { isGray ? isOpaque ? 1 : 2 : isOpaque ? 3 : 4 }

    private static func lines(_ image: Bitmap, _ channels: Int? = nil) -> Lines {
        let n: Int
        if let channels { n = channels } else { let k = kind(image); n = Self.channels(k.isOpaque, k.isGray) }
        let pixels = image.pixels, w = image.width, h = image.height, isOpaque = n & 1 == 1
        return Lines(width: w, height: h, depth: 8, channels: n) { y, row in
            let p = pixels.span, from = p.bytes
            var x = 0
            if n == 3 {
                // What is written too much is written over.
                while x &+ 6 <= w {
                    let v = from.load(fromByteOffset: (y &* w &+ x) &* 4, as: SIMD16<UInt8>.self)
                    row.storeBytes(of: SIMD16(v[0], v[1], v[2], v[4], v[5], v[6], v[8], v[9], v[10], v[12], v[13], v[14], 0, 0, 0, 0), toByteOffset: x &* 3, as: SIMD16<UInt8>.self)
                    x &+= 4
                }
            }
            while x < w {
                let c = plain(p, (y &* w &+ x) &* 4), at = x &* n
                row.storeBytes(of: c.x, toByteOffset: at, as: UInt8.self)
                if n > 2 { row.storeBytes(of: c.y, toByteOffset: at &+ 1, as: UInt8.self); row.storeBytes(of: c.z, toByteOffset: at &+ 2, as: UInt8.self) }
                if !isOpaque { row.storeBytes(of: c.w, toByteOffset: at &+ n &- 1, as: UInt8.self) }
                x &+= 1
            }
        }
    }
    /// Writes 16 bits for each number.
    public static func encode(_ image: DeepBitmap, _ info: ImageInfo = ImageInfo(), effort: Deflate.Effort = .quick) -> [UInt8] {
        let pixels = image.pixels, w = image.width, isOpaque = image.pixels.allSatisfy { $0.w >= 1 }, isGray = image.pixels.allSatisfy { $0.x == $0.y && $0.x == $0.z }
        let n = isGray ? isOpaque ? 1 : 2 : isOpaque ? 3 : 4
        return Lines(width: w, height: image.height, depth: 16, channels: n) { y, row in
            for x in 0..<w {
                let c = pixels[y &* w &+ x], a = min(max(c.w, 0), 1), at = x &* n &* 2
                @inline(__always) func put(_ v: Float, _ k: Int, _ row: inout MutableRawSpan) {
                    let v = UInt16(min(max(v, 0), 1) * 65535 + 0.5)
                    row.storeBytes(of: v, toByteOffset: at &+ k &* 2, as: UInt16.self, .bigEndian)
                }
                let k = a > 0 ? 1 / a : 0
                put(c.x * k, 0, &row)
                if n > 2 { put(c.y * k, 1, &row); put(c.z * k, 2, &row) }
                if !isOpaque { put(a, n &- 1, &row) }
            }
        }.file(info, effort)
    }

    /// A picture, row by row as it will be in the file.
    private struct Lines: Sendable {
        let width: Int, height: Int, depth: Int, channels: Int
        /// Writes a row.
        let fill: @Sendable (Int, inout MutableRawSpan) -> Void
        private var size: Int { channels &* depth / 8 }

        func file(_ info: ImageInfo, _ effort: Deflate.Effort) -> [UInt8] {
            file(info, chunk(0x4944_4154, packed(effort)))
        }
        func packed(_ effort: Deflate.Effort) -> [UInt8] { Deflate.zlib(filtered(0..<height), effort) }
        /// Only some of it.
        func part(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Lines {
            if w == width, h == height { return self }
            let whole = self, n = size
            return Lines(width: w, height: h, depth: depth, channels: channels) { row, out in
                var all = [UInt8](repeating: 0, count: whole.width &* n &+ 16)
                do { var s = all.mutableSpan, m = s.mutableBytes; whole.fill(y &+ row, &m) }
                for i in 0..<w &* n { out.storeBytes(of: all[x &* n &+ i], toByteOffset: i, as: UInt8.self) }
            }
        }
        func file(concurrently info: ImageInfo, _ effort: Deflate.Effort) async -> [UInt8] {
            // What each one packs has to be long enough, since nobody sees what the others have.
            let n = min(height, (height &* width &* size) &>> 19, 32)
            if n < 2 { return file(info, effort) }
            let parts = await (0..<n).concurrentMap { i in
                let raw = filtered(height &* i / n..<height &* (i &+ 1) / n)
                return (chunk: chunk(0x4944_4154, (i == 0 ? [0x78, 0xDA] : []) + Deflate.raw(raw, effort, isLast: i == n &- 1)), sum: Checksum.adler32(raw), count: raw.count)
            }
            var body: [UInt8] = [], sum: UInt32 = 1
            body.reserveCapacity(parts.reduce(16) { $0 &+ $1.chunk.count })
            for p in parts { body += p.chunk; sum = Checksum.adler32(sum, then: p.sum, count: p.count) }
            return file(info, body + chunk(0x4944_4154, stride(from: 24, through: 0, by: -8).map { UInt8(truncatingIfNeeded: sum &>> $0) }))
        }

        func file(_ info: ImageInfo, _ body: [UInt8]) -> [UInt8] {
            var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], head = ByteWriter()
            head.u32(width); head.u32(height); head.bytes += [UInt8(depth), [0, 0, 4, 2, 6][channels], 0, 0, 0]
            out += chunk(0x4948_4452, head.bytes)
            if let p = info.profile { out += chunk(0x6943_4350, Array("ICC".utf8) + [0, 0] + Deflate.zlib(p, .quick)) } else { out += chunk(0x7352_4742, [0]) }
            if let d = info.density { var w = ByteWriter(); w.u32(Int((d.x / 0.0254).rounded())); w.u32(Int((d.y / 0.0254).rounded())); w.u8(1); out += chunk(0x7048_5973, w.bytes) }
            if info.orientation != 1 || !info.tags.isEmpty { out += chunk(0x6558_4966, Exif.write(info.tags, orientation: info.orientation)) }
            return out + body + chunk(0x4945_4E44, [])
        }

        /// Some rows, each as what is new in it: compared with the pixel to the left, with the one above, or with both, whichever has the smallest numbers.
        private func filtered(_ rows: Range<Int>) -> [UInt8] {
            // Rows have room for a pixel before them, and for a whole vector behind.
            let stride = width &* size, room = 16, wide = room &+ stride &+ 16
            var out = [UInt8](repeating: 0, count: rows.count &* (stride &+ 1) &+ 16), row = [UInt8](repeating: 0, count: wide), last = row
            var kinds = [UInt8](repeating: 0, count: wide &* 3)
            func fill(_ y: Int, _ row: inout [UInt8]) { var s = row.mutableSpan, m = s.mutableBytes, own = m._mutatingExtracting(droppingFirst: room); self.fill(y, &own) }
            if rows.lowerBound > 0 { fill(rows.lowerBound &- 1, &last) }
            var at = 0
            for y in rows {
                fill(y, &row)
                do {
                    var s = kinds.mutableSpan, m = s.mutableBytes, o = out.mutableSpan, to = o.mutableBytes
                    let sums = differences(row.span.bytes, last.span.bytes, room, size, stride, &m, wide), best = sums.y <= sums.x && sums.y <= sums.z ? 1 : sums.x <= sums.z ? 0 : 2
                    to.storeBytes(of: [1, 2, 4][best], toByteOffset: at, as: UInt8.self); at &+= 1
                    var x = 0
                    while x < stride { to.storeBytes(of: m.bytes.load(fromByteOffset: best &* wide &+ x, as: SIMD16<UInt8>.self), toByteOffset: at &+ x, as: SIMD16<UInt8>.self); x &+= 16 }
                    at &+= stride
                }
                swap(&last, &row)
            }
            out.removeLast(16)
            return out
        }

        /// Writes all three kinds of differences, and returns how much each is.
        @inline(__always)
        private func differences(_ row: RawSpan, _ above: RawSpan, _ start: Int, _ n: Int, _ count: Int, _ to: inout MutableRawSpan, _ wide: Int) -> SIMD3<Int> {
            typealias Words = SIMD8<Int16>
            var sums = SIMD3<Int>(), x = 0
            @inline(__always) func words(_ s: RawSpan, _ at: Int) -> Words { Words(s.load(fromByteOffset: at, as: SIMD8<UInt8>.self)) }
            /// How far each of the lowest bytes is from zero, either way.
            @inline(__always) func size(_ v: Words) -> Words { let w = (v &<< 8) &>> 8, s = w &>> 15; return (w ^ s) &- s }
            while x < count {
                // So many that the sums still fit.
                var some = (Words.zero, Words.zero, Words.zero)
                let end = min(count, x &+ 1024)
                while x < end {
                    let p = start &+ x, v = words(row, p), a = words(row, p &- n), b = words(above, p), c = words(above, p &- n)
                    // The smaller and the larger of two, by the sign of their difference.
                    let d = a &- b, less = d & (d &>> 15), low = b &+ less, high = a &- less, t = c &* 3 &- a &- b
                    let farHigh = (t &- high) &>> 15, other = low & ~farHigh | c & farHigh, farLow = (low &- t) &>> 15, both = high & ~farLow | other & farLow
                    let one = v &- a, two = v &- b, three = v &- both
                    to.storeBytes(of: SIMD8<UInt8>(low: one), toByteOffset: x, as: SIMD8<UInt8>.self)
                    to.storeBytes(of: SIMD8<UInt8>(low: two), toByteOffset: wide &+ x, as: SIMD8<UInt8>.self)
                    to.storeBytes(of: SIMD8<UInt8>(low: three), toByteOffset: wide &* 2 &+ x, as: SIMD8<UInt8>.self)
                    some.0 &+= size(one); some.1 &+= size(two); some.2 &+= size(three)
                    x &+= 8
                }
                @inline(__always) func total(_ v: Words) -> Int { var n = 0; for i in 0..<8 { n &+= Int(v[i]) }; return n }
                sums &+= SIMD3(total(some.0), total(some.1), total(some.2))
            }
            return sums
        }
    }
}
