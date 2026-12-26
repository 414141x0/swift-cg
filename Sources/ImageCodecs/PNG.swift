// ImageCodecs/PNG.swift
// Reads PNG pictures of every kind, and writes them.

public import ByteCodecs
public import Raster
import SIMDKit

public enum PNG {
    /// Largest width or height we are willing to read.
    private static let limit = 1 << 14

    private struct Header {
        var width = 0, height = 0, depth = 0, kind = 0, channels = 0, isInterlaced = false
        var palette: [SIMD4<UInt8>] = [], transparent = SIMD3<Int>(repeating: -1)
        init(_ b: borrowing ByteView) throws(CodecError) {
            guard b.count > 57, b.u32(0) == 0x8950_4E47, b.u32(4) == 0x0D0A_1A0A, b.u32(12) == 0x4948_4452 else { throw .damaged }
            width = b.u32(16); height = b.u32(20); depth = b.u8(24); kind = b.u8(25); isInterlaced = b.u8(28) == 1
            guard 1...limit ~= width, 1...limit ~= height, b.u8(26) == 0, b.u8(27) == 0 else { throw .damaged }
            switch (kind, depth) {
            case (0, 1), (0, 2), (0, 4), (0, 8), (0, 16), (3, 1), (3, 2), (3, 4), (3, 8): channels = 1
            case (2, 8), (2, 16): channels = 3
            case (4, 8), (4, 16): channels = 2
            case (6, 8), (6, 16): channels = 4
            default: throw .damaged
            }
        }
    }
    private static func forEachChunk(_ b: borrowing ByteView, _ body: (_ tag: Int, _ from: Int, _ count: Int) -> Void) {
        var at = 8
        while at &+ 12 <= b.count {
            let n = b.u32(at), tag = b.u32(at &+ 4)
            guard n <= b.count &- at &- 12 else { break }
            if tag == 0x4945_4E44 { break } // IEND
            body(tag, at &+ 8, n)
            at &+= n &+ 12
        }
    }

    public static func info(_ data: Span<UInt8>) throws(CodecError) -> ImageInfo {
        let b = ByteView(data), h = try Header(b)
        var info = ImageInfo(), exif = 0..<0, profile = 0..<0
        info.width = h.width; info.height = h.height; info.depth = h.depth; info.isGray = h.kind == 0 || h.kind == 4; info.hasOpacity = h.kind >= 4
        forEachChunk(b) { tag, at, n in
            switch tag {
            case 0x7452_4E53: info.hasOpacity = true // tRNS
            case 0x7048_5973: if n >= 9, b.u8(at &+ 8) == 1 { info.density = SIMD2(Double(b.u32(at)), Double(b.u32(at &+ 4))) * 0.0254 } // pHYs
            case 0x6558_4966: exif = at..<at &+ n // eXIf
            case 0x6943_4350: // iCCP
                var from = at
                while from < at &+ n, b.u8(from) != 0 { from &+= 1 }
                profile = min(from &+ 2, at &+ n)..<at &+ n
            default: break
            }
        }
        if !exif.isEmpty { Exif.read(data.extracting(exif), into: &info) }
        if !profile.isEmpty { do { info.profile = try Inflate.zlib(data.extracting(profile)) } catch {} }
        return info
    }

    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap { try pixels(data, isDeep: false).bitmap }

    /// - Parameter isDeep: Whether pictures with 16 bits stay as they are.
    public static func pixels(_ data: Span<UInt8>, isDeep: Bool = true) throws(CodecError) -> ImagePixels {
        let b = ByteView(data)
        var h = try Header(b), packed: [UInt8] = []
        packed.reserveCapacity(data.count)
        let kind = h.kind, depth = h.depth, channels = h.channels, width = h.width, height = h.height
        forEachChunk(b) { tag, at, n in
            switch tag {
            case 0x504C_5445: // PLTE
                for i in 0..<min(n / 3, 256) { h.palette.append(SIMD4(data[at &+ i &* 3], data[at &+ i &* 3 &+ 1], data[at &+ i &* 3 &+ 2], 255)) }
            case 0x7452_4E53: // tRNS
                if kind == 3 { for i in 0..<min(n, h.palette.count) { h.palette[i].w = data[at &+ i]; h.palette[i] = multiplied(h.palette[i]) } }
                else if kind == 0, n >= 2 { h.transparent = SIMD3(repeating: b.u16(at)) }
                else if kind == 2, n >= 6 { h.transparent = SIMD3(b.u16(at), b.u16(at &+ 2), b.u16(at &+ 4)) }
            case 0x4944_4154: // IDAT
                packed.append(contentsOf: repeatElement(0, count: n))
                var to = packed.mutableSpan
                let start = to.count &- n
                for i in 0..<n { to[start &+ i] = data[at &+ i] }
            default: break
            }
        }

        let bits = channels &* depth, size = max(1, bits / 8)
        // Interlaced pictures are seven small ones that fill in each other's gaps.
        let passes: [(x: Int, y: Int, dx: Int, dy: Int)] = h.isInterlaced
            ? [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)] : [(0, 0, 1, 1)]
        var total = 0
        for p in passes {
            let w = (width &- p.x &+ p.dx &- 1) / p.dx, h = (height &- p.y &+ p.dy &- 1) / p.dy
            if w > 0, h > 0 { total &+= ((w &* bits &+ 7) / 8 &+ 1) &* h }
        }
        var bytes = try Inflate.zlib(packed.span, expecting: total)
        packed = []
        guard bytes.count >= total else { throw .damaged }

        let isDeep = isDeep && depth == 16, palette = h.palette, transparent = h.transparent
        var deep = [SIMD4<Float>](repeating: .zero, count: isDeep ? width &* height : 0), out = [UInt8](repeating: 0, count: isDeep ? 0 : width &* height &* 4)
        var deepTo = deep.mutableSpan, to = out.mutableSpan, raw = bytes.mutableSpan, start = 0
        for p in passes {
            let w = (width &- p.x &+ p.dx &- 1) / p.dx, h = (height &- p.y &+ p.dy &- 1) / p.dy
            guard w > 0, h > 0 else { continue }
            let stride = (w &* bits &+ 7) / 8
            for y in 0..<h {
                let row = start &+ 1
                unfilter(&raw, row: row, stride: stride, above: y == 0 ? nil : row &- stride &- 1, size: size, raw[start])
                start = row &+ stride
                let line = (p.y &+ y &* p.dy) &* width &+ p.x
                @inline(__always) func put(_ x: Int, _ c: SIMD4<UInt8>, _ to: inout MutableSpan<UInt8>) {
                    let o = (line &+ x &* p.dx) &* 4
                    to[o] = c.x; to[o &+ 1] = c.y; to[o &+ 2] = c.z; to[o &+ 3] = c.w
                }
                if depth == 8 {
                    switch kind {
                    case 6: for x in 0..<w { let i = row &+ x &* 4; put(x, multiplied(SIMD4(raw[i], raw[i &+ 1], raw[i &+ 2], raw[i &+ 3])), &to) }
                    case 2:
                        for x in 0..<w {
                            let i = row &+ x &* 3
                            put(x, SIMD4(raw[i], raw[i &+ 1], raw[i &+ 2], 255), &to)
                            if transparent.x >= 0, SIMD3(Int(raw[i]), Int(raw[i &+ 1]), Int(raw[i &+ 2])) == transparent { put(x, .zero, &to) }
                        }
                    case 3: for x in 0..<w { let v = Int(raw[row &+ x]); put(x, v < palette.count ? palette[v] : SIMD4(0, 0, 0, 255), &to) }
                    case 4: for x in 0..<w { let v = raw[row &+ x &* 2]; put(x, multiplied(SIMD4(v, v, v, raw[row &+ x &* 2 &+ 1])), &to) }
                    default: for x in 0..<w { let v = raw[row &+ x]; put(x, Int(v) == transparent.x ? .zero : SIMD4(v, v, v, 255), &to) }
                    }
                } else if depth == 16 {
                    for x in 0..<w {
                        let i = row &+ x &* channels &* 2
                        @inline(__always) func word(_ k: Int, _ raw: borrowing MutableSpan<UInt8>) -> Int { Int(raw[i &+ k &* 2]) &<< 8 | Int(raw[i &+ k &* 2 &+ 1]) }
                        let r = word(0, raw), isGray = channels < 3, g = isGray ? r : word(1, raw), b = isGray ? r : word(2, raw)
                        let a = channels & 1 == 0 ? word(channels &- 1, raw) : transparent.x >= 0 && SIMD3(r, g, b) == transparent ? 0 : 65535
                        if isDeep {
                            let c = SIMD4<Float>(Float(r), Float(g), Float(b), Float(a)) * (1 / 65535)
                            deepTo[line &+ x &* p.dx] = SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, c.w)
                        } else { put(x, multiplied(SIMD4(truncatingIfNeeded: SIMD4(r, g, b, a) &>> 8)), &to) }
                    }
                } else {
                    for x in 0..<w {
                        let bit = x &* depth, v = Int(raw[row &+ bit / 8]) &>> (8 &- depth &- bit % 8) & (1 &<< depth &- 1)
                        if kind == 3 { put(x, v < palette.count ? palette[v] : SIMD4(0, 0, 0, 255), &to) }
                        else { let g = UInt8(v &* 255 / (1 &<< depth &- 1)); put(x, v == transparent.x ? .zero : SIMD4(g, g, g, 255), &to) }
                    }
                }
            }
        }
        return isDeep ? .deep(DeepBitmap(width: width, height: height, pixels: deep)) : .plain(Bitmap(width: width, height: height, pixels: out))
    }

    /// Whichever of the three is closest to where a straight line through them would go.
    @inline(__always) private static func paeth(_ a: SIMD4<Int16>, _ b: SIMD4<Int16>, _ c: SIMD4<Int16>) -> SIMD4<Int16> {
        @inline(__always) func size(_ v: SIMD4<Int16>) -> SIMD4<Int16> { v.replacing(with: 0 &- v, where: v .< 0) }
        let pa = size(b &- c), pb = size(a &- c), pc = size(a &+ b &- c &- c)
        let other = c.replacing(with: b, where: pb .<= pc)
        return other.replacing(with: a, where: pa .<= pb .& pa .<= pc)
    }

    private static func unfilter(_ s: inout MutableSpan<UInt8>, row: Int, stride: Int, above: Int?, size n: Int, _ filter: UInt8) {
        switch filter {
        case 3 where n < 3 || n > 4, 4 where n < 3 || n > 4:
            for i in 0..<stride {
                let a = i >= n ? Int(s[row &+ i &- n]) : 0, b = if let above { Int(s[above &+ i]) } else { 0 }
                if filter == 3 { s[row &+ i] &+= UInt8((a &+ b) / 2); continue }
                var c = 0
                if i >= n, let above { c = Int(s[above &+ i &- n]) }
                let pa = abs(b &- c), pb = abs(a &- c), pc = abs(a &+ b &- 2 &* c)
                s[row &+ i] &+= UInt8(pa <= pb && pa <= pc ? a : pb <= pc ? b : c)
            }
        case 1: for i in row &+ n..<max(row &+ n, row &+ stride) { s[i] &+= s[i &- n] }
        case 2: if let above { for i in 0..<stride { s[row &+ i] &+= s[above &+ i] } }
        case 3, 4:
            // A whole pixel at a time.
            var a = SIMD4<Int16>(), c = SIMD4<Int16>(), x = 0
            while x < stride {
                let i = row &+ x
                var b = SIMD4<Int16>()
                if let above { let j = above &+ x; b = SIMD4(Int16(s[j]), Int16(s[j &+ 1]), Int16(s[j &+ 2]), n == 4 ? Int16(s[j &+ 3]) : 0) }
                let v = SIMD4(Int16(s[i]), Int16(s[i &+ 1]), Int16(s[i &+ 2]), n == 4 ? Int16(s[i &+ 3]) : 0)
                a = (v &+ (filter == 3 ? (a &+ b) &>> 1 : paeth(a, b, c))) & 255
                c = b
                s[i] = UInt8(truncatingIfNeeded: a.x); s[i &+ 1] = UInt8(truncatingIfNeeded: a.y); s[i &+ 2] = UInt8(truncatingIfNeeded: a.z)
                if n == 4 { s[i &+ 3] = UInt8(truncatingIfNeeded: a.w) }
                x &+= n
            }
        default: break
        }
    }

    // MARK: - Writing

    /// Writes a picture with as few numbers for a pixel as it needs. What `info` says about its size and kind doesn't matter.
    public static func encode(_ image: Bitmap, _ info: ImageInfo = ImageInfo(), effort: Deflate.Effort = .quick) -> [UInt8] {
        let p = image.pixels.span, w = image.width, h = image.height
        var isOpaque = true, isGray = true
        for i in stride(from: 0, to: p.count, by: 4) {
            if p[i &+ 3] != 255 { isOpaque = false }
            if p[i] != p[i &+ 1] || p[i] != p[i &+ 2] { isGray = false }
        }
        let n = isGray ? isOpaque ? 1 : 2 : isOpaque ? 3 : 4
        return write(w, h, depth: 8, channels: n, info, effort) { y, row in
            for x in 0..<w {
                let c = plain(p, (y &* w &+ x) &* 4), at = x &* n
                row[at] = c.x
                if n > 2 { row[at &+ 1] = c.y; row[at &+ 2] = c.z }
                if !isOpaque { row[at &+ n &- 1] = c.w }
            }
        }
    }
    /// Writes 16 bits for each number.
    public static func encode(_ image: DeepBitmap, _ info: ImageInfo = ImageInfo(), effort: Deflate.Effort = .quick) -> [UInt8] {
        let p = image.pixels.span, w = image.width, isOpaque = image.pixels.allSatisfy { $0.w >= 1 }, isGray = image.pixels.allSatisfy { $0.x == $0.y && $0.x == $0.z }
        let n = isGray ? isOpaque ? 1 : 2 : isOpaque ? 3 : 4
        return write(w, image.height, depth: 16, channels: n, info, effort) { y, row in
            for x in 0..<w {
                let c = p[y &* w &+ x], a = min(max(c.w, 0), 1), at = x &* n &* 2
                @inline(__always) func put(_ v: Float, _ k: Int, _ row: inout MutableSpan<UInt8>) {
                    let v = UInt16(min(max(v, 0), 1) * 65535 + 0.5)
                    row[at &+ k &* 2] = UInt8(v &>> 8); row[at &+ k &* 2 &+ 1] = UInt8(truncatingIfNeeded: v)
                }
                let k = a > 0 ? 1 / a : 0
                put(c.x * k, 0, &row)
                if n > 2 { put(c.y * k, 1, &row); put(c.z * k, 2, &row) }
                if !isOpaque { put(a, n &- 1, &row) }
            }
        }
    }

    /// What is new in a row, compared with the pixel to the left, with the one above, and with both. Returns how much that is.
    private static func differences(_ row: [UInt8], _ last: [UInt8], _ n: Int, _ left: inout [UInt8], _ up: inout [UInt8], _ both: inout [UInt8]) -> SIMD3<Int> {
        let r = row.span, u = last.span
        var s = left.mutableSpan, t = up.mutableSpan, v = both.mutableSpan, sums = SIMD3<Int>()
        for i in 0..<r.count {
            let x = Int32(r[i]), a = i >= n ? Int32(r[i &- n]) : 0, b = Int32(u[i]), c = i >= n ? Int32(u[i &- n]) : 0
            let pa = abs(b &- c), pb = abs(a &- c), pc = abs(a &+ b &- 2 &* c)
            let one = UInt8(truncatingIfNeeded: x &- a), two = UInt8(truncatingIfNeeded: x &- b), three = UInt8(truncatingIfNeeded: x &- (pa <= pb && pa <= pc ? a : pb <= pc ? b : c))
            s[i] = one; t[i] = two; v[i] = three
            sums &+= SIMD3(Int(Int8(bitPattern: one).magnitude), Int(Int8(bitPattern: two).magnitude), Int(Int8(bitPattern: three).magnitude))
        }
        return sums
    }

    private static func write(_ width: Int, _ height: Int, depth: Int, channels: Int, _ info: ImageInfo, _ effort: Deflate.Effort, _ fill: (Int, inout MutableSpan<UInt8>) -> Void) -> [UInt8] {
        let n = channels &* depth / 8, stride = width &* n
        var raw: [UInt8] = [], row = [UInt8](repeating: 0, count: stride), last = row, left = row, up = row, both = row
        raw.reserveCapacity((stride &+ 1) &* height)
        for y in 0..<height {
            do { var r = row.mutableSpan; fill(y, &r) }
            // Of the ways to write a row, the one with the smallest numbers is taken.
            let sums = differences(row, last, n, &left, &up, &both)
            if sums.y <= sums.x, sums.y <= sums.z { raw.append(2); raw += up } else if sums.x <= sums.z { raw.append(1); raw += left } else { raw.append(4); raw += both }
            swap(&last, &row)
        }

        var out = ByteWriter()
        out.bytes = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func chunk(_ tag: Int, _ body: [UInt8]) {
            out.u32(body.count)
            let from = out.count
            out.u32(tag); out.bytes += body
            out.u32(Int(Checksum.crc32(out.bytes.span.extracting(from...))))
        }
        var head = ByteWriter()
        head.u32(width); head.u32(height); head.bytes += [UInt8(depth), [0, 0, 4, 2, 6][channels], 0, 0, 0]
        chunk(0x4948_4452, head.bytes)
        if let p = info.profile { chunk(0x6943_4350, Array("ICC".utf8) + [0, 0] + Deflate.zlib(p, .quick)) } else { chunk(0x7352_4742, [0]) }
        if let d = info.density { var w = ByteWriter(); w.u32(Int((d.x / 0.0254).rounded())); w.u32(Int((d.y / 0.0254).rounded())); w.u8(1); chunk(0x7048_5973, w.bytes) }
        if info.orientation != 1 || !info.tags.isEmpty { chunk(0x6558_4966, Exif.write(info.tags, orientation: info.orientation)) }
        chunk(0x4944_4154, Deflate.zlib(raw, effort))
        chunk(0x4945_4E44, [])
        return out.bytes
    }
}
