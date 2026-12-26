// ByteCodecs/Bytes.swift
// Reading numbers from files that can't be trusted.

public enum CodecError: Error, Hashable, Sendable {
    /// It isn't what it says it is, or a part of it is missing.
    case damaged
    /// It may be right, but it is of a kind that isn't read.
    case unsupported
}

/// Looks at bytes. What is outside of them is 0.
public struct ByteView: ~Escapable, BitwiseCopyable {
    public let raw: RawSpan
    /// Whether the lowest byte of a number comes first.
    public var isLittle: Bool
    @_lifetime(copy raw)
    @inlinable public init(_ raw: RawSpan, isLittle: Bool = false) { self.raw = raw; self.isLittle = isLittle }
    @_lifetime(copy bytes)
    @inlinable public init(_ bytes: Span<UInt8>, isLittle: Bool = false) { self.init(bytes.bytes, isLittle: isLittle) }

    @inlinable public var count: Int { raw.byteCount }
    @inlinable @inline(__always) public func u8(_ at: Int) -> Int { at >= 0 && at < count ? Int(raw.load(fromByteOffset: at, as: UInt8.self)) : 0 }
    @inlinable @inline(__always) public func u16(_ at: Int) -> Int {
        at >= 0 && at <= count &- 2 ? Int(raw.load(fromByteOffset: at, as: UInt16.self, isLittle ? .littleEndian : .bigEndian)) : 0
    }
    @inlinable @inline(__always) public func u32(_ at: Int) -> Int {
        at >= 0 && at <= count &- 4 ? Int(raw.load(fromByteOffset: at, as: UInt32.self, isLittle ? .littleEndian : .bigEndian)) : 0
    }
    /// How many of `n` entries of `size` bytes, the first of them at `at`, there really are.
    @inlinable public func fit(_ n: Int, _ at: Int, _ size: Int) -> Int { at < 0 ? 0 : max(0, min(n, (count &- at) / size)) }
}

/// Tells whether bytes are still the same.
public enum Checksum {
    private static let table: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c &>> 1 ^ (c & 1 == 0 ? 0 : 0xEDB8_8320) } }
    /// As PNG and gzip have it. Go on from the sum of what came before with `after`.
    public static func crc32(_ data: Span<UInt8>, after sum: UInt32 = 0) -> UInt32 {
        let table = table
        var c = ~sum
        for i in data.indices { c = c &>> 8 ^ table[Int((c ^ UInt32(data[i])) & 255)] }
        return ~c
    }
    /// As zlib has it.
    public static func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        // Sums of 5552 bytes are small enough to be reduced only then.
        for i in stride(from: 0, to: data.count, by: 5552) {
            for v in data[i..<min(i &+ 5552, data.count)] { a &+= UInt32(v); b &+= a }
            a %= 65521; b %= 65521
        }
        return b &<< 16 | a
    }
}
