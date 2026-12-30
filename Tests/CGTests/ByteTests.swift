import ByteCodecs
import Foundation
import Testing

@Suite struct ByteTests {
    private static func noise(_ n: Int, _ seed: UInt64, _ range: UInt64 = 256) -> [UInt8] {
        var s = seed
        return (0..<n).map { _ in s ^= s << 13; s ^= s >> 7; s ^= s << 17; return UInt8(truncatingIfNeeded: s % range) }
    }

    @Test func `what was packed comes out again`() throws {
        let words = Array("fonts, glyphs and outlines; ".utf8)
        var texts: [[UInt8]] = [[], [7], [1, 2], words + words + words, [UInt8](repeating: 0, count: 200_000), Self.noise(5000, 3), Self.noise(12_000, 5, 6)]
        // Kinds of data that need codes of their own.
        texts.append(Self.noise(3000, 9, 4) + (0..<6000).flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0 &* 7)] } + Self.noise(3000, 11, 200) + Array(repeating: words, count: 60).flatMap { $0 })
        for t in texts {
            let packed = Brotli.compress(t)
            #expect(packed.count <= t.count + 16)
            #expect(try Brotli.decompress(packed.span, expecting: t.count) == t)
            // Deflate, read by us and by the system, which knows it without a wrapper.
            let older = Deflate.zlib(t)
            #expect(older.count <= t.count + 5 * (t.count / 65535 + 1) + 6)
            #expect(try Inflate.zlib(older.span, expecting: t.count) == t)
            if !t.isEmpty { #expect(try Array(NSData(data: Data(Deflate.raw(t))).decompressed(using: .zlib) as Data) == t) }
        }
        #expect(Deflate.zlib(Array("Wikipedia".utf8)).suffix(4) == [0x11, 0xE6, 0x03, 0x98])
    }

    @Test func `messages of one stream repeat each other`() throws {
        func bytes(_ hex: String) -> [UInt8] { let d = Array(hex.utf8).map { $0 < 58 ? $0 - 48 : $0 - 87 }; return stride(from: 0, to: d.count, by: 2).map { d[$0] << 4 | d[$0 + 1] } }
        // By zlib, each with a flush. The fourth is 120,000 bytes long, more than is kept.
        let packed = ["78daaa56ca2f50b23234d0514a51b2aa56ca484d2c2a494a4d2c89cfcc2b492d2a4bcc51b23231343235a8ad05000000ffff", "aa86a83404abcc2bcdc9a905000000ffff", "aa265a2f000000ffff",
            "ecc2010d00000c02a0acf7fd3bd8c004302eaf" + String(repeating: "aa", count: 115) + "ea58000000ffff", "000000ffff", "aa56ca2f50b232d0512a51b252828b2ad502000000ffff"].map(bytes)
        let hello = #"{"op":10,"d":{"heartbeat_interval":41250}}"#, texts = [hello, #"{"op":11,"d":null}"#, hello, String(repeating: "abc", count: 40_000), "", #"{"op":0,"t":"abcabcabc"}"#]
        for step in [1, 7, 1000] {
            var stream = ZlibStream(), got: [String] = []
            for _ in 0..<2 {
                for p in packed { for i in stride(from: 0, to: p.count, by: step) { if let m = try stream.decompress(Array(p[i..<min(i + step, p.count)]).span) { got.append(String(decoding: m, as: UTF8.self)) } } }
                #expect(got == texts)
                got = []; stream.reset()
            }
        }
        // Without the header, as WebSockets send it.
        var raw = ZlibStream(raw: true)
        let bare = Array(packed[0][2...]), answer = try raw.decompress(bare.span)
        #expect(answer == Array(hello.utf8))
        // The second message needs the first, and after an error nothing else comes.
        var late = ZlibStream(raw: true)
        for p in [packed[2], packed[0]] { #expect(throws: CodecError.damaged) { let part = p; _ = try late.decompress(part.span) } }
        // Not flushed: the last byte is only partly used.
        let bit: [UInt8] = [0x4A]
        try raw.append(bit.span)
        #expect(throws: CodecError.damaged) { try raw.inflatePending() }
        var small = ZlibStream(limit: 100_000)
        #expect(throws: CodecError.unsupported) { for p in packed { _ = try small.decompress(p.span) } }
    }

    @Test func `differences between versions are small`() throws {
        let old = Self.noise(60_000, 21, 90)
        var new = old
        new.replaceSubrange(30_000..<30_010, with: Self.noise(50, 23)); new[500] ^= 1
        let packed = Brotli.compress(new, after: old)
        #expect(packed.count < 200)
        #expect(try Brotli.decompress(packed.span, after: old.span, expecting: new.count) == new)
    }

    @Test func `what unpacks to too much is refused`() throws {
        let packed = Deflate.zlib([UInt8](repeating: 7, count: 5_000_000)), exact = try Inflate.zlib(packed.span, limit: 5_000_000)
        #expect(packed.count < 10_000 && exact.count == 5_000_000)
        #expect(throws: CodecError.damaged) { _ = try Inflate.zlib(packed.span, limit: 4_999_999) }
        #expect(throws: CodecError.damaged) { _ = try Inflate.zlib(packed.span, limit: 1000) }
    }
}
