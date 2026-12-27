// ImageCodecs/WebPLossless.swift
// The lossless half of WebP (RFC 9649): pixels as repeats and prefix codes, after some steps that make them easier to say.

import PackedBits
import ByteCodecs
import _Concurrency

extension WebP {
    /// Reads pixels of 32 bits, blue in the lowest eight and opacity in the highest.
    struct Lossless: ~Copyable, ~Escapable {
        /// What has to be undone after the pixels are there, the last one first.
        private enum Step: Sendable {
            /// Differences from a guess, which a small picture chooses for each square of 2ⁿ pixels.
            case guess(Int, [UInt32])
            /// Red and blue without what green says about them.
            case mixed(Int, [UInt32])
            case green
            /// Numbers of colours, several of which may share a pixel.
            case palette([UInt32], Int)

            /// - Parameter top: Which row is the first one of `p`.
            func undo(_ p: inout [UInt32], _ w: Int, _ rows: Range<Int>, _ top: Int) {
                switch self {
                case .guess(let n, let small): Lossless.unguess(&p, w, rows, top, n, small)
                case .mixed(let n, let small): Lossless.unmix(&p, w, rows, top, n, small)
                case .green:
                    var o = p.mutableSpan, m = o.mutableBytes, i = (rows.lowerBound &- top) &* w &* 4
                    let end = (rows.upperBound &- top) &* w &* 4
                    while i &+ 32 <= end {
                        let v = m.bytes.load(fromByteOffset: i, as: SIMD8<UInt32>.self), g = v &>> 8 & 255
                        m.storeBytes(of: v & 0xFF00_FF00 | (v & 0x00FF_00FF &+ (g | g &<< 16)) & 0x00FF_00FF, toByteOffset: i, as: SIMD8<UInt32>.self)
                        i &+= 32
                    }
                    while i < end {
                        let v = m.bytes.load(fromByteOffset: i, as: UInt32.self), g = v &>> 8 & 255
                        m.storeBytes(of: v & 0xFF00_FF00 | (v & 0x00FF_00FF &+ (g | g &<< 16)) & 0x00FF_00FF, toByteOffset: i, as: UInt32.self)
                        i &+= 4
                    }
                case .palette: break
                }
            }
        }
        private var bits: BitSource
        private let width: Int, height: Int

        /// - Parameter size: The size of the picture, if that is said somewhere else.
        @_lifetime(copy data)
        init(_ data: RawSpan, size: (Int, Int)? = nil) throws(CodecError) {
            var b = BitSource(data)
            guard let size else {
                guard b.take(8) == 0x2F else { throw .damaged }
                let w = b.take(14) &+ 1, h = b.take(14) &+ 1
                guard b.take(4) &>> 1 == 0 else { throw .damaged }
                bits = b; width = w; height = h
                return
            }
            bits = b; (width, height) = size
        }

        /// The pixels, blue first.
        @_lifetime(self: copy self)
        mutating func pixels() throws(CodecError) -> [UInt32] {
            let (steps, w) = try readSteps()
            return try whole(steps, w)
        }
        @_lifetime(self: copy self)
        private mutating func whole(_ steps: [Step], _ w: Int) throws(CodecError) -> [UInt32] {
            var out = try picture(w, height, isMain: true), w = w
            for s in steps.reversed() {
                if case .palette(let colors, let n) = s { out = Self.colored(out, w, width, height, colors, n); w = width } else { s.undo(&out, w, 0..<height, 0) }
            }
            return out
        }
        /// The pixels as bytes, red first, with the colours multiplied by the opacity.
        @_lifetime(self: copy self)
        mutating func bytes() throws(CodecError) -> [UInt8] {
            let (steps, w) = try readSteps()
            guard var undoing = Undoing(steps, width, height) else {
                let out = try whole(steps, w)
                var bytes = [UInt8](repeating: 0, count: out.count &* 4), b = bytes.mutableSpan, to = b.mutableBytes
                WebP.write(out.span, &to, 0)
                return bytes
            }
            var reading = try start(w, height, isMain: true)
            while undoing.row < height {
                let rows = undoing.row..<min(undoing.row &+ Undoing.most, height)
                try read(&reading, rows.upperBound &* w)
                undoing.add(reading.out.span.extracting(rows.lowerBound &* w..<rows.upperBound &* w))
            }
            return undoing.out
        }
        /// The same, while another task undoes the steps of the rows before.
        static func bytes(concurrently data: [UInt8], _ range: Range<Int>) async throws(CodecError) -> [UInt8] {
            var reader = try Lossless(data.span.extracting(range).bytes)
            let (steps, w) = try reader.readSteps(), h = reader.height
            guard h > 128, let undoing = Undoing(steps, w, h) else { var again = try Lossless(data.span.extracting(range).bytes); return try again.bytes() }
            var reading = try reader.start(w, h, isMain: true), last: [UInt32] = []
            let other = Other(undoing)
            for from in stride(from: 0, to: h, by: 64) {
                let end = min(from &+ 64, h), before = last
                async let done: Void = other.add(before)
                var error: CodecError?
                do throws(CodecError) { try reader.read(&reading, end &* w) } catch let e { error = e }
                await done
                if let error { throw error }
                last = Array(reading.out[from &* w..<end &* w])
            }
            await other.add(last)
            return await other.undoing.out
        }
        private actor Other {
            private(set) var undoing: Undoing
            init(_ u: Undoing) { undoing = u }
            func add(_ p: [UInt32]) { undoing.add(p.span) }
        }

        @_lifetime(self: copy self)
        private mutating func readSteps() throws(CodecError) -> ([Step], width: Int) {
            var steps: [Step] = [], seen = 0, w = width
            while bits.take(1) == 1 {
                let kind = bits.take(2)
                guard seen & 1 &<< kind == 0 else { throw .damaged }
                seen |= 1 &<< kind
                switch kind {
                case 0, 1:
                    let n = bits.take(3) &+ 2, small = try picture(w.shares(n), height.shares(n), isMain: false)
                    steps.append(kind == 0 ? .guess(n, small) : .mixed(n, small))
                case 2: steps.append(.green)
                default:
                    let count = bits.take(8) &+ 1
                    var colors = try picture(count, 1, isMain: false)
                    for i in colors.indices.dropFirst() { colors[i] = colors[i].plus(colors[i &- 1]) }
                    let n = count > 16 ? 0 : count > 4 ? 1 : count > 2 ? 2 : 3
                    // Whoever counts too far gets nothing.
                    colors.append(contentsOf: repeatElement(0, count: (n == 0 ? 256 : 1 &<< (8 &>> n)) &- count))
                    steps.append(.palette(colors, n)); w = w.shares(n)
                }
            }
            return (steps, w)
        }

        // MARK: - Pixels

        /// The codes of a part of the picture: for green, lengths and colours seen lately, then red, blue, opacity and distances.
        private struct Group: Sendable {
            var heads = InlineArray<5, Int>(repeating: 0)
            /// The opacity, if all have the same.
            var opacity: UInt32?
        }

        @_lifetime(self: copy self)
        private mutating func picture(_ w: Int, _ h: Int, isMain: Bool) throws(CodecError) -> [UInt32] {
            var r = try start(w, h, isMain: isMain)
            try read(&r, w &* h)
            r.out.removeLast(8)
            return r.out
        }
        /// What is known about a part of the picture before its pixels.
        private struct Plan: Sendable { let width: Int, total: Int, lately: Int, share: Int, which: [UInt32], codes: PrefixCodes, groups: [Group] }
        /// A part of the picture as far as it is read.
        private struct Reading {
            struct Place { var i = 0, x = 0, y = 0, kept = 0, group: Group }
            let plan: Plan
            /// The colours seen lately, by a number made of them.
            var colors: [UInt32], out: [UInt32], place: Place
        }
        @_lifetime(self: copy self)
        private mutating func start(_ w: Int, _ h: Int, isMain: Bool) throws(CodecError) -> Reading {
            let lately = bits.take(1) == 1 ? bits.take(4) : 0
            guard lately <= 11 else { throw .damaged }
            var share = 0, which: [UInt32] = [], count = 1
            if isMain, bits.take(1) == 1 {
                share = bits.take(3) &+ 2
                which = try picture(w.shares(share), h.shares(share), isMain: false)
                for i in which.indices { which[i] = which[i] &>> 8 & 0xFFFF; count = max(count, Int(which[i]) &+ 1) }
            }
            // Each code takes some bits. Broken files shouldn't cost memory.
            guard count &* 10 <= bits.bytes.byteCount &* 8 else { throw .damaged }
            var codes = PrefixCodes(), groups = [Group](repeating: Group(), count: count)
            for g in 0..<count {
                for k in 0..<5 {
                    try readCode(k == 0 ? 280 &+ (lately > 0 ? 1 &<< lately : 0) : k == 4 ? 40 : 256, &codes)
                    groups[g].heads[k] = codes.head(codes.count &- 1)
                    if k == 3, let s = codes.only { groups[g].opacity = UInt32(s) &<< 24 }
                }
            }

            let plan = Plan(width: w, total: w &* h, lately: lately, share: share, which: which, codes: codes, groups: groups)
            return Reading(plan: plan, colors: [UInt32](repeating: 0, count: lately > 0 ? 1 &<< lately : 0), out: [UInt32](repeating: 0, count: w &* h &+ 8), place: .init(group: groups[share > 0 ? Int(which[0]) : 0]))
        }
        /// Goes on until at least `goal` pixels are there.
        @_lifetime(self: copy self)
        private mutating func read(_ r: inout Reading, _ goal: Int) throws(CodecError) { try read(r.plan, &r.place, &r.out, &r.colors, goal) }
        @_lifetime(self: copy self)
        private mutating func read(_ p: Plan, _ place: inout Reading.Place, _ out: inout [UInt32], _ colors: inout [UInt32], _ goal: Int) throws(CodecError) {
            // Copies, which stay in registers.
            var b = bits, i = place.i, x = place.x, y = place.y, kept = place.kept, group = place.group
            defer { bits = b; place = .init(i: i, x: x, y: y, kept: kept, group: group) }
            let w = p.width, total = p.total, lately = p.lately, share = p.share, mask = share > 0 ? 1 &<< share &- 1 : Int.max, across = w.shares(share)
            let codes = p.codes, all = codes.all, which = p.which.span, groups = p.groups.span
            var o = out.mutableSpan, c = colors.mutableSpan
            @inline(__always) func keep(_ upTo: Int, _ o: borrowing MutableSpan<UInt32>, _ c: inout MutableSpan<UInt32>) {
                while kept < upTo { c[Int((o[kept] &* 0x1E35_A7BD) &>> UInt32(32 &- lately))] = o[kept]; kept &+= 1 }
            }
            while i < goal {
                if x & mask == 0, share > 0 { group = groups[Int(which[(y &>> share) &* across &+ x &>> share])] }
                if b.count < 48 { b.fill() }
                let s = codes.next(group.heads[0], all, &b)
                if s < 0 { throw .damaged }
                if s < 256 {
                    let r = codes.next(group.heads[1], all, &b), l = codes.next(group.heads[2], all, &b)
                    if r | l < 0 { throw .damaged }
                    let color = UInt32(truncatingIfNeeded: r &<< 16 | s &<< 8 | l)
                    if let a = group.opacity { o[i] = color | a } else {
                        if b.count < 15 { b.fill() }
                        let a = codes.next(group.heads[3], all, &b)
                        if a < 0 { throw .damaged }
                        o[i] = color | UInt32(truncatingIfNeeded: a) &<< 24
                    }
                    i &+= 1; x &+= 1
                    if x == w { x = 0; y &+= 1; if b.isShort { throw .damaged } }
                } else if s < 280 {
                    let n = Self.number(s &- 256, &b)
                    if b.count < 15 { b.fill() }
                    let d = codes.next(group.heads[4], all, &b)
                    if d < 0 { throw .damaged }
                    let short = Self.number(d, &b)
                    var back = short &- 120
                    if short <= 120 { let p = WebP.near[short &- 1]; back = max(1, Int(p.x) &+ Int(p.y) &* w) }
                    guard back <= i, n <= total &- i else { throw .damaged }
                    if back == 1 { let v = o[i &- 1]; for k in i..<i &+ n { o[k] = v } } else { for k in i..<i &+ n { o[k] = o[k &- back] } }
                    i &+= n; x &+= n
                    while x >= w { x &-= w; y &+= 1 }
                    if b.isShort { throw .damaged }
                    // It may have ended somewhere in the middle of a square.
                    if share > 0, i < total { group = groups[Int(which[(y &>> share) &* across &+ x &>> share])] }
                } else {
                    // Only now it matters which colours were seen.
                    keep(i, o, &c)
                    guard s &- 280 < c.count else { throw .damaged }
                    o[i] = c[s &- 280]
                    i &+= 1; x &+= 1
                    if x == w { x = 0; y &+= 1 }
                }
            }
            if b.isShort { throw .damaged }
        }

        /// A length or a distance: a symbol for how large it is about, and bits for the rest.
        @inline(__always) @_lifetime(b: copy b)
        private static func number(_ s: Int, _ b: inout BitSource) -> Int {
            if s < 4 { return s &+ 1 }
            let n = (s &- 2) &>> 1
            return (2 &+ s & 1) &<< n &+ b.take(n) &+ 1
        }

        @_lifetime(self: copy self)
        private mutating func readCode(_ count: Int, _ codes: inout PrefixCodes) throws(CodecError) {
            if bits.take(1) == 1 {
                // One or two symbols.
                let two = bits.take(1) == 1, first = bits.take(bits.take(1) == 1 ? 8 : 1)
                guard two else { if first < count { codes.add(only: first); return }; throw .damaged }
                let second = bits.take(8)
                guard first < count, second < count, first != second else { throw .damaged }
                var lengths = [UInt8](repeating: 0, count: max(first, second) &+ 1)
                lengths[first] = 1; lengths[second] = 1
                _ = codes.add(lengths[...])
                return
            }
            let order: InlineArray<19, Int> = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
            var lengths = [UInt8](repeating: 0, count: 19), small = PrefixCodes()
            for k in 0..<4 &+ bits.take(4) { lengths[order[k]] = UInt8(bits.take(3)) }
            guard small.addAny(lengths) else { throw .damaged }
            var left = Int.max
            if bits.take(1) == 1 { let n = 2 &+ 2 &* bits.take(3); left = 2 &+ bits.take(n) }
            lengths = [UInt8](repeating: 0, count: count)
            var i = 0, last: UInt8 = 8
            while i < count, left > 0 {
                left &-= 1
                let s = small.next(0, &bits)
                guard s >= 0, !bits.isShort else { throw .damaged }
                if s < 16 { lengths[i] = UInt8(s); if s > 0 { last = UInt8(s) }; i &+= 1; continue }
                let n = s == 16 ? 3 &+ bits.take(2) : s == 17 ? 3 &+ bits.take(3) : 11 &+ bits.take(7)
                guard i &+ n <= count else { throw .damaged }
                if s == 16 { for k in i..<i &+ n { lengths[k] = last } }
                i &+= n
            }
            guard codes.addAny(lengths) else { throw .damaged }
        }

        // MARK: - Steps

        /// Undoes steps some rows at a time, so that all of it is still near when the next step needs it.
        private struct Undoing: Sendable {
            /// How many rows there can be at once.
            static let most = 32
            private let steps: [Step], width: Int
            private var near: [UInt32], above: [UInt32]
            private(set) var out: [UInt8], row = 0
            /// `nil` if there are few colours. Then the picture has another width until they are there.
            init?(_ steps: [Step], _ w: Int, _ h: Int) {
                for s in steps { if case .palette = s { return nil } }
                self.steps = steps; width = w; near = [UInt32](repeating: 0, count: w &* (Self.most &+ 1)); above = [UInt32](repeating: 0, count: w); out = [UInt8](repeating: 0, count: w &* h &* 4)
            }
            private static func write(_ p: Span<UInt32>, _ out: inout [UInt8], _ at: Int) { var o = out.mutableSpan, to = o.mutableBytes; WebP.write(p, &to, at) }
            private static func copy(_ p: Span<UInt32>, _ to: inout [UInt32], _ at: Int) { var o = to.mutableSpan; for i in p.indices { o[at &+ i] = p[i] } }
            mutating func add(_ p: Span<UInt32>) {
                var from = 0
                while from < p.count {
                    // The first row is the one above, as it is after the guess. Nobody else needs it.
                    let rows = row..<row &+ min((p.count &- from) / width, Self.most), n = rows.count &* width
                    Self.copy(p.extracting(from..<from &+ n), &near, width)
                    for s in steps.reversed() {
                        s.undo(&near, width, rows, rows.lowerBound &- 1)
                        if case .guess = s { Self.copy(near.span.extracting(n..<n &+ width), &above, 0) }
                    }
                    Self.write(near.span.extracting(width..<width &+ n), &out, row &* width &* 4)
                    Self.copy(above.span, &near, 0)
                    row = rows.upperBound; from &+= n
                }
            }
        }

        private static func unmix(_ p: inout [UInt32], _ w: Int, _ rows: Range<Int>, _ top: Int, _ n: Int, _ small: [UInt32]) {
            let across = w.shares(n)
            var o = p.mutableSpan
            for y in rows {
                let row = (y &- top) &* w
                for bx in 0..<across {
                    let m = small[(y &>> n) &* across &+ bx]
                    let greenRed = Int32(Int8(truncatingIfNeeded: m)), greenBlue = Int32(Int8(truncatingIfNeeded: m &>> 8)), redBlue = Int32(Int8(truncatingIfNeeded: m &>> 16))
                    for i in row &+ bx &<< n..<row &+ min(w, (bx &+ 1) &<< n) {
                        let v = o[i], g = Int32(Int8(truncatingIfNeeded: v &>> 8))
                        let r = Int32(truncatingIfNeeded: v &>> 16) &+ (greenRed &* g) &>> 5
                        let b = Int32(truncatingIfNeeded: v) &+ (greenBlue &* g) &>> 5 &+ (redBlue &* Int32(Int8(truncatingIfNeeded: r))) &>> 5
                        o[i] = v & 0xFF00_FF00 | UInt32(truncatingIfNeeded: r & 255) &<< 16 | UInt32(truncatingIfNeeded: b & 255)
                    }
                }
            }
        }

        private static func unguess(_ p: inout [UInt32], _ w: Int, _ rows: Range<Int>, _ top: Int, _ n: Int, _ small: [UInt32]) {
            let across = w.shares(n)
            var o = p.mutableSpan
            // Nothing is known about the first pixel, and those above and to the left have only one neighbour.
            if rows.lowerBound == 0 {
                let row = (0 &- top) &* w
                o[row] = o[row].plus(0xFF00_0000)
                for x in row &+ 1..<row &+ w { o[x] = o[x].plus(o[x &- 1]) }
            }
            for y in max(rows.lowerBound, 1)..<max(rows.upperBound, 1) {
                let row = (y &- top) &* w
                o[row] = o[row].plus(o[row &- w])
                for bx in 0..<across {
                    let from = row &+ max(1, bx &<< n), to = row &+ min(w, (bx &+ 1) &<< n)
                    if from >= to { continue }
                    // What is to the left, above, and above to either side.
                    @inline(__always) func go(_ o: inout MutableSpan<UInt32>, _ guess: (UInt32, UInt32, UInt32, UInt32) -> UInt32) {
                        var l = o[from &- 1], tl = o[from &- w &- 1], t = o[from &- w]
                        for i in from..<to { let tr = o[i &- w &+ 1]; l = o[i].plus(guess(l, t, tl, tr)); o[i] = l; tl = t; t = tr }
                    }
                    switch small[(y &>> n) &* across &+ bx] &>> 8 & 15 {
                    case 1: go(&o) { l, _, _, _ in l }
                    case 2: for i in from..<to { o[i] = o[i].plus(o[i &- w]) }
                    case 3: for i in from..<to { o[i] = o[i].plus(o[i &- w &+ 1]) }
                    case 4: for i in from..<to { o[i] = o[i].plus(o[i &- w &- 1]) }
                    case 5: go(&o) { l, t, _, tr in l.middle(tr).middle(t) }
                    case 6: go(&o) { l, _, tl, _ in l.middle(tl) }
                    case 7: go(&o) { l, t, _, _ in l.middle(t) }
                    case 8: for i in from..<to { o[i] = o[i].plus(o[i &- w &- 1].middle(o[i &- w])) }
                    case 9: for i in from..<to { o[i] = o[i].plus(o[i &- w].middle(o[i &- w &+ 1])) }
                    case 10: go(&o) { l, t, tl, tr in l.middle(tl).middle(t.middle(tr)) }
                    case 11, 12:
                        // What comes next waits for what came before, so that every step counts. With room between the bytes there are fewer.
                        let isNearer = small[(y &>> n) &* across &+ bx] &>> 8 & 15 == 11
                        var l = o[from &- 1].wide, tl = o[from &- w &- 1].wide
                        if isNearer {
                            for i in from..<to { let t = o[i &- w].wide; l = (o[i].wide &+ (t.far(tl) < l.far(tl) ? l : t)) & 0x00FF_00FF_00FF_00FF; o[i] = l.narrow; tl = t }
                        } else {
                            for i in from..<to { let t = o[i &- w].wide; l = (o[i].wide &+ (l &+ (t &+ 0x0100_0100_0100_0100 &- tl)).limited) & 0x00FF_00FF_00FF_00FF; o[i] = l.narrow; tl = t }
                        }
                    case 13: go(&o) { l, t, tl, _ in l.middle(t).leaningHalf(tl) }
                    default: for i in from..<to { o[i] = o[i].plus(0xFF00_0000) }
                    }
                }
            }
        }

        private static func colored(_ p: [UInt32], _ from: Int, _ w: Int, _ h: Int, _ colors: [UInt32], _ n: Int) -> [UInt32] {
            let size = 8 &>> n, mask = UInt32(1 &<< size &- 1), many = 1 &<< n
            return [UInt32](capacity: w &* h) { out in
                for y in 0..<h { for x in 0..<w { out.append(colors[Int(p[y &* from &+ x &>> n] &>> UInt32(8 &+ (x & (many &- 1)) &* size) & (n == 0 ? 255 : mask))]) } }
            }
        }
    }
}

extension Int {
    /// How many squares of 2ⁿ it takes to cover so many.
    fileprivate func shares(_ n: Int) -> Int { (self &+ 1 &<< n &- 1) &>> n }
}

extension PrefixCodes {
    /// Adds a code, or its only symbol if there is just one.
    fileprivate mutating func addAny(_ lengths: [UInt8]) -> Bool {
        let used = lengths.indices.lazy.filter { lengths[$0] > 0 }
        guard let first = used.first else { return false }
        if used.dropFirst().isEmpty { add(only: first); return true }
        return add(lengths[...])
    }
}

/// Four bytes at once.
extension UInt32 {
    @inline(__always) func plus(_ b: UInt32) -> UInt32 { (self & 0xFF00_FF00 &+ b & 0xFF00_FF00) & 0xFF00_FF00 | (self & 0x00FF_00FF &+ b & 0x00FF_00FF) & 0x00FF_00FF }
    @inline(__always) func minus(_ b: UInt32) -> UInt32 {
        (0x00FF_00FF &+ self & 0xFF00_FF00 &- b & 0xFF00_FF00) & 0xFF00_FF00 | (0xFF00_FF00 &+ self & 0x00FF_00FF &- b & 0x00FF_00FF) & 0x00FF_00FF
    }
    @inline(__always) func middle(_ b: UInt32) -> UInt32 { ((self ^ b) & 0xFEFE_FEFE) &>> 1 &+ self & b }
    @inline(__always) private func part(_ k: UInt32) -> Int32 { Int32(truncatingIfNeeded: self &>> k & 255) }
    /// The four bytes with a byte of room above each.
    @inline(__always) var wide: UInt64 { var v = UInt64(self); v = (v | v &<< 16) & 0x0000_FFFF_0000_FFFF; return (v | v &<< 8) & 0x00FF_00FF_00FF_00FF }
    /// The one of both neighbours that is nearer to what a plane through all three would give.
    @inline(__always) func nearer(_ t: UInt32, _ tl: UInt32) -> UInt32 { let c = tl.wide; return t.wide.far(c) < wide.far(c) ? self : t }
    @inline(__always) func leaning(_ t: UInt32, _ tl: UInt32) -> UInt32 { (wide &+ (t.wide &+ 0x0100_0100_0100_0100 &- tl.wide)).limited.narrow }
    /// - Parameter self: The average of both neighbours.
    @inline(__always) func leaningHalf(_ tl: UInt32) -> UInt32 {
        @inline(__always) func one(_ k: UInt32) -> Int32 { let a = part(k), d = a &- tl.part(k); return a &+ (d &- d &>> 31) &>> 1 }
        return Self.limited(one(0), one(8), one(16), one(24))
    }
    @inline(__always) private static func limited(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> UInt32 {
        @inline(__always) func one(_ v: Int32) -> UInt32 { UInt32(bitPattern: Swift.min(Swift.max(v, 0), 255)) }
        return one(a) | one(b) &<< 8 | one(c) &<< 16 | one(d) &<< 24
    }
}
extension UInt64 {
    @inline(__always) fileprivate var narrow: UInt32 { let v = (self | self &>> 8) & 0x0000_FFFF_0000_FFFF; return UInt32(truncatingIfNeeded: v | v &>> 16) }
    /// How different four bytes are from four others, all together.
    @inline(__always) fileprivate func far(_ b: UInt64) -> UInt64 {
        let ones: UInt64 = 0x0001_0001_0001_0001, d = self &+ ones &<< 8 &- b, less = ~(d &>> 8) & ones, all = less &<< 8 &- less
        return (((d ^ all) & 0x00FF_00FF_00FF_00FF &+ less) &* ones) &>> 48
    }
    /// Four numbers that are 256 too large, not less than 0 and not more than 255.
    @inline(__always) fileprivate var limited: UInt64 {
        let ones: UInt64 = 0x0001_0001_0001_0001, some = (self &>> 8) & ones, more = (self &>> 9) & ones
        return self & (some &<< 8 &- some) | (more &<< 8 &- more)
    }
}
