// ImageCodecs/JPEGParallel.swift
// One JPEG picture, read by several cores.

import _Concurrency
public import ByteCodecs
public import Raster

extension JPEG {
    /// Reads a picture with all the cores there are, if it is worth it. The pixels are the same.
    ///
    /// Nothing in a JPEG file says where in it which part of the picture is. But whoever starts to read at a wrong place soon stumbles upon a
    /// right one, and then goes on as if nothing had happened. So everybody starts somewhere, and looks where the others came by.
    public static func decode(concurrently data: [UInt8]) async throws(CodecError) -> Bitmap {
        var read = Picture()
        guard data.count > 1 << 16, try info(data.span).depth == 8, let start = try? read.read(data.span, isSmall: false, stopsAtScan: true), read.width &* read.height > 1 << 19 else { return try decode(data.span) }
        let p = read, across = p.parts[0].across / p.parts[0].h, down = p.parts[0].down / p.parts[0].v
        guard let index = await Index(data, start, p, count: across &* down) else { return try decode(data.span) }

        // More than there are cores that are quick, so that nobody waits for long.
        let bands = min(down / 2, 24)
        let pieces = await withTaskGroup(of: (Int, [UInt8]).self) { group in
            for i in 0..<bands {
                let rows = down &* i / bands..<down &* (i &+ 1) / bands
                group.addTask {
                    var q = p
                    // What is larger in the picture than in the file needs a look at its neighbours.
                    let more = p.vMax == 1 ? rows : max(0, rows.lowerBound &- 1)..<min(down, rows.upperBound &+ 1), first = more.lowerBound &* across
                    let start = index.mark(first, data.span, p)
                    let samples = straight(data.span, start, p, rows: more, isSmall: false, &q.parts).0
                    return (i, colored(samples.span.bytes, q, rows: rows.lowerBound &* 8 &* p.vMax..<min(p.height, rows.upperBound &* 8 &* p.vMax)))
                }
            }
            var out = [[UInt8]](repeating: [], count: bands)
            for await (i, piece) in group { out[i] = piece }
            return out
        }
        var pixels: [UInt8] = []
        pixels.reserveCapacity(p.width &* p.height &* 4)
        for piece in pieces { pixels += piece }
        return Bitmap(width: p.width, height: p.height, pixels: pixels)
    }

    /// Knows from where to read every unit.
    private struct Index: Sendable {
        /// Units that somebody came by.
        private struct Track: Sendable {
            /// The state before each, of which the last `overlap` belong to the next one as well.
            var marks: [Mark] = [], own = 0
            /// Which unit of the picture the first one is, the first one that is right, and what its averages lack.
            var shift = 0, first = 0, missing = InlineArray<4, Int32>(repeating: 0)
        }
        private static let overlap = 256
        private var tracks: [Track] = [], interval = 0

        /// `nil` if somebody never came to a right place, as in a damaged file.
        init?(_ data: [UInt8], _ start: Int, _ p: Picture, count: Int) async {
            if p.interval > 0 { interval = p.interval; tracks = [Self.restarts(data.span, start, interval)]; return }
            let parts = 16, size = (data.count &- start) / parts
            tracks = await withTaskGroup(of: (Int, Track).self) { group in
                for i in 0..<parts {
                    group.addTask {
                        var m = Mark(at: start &+ i &* size), t = Track(), still = 0
                        let span = data.span, steps = JPEG.steps(p.parts, 8), end = i == parts &- 1 ? .max : start &+ (i &+ 1) &* size
                        t.marks.reserveCapacity(count / parts &* 2)
                        // Not into the middle of a byte that is written as two.
                        if i > 0, span[m.at] == 0, span[m.at &- 1] == 0xFF { m.at &+= 1 }
                        while m.at < end, t.marks.count < count, still < 64 {
                            let at = m.at
                            t.marks.append(m); Self.pass(span, &m, p, steps)
                            still = m.at == at ? still &+ 1 : 0
                        }
                        t.own = t.marks.count
                        if i < parts &- 1 { for _ in 0..<Self.overlap { t.marks.append(m); Self.pass(span, &m, p, steps) } }
                        return (i, t)
                    }
                }
                var out = [Track](repeating: Track(), count: parts)
                for await (i, t) in group { out[i] = t }
                return out
            }
            // Where two came by the same place, they agree from there on.
            let span = data.span
            for i in 1..<parts {
                let old = tracks[i &- 1]
                var a = old.own, b = 0
                while true {
                    guard a < old.marks.count, b < min(tracks[i].marks.count, Self.overlap &* 2) else { return nil }
                    let x = old.marks[a].position(span), y = tracks[i].marks[b].position(span)
                    if x == y { break }
                    if x < y { a &+= 1 } else { b &+= 1 }
                }
                tracks[i].shift = old.shift &+ a &- b; tracks[i].first = old.shift &+ a
                for k in 0..<4 { tracks[i].missing[k] = old.marks[a].last[k] &+ old.missing[k] &- tracks[i].marks[b].last[k] }
            }
            guard let last = tracks.last, last.shift &+ last.marks.count >= count else { return nil }
        }

        /// Those pictures that start anew from time to time say where.
        private static func restarts(_ data: Span<UInt8>, _ start: Int, _ interval: Int) -> Track {
            let raw = data.bytes
            var t = Track(), m = Mark(at: start), at = start
            m.left = interval
            t.marks.append(m)
            while at &+ 17 <= data.count {
                let v = raw.load(fromByteOffset: at, as: SIMD16<UInt8>.self), next = raw.load(fromByteOffset: at &+ 1, as: SIMD16<UInt8>.self)
                let found = (v .== SIMD16(repeating: 0xFF)) .& ((next & 0xF8) .== SIMD16(repeating: 0xD0))
                if found != SIMDMask(repeating: false) { for i in 0..<16 where found[i] { m.at = at &+ i &+ 2; t.marks.append(m) } }
                at &+= 16
            }
            return t
        }

        func mark(_ unit: Int, _ data: Span<UInt8>, _ p: Picture) -> Mark {
            if interval > 0 {
                var m = tracks[0].marks[min(unit / interval, tracks[0].marks.count &- 1)]
                let steps = JPEG.steps(p.parts, 8)
                for _ in 0..<unit % interval { Self.pass(data, &m, p, steps) }
                return m
            }
            let t = tracks[tracks.lastIndex { $0.first <= unit } ?? 0]
            var m = t.marks[min(unit &- t.shift, t.marks.count &- 1)]
            for k in 0..<4 { m.last[k] &+= t.missing[k] }
            return m
        }

        /// Reads a unit without looking at what is in it.
        @inline(__always)
        private static func pass(_ data: Span<UInt8>, _ m: inout Mark, _ p: borrowing Picture, _ steps: [Step]) {
            var bits = Bits(data, m), block = [Int16]()
            if m.left == 0 { bits.restart(); m.last = InlineArray(repeating: 0); m.left = p.interval }
            if m.left > 0 { m.left &-= 1 }
            for s in steps { var none = block.mutableSpan; _ = bits.block(&none, p.codes[s.dc], p.codes[s.ac], &m.last[s.component], isKept: false) }
            m.at = bits.at; m.bits = bits.bits; m.count = bits.count
        }
    }
}
