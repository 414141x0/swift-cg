// ImageCodecs/TIFF.swift
// The pictures of a TIFF file, and new files: gray, palette, RGB or CMYK, in strips or tiles.

public import ByteCodecs
public import Raster

public enum TIFF {
    private static func view(_ data: Span<UInt8>) throws(CodecError) -> Bool {
        guard data.count > 16, let isLittle = Exif.view(data) else { throw .damaged }
        return isLittle
    }
    /// The directories of all pictures.
    private static func directories(_ b: borrowing ByteView) -> [Directory] {
        var all: [Directory] = [], at = b.u32(4), seen: Set<Int> = []
        // Broken files may go round in circles.
        while at > 0, all.count < 4096, seen.insert(at).inserted { let d = Directory(b, at: at); if d.fields.isEmpty { break }; all.append(d); at = d.next }
        return all
    }

    public static func infos(_ data: Span<UInt8>) throws(CodecError) -> [ImageInfo] {
        let b = ByteView(data, isLittle: try view(data))
        var out: [ImageInfo] = []
        for d in directories(b) {
            var info = ImageInfo()
            info.width = d.integers(256, b).first ?? 0; info.height = d.integers(257, b).first ?? 0; info.depth = d.integers(258, b).first ?? 1
            let kind = d.integers(262, b).first ?? 1
            info.isGray = kind < 2; info.hasOpacity = [1, 2].contains(d.integers(338, b).first ?? 0)
            info.profile = d.bytes(34675, b)
            Exif.read(d, b, into: &info)
            out.append(info)
        }
        if out.isEmpty { throw .damaged }
        return out
    }

    public static func decode(_ data: Span<UInt8>) throws(CodecError) -> Bitmap { try pixels(data, isDeep: false).bitmap }

    /// - Parameter isDeep: Whether pictures with 16 bits stay as they are.
    public static func pixels(_ data: Span<UInt8>, at index: Int = 0, isDeep: Bool = true) throws(CodecError) -> ImagePixels {
        let isLittle = try view(data), b = ByteView(data, isLittle: isLittle), all = directories(b)
        guard all.indices ~= index else { throw .damaged }
        let directory = all[index]
        func values(_ tag: Int) -> [Int] { directory.integers(tag, b) }
        func value(_ tag: Int, _ other: Int) -> Int { values(tag).first ?? other }

        let width = value(256, 0), height = value(257, 0), depth = value(258, 1), channels = value(277, 1)
        let compression = value(259, 1), kind = value(262, 1), isPlanar = value(284, 1) == 2 && channels > 1, predictor = value(317, 1)
        guard 1...16384 ~= width, 1...16384 ~= height, 1...8 ~= channels, [1, 2, 4, 8, 16].contains(depth), depth >= 8 || channels == 1,
              values(258).allSatisfy({ $0 == depth }) else { throw .damaged }
        let colors: Int
        switch kind {
        case 0, 1, 3: colors = 1
        case 2: colors = 3
        case 5: colors = 4
        default: throw .damaged
        }
        guard channels >= colors else { throw .damaged }
        let extra = channels > colors ? value(338, 0) : 0, palette = kind == 3 ? values(320) : []
        guard kind != 3 || palette.count >= 3 &<< depth else { throw .damaged }

        // Strips are tiles as wide as the picture.
        let isTiled = !values(324).isEmpty
        let tw = isTiled ? value(322, 0) : width, th = isTiled ? value(323, 0) : min(max(value(278, height), 1), height)
        let offsets = values(isTiled ? 324 : 273), sizes = values(isTiled ? 325 : 279)
        guard 1...32768 ~= tw, 1...32768 ~= th else { throw .damaged }
        let across = (width &+ tw &- 1) / tw, down = (height &+ th &- 1) / th, layers = isPlanar ? channels : 1
        guard offsets.count >= across &* down &* layers else { throw .damaged }
        let inside = isPlanar ? 1 : channels, stride = (tw &* inside &* depth &+ 7) / 8
        // LZW, the best of them at it, makes at most some 1,400 bytes of one; Deflate 1,032.
        guard width &* height &* channels &* depth / 8 / 2048 <= data.count else { throw .damaged }

        let isDeep = isDeep && depth == 16 && (kind == 1 || kind == 2)
        var samples = [UInt8](repeating: 0, count: width &* height &* channels), low = isDeep ? samples : []
        for layer in 0..<layers {
            for ty in 0..<down {
                for tx in 0..<across {
                    let i = (layer &* down &+ ty) &* across &+ tx, from = offsets[i]
                    let size = i < sizes.count ? sizes[i] : data.count &- from
                    guard from >= 0, size >= 0, from <= data.count, size <= data.count &- from else { throw .damaged }
                    let rows = isTiled ? th : min(th, height &- ty &* th), body = data.extracting(from..<from &+ size)
                    var raw: [UInt8]
                    switch compression {
                    case 1: raw = [UInt8](capacity: size) { out in for k in 0..<size { out.append(body[k]) } }
                    case 5: raw = unlzw(body, count: stride &* rows)
                    case 8, 32946: raw = try Inflate.zlib(body, expecting: stride &* rows)
                    case 32773: raw = unpack(body, count: stride &* rows)
                    default: throw .damaged
                    }
                    guard raw.count >= stride &* rows else { throw .damaged }
                    if predictor == 2 {
                        for y in 0..<rows {
                            let row = y &* stride
                            if depth == 8 {
                                var s = raw.mutableSpan
                                if inside == 3 || inside == 4 {
                                    // A whole pixel at a time.
                                    var last = SIMD4<UInt8>.zero
                                    for x in 0..<tw {
                                        let i = row &+ x &* inside
                                        last &+= SIMD4(s[i], s[i &+ 1], s[i &+ 2], inside == 4 ? s[i &+ 3] : 0)
                                        s[i] = last.x; s[i &+ 1] = last.y; s[i &+ 2] = last.z
                                        if inside == 4 { s[i &+ 3] = last.w }
                                    }
                                } else { for x in inside..<max(inside, tw &* inside) { s[row &+ x] &+= s[row &+ x &- inside] } }
                            }
                            else if depth == 16 {
                                let high = isLittle ? 1 : 0
                                for x in inside..<max(inside, tw &* inside) {
                                    let a = row &+ x &* 2, p = a &- inside &* 2
                                    let v = (Int(raw[a &+ high]) &+ Int(raw[p &+ high])) &<< 8 &+ Int(raw[a &+ 1 &- high]) &+ Int(raw[p &+ 1 &- high])
                                    raw[a &+ high] = UInt8(truncatingIfNeeded: v &>> 8); raw[a &+ 1 &- high] = UInt8(truncatingIfNeeded: v)
                                }
                            }
                        }
                    } else if predictor != 1 { throw .damaged }
                    for y in 0..<min(rows, height &- ty &* th) {
                        let row = y &* stride
                        if depth == 8, !isPlanar {
                            let from = raw.span
                            var to = samples.mutableSpan
                            let o = ((ty &* th &+ y) &* width &+ tx &* tw) &* channels
                            for k in 0..<min(tw, width &- tx &* tw) &* channels { to[o &+ k] = from[row &+ k] }
                            continue
                        }
                        for x in 0..<min(tw, width &- tx &* tw) {
                            let o = ((ty &* th &+ y) &* width &+ tx &* tw &+ x) &* channels &+ layer
                            for c in 0..<inside {
                                let k = x &* inside &+ c
                                if isDeep { low[o &+ c] = raw[row &+ k &* 2 &+ (isLittle ? 0 : 1)] }
                                samples[o &+ c] = switch depth {
                                case 8: raw[row &+ k]
                                case 16: raw[row &+ k &* 2 &+ (isLittle ? 1 : 0)]
                                default: UInt8(Int(raw[row &+ k &* depth / 8]) &>> (8 &- depth &- k &* depth % 8) & (1 &<< depth &- 1))
                                }
                            }
                        }
                    }
                }
            }
        }

        if isDeep {
            var out: [SIMD4<Float>] = []
            out.reserveCapacity(width &* height)
            for i in 0..<width &* height {
                func number(_ k: Int) -> Float { let at = i &* channels &+ k; return Float(Int(samples[at]) &<< 8 | Int(low[at])) / 65535 }
                let r = number(0), a = extra == 1 || extra == 2 ? number(colors) : 1, c = kind == 2 ? SIMD4(r, number(1), number(2), a) : SIMD4(r, r, r, a)
                out.append(extra == 2 ? SIMD4(c.x * a, c.y * a, c.z * a, a) : c)
            }
            return .deep(DeepBitmap(width: width, height: height, pixels: out))
        }
        let most = depth < 8 ? 1 &<< depth &- 1 : 255
        var out: [UInt8] = []
        if kind == 2, extra != 1 {
            out = [UInt8](repeating: 0, count: width &* height &* 4)
            let s = samples.span
            var to = out.mutableSpan
            for i in 0..<width &* height {
                let at = i &* channels, c = multiplied(SIMD4(s[at], s[at &+ 1], s[at &+ 2], extra == 2 ? s[at &+ 3] : 255))
                to[i &* 4] = c.x; to[i &* 4 &+ 1] = c.y; to[i &* 4 &+ 2] = c.z; to[i &* 4 &+ 3] = c.w
            }
            return .plain(Bitmap(width: width, height: height, pixels: out))
        }
        out.reserveCapacity(width &* height &* 4)
        do {
            let s = samples.span
            for i in 0..<width &* height {
                let at = i &* channels
                var c: SIMD3<Int>
                switch kind {
                case 2: c = SIMD3(Int(s[at]), Int(s[at &+ 1]), Int(s[at &+ 2]))
                case 3: let v = Int(s[at]), n = 1 &<< depth; c = SIMD3(palette[v] &>> 8, palette[n &+ v] &>> 8, palette[2 &* n &+ v] &>> 8)
                case 5:
                    let k = 255 &- Int(s[at &+ 3])
                    c = SIMD3(((255 &- Int(s[at])) &* k &+ 127) / 255, ((255 &- Int(s[at &+ 1])) &* k &+ 127) / 255, ((255 &- Int(s[at &+ 2])) &* k &+ 127) / 255)
                default: let v = Int(s[at]) &* 255 / most; c = SIMD3(repeating: kind == 0 ? 255 &- v : v)
                }
                // 1 for colours that have been multiplied by the opacity, 2 for those that haven't.
                let a = extra == 1 || extra == 2 ? Int(s[at &+ colors]) : 255
                for k in 0..<3 { out.append(UInt8(extra == 2 ? (c[k] &* a &+ 127) / 255 : min(c[k], a))) }
                out.append(UInt8(a))
            }
        }
        return .plain(Bitmap(width: width, height: height, pixels: out))
    }

    /// Runs of bytes, after a count each.
    private static func unpack(_ data: Span<UInt8>, count: Int) -> [UInt8] {
        var out: [UInt8] = [], at = 0
        while at < data.count, out.count < count {
            let n = Int(Int8(bitPattern: data[at]))
            at &+= 1
            if n >= 0 { for i in at..<min(at &+ n &+ 1, data.count) { out.append(data[i]) }; at &+= n &+ 1 }
            else if n != -128, at < data.count { for _ in 0..<1 &- n { out.append(data[at]) }; at &+= 1 }
        }
        return out
    }

    /// Codes for strings seen before, from 9 to 12 bits long.
    private static func unlzw(_ data: Span<UInt8>, count: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        // Where each string was written last, which is where it can be copied from.
        var starts = [Int32](repeating: 0, count: 4097), lengths = [Int32](repeating: 0, count: 4097)
        var next = 258, size = 9, bits: UInt32 = 0, have = 0, at = 0, last = (start: 0, length: 0)
        while out.count < count {
            while have < size, at < data.count { bits = bits &<< 8 | UInt32(data[at]); at &+= 1; have &+= 8 }
            guard have >= size else { break }
            let code = Int(bits &>> UInt32(have &- size)) & (1 &<< size &- 1)
            have &-= size
            if code == 257 { break }
            if code == 256 { next = 258; size = 9; last.length = 0; continue }
            let start = out.count
            if code < 256 { out.append(UInt8(code)) }
            else if code < next { for i in 0..<Int(lengths[code]) { out.append(out[Int(starts[code]) &+ i]) } }
            else {
                // The string this one is about to define: the last one and its own first byte.
                guard code == next, last.length > 0 else { break }
                for i in 0...last.length { out.append(out[last.start &+ i]) }
            }
            if last.length > 0, next < 4096 {
                // It is followed by the first byte of this one.
                starts[next] = Int32(truncatingIfNeeded: last.start); lengths[next] = Int32(truncatingIfNeeded: last.length &+ 1)
                next &+= 1
                // One early, as everyone does it.
                if next &+ 1 >= 1 &<< size, size < 12 { size &+= 1 }
            }
            last = (start, out.count &- start)
        }
        return out
    }

    // MARK: - Writing

    /// Writes pictures, one after the other, packed without losing anything.
    public static func encode(_ images: [ImagePixels], _ infos: [ImageInfo] = []) -> [UInt8] {
        var out = ByteWriter(isLittle: true), link = 4
        out.u32(0x002A_4949); out.u32(0)
        for (i, image) in images.enumerated() {
            let info = i < infos.count ? infos[i] : ImageInfo(), w = image.width, h = image.height
            var raw: [UInt8], n = 3, depth = 8
            switch image {
            case .plain(let b):
                if !b.isOpaque { n = 4 }
                raw = [UInt8](repeating: 0, count: w &* h &* n)
                var to = raw.mutableSpan
                let p = b.pixels.span
                for y in 0..<h {
                    var last = SIMD4<UInt8>.zero
                    for x in 0..<w {
                        let k = y &* w &+ x, c = plain(p, k &* 4), d = c &- last, at = k &* n
                        to[at] = d.x; to[at &+ 1] = d.y; to[at &+ 2] = d.z
                        if n == 4 { to[at &+ 3] = d.w }
                        last = c
                    }
                }
            case .deep(let b):
                depth = 16
                if b.pixels.contains(where: { $0.w < 1 }) { n = 4 }
                raw = []
                raw.reserveCapacity(w &* h &* n &* 2)
                var last = SIMD4<UInt16>.zero
                for (k, c) in b.pixels.enumerated() {
                    if k % w == 0 { last = .zero }
                    let a = min(max(c.w, 0), 1), f = a > 0 ? 1 / a : 0, v = SIMD4<UInt16>((SIMD4(c.x * f, c.y * f, c.z * f, a).clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1)) * 65535 + 0.5)), d = v &- last
                    for j in 0..<n { raw.append(UInt8(truncatingIfNeeded: d[j])); raw.append(UInt8(d[j] &>> 8)) }
                    last = v
                }
            }
            let packed = Deflate.zlib(raw, .quick), at = out.count
            out.bytes += packed
            if out.count & 1 == 1 { out.u8(0) }
            func place(_ v: [UInt8]) -> Int { let at = out.count; out.bytes += v; if v.count & 1 == 1 { out.u8(0) }; return at }
            func ratio(_ v: Double) -> Int { let (a, b) = Exif.fraction(v), at = out.count; out.u32(a); out.u32(b); return at }
            func shorts(_ v: [Int]) -> Int { let at = out.count; for x in v { out.u16(x) }; return at }
            let d = info.density ?? SIMD2(72, 72)
            var fields: [(tag: Int, kind: Int, count: Int, value: Int)] = [
                (256, 4, 1, w), (257, 4, 1, h), (258, 3, n, shorts([Int](repeating: depth, count: n))), (259, 3, 1, 8), (262, 3, 1, 2), (273, 4, 1, at), (274, 3, 1, info.orientation),
                (277, 3, 1, n), (278, 4, 1, h), (279, 4, 1, packed.count), (282, 5, 1, ratio(d.x)), (283, 5, 1, ratio(d.y)), (284, 3, 1, 1), (296, 3, 1, 2), (317, 3, 1, 2),
            ]
            if n == 4 { fields.append((338, 3, 1, 2)) }
            if let p = info.profile { fields.append((34675, 7, p.count, place(p))) }
            // The one before says where this one is.
            let here = out.count
            for k in 0..<4 { out.bytes[link &+ k] = UInt8(truncatingIfNeeded: here &>> (k &* 8)) }
            out.u16(fields.count)
            for f in fields { out.u16(f.tag); out.u16(f.kind); out.u32(f.count); if f.kind == 3, f.count == 1 { out.u16(f.value); out.u16(0) } else { out.u32(f.value) } }
            link = out.count
            out.u32(0)
        }
        return out.bytes
    }
}
