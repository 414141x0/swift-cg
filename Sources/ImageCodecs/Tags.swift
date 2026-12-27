// ImageCodecs/Tags.swift
// The directories of TIFF files, which Exif has in other files, too.

import ByteCodecs

/// Something that a camera or a program has written down about a picture.
public struct ImageTag: Sendable, Equatable {
    /// Where it stands, since numbers mean different things there.
    public enum Group: UInt8, Sendable { case image, exif, gps }
    public enum Value: Sendable, Equatable { case numbers([Double]), text(String), bytes([UInt8]) }
    public var group: Group, number: Int, value: Value
    public init(_ group: Group, _ number: Int, _ value: Value) { self.group = group; self.number = number; self.value = value }
}
extension [ImageTag] {
    public subscript(_ g: ImageTag.Group, _ n: Int) -> ImageTag.Value? { first { $0.group == g && $0.number == n }?.value }
    func number(_ g: ImageTag.Group, _ n: Int) -> Double? { if case .numbers(let v)? = self[g, n] { v.first } else { nil } }
}

/// One directory: numbers of fields, and where their values are.
struct Directory {
    private(set) var fields: [(tag: Int, kind: Int, count: Int, at: Int)] = []
    /// Where the next one is, or 0.
    private(set) var next = 0

    /// - Parameter isBig: Whether numbers of places have 64 bits, for files of more than four gigabytes.
    init(_ b: borrowing ByteView, at start: Int, isBig: Bool = false) {
        guard start > 0, start < b.count else { return }
        if isBig {
            let n = b.fit(b.u64(start), start &+ 8, 20)
            for i in 0..<n {
                let at = start &+ 8 &+ i &* 20, kind = b.u16(at &+ 2), n = b.u64(at &+ 4)
                guard let size = Self.size(kind), n <= b.count else { continue }
                let from = n &* size <= 8 ? at &+ 12 : b.u64(at &+ 12)
                fields.append((b.u16(at), kind, b.fit(n, from, size), from))
            }
            next = b.u64(start &+ 8 &+ n &* 20)
            return
        }
        for i in 0..<b.fit(b.u16(start), start &+ 2, 12) {
            let at = start &+ 2 &+ i &* 12, kind = b.u16(at &+ 2), n = b.u32(at &+ 4)
            guard let size = Self.size(kind), n <= b.count else { continue }
            let from = n &* size <= 4 ? at &+ 8 : b.u32(at &+ 8)
            fields.append((b.u16(at), kind, b.fit(n, from, size), from))
        }
        next = b.u32(start &+ 2 &+ b.u16(start) &* 12)
    }
    private static func size(_ kind: Int) -> Int? {
        switch kind { case 1, 2, 6, 7: 1; case 3, 8: 2; case 4, 9, 11, 13: 4; case 5, 10, 12, 16, 17, 18: 8; default: nil }
    }
    func integers(_ tag: Int, _ b: borrowing ByteView) -> [Int] {
        guard let f = fields.first(where: { $0.tag == tag }) else { return [] }
        var out: [Int] = []
        out.reserveCapacity(f.count)
        for k in 0..<f.count {
            switch f.kind { case 1, 7: out.append(b.u8(f.at &+ k)); case 3: out.append(b.u16(f.at &+ k &* 2)); case 4, 13: out.append(b.u32(f.at &+ k &* 4)); case 16, 18: out.append(b.u64(f.at &+ k &* 8)); default: return [] }
        }
        return out
    }
    func bytes(_ tag: Int, _ b: borrowing ByteView) -> [UInt8]? {
        guard let f = fields.first(where: { $0.tag == tag }), f.kind == 1 || f.kind == 7, f.count > 0 else { return nil }
        var out: [UInt8] = []
        for k in 0..<f.count { out.append(UInt8(b.u8(f.at &+ k))) }
        return out
    }
    /// All that is small enough to be about the picture, and not a part of it.
    func tags(_ group: ImageTag.Group, _ b: borrowing ByteView) -> [ImageTag] {
        var out: [ImageTag] = []
        for f in fields where f.count > 0 && f.count <= 1 << 16 {
            if group == .image, [273, 279, 320, 324, 325, 347, 34665, 34853, 34675].contains(f.tag) { continue }
            func signed(_ v: Int) -> Double { Double(Int32(truncatingIfNeeded: v)) }
            func ratio(_ a: Double, _ b: Double) -> Double { b == 0 ? 0 : a / b }
            var numbers: [Double] = [], raw: [UInt8] = []
            for k in 0..<f.count {
                switch f.kind {
                case 2, 7: raw.append(UInt8(b.u8(f.at &+ k)))
                case 1: numbers.append(Double(b.u8(f.at &+ k)))
                case 3: numbers.append(Double(b.u16(f.at &+ k &* 2)))
                case 4, 13: numbers.append(Double(b.u32(f.at &+ k &* 4)))
                case 5: numbers.append(ratio(Double(b.u32(f.at &+ k &* 8)), Double(b.u32(f.at &+ k &* 8 &+ 4))))
                case 6: numbers.append(Double(Int8(truncatingIfNeeded: b.u8(f.at &+ k))))
                case 8: numbers.append(Double(Int16(truncatingIfNeeded: b.u16(f.at &+ k &* 2))))
                case 9: numbers.append(signed(b.u32(f.at &+ k &* 4)))
                case 10: numbers.append(ratio(signed(b.u32(f.at &+ k &* 8)), signed(b.u32(f.at &+ k &* 8 &+ 4))))
                case 16, 17, 18: numbers.append(Double(b.u64(f.at &+ k &* 8)))
                case 11: numbers.append(Double(Float(bitPattern: UInt32(b.u32(f.at &+ k &* 4)))))
                default:
                    let a = UInt64(b.u32(f.at &+ k &* 8)), c = UInt64(b.u32(f.at &+ k &* 8 &+ 4))
                    numbers.append(Double(bitPattern: b.isLittle ? c &<< 32 | a : a &<< 32 | c))
                }
            }
            if f.kind == 2 { out.append(ImageTag(group, f.tag, .text(String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)))) }
            else { out.append(ImageTag(group, f.tag, f.kind == 7 ? .bytes(raw) : .numbers(numbers))) }
        }
        return out
    }
}

/// What starts with a TIFF header, as a file or within another one.
enum Exif {
    static func view(_ data: Span<UInt8>) -> Bool? {
        let b = ByteView(data)
        return data.count < 8 ? nil : b.u32(0) == 0x4949_2A00 ? true : b.u32(0) == 0x4D4D_002A ? false : nil
    }
    static func read(_ data: Span<UInt8>, into info: inout ImageInfo) {
        guard let isLittle = view(data) else { return }
        let b = ByteView(data, isLittle: isLittle)
        read(Directory(b, at: b.u32(4)), b, into: &info)
    }
    static func read(_ d: Directory, _ b: borrowing ByteView, into info: inout ImageInfo) {
        info.tags += d.tags(.image, b)
        if let at = d.integers(34665, b).first { info.tags += Directory(b, at: at).tags(.exif, b) }
        if let at = d.integers(34853, b).first { info.tags += Directory(b, at: at).tags(.gps, b) }
        if let o = info.tags.number(.image, 274), 1...8 ~= o { info.orientation = Int(o) }
        if info.density == nil, let x = info.tags.number(.image, 282), x > 0 {
            let k = info.tags.number(.image, 296) == 3 ? 2.54 : 1
            info.density = SIMD2(x, info.tags.number(.image, 283) ?? x) * k
        }
    }

    /// The other way around: one directory for the picture, and those for the camera and the place.
    static func write(_ tags: [ImageTag], orientation: Int) -> [UInt8] {
        var main = tags.filter { $0.group == .image && ![254, 256, 257, 258, 259, 262, 274, 277, 278, 282, 283, 284, 296, 317, 322, 323, 338].contains($0.number) }
        main.append(ImageTag(.image, 274, .numbers([Double(orientation)])))
        let camera = tags.filter { $0.group == .exif && $0.number != 40965 }, place = tags.filter { $0.group == .gps }
        var w = ByteWriter()
        w.u32(0x4D4D_002A); w.u32(8)
        // The places of the other two are known when the first one is as long as it will be.
        for (n, list) in [(34665, camera), (34853, place)] where !list.isEmpty { main.append(ImageTag(.image, n, .numbers([Double(1 << 20)]))) }
        let start = 8, first = directory(main, at: start, [:])
        let second = camera.isEmpty ? [] : directory(camera, at: start + first.count, [:]), third = place.isEmpty ? [] : directory(place, at: start + first.count + second.count, [:])
        return w.bytes + directory(main, at: start, [34665: start + first.count, 34853: start + first.count + second.count]) + second + third
    }
    private static func directory(_ tags: [ImageTag], at start: Int, _ places: [Int: Int]) -> [UInt8] {
        var w = ByteWriter(), more = ByteWriter()
        let tags = tags.sorted { $0.number < $1.number }, behind = start + 2 + tags.count * 12 + 4
        w.u16(tags.count)
        for t in tags {
            var v = ByteWriter(), kind: Int, count: Int
            switch t.value {
            case .text(let s): kind = 2; v.bytes = Array(s.utf8) + [0]; count = v.count
            case .bytes(let b): kind = 7; v.bytes = b; count = b.count
            case .numbers(let n):
                count = n.count
                if let at = places[t.number], t.group == .image { kind = 4; v.u32(at) }
                else if t.group == .gps, t.number == 0 || t.number == 5 { kind = 1; for x in n { v.u8(Int(x)) } }
                else if n.allSatisfy({ $0 == $0.rounded() && 0..<65536 ~= $0 }) && !(t.group == .gps) { kind = 3; for x in n { v.u16(Int(x)) } }
                else if n.allSatisfy({ $0 == $0.rounded() && 0..<4294967296 ~= $0 }) && !(t.group == .gps) { kind = 4; for x in n { v.u32(Int(x)) } }
                else { kind = n.contains { $0 < 0 } ? 10 : 5; for x in n { let (a, b) = fraction(x); v.u32(a); v.u32(b) } }
            }
            w.u16(t.number); w.u16(kind); w.u32(count)
            if v.count <= 4 { w.bytes += v.bytes; for _ in v.count..<4 { w.u8(0) } }
            else { w.u32(behind + more.count); more.bytes += v.bytes; if v.count & 1 == 1 { more.u8(0) } }
        }
        w.u32(0)
        return w.bytes + more.bytes
    }
    /// The simplest one that is as good as equal.
    static func fraction(_ x: Double) -> (Int, Int) {
        guard x.isFinite, x.magnitude < 2e9 else { return (0, 1) }
        var a = (0.0, 1.0), b = (1.0, 0.0), v = x
        for _ in 0..<24 {
            let whole = v.rounded(.down), n = whole * b.0 + a.0, d = whole * b.1 + a.1
            if n.magnitude > 2e9 || d > 2e9 { break }
            a = b; b = (n, d)
            if (n / d - x).magnitude <= x.magnitude * 1e-12 || v == whole { break }
            v = 1 / (v - whole)
        }
        return (Int(b.0), Int(b.1))
    }
}
