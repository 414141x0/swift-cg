// ImageCodecs/WebPLossy.swift
// The lossy half of WebP, which is a single picture of the film format VP8 (RFC 6386).

import ByteCodecs
import _Concurrency

extension WebP {
    /// Bits of which each says how likely it was, all in one number.
    struct LikelyBits: BitwiseCopyable, ~Escapable {
        /// Where to go on reading.
        struct Place: Sendable { fileprivate var at = 0, value: UInt64 = 0, range: UInt64 = 255, count = 0 }

        private let bytes: RawSpan
        /// The number, from the highest bit on, and how many bits of it are certain. The interval is as large as `range`, in its first eight bits.
        private var at: Int, value: UInt64, range: UInt64, count: Int
        @_lifetime(copy bytes)
        init(_ bytes: RawSpan, _ p: Place = Place()) { self.bytes = bytes; at = p.at; value = p.value; range = p.range; count = p.count }
        var place: Place { Place(at: at, value: value, range: range, count: count) }
        var isShort: Bool { at &- count &>> 3 > bytes.byteCount &+ 8 }

        /// Makes sure that there are enough for seven bits, whatever their odds.
        @inline(__always) @_lifetime(self: copy self)
        private mutating func fill() {
            if at &+ 8 <= bytes.byteCount {
                value |= bytes.load(fromByteOffset: at, as: UInt64.self, .bigEndian) &>> UInt64(count)
                at &+= (63 &- count) &>> 3; count |= 56
            } else { (at, value, count) = Self.slowly(bytes, at, value, count) }
        }
        @inline(never) private static func slowly(_ bytes: RawSpan, _ from: Int, _ old: UInt64, _ n: Int) -> (Int, UInt64, Int) {
            var at = from, value = old, count = n
            while count < 56 {
                // Behind the end there are zeros.
                if at < bytes.byteCount { value |= UInt64(bytes.load(fromByteOffset: at, as: UInt8.self)) &<< UInt64(56 &- count) }
                at &+= 1; count &+= 8
            }
            return (at, value, count)
        }
        /// - Parameter p: How likely it is that the bit isn't set, of 256.
        @inline(__always) @_lifetime(self: copy self)
        mutating func next(_ p: UInt8) -> Bool { if count < 8 { fill() }; return ready(UInt64(p)) }
        /// The same where it is known that there are enough.
        @inline(__always) @_lifetime(self: copy self)
        private mutating func ready(_ p: UInt64) -> Bool {
            let s = split(p)
            if isAbove(s) { takeUpper(s); return true }
            takeLower(s)
            return false
        }
        // What `ready` does, step by step. Those who go different ways afterwards call these themselves, one in each way: then nobody has to wait
        // for the answer, since the processor guesses it most of the time.
        @inline(__always) private func split(_ p: UInt64) -> UInt64 { (range &* p &+ (256 &- p)) &>> 8 }
        @inline(__always) private func isAbove(_ split: UInt64) -> Bool { value >= split &<< 56 }
        /// The interval keeps its upper part, and is made as large as it was.
        @inline(__always) @_lifetime(self: copy self)
        private mutating func takeUpper(_ split: UInt64) { value &-= split &<< 56; range &-= split; let n = range.leadingZeroBitCount &- 56; value = value &<< UInt64(truncatingIfNeeded: n); range = range &<< UInt64(truncatingIfNeeded: n); count &-= n }
        @inline(__always) @_lifetime(self: copy self)
        private mutating func takeLower(_ split: UInt64) { let n = split.leadingZeroBitCount &- 56; value = value &<< UInt64(truncatingIfNeeded: n); range = split &<< UInt64(truncatingIfNeeded: n); count &-= n }
        @inline(__always) @_lifetime(self: copy self)
        mutating func bit(_ p: UInt8) -> Int { next(p) ? 1 : 0 }
        @_lifetime(self: copy self)
        mutating func number(_ n: Int) -> Int { var v = 0; for _ in 0..<n { v = v &<< 1 | bit(128) }; return v }
        @_lifetime(self: copy self)
        mutating func signed(_ n: Int) -> Int { let v = number(n); return next(128) ? 0 &- v : v }
        /// Reads the numbers of a block. Returns up to where there are any.
        @inline(__always) @_lifetime(self: copy self)
        fileprivate mutating func numbers(_ odds: Span<UInt8>, _ kind: Int, _ near: Int, _ steps: SIMD2<Int32>, _ first: Int, _ out: inout MutableSpan<Int16>, _ to: Int) -> Int {
            // A copy, which stays in registers.
            var b = self
            defer { at = b.at; value = b.value; range = b.range; count = b.count }
            let bands: InlineArray<17, UInt8> = [0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0], order: InlineArray<16, UInt8> = [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15]
            // The first eight odds of a place in one number.
            let all = odds.bytes, base = kind &* 264
            @inline(__always) func load(_ n: Int, _ near: Int) -> UInt64 { all.load(fromByteOffset: base &+ Int(bands[n]) &* 33 &+ near &* 11, as: UInt64.self, .littleEndian) }
            var n = first, near = near, p = load(n, near)
            if b.count < 32 { b.fill() }
            while n < 16 {
                var s = b.split(p & 255)
                if b.isAbove(s) { b.takeUpper(s) } else { b.takeLower(s); return n }
                while true {
                    s = b.split(p &>> 8 & 255)
                    if b.isAbove(s) { b.takeUpper(s); break }
                    b.takeLower(s)
                    n &+= 1
                    if n == 16 { return 16 }
                    near = 0; p = load(n, 0)
                    if b.count < 32 { b.fill() }
                }
                let here = n, step = here > 0 ? steps.y : steps.x
                n &+= 1
                s = b.split(p &>> 16 & 255)
                if b.isAbove(s) {
                    b.takeUpper(s)
                    if b.count < 32 { b.fill() }
                    let v: Int32
                    if !b.ready(p &>> 24 & 255) {
                        v = !b.ready(p &>> 32 & 255) ? 2 : b.ready(p &>> 40 & 255) ? 4 : 3
                    } else { v = b.large(p, odds, base &+ Int(bands[here]) &* 33 &+ near &* 11) }
                    if b.count < 32 { b.fill() }
                    near = 2; p = load(n, 2)
                    out[to &+ Int(order[here])] = Int16(truncatingIfNeeded: b.signed(v) &* step)
                } else {
                    b.takeLower(s)
                    near = 1; p = load(n, 1)
                    out[to &+ Int(order[here])] = Int16(truncatingIfNeeded: b.signed(1) &* step)
                    if b.count < 32 { b.fill() }
                }
            }
            return 16
        }
        /// Nobody can guess a sign.
        @inline(__always) @_lifetime(self: copy self)
        private mutating func signed(_ v: Int32) -> Int32 {
            // Half of the interval, so that it is made larger by one bit, or not at all if it is the upper half of an odd one.
            let split = (range &+ 1) &>> 1, isSet = value >= split &<< 56, all: UInt64 = isSet ? .max : 0
            value &-= split &<< 56 & all; range = isSet ? range &- split : split
            let n = range.leadingZeroBitCount &- 56
            value = value &<< UInt64(truncatingIfNeeded: n); range = range &<< UInt64(truncatingIfNeeded: n); count &-= n
            let sign = Int32(truncatingIfNeeded: all)
            return (v ^ sign) &- sign
        }
        /// A number from 5 on.
        @inline(__always) @_lifetime(self: copy self)
        private mutating func large(_ p: UInt64, _ odds: Span<UInt8>, _ place: Int) -> Int32 {
            if !ready(p &>> 48 & 255) {
                if !next(UInt8(truncatingIfNeeded: p &>> 56)) { return next(159) ? 6 : 5 }
                return 7 &+ (next(165) ? 2 : 0) &+ (next(145) ? 1 : 0)
            }
            let more: InlineArray<48, UInt8> = [173, 148, 140, 0, 0, 0, 0, 0, 0, 0, 0, 0, 176, 155, 140, 135, 0, 0, 0, 0, 0, 0, 0, 0, 180, 157, 141, 134, 130, 0, 0, 0, 0, 0, 0, 0, 254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129, 0]
            let high = bit(odds[place &+ 8]), size = high &* 2 &+ bit(odds[place &+ 9 &+ high])
            var k = size &* 12, v: Int32 = 0
            while more[k] > 0 { v = v &* 2 &+ Int32(bit(more[k])); k &+= 1 }
            return v &+ 3 &+ 8 &<< Int32(size)
        }
        /// Many numbers are only there if a bit says so.
        @_lifetime(self: copy self)
        mutating func maybe(_ n: Int) -> Int { next(128) ? signed(n) : 0 }
    }

    /// The three planes of a picture or of some of its rows, as wide and high as whole units of 16 pixels.
    struct Planes: Sendable {
        let width: Int, height: Int, across: Int
        /// The first row of units there is.
        private(set) var top: Int
        var y: [UInt8], u: [UInt8], v: [UInt8]
        init(_ w: Int, _ h: Int, _ rows: Range<Int>) {
            width = w; height = h; across = (w &+ 15) / 16; top = rows.lowerBound
            y = [UInt8](repeating: 0, count: across &* rows.count &* 256 &+ 16); u = [UInt8](repeating: 0, count: across &* rows.count &* 64 &+ 16); v = u
        }
        /// Goes on so that `row` is the first one. Of what there was, only that row is kept.
        mutating func move(to row: Int) {
            let from = (row &- top) &* across &* 64, n = across &* 64
            if from == 0 { return }
            for i in 0..<n &* 4 { y[i] = y[from &* 4 &+ i] }
            for i in 0..<n { u[i] = u[from &+ i]; v[i] = v[from &+ i] }
            top = row
        }
    }

    static func size(lossy d: Span<UInt8>) throws(CodecError) -> (Int, Int) {
        let b = ByteView(d, isLittle: true)
        guard d.count > 10, d[0] & 1 == 0, d[3] == 0x9D, d[4] == 1, d[5] == 0x2A else { throw .damaged }
        let w = b.u16(6) & 0x3FFF, h = b.u16(8) & 0x3FFF
        guard w > 0, h > 0 else { throw .damaged }
        return (w, h)
    }

    /// How large the steps of a segment's numbers are: averages and the rest, of small blocks, of the averages of all of them, and of colours.
    fileprivate struct Steps: Sendable { var small = SIMD2<Int32>.zero, second = SIMD2<Int32>.zero, color = SIMD2<Int32>.zero }

    /// All that is known about a picture before its units, and how far they have been read.
    struct Units: Sendable {
        let width: Int, height: Int, across: Int, down: Int
        private var hasSegments = false, hasMap = false, isWhole = false, strength = InlineArray<4, Int>(repeating: 0), mapOdds = InlineArray<3, UInt8>(repeating: 255)
        private(set) var isSimple = false
        private var level = 0, sharpness = 0, forKind = 0, forSmall = 0, steps = InlineArray<4, Steps>(repeating: Steps()), odds: [UInt8] = [], skipOdds: UInt8 = 0
        /// Where the numbers of the blocks are, and where to go on in each part and in what is said about the units.
        private var ranges: [Range<Int>] = [], places: [LikelyBits.Place] = [], place = LikelyBits.Place(), first: Int
        private var row: Row

        init(_ d: Span<UInt8>) throws(CodecError) {
            (width, height) = try size(lossy: d)
            first = (Int(d[0]) | Int(d[1]) &<< 8 | Int(d[2]) &<< 16) &>> 5
            across = (width &+ 15) / 16; down = (height &+ 15) / 16
            row = Row(across)
            // Every unit takes about a bit at least. Broken files shouldn't cost time.
            guard first <= d.count &- 10, across &* down <= d.count &* 64 else { throw .damaged }

            var b = LikelyBits(d.extracting(10..<10 &+ first).bytes)
            _ = b.number(2)
            var quality = InlineArray<4, Int>(repeating: 0)
            hasSegments = b.next(128)
            if hasSegments {
                hasMap = b.next(128)
                if b.next(128) {
                    isWhole = b.next(128)
                    for i in 0..<4 { quality[i] = b.maybe(7) }
                    for i in 0..<4 { strength[i] = b.maybe(6) }
                }
                if hasMap { for i in 0..<3 where b.next(128) { mapOdds[i] = UInt8(b.number(8)) } }
            }
            isSimple = b.next(128); level = b.number(6); sharpness = b.number(3)
            if b.next(128), b.next(128) {
                for i in 0..<8 where b.next(128) { let v = b.signed(6); if i == 0 { forKind = v } else if i == 4 { forSmall = v } }
            }
            let parts = 1 &<< b.number(2)
            let q = b.number(7), dy = b.maybe(4), d2 = b.maybe(4), a2 = b.maybe(4), dc = b.maybe(4), ac = b.maybe(4)
            for i in 0..<4 {
                let k = !hasSegments ? q : isWhole ? quality[i] : quality[i] &+ q
                @inline(__always) func average(_ v: Int, _ most: Int = 127) -> Int32 { Int32(averageSteps[min(max(v, 0), most)]) }
                @inline(__always) func rest(_ v: Int) -> Int32 { Int32(WebP.steps[min(max(v, 0), 127)]) }
                steps[i].small = SIMD2(average(k &+ dy), rest(k))
                steps[i].second = SIMD2(average(k &+ d2) &* 2, max(8, rest(k &+ a2) &* 155 / 100))
                steps[i].color = SIMD2(average(k &+ dc, 117), rest(k &+ ac))
            }
            _ = b.next(128)
            odds = tokens + [0, 0, 0, 0, 0, 0, 0, 0]
            for i in tokens.indices where b.next(changes[i]) { odds[i] = UInt8(b.number(8)) }
            skipOdds = b.next(128) ? UInt8(b.number(8)) : 0

            // The numbers of the blocks are in parts of their own, one after another for each row.
            let sizes = 10 &+ first, start = sizes &+ 3 &* (parts &- 1)
            guard start <= d.count else { throw .damaged }
            var at = start
            for i in 0..<parts {
                let p = sizes &+ i &* 3, n = i == parts &- 1 ? d.count &- at : min(d.count &- at, Int(d[p]) | Int(d[p &+ 1]) &<< 8 | Int(d[p &+ 2]) &<< 16)
                ranges.append(at..<at &+ n); at &+= n
            }
            places = [LikelyBits.Place](repeating: LikelyBits.Place(), count: parts); place = b.place
        }

        /// Reads the next row.
        /// - Parameter from: Where it goes in `units`, and, 400 times as far, in `numbers`.
        fileprivate mutating func read(_ y: Int, _ d: Span<UInt8>, _ units: inout [Unit], _ numbers: inout [Int16], _ from: Int) throws(CodecError) {
            let part = y & (places.count &- 1), modes = WebP.modes
            var b = LikelyBits(d.extracting(10..<10 &+ first).bytes, place), bits = LikelyBits(d.extracting(ranges[part]).bytes, places[part])
            var numbers = numbers.mutableSpan
            // What is above and to the left counts for how likely everything is.
            row.start()
            for x in 0..<across {
                var unit = Unit()
                if hasMap { unit.segment = b.next(mapOdds[0]) ? 2 &+ b.bit(mapOdds[2]) : b.bit(mapOdds[1]) }
                var isEmpty = skipOdds > 0 && b.next(skipOdds)
                unit.readModes(&b, modes.span, &row, x)
                let s = steps[unit.segment]
                if isEmpty { row.skip(x, isSmall: unit.isSmall) } else { isEmpty = !row.read(&bits, odds.span, x, &unit, s, &numbers, (from &+ x) &* 400) }
                var l = hasSegments ? (isWhole ? strength[unit.segment] : strength[unit.segment] &+ level) : level
                l = min(max(l &+ forKind &+ (unit.isSmall ? forSmall : 0), 0), 63)
                unit.filter = Filter(level: l, sharpness: sharpness, isInside: unit.isSmall || !isEmpty)
                units[from &+ x] = unit
            }
            places[part] = bits.place; place = b.place
            if b.isShort || bits.isShort { throw .damaged }
        }
    }

    static func planes(_ d: Span<UInt8>) throws(CodecError) -> Planes {
        var units = try Units(d), out = Planes(units.width, units.height, 0..<units.down), blocks = Blocks(units.across), brush = Brush(units.across)
        for y in 0..<units.down { try units.read(y, d, &blocks.units, &blocks.numbers, 0); brush.draw(blocks.units.span, &blocks.numbers, 0, y, &out, isSimple: units.isSimple) }
        return out
    }

    // MARK: - Several at a time

    /// The same picture as `colored(planes(d), opacity)`. While one task reads the numbers of some rows, another one draws those before them, and
    /// others give colours to what is drawn already.
    static func pixels(concurrently d: [UInt8], _ range: Range<Int>, _ opacity: [UInt8]) async throws(CodecError) -> [UInt8] {
        let first = try Units(d.span.extracting(range)), some = 8, down = first.down, across = first.across
        let result = await withTaskGroup(of: (Int, [UInt8]).self) { group -> Result<[UInt8], CodecError> in
            var units = first, last: (rows: Range<Int>, blocks: Blocks)?
            let easel = Easel(units, rows: some)
            for from in stride(from: 0, through: (down &- 1) / some &* some &+ some, by: some) {
                let rows = min(from, down)..<min(from &+ some, down), before = last
                async let drawn = easel.draw(before?.rows ?? 0..<0, before?.blocks)
                var next = Blocks(rows.count &* across), error: CodecError?
                do throws(CodecError) { for y in rows { try units.read(y, d.span.extracting(range), &next.units, &next.numbers, (y &- from) &* across) } } catch let e { error = e }
                let planes = await drawn
                if let error { return .failure(error) }
                if let planes, let r = before?.rows {
                    // The last lines wait until those below are there.
                    let lines = max(0, r.lowerBound &* 16 &- 8)..<(r.upperBound == down ? planes.height : r.upperBound &* 16 &- 8)
                    group.addTask { (r.lowerBound, piece(planes, lines)) }
                }
                last = (rows, next)
            }
            var pieces = [[UInt8]](repeating: [], count: down)
            for await (i, p) in group { pieces[i] = p }
            var out: [UInt8] = []
            out.reserveCapacity(first.width &* first.height &* 4 &+ 32)
            for p in pieces where !p.isEmpty { out.append(contentsOf: p[..<(p.count &- 32)]) }
            return .success(out)
        }
        return covered(try result.get(), opacity)
    }
    private actor Easel {
        /// Room for the row above too, which still changes when the one below is softened.
        private var planes: Planes, brush: Brush
        private let isSimple: Bool
        init(_ u: Units, rows: Int) { planes = Planes(u.width, u.height, 0..<rows &+ 1); brush = Brush(u.across); isSimple = u.isSimple }
        func draw(_ rows: Range<Int>, _ blocks: Blocks?) -> Planes? {
            guard var blocks else { return nil }
            planes.move(to: max(0, rows.lowerBound &- 1))
            for y in rows { brush.draw(blocks.units.span, &blocks.numbers, (y &- rows.lowerBound) &* planes.across, y, &planes, isSimple: isSimple) }
            return planes
        }
    }

    // MARK: - Numbers

    /// How a unit of 16 × 16 pixels is filled before the differences are added.
    fileprivate struct Unit {
        var segment = 0, isSmall = false, bright = 0, color = 0
        /// The same for each block of 4 × 4, if those have ways of their own.
        var small = InlineArray<16, UInt8>(repeating: 0)
        /// Up to where each block has numbers: sixteen of the brightness, and four for each colour.
        var ends = InlineArray<24, UInt8>(repeating: 0)
        var filter = Filter(level: 0, sharpness: 0, isInside: false)

        // 0 is the average, 1 a slope, 2 what is above and 3 what is to the left.
        @_lifetime(b: copy b)
        mutating func readModes(_ b: inout LikelyBits, _ odds: Span<UInt8>, _ row: inout Row, _ x: Int) {
            isSmall = !b.next(145)
            if isSmall {
                for i in 0..<16 {
                    let above = x &* 4 &+ i & 3, left = i &>> 2, p = (Int(row.modesAbove[above]) &* 10 &+ Int(row.modesLeft[left])) &* 9
                    @inline(__always) func ask(_ k: Int, _ b: inout LikelyBits) -> Bool { b.next(odds[p &+ k]) }
                    let m: UInt8 = if !ask(0, &b) { 0 } else if !ask(1, &b) { 1 } else if !ask(2, &b) { 2 }
                        else if !ask(3, &b) { if !ask(4, &b) { 3 } else if !ask(5, &b) { 5 } else { 6 } }
                        else if !ask(6, &b) { 4 } else if !ask(7, &b) { 7 } else if !ask(8, &b) { 8 } else { 9 }
                    small[i] = m; row.modesAbove[above] = m; row.modesLeft[left] = m
                }
            } else {
                bright = b.next(156) ? (b.next(128) ? 1 : 3) : (b.next(163) ? 2 : 0)
                for i in 0..<4 { row.modesAbove[x &* 4 &+ i] = UInt8(bright); row.modesLeft[i] = UInt8(bright) }
            }
            color = !b.next(142) ? 0 : !b.next(114) ? 2 : b.next(183) ? 1 : 3
        }
    }

    /// Some units as they were read: what they are, and 400 numbers for each, sixteen for each block and for the averages. All are zero where nothing was read.
    fileprivate struct Blocks: Sendable {
        var units: [Unit], numbers: [Int16]
        init(_ n: Int) { units = [Unit](repeating: Unit(), count: n); numbers = [Int16](repeating: 0, count: n &* 400) }
    }

    /// What was read counts for how likely things are in the next unit and in the row below.
    fileprivate struct Row: Sendable {
        var modesAbove: [UInt8], modesLeft = InlineArray<4, UInt8>(repeating: 0)
        /// Whether blocks nearby had any numbers: four of the brightness, two for each colour, and one of the averages.
        private var someAbove: [UInt8], someLeft = InlineArray<9, UInt8>(repeating: 0)

        init(_ across: Int) { modesAbove = [UInt8](repeating: 0, count: across &* 4); someAbove = [UInt8](repeating: 0, count: across &* 9) }
        mutating func start() { modesLeft = InlineArray(repeating: 0); someLeft = InlineArray(repeating: 0) }

        mutating func skip(_ x: Int, isSmall: Bool) {
            for i in 0..<(isSmall ? 8 : 9) { someAbove[x &* 9 &+ i] = 0; someLeft[i] = 0 }
        }

        /// Reads the numbers of a unit. Returns whether there are any.
        @_lifetime(b: copy b)
        mutating func read(_ b: inout LikelyBits, _ odds: Span<UInt8>, _ x: Int, _ unit: inout Unit, _ steps: Steps, _ out: inout MutableSpan<Int16>, _ to: Int) -> Bool {
            var first = 0, kind = 3, any = false, left = someLeft, all = someAbove.mutableSpan, above = all._mutatingExtracting(x &* 9..<x &* 9 &+ 9)
            if !unit.isSmall {
                // The averages of all blocks are written like a block of their own.
                let n = b.numbers(odds, 1, Int(above[8] &+ left[8]), steps.second, 0, &out, to &+ 384)
                if n > 0 { WebP.averages(&out, to) }
                above[8] = n > 0 ? 1 : 0; left[8] = above[8]
                first = 1; kind = 0
            }
            for i in 0..<16 {
                let a = i & 3, l = i &>> 2, n = b.numbers(odds, kind, Int(above[a] &+ left[l]), steps.small, first, &out, to &+ i &* 16)
                above[a] = n > first ? 1 : 0; left[l] = above[a]
                unit.ends[i] = n > 1 ? UInt8(truncatingIfNeeded: n) : out[to &+ i &* 16] != 0 ? 1 : 0
                if unit.ends[i] > 0 { any = true }
            }
            for i in 16..<24 {
                // Two by two for each colour.
                let from = 4 &+ (i &- 16) &>> 2 &* 2, a = from &+ i & 1, l = from &+ (i &>> 1) & 1, n = b.numbers(odds, 2, Int(above[a] &+ left[l]), steps.color, 0, &out, to &+ i &* 16)
                above[a] = n > 0 ? 1 : 0; left[l] = above[a]
                unit.ends[i] = n > 1 ? UInt8(truncatingIfNeeded: n) : out[to &+ i &* 16] != 0 ? 1 : 0
                if unit.ends[i] > 0 { any = true }
            }
            someLeft = left
            return any
        }
    }

    // MARK: - Pixels

    /// Makes pixels of what was read, row by row.
    fileprivate struct Brush: Sendable {
        /// The last lines of the row above, before they were softened. There is one pixel more to the left, and four to the right.
        private var y: [UInt8], u: [UInt8], v: [UInt8]
        init(_ across: Int) { y = [UInt8](repeating: 127, count: across &* 16 &+ 21); u = [UInt8](repeating: 127, count: across &* 8 &+ 9); v = u }

        /// Draws a row, softens it, and clears its numbers.
        mutating func draw(_ units: Span<Unit>, _ numbers: inout [Int16], _ from: Int, _ row: Int, _ p: inout Planes, isSimple: Bool) {
            var numbers = numbers.mutableSpan
            for x in 0..<p.across { draw(units[from &+ x], &numbers, (from &+ x) &* 400, x, row, &p) }
            keep(row, p)
            for x in 0..<p.across where units[from &+ x].filter.limit > 0 { units[from &+ x].filter.apply(&p, x, row, isSimple: isSimple) }
        }
        private mutating func keep(_ row: Int, _ p: borrowing Planes) {
            let w = p.across &* 16, row = row &- p.top, from = (row &* 16 &+ 15) &* w, half = (row &* 8 &+ 7) &* w / 2
            y[0] = 129; u[0] = 129; v[0] = 129
            for x in 0..<w { y[x &+ 1] = p.y[from &+ x] }
            for x in 0..<w / 2 { u[x &+ 1] = p.u[half &+ x]; v[x &+ 1] = p.v[half &+ x] }
            for x in 0..<4 { y[w &+ 1 &+ x] = y[w] }
        }

        /// Fills a unit, and adds the differences.
        private func draw(_ unit: borrowing Unit, _ all: inout MutableSpan<Int16>, _ n: Int, _ x: Int, _ row: Int, _ p: inout Planes) {
            let w = p.across &* 16, place = row &- p.top
            do {
                var s = p.y.mutableSpan, to = s.mutableBytes
                let at = (place &* w &+ x) &* 16, above = y.span
                if unit.isSmall {
                    for i in 0..<16 {
                        let bx = i & 3, by = i &>> 2, o = at &+ (by &* w &+ bx) &* 4
                        // From below on the left, around the corner, to the right above: L K J I X A … H.
                        var e = InlineArray<16, Int32>(repeating: 0)
                        for k in 0..<4 { e[3 &- k] = x == 0 && bx == 0 ? 129 : Int32(to.bytes.load(fromByteOffset: o &+ k &* w &- 1, as: UInt8.self)) }
                        let line = x &* 16 &+ bx &* 4
                        for k in 0..<9 {
                            // To the right of the last column there is only the row above, for all four.
                            let isAbove = by == 0 || bx == 3 && k > 4
                            e[4 &+ k] = if isAbove { Int32(above[line &+ k]) } else if k == 0, x == 0, bx == 0 { 129 } else { Int32(to.bytes.load(fromByteOffset: o &- w &+ k &- 1, as: UInt8.self)) }
                        }
                        WebP.fill(&to, o, w, Int(unit.small[i]), e)
                        WebP.add(&all, n &+ i &* 16, unit.ends[i], &to, o, w)
                    }
                } else {
                    WebP.fill(&to, at, w, 16, unit.bright, above, x, row)
                    for i in 0..<16 { WebP.add(&all, n &+ i &* 16, unit.ends[i], &to, at &+ ((i &>> 2) &* w &+ i & 3) &* 4, w) }
                }
            }
            let at = (place &* w / 2 &+ x) &* 8
            do { var s = p.u.mutableSpan, to = s.mutableBytes; WebP.fill(&to, at, w / 2, 8, unit.color, u.span, x, row); for i in 0..<4 { WebP.add(&all, n &+ (16 &+ i) &* 16, unit.ends[16 &+ i], &to, at &+ ((i &>> 1) &* w / 2 &+ i & 1) &* 4, w / 2) } }
            do { var s = p.v.mutableSpan, to = s.mutableBytes; WebP.fill(&to, at, w / 2, 8, unit.color, v.span, x, row); for i in 0..<4 { WebP.add(&all, n &+ (20 &+ i) &* 16, unit.ends[20 &+ i], &to, at &+ ((i &>> 1) &* w / 2 &+ i & 1) &* 4, w / 2) } }
        }
    }

    /// From what the averages were written as to the averages themselves, each at its block.
    private static func averages(_ n: inout MutableSpan<Int16>, _ at: Int) {
        var r = InlineArray<4, SIMD4<Int32>>(repeating: .zero)
        for y in 0..<4 { for x in 0..<4 { r[y][x] = Int32(n[at &+ 384 &+ y &* 4 &+ x]); n[at &+ 384 &+ y &* 4 &+ x] = 0 } }
        for round in 0..<2 {
            let a = r[0] &+ r[3], b = r[1] &+ r[2], c = r[1] &- r[2], d = r[0] &- r[3]
            r = turned([a &+ b, d &+ c, a &- b, d &- c])
            if round == 0 { r[0] &+= 3 }
        }
        for y in 0..<4 { for x in 0..<4 { n[at &+ (y &* 4 &+ x) &* 16] = Int16(truncatingIfNeeded: r[y][x] &>> 3) } }
    }
    @inline(__always) private static func turned(_ r: InlineArray<4, SIMD4<Int32>>) -> InlineArray<4, SIMD4<Int32>> {
        [SIMD4(r[0].x, r[1].x, r[2].x, r[3].x), SIMD4(r[0].y, r[1].y, r[2].y, r[3].y), SIMD4(r[0].z, r[1].z, r[2].z, r[3].z), SIMD4(r[0].w, r[1].w, r[2].w, r[3].w)]
    }

    /// Adds the differences of a block, and clears its numbers.
    @inline(__always)
    private static func add(_ n: inout MutableSpan<Int16>, _ from: Int, _ end: UInt8, _ to: inout MutableRawSpan, _ at: Int, _ stride: Int) {
        if end == 0 { return }
        var r = InlineArray<4, SIMD4<Int32>>(repeating: .zero)
        if end == 1 { r = InlineArray(repeating: SIMD4(repeating: (Int32(n[from]) &+ 4) &>> 3)); n[from] = 0 } else {
            do {
                var bytes = n.mutableBytes
                for y in 0..<4 {
                    let v = bytes.bytes.load(fromByteOffset: (from &+ y &* 4) &* 2, as: SIMD4<Int16>.self)
                    r[y] = SIMD4(Int32(v.x), Int32(v.y), Int32(v.z), Int32(v.w))
                }
                bytes.storeBytes(of: .zero, toByteOffset: from &* 2, as: SIMD16<Int16>.self)
            }
            for round in 0..<2 {
                let a = r[0] &+ r[2], b = r[0] &- r[2]
                let c = (r[1] &* 35468) &>> 16 &- (r[3] &* 20091) &>> 16 &- r[3], d = (r[1] &* 20091) &>> 16 &+ r[1] &+ (r[3] &* 35468) &>> 16
                r = turned([a &+ d, b &+ c, b &- c, a &- d])
                if round == 0 { r[0] &+= 4 }
            }
            for y in 0..<4 { r[y] = r[y] &>> 3 }
        }
        for y in 0..<4 {
            let o = at &+ y &* stride, p = to.bytes.load(fromByteOffset: o, as: SIMD4<UInt8>.self)
            to.storeBytes(of: bytes(SIMD4(Int32(p.x), Int32(p.y), Int32(p.z), Int32(p.w)) &+ r[y]), toByteOffset: o, as: SIMD4<UInt8>.self)
        }
    }
    @inline(__always) private static func bytes(_ v: SIMD4<Int32>) -> SIMD4<UInt8> {
        let low = v & ~(v &>> 31), all = low | (255 &- low) &>> 31
        return SIMD4(UInt8(truncatingIfNeeded: all.x), UInt8(truncatingIfNeeded: all.y), UInt8(truncatingIfNeeded: all.z), UInt8(truncatingIfNeeded: all.w))
    }

    /// Fills a square of 16 or 8 pixels.
    /// - Parameter above: The row above, with one pixel more to the left.
    private static func fill(_ to: inout MutableRawSpan, _ at: Int, _ stride: Int, _ size: Int, _ mode: Int, _ above: Span<UInt8>, _ x: Int, _ row: Int) {
        let from = x &* size &+ 1
        @inline(__always) func left(_ y: Int, _ to: borrowing MutableRawSpan) -> Int32 { x == 0 ? 129 : Int32(to.bytes.load(fromByteOffset: at &+ y &* stride &- 1, as: UInt8.self)) }
        @inline(__always) func put(_ v: SIMD8<UInt8>, _ y: Int, _ to: inout MutableRawSpan) { for k in Swift.stride(from: 0, to: size, by: 8) { to.storeBytes(of: v, toByteOffset: at &+ y &* stride &+ k, as: SIMD8<UInt8>.self) } }
        switch mode {
        case 0:
            var sum: Int32 = 0, n: Int32 = 0
            if row > 0 { for k in 0..<size { sum &+= Int32(above[from &+ k]) }; n &+= Int32(size) }
            if x > 0 { for k in 0..<size { sum &+= left(k, to) }; n &+= Int32(size) }
            let v = n == 0 ? 128 : (sum &+ n / 2) / n
            for y in 0..<size { put(SIMD8(repeating: UInt8(truncatingIfNeeded: v)), y, &to) }
        case 1:
            let corner = Int32(above[from &- 1]), bytes = above.bytes
            for y in 0..<size {
                let d = SIMD8<Int16>(repeating: Int16(truncatingIfNeeded: left(y, to) &- corner))
                for k in Swift.stride(from: 0, to: size, by: 8) {
                    let v = SIMD8<Int16>(bytes.load(fromByteOffset: from &+ k, as: SIMD8<UInt8>.self)) &+ d
                    to.storeBytes(of: SIMD8<UInt8>(low: v.limited), toByteOffset: at &+ y &* stride &+ k, as: SIMD8<UInt8>.self)
                }
            }
        case 2: for y in 0..<size { for k in Swift.stride(from: 0, to: size, by: 8) { to.storeBytes(of: above.bytes.load(fromByteOffset: from &+ k, as: SIMD8<UInt8>.self), toByteOffset: at &+ y &* stride &+ k, as: SIMD8<UInt8>.self) } }
        default: for y in 0..<size { put(SIMD8(repeating: UInt8(truncatingIfNeeded: left(y, to))), y, &to) }
        }
    }

    /// Fills a small block from the thirteen pixels around it.
    private static func fill(_ to: inout MutableRawSpan, _ at: Int, _ stride: Int, _ mode: Int, _ e: InlineArray<16, Int32>) {
        // The averages of two and of three neighbours, by the first of them.
        @inline(__always) func two(_ i: Int) -> UInt32 { UInt32(bitPattern: (e[i] &+ e[i &+ 1] &+ 1) &>> 1) }
        @inline(__always) func three(_ i: Int) -> UInt32 { UInt32(bitPattern: (e[i] &+ e[i &+ 1] &* 2 &+ e[i &+ 2] &+ 2) &>> 2) }
        @inline(__always) func put(_ y: Int, _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32, _ to: inout MutableRawSpan) {
            to.storeBytes(of: a | b &<< 8 | c &<< 16 | d &<< 24, toByteOffset: at &+ y &* stride, as: UInt32.self, .littleEndian)
        }
        // The last of them counts twice where there is no other.
        let bottom = UInt32(bitPattern: (e[1] &+ e[0] &* 3 &+ 2) &>> 2), end = UInt32(bitPattern: (e[11] &+ e[12] &* 3 &+ 2) &>> 2)
        switch mode {
        case 0:
            var sum: Int32 = 4
            for k in 0..<4 { sum &+= e[k] &+ e[5 &+ k] }
            let v = UInt32(bitPattern: sum &>> 3)
            for y in 0..<4 { put(y, v, v, v, v, &to) }
        case 1:
            for y in 0..<4 {
                let v = bytes(SIMD4(e[5], e[6], e[7], e[8]) &+ (e[3 &- y] &- e[4]))
                to.storeBytes(of: v, toByteOffset: at &+ y &* stride, as: SIMD4<UInt8>.self)
            }
        case 2: for y in 0..<4 { put(y, three(4), three(5), three(6), three(7), &to) }
        case 3: for y in 0..<4 { let v = y == 3 ? bottom : three(2 &- y); put(y, v, v, v, v, &to) }
        case 4: for y in 0..<4 { put(y, three(5 &+ y), three(6 &+ y), three(7 &+ y), y == 3 ? end : three(8 &+ y), &to) }
        case 5: for y in 0..<4 { put(y, three(3 &- y), three(4 &- y), three(5 &- y), three(6 &- y), &to) }
        case 6:
            put(0, two(4), two(5), two(6), two(7), &to); put(1, three(3), three(4), three(5), three(6), &to)
            put(2, three(2), two(4), two(5), two(6), &to); put(3, three(1), three(3), three(4), three(5), &to)
        case 7:
            put(0, two(5), two(6), two(7), two(8), &to); put(1, three(5), three(6), three(7), three(8), &to)
            put(2, two(6), two(7), two(8), three(9), &to); put(3, three(6), three(7), three(8), three(10), &to)
        case 8:
            put(0, two(3), three(3), three(4), three(5), &to); put(1, two(2), three(2), two(3), three(3), &to)
            put(2, two(1), three(1), two(2), three(2), &to); put(3, two(0), three(0), two(1), three(1), &to)
        default:
            let l = UInt32(bitPattern: e[0])
            put(0, two(2), three(1), two(1), three(0), &to); put(1, two(1), three(0), two(0), bottom, &to)
            put(2, two(0), bottom, l, l, &to); put(3, l, l, l, l, &to)
        }
    }

    // MARK: - Filters

    /// Softens the edges of blocks where they can only have come from the large steps.
    fileprivate struct Filter: Sendable {
        /// How large a step at an edge may be to be softened, and those near it, and what counts as a real one.
        var limit = 0, near: Int16 = 0, real: Int16 = 0, isInside: Bool
        init(level l: Int, sharpness: Int, isInside: Bool) {
            self.isInside = isInside
            if l == 0 { return }
            var n = l
            if sharpness > 0 { n = min(n &>> (sharpness > 4 ? 2 : 1), 9 &- sharpness) }
            n = max(n, 1)
            near = Int16(n); limit = 2 &* l &+ n; real = l >= 40 ? 2 : l >= 15 ? 1 : 0
        }

        func apply(_ p: inout Planes, _ x: Int, _ y: Int, isSimple: Bool) {
            let w = p.across &* 16, at = ((y &- p.top) &* w &+ x) &* 16, half = ((y &- p.top) &* w / 2 &+ x) &* 8, most = Int16(limit)
            do {
                var s = p.y.mutableSpan, b = s.mutableBytes
                // First across the edges that go down, then across the others.
                if x > 0 { for k in [0, 8] as InlineArray<2, Int> { acrossColumns(&b, at &+ k &* w, w, most &+ 4, isOuter: true, isSimple) } }
                if isInside { for e in [4, 8, 12] as InlineArray<3, Int> { for k in [0, 8] as InlineArray<2, Int> { acrossColumns(&b, at &+ k &* w &+ e, w, most, isOuter: false, isSimple) } } }
                if y > 0 { for k in [0, 8] as InlineArray<2, Int> { acrossRows(&b, at &+ k, w, most &+ 4, isOuter: true, isSimple) } }
                if isInside { for e in [4, 8, 12] as InlineArray<3, Int> { for k in [0, 8] as InlineArray<2, Int> { acrossRows(&b, at &+ e &* w &+ k, w, most, isOuter: false, isSimple) } } }
            }
            if isSimple { return }
            @inline(__always) func color(_ b: inout MutableRawSpan) {
                if x > 0 { acrossColumns(&b, half, w / 2, most &+ 4, isOuter: true, false) }
                if isInside { acrossColumns(&b, half &+ 4, w / 2, most, isOuter: false, false) }
                if y > 0 { acrossRows(&b, half, w / 2, most &+ 4, isOuter: true, false) }
                if isInside { acrossRows(&b, half &+ 2 &* w, w / 2, most, isOuter: false, false) }
            }
            do { var s = p.u.mutableSpan, b = s.mutableBytes; color(&b) }
            do { var s = p.v.mutableSpan, b = s.mutableBytes; color(&b) }
        }

        typealias Words = SIMD8<Int16>
        @inline(__always) private func acrossRows(_ b: inout MutableRawSpan, _ at: Int, _ w: Int, _ most: Int16, isOuter: Bool, _ isSimple: Bool) {
            var r = InlineArray<8, Words>(repeating: .zero)
            for k in 0..<8 { r[k] = Words(b.bytes.load(fromByteOffset: at &+ (k &- 4) &* w, as: SIMD8<UInt8>.self)) }
            soften(&r, most, isOuter: isOuter, isSimple)
            for k in 1..<7 { b.storeBytes(of: SIMD8<UInt8>(low: r[k]), toByteOffset: at &+ (k &- 4) &* w, as: SIMD8<UInt8>.self) }
        }
        @inline(__always) private func acrossColumns(_ b: inout MutableRawSpan, _ at: Int, _ w: Int, _ most: Int16, isOuter: Bool, _ isSimple: Bool) {
            var r = InlineArray<8, Words>(repeating: .zero)
            for k in 0..<8 { r[k] = Words(b.bytes.load(fromByteOffset: at &+ k &* w &- 4, as: SIMD8<UInt8>.self)) }
            r.transpose()
            soften(&r, most, isOuter: isOuter, isSimple)
            r.transpose()
            for k in 0..<8 { b.storeBytes(of: SIMD8<UInt8>(low: r[k]), toByteOffset: at &+ k &* w &- 4, as: SIMD8<UInt8>.self) }
        }

        /// Changes eight pixels on each side of an edge, which is in the middle of the eight lines.
        @inline(__always) private func soften(_ r: inout InlineArray<8, Words>, _ most: Int16, isOuter: Bool, _ isSimple: Bool) {
            let p2 = r[1], p1 = r[2], p0 = r[3], q0 = r[4], q1 = r[5], q2 = r[6]
            // All ones where something is more than something else.
            @inline(__always) func isMore(_ a: Words, _ b: Words) -> Words { (b &- a) &>> 15 }
            var skips = isMore((p0 &- q0).size &* 4 &+ (p1 &- q1).size, Words(repeating: 2 &* most &+ 1)), isReal = Words.zero
            if !isSimple {
                let near = Words(repeating: self.near), a = (p1 &- p0).size, b = (q1 &- q0).size
                skips |= isMore((r[0] &- p2).size, near) | isMore((p2 &- p1).size, near) | isMore(a, near) | isMore(b, near) | isMore((q2 &- q1).size, near) | isMore((r[7] &- q2).size, near)
                isReal = isMore(a, Words(repeating: real)) | isMore(b, Words(repeating: real))
            } else { isReal = Words(repeating: -1) }
            if skips == Words(repeating: -1) { return }
            let step = (q0 &- p0) &* 3, outer = (p1 &- q1).limitedSigned
            // Next to a real edge only two pixels change.
            let a = ((step &+ (isOuter ? outer : outer & isReal)).limitedSigned) & ~skips, one = a & isReal, up = (one &+ 4).limitedSigned &>> 3, down = (one &+ 3).limitedSigned &>> 3
            if isOuter {
                // Up to 27 × 128 fits.
                let rest = a & ~isReal, x = (rest &* 27 &+ 63) &>> 7, y = (rest &* 18 &+ 63) &>> 7, z = (rest &* 9 &+ 63) &>> 7
                r[1] = (p2 &+ z).limited; r[2] = (p1 &+ y).limited; r[3] = (p0 &+ down &+ x).limited
                r[4] = (q0 &- up &- x).limited; r[5] = (q1 &- y).limited; r[6] = (q2 &- z).limited
            } else {
                let up = (a &+ 4).limitedSigned &>> 3, down = (a &+ 3).limitedSigned &>> 3, half = ((up &+ 1) &>> 1) & ~isReal & ~skips
                r[2] = (p1 &+ half).limited; r[3] = (p0 &+ down).limited; r[4] = (q0 &- up).limited; r[5] = (q1 &- half).limited
            }
        }
    }

    // MARK: - Colours

    /// The pixels, with colours that go smoothly from one to the next. The numbers are those of the reference decoder.
    /// - Parameter opacity: One byte for each pixel, if there is any.
    static func colored(_ p: borrowing Planes, _ opacity: [UInt8]) -> [UInt8] {
        var out = piece(p, 0..<p.height)
        out.removeLast(32)
        return covered(out, opacity)
    }
    /// Some lines, with 32 bytes more: the last ones of a line are written together with some that are written over later.
    private static func piece(_ p: borrowing Planes, _ lines: Range<Int>) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: (p.width &* lines.count &+ 8) &* 4)
        do { var o = out.mutableSpan, to = o.mutableBytes; colored(p, lines, &to) }
        return out
    }
    private static func colored(_ p: borrowing Planes, _ rows: Range<Int>, _ to: inout MutableRawSpan) {
        let w = p.width, h = p.height, half = (w &+ 1) / 2, stride = p.across &* 8, second = w &+ 40
        var lines = [UInt8](repeating: 0, count: 2 &* second), l = lines.mutableSpan, line = l.mutableBytes
        for y in rows {
            let near = y / 2, far = min(max(near &+ (y & 1 == 0 ? -1 : 1), 0), (h &+ 1) / 2 &- 1), top = p.top &* 8
            enlarge(p.u.span.bytes, (near &- top) &* stride, (far &- top) &* stride, half, w, &line, 0)
            enlarge(p.v.span.bytes, (near &- top) &* stride, (far &- top) &* stride, half, w, &line, second)
            let bright = p.y.span.bytes, from = (y &- 2 &* top) &* p.across &* 16
            var x = 0
            while x < w {
                typealias Row = SIMD8<Int32>
                let a = (Row(SIMD8<Int16>(bright.load(fromByteOffset: from &+ x, as: SIMD8<UInt8>.self))) &* 19077) &>> 8
                let u = Row(SIMD8<Int16>(line.bytes.load(fromByteOffset: x, as: SIMD8<UInt8>.self))), v = Row(SIMD8<Int16>(line.bytes.load(fromByteOffset: second &+ x, as: SIMD8<UInt8>.self)))
                let r = SIMD8<Int16>(low: (a &+ (v &* 26149) &>> 8 &- 14234) &>> 6).limited
                let g = SIMD8<Int16>(low: (a &- (u &* 6419) &>> 8 &- (v &* 13320) &>> 8 &+ 8708) &>> 6).limited
                let b = SIMD8<Int16>(low: (a &+ (u &* 33050) &>> 8 &- 17685) &>> 6).limited
                let rg = r | g &<< 8, ba = b | Int16(bitPattern: 0xFF00)
                to.storeBytes(of: SIMD16<Int16>(rg[0], ba[0], rg[1], ba[1], rg[2], ba[2], rg[3], ba[3], rg[4], ba[4], rg[5], ba[5], rg[6], ba[6], rg[7], ba[7]), toByteOffset: ((y &- rows.lowerBound) &* w &+ x) &* 4, as: SIMD16<Int16>.self)
                x &+= 8
            }
        }
    }
    /// With the colours multiplied by the opacity.
    private static func covered(_ colors: consuming [UInt8], _ opacity: [UInt8]) -> [UInt8] {
        var out = colors
        if !opacity.isEmpty {
            var o = out.mutableSpan
            for i in opacity.indices where opacity[i] < 255 {
                let c = multiplied(SIMD4(o[i &* 4], o[i &* 4 &+ 1], o[i &* 4 &+ 2], opacity[i]))
                o[i &* 4] = c.x; o[i &* 4 &+ 1] = c.y; o[i &* 4 &+ 2] = c.z; o[i &* 4 &+ 3] = c.w
            }
        }
        return out
    }

    /// A row of colours, twice as wide: nine parts of the nearest, three of the next ones, and one of the farthest.
    @inline(__always)
    private static func enlarge(_ s: RawSpan, _ near: Int, _ far: Int, _ n: Int, _ w: Int, _ to: inout MutableRawSpan, _ at: Int) {
        @inline(__always) func one(_ i: Int) -> Int { Int(s.load(fromByteOffset: i, as: UInt8.self)) }
        @inline(__always) func put(_ x: Int, _ v: Int, _ to: inout MutableRawSpan) { to.storeBytes(of: UInt8(truncatingIfNeeded: v), toByteOffset: at &+ x, as: UInt8.self) }
        put(0, (one(near) &* 3 &+ one(far) &+ 2) &>> 2, &to)
        var x = 1
        @inline(__always) func load(_ i: Int) -> SIMD8<Int16> { SIMD8(s.load(fromByteOffset: i, as: SIMD8<UInt8>.self)) }
        while x &+ 8 <= n {
            let tl = load(near &+ x &- 1), t = load(near &+ x), l = load(far &+ x &- 1), c = load(far &+ x), sum = tl &+ t &+ l &+ c &+ 8
            let left = ((sum &+ (t &+ l) &* 2) &>> 3 &+ tl) &>> 1, right = ((sum &+ (tl &+ c) &* 2) &>> 3 &+ t) &>> 1
            to.storeBytes(of: left | right &<< 8, toByteOffset: at &+ 2 &* x &- 1, as: SIMD8<Int16>.self)
            x &+= 8
        }
        while x < n {
            let tl = one(near &+ x &- 1), t = one(near &+ x), l = one(far &+ x &- 1), c = one(far &+ x), sum = tl &+ t &+ l &+ c &+ 8
            put(2 &* x &- 1, ((sum &+ (t &+ l) &* 2) &>> 3 &+ tl) &>> 1, &to); put(2 &* x, ((sum &+ (tl &+ c) &* 2) &>> 3 &+ t) &>> 1, &to)
            x &+= 1
        }
        if w & 1 == 0 { put(w &- 1, (one(near &+ n &- 1) &* 3 &+ one(far &+ n &- 1) &+ 2) &>> 2, &to) }
    }
}
