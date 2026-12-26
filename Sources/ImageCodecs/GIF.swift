// ImageCodecs/GIF.swift
// Pictures of 256 colours, which may move.

public import ByteCodecs
public import Raster

public struct GIF: Sendable {
    private struct Frame: Sendable {
        var x = 0, y = 0, width = 0, height = 0, data = 0, codeSize = 0
        /// Where its colours are, and how many there are of them.
        var table = 0, colors = 0, transparent = -1, disposal = 0, isInterlaced = false
        /// Whether nothing of what was there before is seen any more.
        var isWhole = false
    }
    private var frames: [Frame] = []
    public private(set) var infos: [ImageInfo] = []
    public private(set) var loopCount: Int?
    private var width = 0, height = 0

    public init(_ data: Span<UInt8>) throws(CodecError) {
        let b = ByteView(data, isLittle: true)
        guard data.count > 13, b.u32(0) == 0x3846_4947 else { throw .damaged }
        width = b.u16(6); height = b.u16(8)
        guard 1...16384 ~= width, 1...16384 ~= height else { throw .damaged }
        let global = b.u8(10) & 0x80 != 0 ? 2 &<< (b.u8(10) & 7) : 0
        var at = 13 &+ global &* 3, next = Frame(), delay: Double?
        /// Goes past the parts that a block is cut into.
        func skip(_ at: Int) -> Int { var p = at; while p < b.count, b.u8(p) != 0 { p &+= b.u8(p) &+ 1 }; return p &+ 1 }
        while at < data.count {
            switch b.u8(at) {
            case 0x21:
                if b.u8(at &+ 1) == 0xF9 {
                    let flags = b.u8(at &+ 3)
                    next.disposal = flags &>> 2 & 7; next.transparent = flags & 1 != 0 ? b.u8(at &+ 6) : -1
                    delay = Double(b.u16(at &+ 4)) / 100
                } else if b.u8(at &+ 1) == 0xFF, b.u32(at &+ 3) == 0x5354_454E, b.u8(at &+ 14) == 3 { loopCount = b.u16(at &+ 16) }
                at = skip(at &+ 2)
            case 0x2C:
                next.x = b.u16(at &+ 1); next.y = b.u16(at &+ 3); next.width = b.u16(at &+ 5); next.height = b.u16(at &+ 7)
                let flags = b.u8(at &+ 9)
                next.isInterlaced = flags & 0x40 != 0
                (next.table, next.colors) = flags & 0x80 != 0 ? (at &+ 10, 2 &<< (flags & 7)) : (13, global)
                at &+= 10 &+ (flags & 0x80 != 0 ? next.colors &* 3 : 0)
                next.codeSize = b.u8(at); next.data = at &+ 1
                next.isWhole = next.x == 0 && next.y == 0 && next.width >= width && next.height >= height && next.transparent < 0
                at = skip(at &+ 1)
                frames.append(next)
                var info = ImageInfo()
                info.width = width; info.height = height; info.hasOpacity = !next.isWhole; info.delay = delay
                infos.append(info)
                next = Frame(); delay = nil
            default: at = data.count
            }
        }
        if frames.isEmpty { throw .damaged }
    }

    /// What is seen of the whole picture once frame `i` is there.
    public func frame(_ i: Int, _ data: Span<UInt8>) throws(CodecError) -> Bitmap {
        guard frames.indices ~= i else { throw .damaged }
        // Nothing before the last frame that covered everything matters.
        var first = i
        while first > 0, !frames[first].isWhole { first &-= 1 }
        var out = [UInt8](repeating: 0, count: width &* height &* 4), before: [UInt8] = []
        for k in first...i {
            let f = frames[k]
            if f.disposal == 3, k < i { before = out }
            draw(f, data, &out)
            if k == i { break }
            if f.disposal == 3 { out = before } else if f.disposal == 2 {
                for y in f.y..<max(f.y, min(f.y &+ f.height, height)) { for x in f.x &* 4..<max(f.x &* 4, min(f.x &+ f.width, width) &* 4) { out[y &* width &* 4 &+ x] = 0 } }
            }
        }
        return Bitmap(width: width, height: height, pixels: out)
    }

    private func draw(_ f: Frame, _ data: Span<UInt8>, _ out: inout [UInt8]) {
        let b = ByteView(data), clear = 1 &<< f.codeSize
        guard 2...11 ~= f.codeSize, f.width > 0, f.height > 0 else { return }
        var colors = [SIMD4<UInt8>](repeating: SIMD4(0, 0, 0, 255), count: 4096)
        for i in 0..<f.colors { colors[i] = SIMD4(UInt8(b.u8(f.table &+ i &* 3)), UInt8(b.u8(f.table &+ i &* 3 &+ 1)), UInt8(b.u8(f.table &+ i &* 3 &+ 2)), 255) }
        var to = out.mutableSpan
        let width = width, height = height
        var x = 0, y = 0, pass = 0
        /// `false` when there is no more room.
        @inline(__always) func put(_ v: UInt8, _ to: inout MutableSpan<UInt8>) -> Bool {
            let px = f.x &+ x, py = f.y &+ y
            if Int(v) != f.transparent, px < width, py < height {
                let o = (py &* width &+ px) &* 4, c = colors[Int(v)]
                to[o] = c.x; to[o &+ 1] = c.y; to[o &+ 2] = c.z; to[o &+ 3] = 255
            }
            x &+= 1
            if x < f.width { return true }
            x = 0
            if !f.isInterlaced { y &+= 1; return y < f.height }
            y &+= pass == 0 ? 8 : 16 &>> pass
            while y >= f.height { pass &+= 1; if pass > 3 { return false }; y = 8 &>> pass }
            return true
        }
        // Every string is another one and one more number.
        var before = [Int16](repeating: 0, count: 4096), last = [UInt8](repeating: 0, count: 4096), stack = [UInt8](repeating: 0, count: 4097)
        for i in 0..<min(clear, 256) { last[i] = UInt8(i) }
        var next = clear &+ 2, size = f.codeSize &+ 1, bits: UInt32 = 0, have = 0, at = f.data, left = 0, old = -1, first: UInt8 = 0
        while true {
            while have < size {
                if left == 0 { left = b.u8(at); at &+= 1; if left == 0 { return } }
                guard at < b.count else { return }
                bits |= UInt32(b.u8(at)) &<< UInt32(have); at &+= 1; left &-= 1; have &+= 8
            }
            let code = Int(bits) & (1 &<< size &- 1)
            bits &>>= UInt32(size); have &-= size
            if code == clear { next = clear &+ 2; size = f.codeSize &+ 1; old = -1; continue }
            if code == clear &+ 1 || code > next || old < 0 && code >= clear { return }
            var c = code, n = 0
            // The string that this one is about to define: the last one, and its own first number.
            if code == next { stack[0] = first; n = 1; c = old }
            while c >= clear { stack[n] = last[c]; n &+= 1; c = Int(before[c]) }
            first = UInt8(truncatingIfNeeded: c); stack[n] = first; n &+= 1
            while n > 0 { n &-= 1; if !put(stack[n], &to) { return } }
            if old >= 0, next < 4096 {
                before[next] = Int16(old); last[next] = first; next &+= 1
                if next == 1 &<< size, size < 12 { size &+= 1 }
            }
            old = code
        }
    }

    // MARK: - Writing

    /// Writes pictures of the same size, each with its own colours and for as long as `delay` of its `info` says.
    /// - Parameter loopCount: How often it starts again, where 0 is for ever, or `nil` to be shown once.
    public static func encode(_ images: [Bitmap], _ infos: [ImageInfo] = [], loopCount: Int? = 0) -> [UInt8] {
        guard let first = images.first else { return [] }
        var out = ByteWriter(isLittle: true)
        out.bytes = Array("GIF89a".utf8)
        out.u16(first.width); out.u16(first.height); out.bytes += [0x70, 0, 0]
        if images.count > 1, let loopCount { out.bytes += [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 1]; out.u16(loopCount); out.u8(0) }
        for (i, image) in images.enumerated() {
            let (table, numbers, transparent) = Palette.fit(image)
            var bits = 1
            while 1 &<< bits < table.count { bits &+= 1 }
            let delay = Int(((i < infos.count ? infos[i].delay : nil) ?? 0) * 100 + 0.5)
            out.bytes += [0x21, 0xF9, 4, transparent == nil ? 4 : 9]
            out.u16(delay); out.bytes += [UInt8(transparent ?? 0), 0, 0x2C]
            out.u16(0); out.u16(0); out.u16(image.width); out.u16(image.height); out.u8(0x80 | bits &- 1)
            for k in 0..<1 &<< bits { let c = k < table.count ? table[k] : .zero; out.bytes += [c.x, c.y, c.z] }
            pack(numbers, max(bits, 2), &out)
        }
        out.u8(0x3B)
        return out.bytes
    }
    private static func pack(_ numbers: [UInt8], _ codeSize: Int, _ out: inout ByteWriter) {
        out.u8(codeSize)
        let clear = 1 &<< codeSize
        // For a string and one more number: the code of both.
        var known = [UInt32](repeating: 0, count: 1 &<< 13), next = clear &+ 2, size = codeSize &+ 1, bits: UInt32 = 0, have = 0, part: [UInt8] = []
        func put(_ code: Int) {
            bits |= UInt32(code) &<< UInt32(have); have &+= size
            while have >= 8 { byte() }
        }
        func byte() {
            part.append(UInt8(truncatingIfNeeded: bits)); bits &>>= 8; have &-= 8
            if part.count == 255 { out.u8(255); out.bytes += part; part.removeAll(keepingCapacity: true) }
        }
        put(clear)
        var code = Int(numbers[0])
        for v in numbers.dropFirst() {
            // 12 bits for the string, 8 for the number, 12 for the code.
            let key = UInt32(code) &<< 8 | UInt32(v)
            var h = Int((key &* 0x9E37_79B1) &>> 19)
            while known[h] != 0, known[h] &>> 12 != key { h = (h &+ 1) & 8191 }
            if known[h] != 0 { code = Int(known[h] & 4095); continue }
            put(code)
            if next < 4096 {
                known[h] = key &<< 12 | UInt32(next)
                if next == 1 &<< size { size &+= 1 }
                next &+= 1
            } else {
                put(clear)
                for i in known.indices { known[i] = 0 }
                next = clear &+ 2; size = codeSize &+ 1
            }
            code = Int(v)
        }
        put(code)
        if next == 1 &<< size, size < 12 { size &+= 1 }
        put(clear &+ 1)
        if have > 0 { have = 8; byte() }
        if !part.isEmpty { out.u8(part.count); out.bytes += part }
        out.u8(0)
    }
}

/// Finds the 256 colours that come closest to a picture.
enum Palette {
    /// Where a colour is when each of its numbers has 32 steps.
    @inline(__always) private static func cell<T: FixedWidthInteger>(_ r: T, _ g: T, _ b: T) -> Int { (Int(r) &>> 3) &<< 10 | (Int(g) &>> 3) &<< 5 | Int(b) &>> 3 }

    static func fit(_ image: Bitmap) -> (colors: [SIMD4<UInt8>], numbers: [UInt8], transparent: Int?) {
        let n = image.width &* image.height, p = image.pixels.span
        var numbers = [UInt8](repeating: 0, count: n), colors: [SIMD4<UInt8>] = [], known: [UInt32: UInt8] = [:], hasClear = false, isExact = true
        // Most drawings have no more than that.
        for i in 0..<n {
            var c = plain(p, i &* 4)
            if c.w < 128 { hasClear = true; continue }
            c.w = 255
            let key = UInt32(c.x) &<< 16 | UInt32(c.y) &<< 8 | UInt32(c.z)
            if let k = known[key] { numbers[i] = k; continue }
            if colors.count == 255 { isExact = false; break }
            numbers[i] = UInt8(colors.count); known[key] = numbers[i]; colors.append(c)
        }
        if !isExact { colors = cut(p, n) }
        let transparent = hasClear || !isExact && image.pixels.indices.contains { $0 & 3 == 3 && image.pixels[$0] < 128 } ? colors.count : nil
        if transparent != nil { colors.append(.zero) }
        if isExact {
            if let t = transparent { for i in 0..<n where p[i &* 4 &+ 3] < 128 { numbers[i] = UInt8(t) } }
            return (colors, numbers, transparent)
        }
        // What a colour is off by goes on to its neighbours that haven't been looked at.
        let w = image.width, list = transparent == nil ? colors : colors.dropLast(1).map { $0 }
        var nearest = [Int16](repeating: -1, count: 1 &<< 15), now = [SIMD4<Int32>](repeating: .zero, count: w &+ 2), next = now
        for y in 0..<image.height {
            swap(&now, &next)
            for i in next.indices { next[i] = .zero }
            for x in 0..<w {
                let i = y &* w &+ x, c = plain(p, i &* 4)
                if c.w < 128 { numbers[i] = UInt8(transparent ?? 0); continue }
                let v = SIMD4<Int32>(truncatingIfNeeded: c) &+ now[x &+ 1] / 16, want = v.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255))
                let key = cell(want.x, want.y, want.z)
                if nearest[key] < 0 {
                    let middle = (want &>> 3) &<< 3 &+ 4
                    var best = Int32.max
                    for (k, q) in list.enumerated() {
                        let d = SIMD4<Int32>(truncatingIfNeeded: q) &- middle, far = d.x &* d.x &* 2 &+ d.y &* d.y &* 4 &+ d.z &* d.z
                        if far < best { best = far; nearest[key] = Int16(k) }
                    }
                }
                let k = Int(nearest[key]), off = want &- SIMD4<Int32>(truncatingIfNeeded: list[k])
                numbers[i] = UInt8(k)
                now[min(x &+ 2, w &+ 1)] &+= off &* 7; next[x] &+= off &* 3; next[x &+ 1] &+= off &* 5; next[min(x &+ 2, w &+ 1)] &+= off
            }
        }
        return (colors, numbers, transparent)
    }

    /// Cuts the room of all colours in two again and again, each time where the most pixels are farthest apart.
    private static func cut(_ p: borrowing Span<UInt8>, _ n: Int) -> [SIMD4<UInt8>] {
        var counts = [Int32](repeating: 0, count: 1 &<< 15), sums = [SIMD3<Int32>](repeating: .zero, count: 1 &<< 15)
        for i in 0..<n {
            let c = plain(p, i &* 4)
            if c.w < 128 { continue }
            let k = cell(c.x, c.y, c.z)
            counts[k] &+= 1; sums[k] &+= SIMD3(Int32(c.x), Int32(c.y), Int32(c.z))
        }
        struct Box { var cells: [Int], count = 0, axis = 0, spread = 0.0 }
        func part(_ cell: Int, _ axis: Int) -> Int { cell &>> (10 &- 5 &* axis) & 31 }
        func box(_ cells: [Int]) -> Box {
            var b = Box(cells: cells)
            var sum = SIMD3<Double>.zero, squares = SIMD3<Double>.zero
            for c in cells { let k = Double(counts[c]), v = SIMD3(Double(part(c, 0)), Double(part(c, 1)), Double(part(c, 2))); b.count &+= Int(counts[c]); sum += v * k; squares += v * v * k }
            let off = squares - sum * sum / Double(max(b.count, 1))
            b.axis = off.x >= off.y && off.x >= off.z ? 0 : off.y >= off.z ? 1 : 2
            b.spread = cells.count > 1 ? off[b.axis] : 0
            return b
        }
        var boxes = [box(counts.indices.filter { counts[$0] > 0 })]
        while boxes.count < 255, let i = boxes.indices.max(by: { boxes[$0].spread < boxes[$1].spread }), boxes[i].spread > 0 {
            let b = boxes[i], sorted = b.cells.sorted { part($0, b.axis) < part($1, b.axis) }
            var seen = 0, at = 0
            while at < sorted.count &- 1, seen &* 2 < b.count { seen &+= Int(counts[sorted[at]]); at &+= 1 }
            boxes[i] = box(Array(sorted[..<at])); boxes.append(box(Array(sorted[at...])))
        }
        return boxes.map { b in
            let s = b.cells.reduce(SIMD3<Int>.zero) { $0 &+ SIMD3<Int>(truncatingIfNeeded: sums[$1]) }, c = max(b.count, 1), v = (s &+ c / 2) / SIMD3(repeating: c)
            return SIMD4(UInt8(v.x), UInt8(v.y), UInt8(v.z), 255)
        }
    }
}
