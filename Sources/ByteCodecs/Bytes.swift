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
    /// Whatever doesn't fit is as large as can be.
    @inlinable @inline(__always) public func u64(_ at: Int) -> Int {
        at >= 0 && at <= count &- 8 ? Int(clamping: raw.load(fromByteOffset: at, as: UInt64.self, isLittle ? .littleEndian : .bigEndian)) : 0
    }
    /// How many of `n` entries of `size` bytes, the first of them at `at`, there really are.
    @inlinable public func fit(_ n: Int, _ at: Int, _ size: Int) -> Int { at < 0 ? 0 : max(0, min(n, (count &- at) / size)) }
}

/// Tells whether bytes are still the same.
public enum Checksum {
    /// What each value of a byte does to the sum, when so many bytes follow it: 0, then 1, up to 7.
    private static let table: [UInt32] = {
        var t = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c &>> 1 ^ (c & 1 == 0 ? 0 : 0xEDB8_8320) } }
        for i in 256..<2048 { t.append(t[i - 256] &>> 8 ^ t[Int(t[i - 256] & 255)]) }
        return t
    }()
    /// As PNG and gzip have it. Go on from the sum of what came before with `after`.
    public static func crc32(_ data: Span<UInt8>, after sum: UInt32 = 0) -> UInt32 {
        let all = table, table = all.span, bytes = data.bytes
        var c = ~sum, i = 0
        while i &+ 8 <= data.count {
            let v = bytes.load(fromByteOffset: i, as: UInt64.self, .littleEndian) ^ UInt64(c)
            @inline(__always) func part(_ k: Int) -> UInt32 { table[(7 &- k) &* 256 &+ Int(truncatingIfNeeded: v &>> UInt64(k &* 8) & 255)] }
            c = part(0) ^ part(1) ^ part(2) ^ part(3) ^ part(4) ^ part(5) ^ part(6) ^ part(7)
            i &+= 8
        }
        while i < data.count { c = c &>> 8 ^ table[Int((c ^ UInt32(data[i])) & 255)]; i &+= 1 }
        return ~c
    }
    /// As zlib has it.
    public static func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0, i = 0
        let bytes = data.span.bytes
        // Eight sums side by side, for as long as they fit.
        while i &+ 128 <= data.count {
            var ones = SIMD8<UInt16>.zero, sums = ones
            for k in 0..<16 {
                let v = bytes.load(fromByteOffset: i &+ k &* 8, as: SIMD8<UInt8>.self)
                sums &+= ones
                ones &+= SIMD8<UInt16>(UInt16(v[0]), UInt16(v[1]), UInt16(v[2]), UInt16(v[3]), UInt16(v[4]), UInt16(v[5]), UInt16(v[6]), UInt16(v[7]))
            }
            b &+= a &* 128
            for k in 0..<8 { a &+= UInt32(ones[k]); b &+= UInt32(sums[k]) &* 8 &+ UInt32(ones[k]) &* UInt32(8 &- k) }
            a %= 65521; b %= 65521
            i &+= 128
        }
        while i < data.count { a &+= UInt32(data[i]); b &+= a; i &+= 1 }
        return (b % 65521) &<< 16 | a % 65521
    }
    /// The sum of one text and then another with `count` bytes, from the sums of both.
    public static func adler32(_ first: UInt32, then second: UInt32, count: Int) -> UInt32 {
        let m = 65521, a = Int(first & 0xFFFF), c = Int(second & 0xFFFF)
        return UInt32((Int(first &>> 16) + Int(second &>> 16) + count % m * (a + m - 1)) % m) &<< 16 | UInt32((a + c + m - 1) % m)
    }
}
