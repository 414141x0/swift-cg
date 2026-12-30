// ByteCodecs/Inflate.swift

import PackedBits

/// Deflate (RFC 1951) and the two wrappers it comes in: zlib (RFC 1950) and gzip (RFC 1952).
public enum Inflate {
    package static let order: InlineArray<19, Int> = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    public static func zlib(_ input: Span<UInt8>, expecting size: Int = 0) throws(CodecError) -> [UInt8] {
        let b = ByteView(input), header = b.u16(0)
        guard input.count >= 6, header &>> 8 & 15 == 8, header % 31 == 0 else { throw .damaged }
        return try raw(input.extracting((header & 0x20 == 0 ? 2 : 6)...), expecting: size)
    }

    public static func gzip(_ input: Span<UInt8>) throws(CodecError) -> [UInt8] {
        let b = ByteView(input), flags = b.u8(3)
        var p = 10
        if flags & 4 != 0 { p &+= 2 &+ b.u8(10) &+ b.u8(11) &<< 8 }
        for bit in [8, 16] where flags & bit != 0 { while b.u8(p) != 0 { p &+= 1 }; p &+= 1 }
        if flags & 2 != 0 { p &+= 2 }
        guard b.u16(0) == 0x1F8B, p < input.count else { throw .damaged }
        return try raw(input.extracting(p...))
    }

    /// `size` is how much is expected to come out, if that is known.
    public static func raw(_ input: Span<UInt8>, expecting size: Int = 0) throws(CodecError) -> [UInt8] {
        // Nothing gets more than 1032 times as large.
        var out = [UInt8](repeating: 0, count: max(4096, min(size, input.count &* 1032)) &+ InflateStream.room), n = 0
        var stream = InflateStream(input.bytes)
        while true {
            var span = out.mutableSpan, place = span.mutableBytes
            if try stream.read(into: &place, at: &n) { break }
            out.append(contentsOf: repeatElement(0, count: out.count))
        }
        out.removeLast(out.count &- n)
        return out
    }
}

/// Persistent streaming RFC 1950 (zlib) and RFC 1951 (raw DEFLATE) decompressor supporting
/// `Z_SYNC_FLUSH` (`00 00 FF FF`) frame boundaries across a retained 32 KiB sliding dictionary.
///
/// Designed for continuous transport streams such as Discord Gateway `compress=zlib-stream`
/// and RFC 7692 WebSocket `permessage-deflate`, with zero external dependencies and 16-byte
/// SIMD back-reference copying.
public struct ZlibStream: ~Copyable, Sendable {
    private static let windowSize = 32_768
    private var history: [UInt8]
    private var pending: [UInt8]
    private var headerParsed: Bool
    private let isRaw: Bool

    /// Creates a new persistent decompressor.
    ///
    /// - Parameter raw: Pass `false` (default) for zlib-wrapped streams (RFC 1950, 2-byte header),
    ///   or `true` for raw DEFLATE streams (RFC 1951 / RFC 7692 `permessage-deflate`).
    public init(raw: Bool = false) {
        self.history = []
        self.history.reserveCapacity(Self.windowSize)
        self.pending = []
        self.pending.reserveCapacity(8192)
        self.isRaw = raw
        self.headerParsed = raw
    }

    /// Resets the sliding dictionary and framing state for a fresh transport connection.
    public mutating func reset() {
        history.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        headerParsed = isRaw
    }

    /// `true` when the accumulated compressed buffer ends with the 4-byte `Z_SYNC_FLUSH` trailer (`00 00 FF FF`).
    public var hasSyncFlushSuffix: Bool {
        let c = pending.count
        return c >= 4
            && pending[c &- 4] == 0x00
            && pending[c &- 3] == 0x00
            && pending[c &- 2] == 0xFF
            && pending[c &- 1] == 0xFF
    }

    /// Appends compressed wire bytes into the pending input buffer without decompressing yet.
    public mutating func append(_ chunk: borrowing Span<UInt8>) {
        guard !chunk.isEmpty else { return }
        pending.reserveCapacity(pending.count &+ chunk.count)
        for i in 0..<chunk.count { pending.append(chunk[i]) }
    }

    /// Appends `chunk` and immediately decompresses if a `Z_SYNC_FLUSH` (`00 00 FF FF`) boundary
    /// is complete; otherwise returns `nil` while waiting for continuation frames.
    public mutating func decompress(_ chunk: borrowing Span<UInt8>) throws(CodecError) -> [UInt8]? {
        append(chunk)
        guard hasSyncFlushSuffix else { return nil }
        return try inflatePending()
    }

    /// Decompresses all currently buffered bytes up to a byte-aligned `Z_SYNC_FLUSH` or final block boundary,
    /// updates the persistent 32 KiB sliding dictionary, and clears the pending input buffer.
    public mutating func inflatePending() throws(CodecError) -> [UInt8] {
        guard !pending.isEmpty else { return [] }
        var start = 0
        if !headerParsed {
            guard pending.count >= 2 else { throw .damaged }
            let header = (Int(pending[0]) &<< 8) | Int(pending[1])
            guard (header &>> 8) & 15 == 8, header % 31 == 0 else { throw .damaged }
            start = (header & 0x20 == 0) ? 2 : 6
            guard start <= pending.count else { throw .damaged }
            headerParsed = true
        }

        let prefixLen = history.count
        let initialFree = max(4096, (pending.count &- start) &* 4) &+ InflateStream.room
        var work = [UInt8](repeating: 0, count: prefixLen &+ initialFree)
        for i in 0..<prefixLen { work[i] = history[i] }

        var n = prefixLen
        do {
            let src = pending.span.extracting(start...)
            var stream = InflateStream(src.bytes)
            while true {
                var span = work.mutableSpan
                var place = span.mutableBytes
                if try stream.read(into: &place, at: &n, stopAtInputEnd: true) { break }
                work.append(contentsOf: repeatElement(0, count: max(4096, work.count)))
            }
        }

        let produced = n &- prefixLen
        let result = [UInt8](capacity: produced) { out in
            for i in prefixLen..<n { out.append(work[i]) }
        }

        let keepStart = max(0, n &- Self.windowSize)
        let keepCount = n &- keepStart
        history.removeAll(keepingCapacity: true)
        history.reserveCapacity(keepCount)
        for i in keepStart..<n { history.append(work[i]) }
        pending.removeAll(keepingCapacity: true)
        return result
    }
}

/// Unpacks as much as there is place for, and goes on from there the next time.
package struct InflateStream: ~Copyable, ~Escapable {
    /// How much place there has to be behind what comes out. The last 32 KB that came out have to stay where they are, too.
    package static let room = 290
    private enum State { case between, stored(Int), coded }

    private var bits: BitSource, codes = RepeatCodes(), state = State.between, isLast = false

    @_lifetime(copy bytes)
    package init(_ bytes: RawSpan) { bits = BitSource(bytes) }
    /// With the wrapper of zlib.
    @_lifetime(copy bytes)
    package init(zlib bytes: RawSpan) throws(CodecError) {
        let header = ByteView(bytes).u16(0)
        guard bytes.byteCount >= 6, header &>> 8 & 15 == 8, header % 31 == 0 else { throw .damaged }
        bits = BitSource(bytes, at: header & 0x20 == 0 ? 2 : 6)
    }

    /// Writes from `n` on. Returns true at the end, and false when there is no more place.
    /// When `stopAtInputEnd` is `true`, returns `true` cleanly at a byte-aligned `Z_SYNC_FLUSH` boundary
    /// even when the DEFLATE stream has not yet emitted a `BFINAL=1` block.
    @_lifetime(self: copy self)
    package mutating func read(into out: inout MutableRawSpan, at n: inout Int, stopAtInputEnd: Bool = false) throws(CodecError) -> Bool {
        while true {
            switch state {
            case .between:
                if isLast { return true }
                if stopAtInputEnd && bits.position >= bits.bytes.byteCount { return true }
                isLast = bits.take(1) == 1
                switch bits.take(2) {
                case 0:
                    bits.drop(bits.count & 7)
                    let count = bits.take(16)
                    guard bits.take(16) == count ^ 0xFFFF else { throw .damaged }
                    state = .stored(count)
                case 1: codes.setUsual(); state = .coded
                case 2: try readCodes(); state = .coded
                default: throw .damaged
                }
            case .stored(let left):
                let count = min(left, max(0, out.byteCount &- n &- Self.room))
                guard bits.copy(count, to: &out, at: n) else { throw .damaged }
                n &+= count
                if count < left { state = .stored(left &- count); return false }
                state = .between
            case .coded:
                let isDone = try block(&out, &n)
                guard !bits.isShort else { throw .damaged }
                if !isDone { return false }
                state = .between
            }
        }
    }

    @_lifetime(self: copy self)
    private mutating func readCodes() throws(CodecError) {
        let literals = bits.take(5) &+ 257, all = literals &+ bits.take(5) &+ 1, count = bits.take(4) &+ 4
        var lengths = [UInt8](repeating: 0, count: 19), i = 0, small = PrefixCodes()
        for k in 0..<count { lengths[Inflate.order[k]] = UInt8(bits.take(3)) }
        guard small.add(lengths[...]) else { throw .damaged }
        lengths = [UInt8](repeating: 0, count: all)
        while i < all {
            let s = small.next(0, &bits)
            if 0..<16 ~= s { lengths[i] = UInt8(s); i &+= 1; continue }
            guard s >= 0, s != 16 || i > 0 else { throw .damaged }
            let value = s == 16 ? lengths[i &- 1] : 0, n = s == 16 ? bits.take(2) &+ 3 : s == 17 ? bits.take(3) &+ 3 : bits.take(7) &+ 11
            guard i &+ n <= all else { throw .damaged }
            for _ in 0..<n { lengths[i] = value; i &+= 1 }
        }
        guard codes.set(lengths.span, literals: literals) else { throw .damaged }
    }

    /// Returns false when `out` is full before the block ends.
    @_lifetime(self: copy self)
    private mutating func block(_ out: inout MutableRawSpan, _ n: inout Int) throws(CodecError) -> Bool {
        typealias C = RepeatCodes
        let table = codes.entries.span
        // Copies, which stay in registers.
        var b = bits, at = n
        defer { bits = b; n = at }
        while at &+ Self.room <= out.byteCount {
            // As many as a repeat takes: 15 and 5 for its length, 15 and 13 for its distance.
            if b.count < 48 { b.fill() }
            var e = table[Int(truncatingIfNeeded: b.bits & C.literalMask)]
            if e & C.literals != 0 {
                // Three looks take 33 bits at the most.
                for _ in 0..<2 {
                    out.storeBytes(of: UInt16(truncatingIfNeeded: e &>> 16), toByteOffset: at, as: UInt16.self, .littleEndian)
                    at &+= Int(e &>> 5 & 3); b.drop(Int(e & 31))
                    e = table[Int(truncatingIfNeeded: b.bits & C.literalMask)]
                    if e & C.literals == 0 { break }
                }
                if e & C.literals != 0 {
                    out.storeBytes(of: UInt16(truncatingIfNeeded: e &>> 16), toByteOffset: at, as: UInt16.self, .littleEndian)
                    at &+= Int(e &>> 5 & 3); b.drop(Int(e & 31))
                    continue
                }
                if b.count < 48 { b.fill() }
            }
            if e & C.isSpecial != 0 {
                if e & C.isEnd != 0 { b.drop(Int(e & 31)); return true }
                e = C.long(e, table, b.bits)
                if e & C.literals != 0 { out.storeBytes(of: UInt8(truncatingIfNeeded: e &>> 16), toByteOffset: at, as: UInt8.self); at &+= 1; b.drop(Int(e & 31)); continue }
                if e & C.isEnd != 0 { b.drop(Int(e & 31)); return true }
                if e & C.isSpecial != 0 { throw .damaged }
            }
            let length = C.number(e, b.bits)
            b.drop(Int(e & 31))
            var d = table[C.distances &+ Int(truncatingIfNeeded: b.bits & C.distanceMask)]
            if d & C.isSpecial != 0 {
                d = C.long(d, table, b.bits)
                if d & C.isSpecial != 0 { throw .damaged }
            }
            let distance = C.number(d, b.bits)
            b.drop(Int(d & 31))
            guard distance <= at else { throw .damaged }
            out.repeatBytes(length, from: distance, at: at)
            at &+= length
        }
        return false
    }
}

/// The two codes of a block in one table, made so that most of it takes one look: up to two bytes at once, or all there is to say about a length
/// or a distance.
///
/// The lowest 5 bits of an entry are how many bits it takes, with those of the number that follows the code. Then come: how many bytes it stands
/// for, whether it is something else, how long the code alone is, and in the upper half the bytes or the smallest number.
private struct RepeatCodes {
    static let literals: UInt32 = 0x60, isSpecial: UInt32 = 0x80, isEnd: UInt32 = 0x1000, isLong: UInt32 = 0x2000
    static let literalBits = 11, distanceBits = 9, literalMask: UInt64 = 1 << 11 - 1, distanceMask: UInt64 = 1 << 9 - 1, distances = 1 << 11
    private static let lengths: InlineArray<29, UInt16> = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]

    private(set) var entries = [UInt32](repeating: 0, count: 1 << 11 + 1 << 9)

    /// A length or a distance.
    @inline(__always) static func number(_ e: UInt32, _ bits: UInt64) -> Int {
        Int(e &>> 16) &+ Int(truncatingIfNeeded: (bits & (1 &<< UInt64(e & 31) &- 1)) &>> UInt64(e &>> 8 & 15))
    }
    /// The entry for a code that is longer than the table is wide.
    @inline(never) static func long(_ e: UInt32, _ table: Span<UInt32>, _ bits: UInt64) -> UInt32 {
        if e & isLong == 0 { return e }
        return table[Int(e &>> 16) &+ Int(truncatingIfNeeded: bits &>> UInt64(e & 31) & (1 &<< UInt64(e &>> 8 & 15) &- 1))]
    }

    mutating func setUsual() {
        let lengths = [UInt8](repeating: 8, count: 144) + [UInt8](repeating: 9, count: 112) + [UInt8](repeating: 7, count: 24) + [UInt8](repeating: 8, count: 8) + [UInt8](repeating: 5, count: 32)
        _ = set(lengths.span, literals: 288)
    }

    /// Takes the lengths of all codes. False if there are no such codes.
    mutating func set(_ all: Span<UInt8>, literals n: Int) -> Bool {
        entries.removeLast(entries.count &- (1 << 11 + 1 << 9))
        guard add(all.extracting(..<n), at: 0, width: Self.literalBits, { s in
            if s < 256 { return UInt32(s) &<< 16 | 1 &<< 5 }
            if s == 256 { return Self.isSpecial | Self.isEnd }
            guard s < 286 else { return Self.isSpecial }
            let k = s &- 257
            return UInt32(Self.lengths[k]) &<< 16 | UInt32(k < 8 || k == 28 ? 0 : (k &- 4) &>> 2)
        }), add(all.extracting(n...), at: Self.distances, width: Self.distanceBits, { d in
            // Two steps for every doubling.
            guard d < 30 else { return Self.isSpecial }
            let bits = max(0, d &>> 1 &- 1)
            return UInt32((d < 2 ? d : (2 | d & 1) &<< bits) &+ 1) &<< 16 | UInt32(bits)
        }) else { return false }
        // Two bytes whose codes fit into one look. What is lower in the table is still as it was.
        var t = entries.mutableSpan
        for i in stride(from: 1 << 11 &- 1, through: 0, by: -1) {
            let e = t[i]
            guard e & Self.literals != 0, e & 31 < 10 else { continue }
            let f = t[i &>> Int(e & 31)], n = e & 31 &+ f & 31
            if f & Self.literals != 0, n <= 11 { t[i] = (f & 0x00FF_0000) &<< 8 | e & 0x00FF_0000 | 2 &<< 5 | n }
        }
        return true
    }

    /// `meaning` gives the entry for a symbol, with only the bits that follow counted.
    @inline(__always)
    private mutating func add(_ lengths: Span<UInt8>, at start: Int, width: Int, _ meaning: (Int) -> UInt32) -> Bool {
        var counts = InlineArray<16, Int>(repeating: 0), place = InlineArray<17, Int>(repeating: 0)
        for i in lengths.indices { counts[Int(lengths[i]) & 15] &+= 1 }
        counts[0] = 0
        var code = 0, longest = 0
        for l in 1..<16 {
            code = code &<< 1 &+ counts[l]
            if code > 1 &<< l { return false }
            place[l &+ 1] = place[l] &+ counts[l]
            if counts[l] > 0 { longest = l }
        }
        let isShort = code < 1 &<< 15
        var symbols = InlineArray<320, UInt16>(repeating: 0)
        for i in lengths.indices where lengths[i] > 0 { let l = Int(lengths[i]); symbols[place[l]] = UInt16(truncatingIfNeeded: i); place[l] &+= 1 }
        if isShort { for i in 0..<1 &<< width { entries[start &+ i] = Self.isSpecial } }
        // Codes come highest bit first, unlike everything else. So they are counted up the wrong way round.
        var bits = 0, k = 0, table = -1, under = 0
        for l in 1..<max(longest &+ 1, 1) {
            for left in stride(from: counts[l], to: 0, by: -1) {
                let m = meaning(Int(symbols[k])), extra = m & 31
                k &+= 1
                if l <= width {
                    let e = m &+ UInt32(l) | UInt32(l) &<< 8
                    var i = bits
                    while i < 1 &<< width { entries[start &+ i] = e; i &+= 1 &<< l }
                } else {
                    let low = bits & (1 &<< width &- 1)
                    if low != table {
                        // Another table for all that begins like this, as wide as it has to be.
                        table = low; under = l &- width
                        var space = 1 &<< under &- left
                        while space > 0, under &+ width < longest { under &+= 1; space = space &<< 1 &- counts[under &+ width] }
                        let first = entries.count
                        entries.append(contentsOf: repeatElement(Self.isSpecial, count: 1 &<< under))
                        entries[start &+ low] = Self.isSpecial | Self.isLong | UInt32(first) &<< 16 | UInt32(under) &<< 8 | UInt32(width)
                    }
                    let first = Int(entries[start &+ low] &>> 16)
                    let e = m & ~31 | UInt32(l) &+ extra | UInt32(l) &<< 8
                    var i = bits &>> width
                    while i < 1 &<< under { entries[first &+ i] = e; i &+= 1 &<< (l &- width) }
                }
                // One more, from the other side.
                var bit = 1 &<< (l &- 1)
                while bits & bit != 0 { bits ^= bit; bit &>>= 1 }
                bits |= bit
            }
        }
        return true
    }
}
