// ImageCodecs/JPEGBits.swift
// The bits of a JPEG picture, and what they stand for.

import ByteCodecs

extension JPEG {
    /// A Huffman code.
    struct Huffman: Sendable {
        static let width = 10, wide = 12
        /// For the next ten bits: how many of them the code takes and what it stands for (<< 8), or 0 if it is longer.
        private(set) var short = [UInt16](repeating: 0, count: 1 << Huffman.width)
        /// For the next twelve bits, the same with the number that follows, or 0 if both together are longer: how many bits they take, how many
        /// zeros come before the number (<< 8), and the number (<< 16). The end of a block is so many zeros that it is over.
        private(set) var numbers = [Int32](repeating: 0, count: 1 << Huffman.wide)
        private(set) var values: [UInt8] = []
        /// By length: the first code that is too large, moved to 16 bits, and what to add for its place among the values.
        private(set) var limit = InlineArray<18, Int32>(repeating: 0), shift = InlineArray<17, Int32>(repeating: 0)

        init() {}
        init?(_ data: Span<UInt8>, at: Int, end: Int) {
            guard at &+ 16 <= end else { return nil }
            var code: Int32 = 0, count: Int32 = 0
            for n in 1...16 {
                let these = Int32(data[at &+ n &- 1])
                shift[n] = count &- code
                if n <= Self.width {
                    for i in 0..<these where at &+ 16 &+ Int(count &+ i) < end {
                        let v = UInt16(data[at &+ 16 &+ Int(count &+ i)]), first = Int((code &+ i) &<< Int32(Self.width &- n))
                        guard first &+ 1 &<< (Self.width &- n) <= short.count else { return nil }
                        for k in first..<first &+ 1 &<< (Self.width &- n) { short[k] = v &<< 8 | UInt16(n) }
                    }
                }
                code &+= these; count &+= these
                if code > 1 &<< Int32(n) { return nil }
                limit[n] = code &<< Int32(16 &- n)
                code &<<= 1
            }
            guard at &+ 16 &+ Int(count) <= end else { return nil }
            limit[17] = .max
            for i in 0..<Int(count) { values.append(data[at &+ 16 &+ i]) }
            for k in numbers.indices {
                let e = Int32(short[k &>> (Self.wide &- Self.width)])
                var s = e == 0 ? Int32(truncatingIfNeeded: long(UInt64(k) &<< UInt64(64 &- Self.wide))) : e
                if s & 0xFF > Self.wide { continue }
                let n = s & 0xFF
                s &>>= 8
                let run = s &>> 4, size = s & 15
                if size == 0 { numbers[k] = (run == 15 ? 15 : 64) &<< 8 | n; continue }
                guard n &+ size <= Int32(Self.wide) else { continue }
                var v = (Int32(k) &>> (Int32(Self.wide) &- n &- size)) & (1 &<< size &- 1)
                if v < 1 &<< (size &- 1) { v = v &- 1 &<< size &+ 1 }
                numbers[k] = v &<< 16 | run &<< 8 | (n &+ size)
            }
        }

        /// A code that is longer than the table is wide: how many bits it takes, and what it stands for (<< 8).
        @inline(never) func long(_ bits: UInt64) -> Int {
            let next = Int32(truncatingIfNeeded: bits &>> 48)
            var n = Self.width &+ 1
            while n < 17, next >= limit[n] { n &+= 1 }
            guard n < 17 else { return 16 }
            let i = Int(next &>> Int32(16 &- n) &+ shift[n])
            return n | (i >= 0 && i < values.count ? Int(values[i]) &<< 8 : 0)
        }
    }

    /// A place in a scan, from where one can go on.
    struct Mark: Sendable, BitwiseCopyable {
        var at: Int, bits: UInt64 = 0, count = 0
        /// The last average of each component.
        var last = InlineArray<4, Int32>(repeating: 0)
        /// How many units there are until the numbers start anew.
        var left = -1

        init(at: Int) { self.at = at }
        /// How many bits of the file have been used. Whoever comes to the same place gets the same number.
        func position(_ data: Span<UInt8>) -> Int {
            var p = at
            for _ in 0..<count &>> 3 { p &-= p > 1 && p <= data.count && data[p &- 1] == 0 && data[p &- 2] == 0xFF ? 2 : 1 }
            return p &* 8 &- count & 7
        }
    }

    /// Reads bits, the highest of each byte first. Behind the end, and behind a marker, there are only zeros.
    struct Bits: BitwiseCopyable, ~Escapable {
        private let data: RawSpan
        private(set) var at: Int
        private(set) var bits: UInt64 = 0, count = 0
        @_lifetime(copy data)
        init(_ data: Span<UInt8>, at: Int) { self.data = data.bytes; self.at = at }
        @_lifetime(copy data)
        init(_ data: Span<UInt8>, _ m: Mark) { self.data = data.bytes; at = m.at; bits = m.bits; count = m.count }

        /// Makes sure that there are at least 48 bits.
        @inline(__always) @_lifetime(self: copy self)
        mutating func fill() {
            if at &+ 8 <= data.byteCount {
                let v = data.load(fromByteOffset: at, as: UInt64.self, .bigEndian)
                // Without a byte of ones, which may be a marker, all eight can be taken at once.
                if (v & 0x7F7F_7F7F_7F7F_7F7F &+ 0x0101_0101_0101_0101) & v & 0x8080_8080_8080_8080 == 0 {
                    let n = (64 &- count) &>> 3
                    // What there is of the byte after these comes again, and is the same.
                    bits |= v &>> UInt64(count)
                    at &+= n; count &+= n &* 8
                    return
                }
            }
            (at, bits, count) = Self.slowly(data, at, bits, count)
        }
        // This and `long` take and give numbers, so that nothing has to be in memory for them.
        @inline(never)
        private static func slowly(_ data: RawSpan, _ from: Int, _ old: UInt64, _ n: Int) -> (Int, UInt64, Int) {
            var at = from, bits = old, count = n
            while count <= 48 {
                var v: UInt64 = 0
                if at < data.byteCount {
                    v = UInt64(data.load(fromByteOffset: at, as: UInt8.self))
                    if v == 0xFF {
                        if at &+ 1 < data.byteCount, data.load(fromByteOffset: at &+ 1, as: UInt8.self) == 0 { at &+= 2 } else { v = 0 }
                    } else { at &+= 1 }
                }
                bits |= v &<< UInt64(56 &- count)
                count &+= 8
            }
            return (at, bits, count)
        }
        @inline(__always) @_lifetime(self: copy self)
        mutating func skip(_ n: Int) { bits &<<= UInt64(n); count &-= n }
        /// `n` bits, at most 16.
        @inline(__always) @_lifetime(self: copy self)
        mutating func take(_ n: Int) -> Int32 {
            if n == 0 { return 0 }
            if count < n { fill() }
            let v = Int32(truncatingIfNeeded: bits &>> UInt64(64 &- n))
            skip(n)
            return v
        }
        /// A number whose first bit tells its sign.
        @inline(__always) @_lifetime(self: copy self)
        mutating func number(_ n: Int) -> Int32 {
            let v = take(n)
            return n > 0 && v < 1 &<< Int32(n &- 1) ? v &- (1 &<< Int32(n)) &+ 1 : v
        }
        @inline(__always) @_lifetime(self: copy self)
        mutating func symbol(_ code: borrowing Huffman) -> Int {
            if count < 16 { fill() }
            let s = code.short[Int(truncatingIfNeeded: bits &>> UInt64(64 &- Huffman.width))]
            if s != 0 { skip(Int(s & 0xFF)); return Int(s &>> 8) }
            let e = code.long(bits)
            skip(e & 0xFF)
            return e &>> 8
        }
        /// Goes on after the next restart marker, if there is one.
        @_lifetime(self: copy self)
        mutating func restart() {
            bits = 0; count = 0
            let b = ByteView(data)
            while at &+ 1 < data.byteCount {
                if b.u8(at) == 0xFF, b.u8(at &+ 1) != 0, b.u8(at &+ 1) != 0xFF {
                    if b.u8(at &+ 1) & 0xF8 == 0xD0 { at &+= 2 }
                    return
                }
                at &+= 1
            }
        }

        /// Reads the numbers of a block. Returns how far they go.
        @inline(__always) @_lifetime(self: copy self)
        mutating func block(_ out: inout MutableSpan<Int16>, _ dc: borrowing Huffman, _ ac: borrowing Huffman, _ last: inout Int32, isKept: Bool) -> Int {
            // A copy, which stays in registers.
            var bits = self
            defer { at = bits.at; self.bits = bits.bits; count = bits.count }
            last &+= bits.number(min(bits.symbol(dc), 16))
            if isKept || out.count > 0 { out[0] = Int16(truncatingIfNeeded: last) }
            let numbers = ac.numbers.span
            var k = 1, end = 1
            block: while k < 64 {
                if bits.count < 48 { bits.fill() }
                // Three looks take 36 bits at the most, so that there is always enough for them.
                for _ in 0..<3 {
                    let e = numbers[Int(truncatingIfNeeded: bits.bits &>> UInt64(64 &- Huffman.wide))]
                    if e == 0 {
                        // A long code, or a large number.
                        let s = bits.symbol(ac), size = s & 15
                        if size == 0 { if s &>> 4 == 15 { k &+= 16; continue block } else { break block } }
                        k &+= s &>> 4
                        let v = bits.number(size)
                        if isKept { out[Int(JPEG.order[min(k, 79)])] = Int16(truncatingIfNeeded: v) }
                        k &+= 1; end = k
                        continue block
                    }
                    bits.skip(Int(e & 0xFF)); k &+= Int(e &>> 8 & 0xFF)
                    // Where only zeros follow, one more of them does no harm.
                    if isKept { out[Int(JPEG.order[k])] = Int16(truncatingIfNeeded: e &>> 16) }
                    k &+= 1
                    if k >= 64 { break block }
                    end = k
                }
            }
            if k == 64 { end = 64 }
            return end
        }
    }
}
