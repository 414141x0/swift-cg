// CG/Font.swift
// The file of a font, and what it says about itself.

public typealias CGGlyph = UInt16
public typealias CGFontIndex = UInt16
public let kCGFontIndexInvalid = CGFontIndex.max, kCGGlyphMax = CGGlyph.max

/// Numbers are in font units.
public final class CGFont: Sendable {
    private struct Table: Sendable { let tag: UInt32, start: Int, length: Int }
    /// The whole file.
    public let data: [UInt8]
    private let tables: [Table]
    public let unitsPerEm: Int32, numberOfGlyphs: Int
    public let ascent: Int32, descent: Int32, leading: Int32
    public let fontBBox: CGRect
    public let postScriptName: String?, fullName: String?

    /// `nil` if it isn't an OpenType font. From a collection, it takes the first one.
    public init?(_ provider: CGDataProvider) {
        guard let d = provider.data else { return nil }
        func number(_ at: Int, _ n: Int) -> Int {
            guard at >= 0, at + n <= d.count else { return 0 }
            var v = 0
            for i in 0..<n { v = v << 8 | Int(d[at + i]) }
            return v
        }
        func short(_ at: Int) -> Int32 { Int32(Int16(truncatingIfNeeded: number(at, 2))) }
        let start = number(0, 4) == 0x7474_6366 ? number(12, 4) : 0, kind = number(start, 4)
        guard [0x0001_0000, 0x4F54_544F, 0x7472_7565].contains(kind) else { return nil }
        var tables: [Table] = []
        for i in 0..<number(start + 4, 2) {
            let at = start + 12 + i * 16, t = Table(tag: UInt32(number(at, 4)), start: number(at + 8, 4), length: number(at + 12, 4))
            if t.start <= d.count, t.length <= d.count - t.start { tables.append(t) }
        }
        func table(_ tag: UInt32, _ size: Int) -> Int? { tables.first { $0.tag == tag && $0.length >= size }?.start }
        guard let head = table(0x6865_6164, 54), let maxp = table(0x6D61_7870, 6) else { return nil }
        data = d
        self.tables = tables
        unitsPerEm = Int32(number(head + 18, 2)); numberOfGlyphs = number(maxp + 4, 2)
        let x = CGFloat(short(head + 36)), y = CGFloat(short(head + 38))
        fontBBox = CGRect(x: x, y: y, width: CGFloat(short(head + 40)) - x, height: CGFloat(short(head + 42)) - y)
        if let h = table(0x6868_6561, 36) { ascent = short(h + 4); descent = short(h + 6); leading = short(h + 8) } else { ascent = 0; descent = 0; leading = 0 }
        let name = table(0x6E61_6D65, 6)
        func string(_ id: Int) -> String? {
            guard let n = name else { return nil }
            var best: (rank: Int, text: String)? = nil
            for i in 0..<number(n + 2, 2) where number(n + 6 + i * 12 + 6, 2) == id {
                let r = n + 6 + i * 12, platform = number(r, 2), at = n + number(n + 4, 2) + number(r + 10, 2), length = number(r + 8, 2)
                // English first.
                let rank = platform == 3 && number(r + 4, 2) == 0x409 ? 3 : platform == 1 && number(r + 4, 2) == 0 ? 2 : 1
                if rank <= best?.rank ?? 0 || at + length > d.count { continue }
                if platform == 1 { best = (rank, String(decoding: d[at..<at + length].map { $0 < 128 ? $0 : 63 }, as: UTF8.self)) }
                else { best = (rank, String(decoding: (0..<length / 2).map { UInt16(number(at + $0 * 2, 2)) }, as: UTF16.self)) }
            }
            return best?.text
        }
        postScriptName = string(6); fullName = string(4)
    }

    /// The four letters of each table as one number.
    public var tableTags: [UInt32]? { tables.map { $0.tag } }
    public func table(for tag: UInt32) -> [UInt8]? { tables.first { $0.tag == tag }.map { Array(data[$0.start..<$0.start + $0.length]) } }
}
