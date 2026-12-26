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

    @Test func `differences between versions are small`() throws {
        let old = Self.noise(60_000, 21, 90)
        var new = old
        new.replaceSubrange(30_000..<30_010, with: Self.noise(50, 23)); new[500] ^= 1
        let packed = Brotli.compress(new, after: old)
        #expect(packed.count < 200)
        #expect(try Brotli.decompress(packed.span, after: old.span, expecting: new.count) == new)
    }
}
