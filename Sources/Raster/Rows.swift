// Raster/Rows.swift
// Rows of pixels put over other rows. All of them have eight bits for red, green, blue and opacity, in this order, with the colours multiplied by the opacity.
//
// Four pixels are eight pairs of values: red with green, and blue with opacity. The two of a pair are worked on apart from each other, so that there is room for products.

import SIMDKit

/// Four pixels, as pairs.
typealias Pixels = SIMD8<UInt16>

extension Pixels {
    @inline(__always) var evens: Pixels { self & 255 }
    @inline(__always) var odds: Pixels { self &>> 8 }
    /// Both products divided by 255, to the nearest.
    @inline(__always) init(evens a: Pixels, odds b: Pixels) {
        let x = a &+ 128, y = b &+ 128
        self = ((x &+ (x &>> 8)) &>> 8) | ((y &+ (y &>> 8)) & 0xFF00)
    }
    /// Every value multiplied by a number for its pixel.
    @inline(__always) func scaled(_ k: Pixels) -> Pixels { Pixels(evens: evens &* k, odds: odds &* k) }
    /// The opacity of each pixel, twice.
    @inline(__always) var opacities: Pixels { let o = odds; return Pixels(o[1], o[1], o[3], o[3], o[5], o[5], o[7], o[7]) }
    /// The first four numbers twice each, and the last four.
    @inline(__always) var lowTwice: Pixels { Pixels(self[0], self[0], self[1], self[1], self[2], self[2], self[3], self[3]) }
    @inline(__always) var highTwice: Pixels { Pixels(self[4], self[4], self[5], self[5], self[6], self[6], self[7], self[7]) }
    @inline(__always) init(_ c: SIMD4<UInt8>) {
        let a = UInt16(c.x) | UInt16(c.y) &<< 8, b = UInt16(c.z) | UInt16(c.w) &<< 8
        self.init(a, b, a, b, a, b, a, b)
    }
}
@inline(__always) func multiplied255(_ a: UInt8, _ b: UInt8) -> UInt8 {
    let t = UInt32(a) &* UInt32(b) &+ 128
    return UInt8(truncatingIfNeeded: (t &+ t &>> 8) &>> 8)
}
@inline(__always) func multiplied255(_ a: SIMD4<UInt8>, _ k: UInt8) -> SIMD4<UInt8> { SIMD4(multiplied255(a.x, k), multiplied255(a.y, k), multiplied255(a.z, k), multiplied255(a.w, k)) }

extension MutableRawSpan {
    @inline(__always) func four(_ at: Int) -> Pixels { bytes.load(fromByteOffset: at, as: Pixels.self) }
    @inline(__always) @_lifetime(self: copy self) mutating func put(_ v: Pixels, _ at: Int) { storeBytes(of: v, toByteOffset: at, as: Pixels.self) }
    @inline(__always) @_lifetime(self: copy self) mutating func put(_ v: SIMD16<UInt8>, _ at: Int) { storeBytes(of: v, toByteOffset: at, as: SIMD16<UInt8>.self) }
    @inline(__always) func one(_ at: Int) -> SIMD4<UInt8> { bytes.load(fromByteOffset: at, as: SIMD4<UInt8>.self) }
    @inline(__always) @_lifetime(self: copy self) mutating func put(_ v: SIMD4<UInt8>, _ at: Int) { storeBytes(of: v, toByteOffset: at, as: SIMD4<UInt8>.self) }
}

/// One colour that goes over whatever is there.
struct SolidRow {
    let color: SIMD4<UInt8>
    private let four: Pixels, evens: Pixels, odds: Pixels
    private let opacity: UInt16
    let isOpaque: Bool

    init(_ c: SIMD4<UInt8>) {
        color = c; four = Pixels(c); evens = four.evens; odds = four.odds
        opacity = UInt16(c.w); isOpaque = c.w == 255
    }

    /// Fully covers `n` pixels.
    @inline(__always) @_lifetime(out: copy out)
    func fill(_ out: inout MutableRawSpan, _ start: Int, _ n: Int) {
        if n <= 0 { return }
        let end = start &+ n &* 4
        var at = start
        if isOpaque {
            if n < 4 { while at < end { out.put(color, at); at &+= 4 }; return }
            let two = SIMD16(lowHalf: four, highHalf: four), eight = SIMD32(lowHalf: two, highHalf: two)
            while at &+ 128 <= end {
                out.storeBytes(of: eight, toByteOffset: at, as: SIMD32<UInt16>.self); out.storeBytes(of: eight, toByteOffset: at &+ 64, as: SIMD32<UInt16>.self)
                at &+= 128
            }
            while at &+ 16 <= end { out.put(four, at); at &+= 16 }
            // The last four overlap with those before them, which changes nothing.
            out.put(four, end &- 16)
            return
        }
        if opacity == 0 { return }
        let rest = Pixels(repeating: 255 &- opacity)
        while at &+ 16 <= end { out.put(four &+ out.four(at).scaled(rest), at); at &+= 16 }
        while at < end { single(&out, at, 255); at &+= 4 }
    }

    /// Covers `n` pixels to the same degree.
    @inline(__always) @_lifetime(out: copy out)
    func fill(_ out: inout MutableRawSpan, _ start: Int, _ n: Int, level: UInt8) {
        if level == 255 { return fill(&out, start, n) }
        if level == 0 || n <= 0 { return }
        SolidRow(multiplied255(color, level)).fill(&out, start, n)
    }

    @inline(__always) @_lifetime(out: copy out)
    private func single(_ out: inout MutableRawSpan, _ at: Int, _ m: UInt8) {
        if m == 0 { return }
        let s = m == 255 ? color : multiplied255(color, m)
        out.put(s &+ multiplied255(out.one(at), 255 &- s.w), at)
    }

    /// Covers eight pixels, all of which must be there.
    @inline(__always) @_lifetime(out: copy out)
    func cover(_ out: inout MutableRawSpan, _ at: Int, _ m: SIMD8<UInt8>) {
        let m = SIMD8<UInt16>(UInt16(m[0]), UInt16(m[1]), UInt16(m[2]), UInt16(m[3]), UInt16(m[4]), UInt16(m[5]), UInt16(m[6]), UInt16(m[7]))
        // What is left of the pixels below. For opaque colours it is what isn't covered.
        let k: Pixels
        if isOpaque { k = 255 &- m } else { let t = m &* opacity &+ 128; k = 255 &- ((t &+ (t &>> 8)) &>> 8) }
        four(&out, at, m.lowTwice, k.lowTwice)
        four(&out, at &+ 16, m.highTwice, k.highTwice)
    }
    @inline(__always) @_lifetime(out: copy out)
    private func four(_ out: inout MutableRawSpan, _ at: Int, _ m: Pixels, _ k: Pixels) {
        let old = out.four(at)
        out.put(Pixels(evens: evens &* m &+ old.evens &* k, odds: odds &* m &+ old.odds &* k), at)
    }
    @inline(__always) @_lifetime(out: copy out)
    func cover(_ out: inout MutableRawSpan, _ at: Int, _ m: SIMD8<UInt8>, first n: Int) { for i in 0..<n { single(&out, at &+ i &* 4, m[i]) } }

    /// Covers rows of whole blocks of eight pixels.
    @_lifetime(out: copy out)
    func cover(_ out: inout MutableRawSpan, _ start: Int, _ stride: Int, _ mask: RawSpan, _ first: Int, _ width: Int, blocks: Int, _ height: Int) {
        for y in 0..<height {
            var i = first &+ y &* width, at = start &+ y &* stride
            for _ in 0..<blocks {
                // Empty blocks aren't skipped: in small masks nobody can guess where they are, and a wrong guess takes longer.
                cover(&out, at, mask.load(fromByteOffset: i, as: SIMD8<UInt8>.self))
                i &+= 8; at &+= 32
            }
        }
    }

    /// Covers a row of pixels as `mask` says.
    @inline(__always) @_lifetime(out: copy out)
    func cover(_ out: inout MutableRawSpan, _ start: Int, _ mask: RawSpan) { cover(&out, start, mask, 0, mask.byteCount) }
    /// Covers `n` pixels as `mask` says from `first` on. It is faster if there are eight more bytes after them.
    @inline(__always) @_lifetime(out: copy out)
    func cover(_ out: inout MutableRawSpan, _ start: Int, _ mask: RawSpan, _ first: Int, _ n: Int) {
        let start = start &- first &* 4, n = first &+ n
        var i = first
        while i &+ 8 <= n {
            let word = mask.load(fromByteOffset: i, as: UInt64.self)
            if word == .max, isOpaque { out.put(four, start &+ i &* 4); out.put(four, start &+ i &* 4 &+ 16) }
            else if word != 0 { cover(&out, start &+ i &* 4, mask.load(fromByteOffset: i, as: SIMD8<UInt8>.self)) }
            i &+= 8
        }
        if i == n { return }
        if i &+ 8 <= mask.byteCount, start &+ i &* 4 &+ 32 <= out.byteCount {
            // Pixels after the end are not covered.
            let word = mask.load(fromByteOffset: i, as: UInt64.self) & ((1 &<< UInt64(truncatingIfNeeded: (n &- i) &* 8)) &- 1)
            if word != 0 { cover(&out, start &+ i &* 4, SIMD8<UInt8>(littleEndian: word)) }
            return
        }
        while i < n { single(&out, start &+ i &* 4, mask.load(fromByteOffset: i, as: UInt8.self)); i &+= 1 }
    }
}

/// Masks multiplied by each other.
@inline(__always) func multiplied255(_ a: SIMD8<UInt8>, _ b: SIMD8<UInt8>) -> SIMD8<UInt8> {
    let t = SIMD8<UInt16>(truncatingIfNeeded: a) &* SIMD8<UInt16>(truncatingIfNeeded: b) &+ 128
    return SIMD8<UInt8>(truncatingIfNeeded: (t &+ (t &>> 8)) &>> 8)
}

extension SIMD8<UInt8> {
    /// The bytes of a number, the lowest one first.
    @inline(__always) init(littleEndian v: UInt64) {
        self.init(UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v &>> 8), UInt8(truncatingIfNeeded: v &>> 16), UInt8(truncatingIfNeeded: v &>> 24),
                  UInt8(truncatingIfNeeded: v &>> 32), UInt8(truncatingIfNeeded: v &>> 40), UInt8(truncatingIfNeeded: v &>> 48), UInt8(truncatingIfNeeded: v &>> 56))
    }
}

/// Puts a row of pixels over another.
@inline(__always) @_lifetime(out: copy out)
func putOver(_ out: inout MutableRawSpan, _ start: Int, _ source: RawSpan) {
    let n = source.byteCount
    var i = 0
    // Mostly pictures are opaque.
    while i &+ 64 <= n {
        let s = source.load(fromByteOffset: i, as: SIMD32<UInt16>.self), a = s.lowHalf & s.highHalf, all = a.lowHalf & a.highHalf
        if all[1] & all[3] & all[5] & all[7] >= 0xFF00 { out.storeBytes(of: s, toByteOffset: start &+ i, as: SIMD32<UInt16>.self) }
        else {
            let b = s.lowHalf | s.highHalf, any = b.lowHalf | b.highHalf
            if any[1] | any[3] | any[5] | any[7] > 255 { for k in 0..<4 { putOver(&out, start &+ i &+ k &* 16, source.load(fromByteOffset: i &+ k &* 16, as: Pixels.self)) } }
        }
        i &+= 64
    }
    while i &+ 16 <= n { putOver(&out, start &+ i, source.load(fromByteOffset: i, as: Pixels.self)); i &+= 16 }
    while i < n {
        let s = source.load(fromByteOffset: i, as: SIMD4<UInt8>.self)
        out.put(s &+ multiplied255(out.one(start &+ i), 255 &- s.w), start &+ i)
        i &+= 4
    }
}
@inline(__always) @_lifetime(out: copy out)
private func putOver(_ out: inout MutableRawSpan, _ at: Int, _ s: Pixels) { out.put(s &+ out.four(at).scaled(255 &- s.opacities), at) }

/// Multiplies a row of pixels by a mask.
@inline(__always)
func multiply(_ row: inout MutableSpan<UInt8>, by mask: RawSpan) {
    var out = row.mutableBytes
    let n = mask.byteCount
    var i = 0
    while i &+ 8 <= n {
        let word = mask.load(fromByteOffset: i, as: UInt64.self)
        if word != .max {
            let b = mask.load(fromByteOffset: i, as: SIMD8<UInt8>.self)
            let m = SIMD8<UInt16>(UInt16(b[0]), UInt16(b[1]), UInt16(b[2]), UInt16(b[3]), UInt16(b[4]), UInt16(b[5]), UInt16(b[6]), UInt16(b[7]))
            out.put(out.four(i &* 4).scaled(m.lowTwice), i &* 4); out.put(out.four(i &* 4 &+ 16).scaled(m.highTwice), i &* 4 &+ 16)
        }
        i &+= 8
    }
    while i < n { out.put(multiplied255(out.one(i &* 4), mask.load(fromByteOffset: i, as: UInt8.self)), i &* 4); i &+= 1 }
}
@inline(__always)
func multiply(_ row: inout MutableSpan<UInt8>, by m: UInt8) {
    var out = row.mutableBytes
    let n = out.byteCount, k = Pixels(repeating: UInt16(m))
    var i = 0
    while i &+ 16 <= n { out.put(out.four(i).scaled(k), i); i &+= 16 }
    while i < n { out.put(multiplied255(out.one(i), m), i); i &+= 4 }
}

@inline(__always) func float4(_ v: SIMD4<UInt8>) -> SIMD4<Float> { SIMD4<Float>(Float(v.x), Float(v.y), Float(v.z), Float(v.w)) * (1 / 255) }

/// Puts a row of pixels over another in any way there is. `mask` says how much of that is seen, if it isn't empty.
@inline(never) @_lifetime(out: copy out)
func composite(_ out: inout MutableRawSpan, _ start: Int, _ source: RawSpan, _ mode: ColorCompositeMode, _ mask: RawSpan) {
    for i in 0..<source.byteCount / 4 {
        var m = mask.byteCount == 0 ? 255 : mask.load(fromByteOffset: i, as: UInt8.self)
        if m == 0 { continue }
        let old = float4(out.one(start &+ i &* 4))
        var from = float4(source.load(fromByteOffset: i &* 4, as: SIMD4<UInt8>.self))
        // Light is added before it is cut off.
        if mode == .plus { from *= Float(m) * (1 / 255); m = 255 }
        var new = mode.composite(from, over: old)
        if m != 255 { new = old + (new - old) * (Float(m) * (1 / 255)) }
        // No colour is more than its opacity.
        out.put(new.lesser(SIMD4(repeating: min(new.w, 1))).greater(.zero).unitBytes, start &+ i &* 4)
    }
}
