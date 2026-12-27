// PackedBits/Writing.swift
// What packing has in common in all formats, besides looking for matches.

/// Bits, the lowest ones first.
public struct BitSink {
    /// There is always room for eight bytes more than the `size` that count.
    @usableFromInline var bytes = [UInt8](repeating: 0, count: 64), size = 0
    @usableFromInline var bits: UInt64 = 0
    @usableFromInline var used = 0
    public init() {}
    public var count: Int { size &* 8 &+ used }
    /// - Parameter n: At most 32.
    @inlinable @inline(__always)
    public mutating func put(_ v: Int, _ n: Int) {
        bits |= UInt64(truncatingIfNeeded: v) &<< UInt64(used)
        used &+= n
        if used >= 32 { flush() }
    }
    @usableFromInline mutating func flush() {
        if size &+ 16 > bytes.count { bytes.append(contentsOf: repeatElement(0, count: bytes.count)) }
        let n = used &>> 3, v = bits, at = size
        do { var s = bytes.mutableSpan, m = s.mutableBytes; m.storeBytes(of: v, toByteOffset: at, as: UInt64.self, .littleEndian) }
        size &+= n; used &-= n &* 8
        bits = n == 8 ? 0 : bits &>> UInt64(n &* 8)
    }
    public mutating func align() { used = (used &+ 7) & ~7; flush() }
    public mutating func append(_ s: ArraySlice<UInt8>) { align(); bytes.removeLast(bytes.count &- size); bytes += s; size = bytes.count; bytes.append(contentsOf: repeatElement(0, count: 64)) }
    public func finish() -> [UInt8] { var s = self; s.align(); s.bytes.removeLast(s.bytes.count &- s.size); return s.bytes }
    public func finish(with other: BitSink) -> [UInt8] { finish() + other.finish() }
}

/// A prefix code: how many bits each symbol takes, and which.
public struct PrefixCode {
    public var lengths: [UInt8]
    public internal(set) var bits: [UInt16]

    public init(_ counts: [Int32], limit: Int = 15) {
        let used = counts.indices.filter { counts[$0] > 0 }
        lengths = [UInt8](repeating: 0, count: counts.count); bits = [UInt16](repeating: 0, count: counts.count)
        if used.count < 2 { return }
        // Rare symbols are made more common until no code is too long.
        var least: Int32 = 1
        while true {
            let leaves = used.sorted { (max(counts[$0], least), $0) < (max(counts[$1], least), $1) }, n = leaves.count
            var weight = leaves.map { Int(max(counts[$0], least)) }, parent = [Int](repeating: 0, count: 2 &* n &- 1), a = 0, b = n
            func take() -> Int { if a < n, b >= weight.count || weight[a] <= weight[b] { a &+= 1; return a &- 1 }; b &+= 1; return b &- 1 }
            while weight.count < 2 &* n &- 1 { let x = take(), y = take(); parent[x] = weight.count; parent[y] = weight.count; weight.append(weight[x] &+ weight[y]) }
            var depth = [Int](repeating: 0, count: 2 &* n &- 1)
            for i in stride(from: 2 &* n &- 3, through: 0, by: -1) { depth[i] = depth[parent[i]] &+ 1 }
            if depth[..<n].max()! <= limit { for (i, s) in leaves.enumerated() { lengths[s] = UInt8(depth[i]) }; break }
            least &*= 2
        }
        assign()
    }
    /// The code with these lengths.
    public init(lengths: [UInt8]) { self.lengths = lengths; bits = [UInt16](repeating: 0, count: lengths.count); assign() }
    /// Gives each symbol its bits: the shorter ones and the lower symbols come first.
    private mutating func assign() {
        var next = 0
        for l in 1...16 {
            for s in lengths.indices where Int(lengths[s]) == l { bits[s] = UInt16(truncatingIfNeeded: next).bitReversed(l); next &+= 1 }
            next &<<= 1
        }
    }
    @inlinable @inline(__always) public func put(_ s: Int, _ out: inout BitSink) { out.put(Int(bits[s]), Int(lengths[s])) }
}
extension UInt16 { fileprivate func bitReversed(_ n: Int) -> UInt16 { var v = self, r: UInt16 = 0; for _ in 0..<n { r = r &<< 1 | v & 1; v &>>= 1 }; return r } }
