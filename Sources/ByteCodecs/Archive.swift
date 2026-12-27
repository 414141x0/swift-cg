// ByteCodecs/Archive.swift
// Several files in one, as ZIP has them.

public struct Archive: Sendable {
    public struct Entry: Sendable { public let name: String; public let size: Int; fileprivate let packed: Int, at: Int, method: Int, sum: Int }
    public let entries: [Entry]

    /// Reads what there is, but none of the files yet.
    public init(_ data: Span<UInt8>) throws(CodecError) {
        let b = ByteView(data, isLittle: true)
        // The list stands at the end, with a remark behind it that may be 64 kB long.
        var end = b.count &- 22
        while end >= max(0, b.count &- 65_557), b.u32(end) != 0x0605_4B50 { end &-= 1 }
        guard end >= 0, b.u32(end) == 0x0605_4B50 else { throw .damaged }
        var out: [Entry] = [], at = b.u32(end &+ 16)
        for _ in 0..<b.u16(end &+ 10) {
            guard at &+ 46 <= b.count, b.u32(at) == 0x0201_4B50 else { throw .damaged }
            let n = b.u16(at &+ 28), from = at &+ 46
            guard from &+ n <= b.count else { throw .damaged }
            let name = [UInt8](capacity: n) { o in for i in 0..<n { o.append(data[from &+ i]) } }
            out.append(Entry(name: String(decoding: name, as: UTF8.self), size: b.u32(at &+ 24), packed: b.u32(at &+ 20), at: b.u32(at &+ 42), method: b.u16(at &+ 10), sum: b.u32(at &+ 16)))
            at = from &+ n &+ b.u16(at &+ 30) &+ b.u16(at &+ 32)
        }
        entries = out
    }

    /// Unpacks one of the files.
    /// - Parameter limit: How large it may be, since a small archive can say it holds whatever it likes.
    public func read(_ e: Entry, _ data: Span<UInt8>, limit: Int = 1 << 30) throws(CodecError) -> [UInt8] {
        let b = ByteView(data, isLittle: true), from = e.at &+ 30 &+ b.u16(e.at &+ 26) &+ b.u16(e.at &+ 28)
        guard b.u32(e.at) == 0x0403_4B50, from &+ e.packed <= b.count, e.size <= limit else { throw .damaged }
        var out: [UInt8] = []
        switch e.method {
        case 0: out = [UInt8](capacity: e.packed) { o in for i in from..<from &+ e.packed { o.append(data[i]) } }
        case 8: out = try Inflate.raw(data.extracting(from..<from &+ e.packed), expecting: e.size)
        default: throw .unsupported
        }
        guard out.count == e.size, Int(Checksum.crc32(out.span)) == e.sum else { throw .damaged }
        return out
    }
}
