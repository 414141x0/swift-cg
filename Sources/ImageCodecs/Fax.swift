// ImageCodecs/Fax.swift
// How fax machines pack black and white, which TIFF files have, too: only the lengths of runs, or how they differ from the row above.

import ByteCodecs

enum Fax {
    enum Kind { case plain, group3(isMixed: Bool), group4 }

    /// The codes of both colours: in the upper four bits how long each is, for runs of 0 to 63, and then of 64, 128 and so on up to 2560.
    private static func codes(_ isBlack: Bool) -> InlineArray<104, UInt16> {
        isBlack ? [
            0xA037, 0x3002, 0x2003, 0x2002, 0x3003, 0x4003, 0x4002, 0x5003, 0x6005, 0x6004, 0x7004, 0x7005, 0x7007, 0x8004, 0x8007, 0x9018, 0xA017, 0xA018,
            0xA008, 0xB067, 0xB068, 0xB06C, 0xB037, 0xB028, 0xB017, 0xB018, 0xC0CA, 0xC0CB, 0xC0CC, 0xC0CD, 0xC068, 0xC069, 0xC06A, 0xC06B, 0xC0D2, 0xC0D3,
            0xC0D4, 0xC0D5, 0xC0D6, 0xC0D7, 0xC06C, 0xC06D, 0xC0DA, 0xC0DB, 0xC054, 0xC055, 0xC056, 0xC057, 0xC064, 0xC065, 0xC052, 0xC053, 0xC024, 0xC037,
            0xC038, 0xC027, 0xC028, 0xC058, 0xC059, 0xC02B, 0xC02C, 0xC05A, 0xC066, 0xC067, 0xA00F, 0xC0C8, 0xC0C9, 0xC05B, 0xC033, 0xC034, 0xC035, 0xD06C,
            0xD06D, 0xD04A, 0xD04B, 0xD04C, 0xD04D, 0xD072, 0xD073, 0xD074, 0xD075, 0xD076, 0xD077, 0xD052, 0xD053, 0xD054, 0xD055, 0xD05A, 0xD05B, 0xD064,
            0xD065, 0xB008, 0xB00C, 0xB00D, 0xC012, 0xC013, 0xC014, 0xC015, 0xC016, 0xC017, 0xC01C, 0xC01D, 0xC01E, 0xC01F
        ] : [
            0x8035, 0x6007, 0x4007, 0x4008, 0x400B, 0x400C, 0x400E, 0x400F, 0x5013, 0x5014, 0x5007, 0x5008, 0x6008, 0x6003, 0x6034, 0x6035, 0x602A, 0x602B,
            0x7027, 0x700C, 0x7008, 0x7017, 0x7003, 0x7004, 0x7028, 0x702B, 0x7013, 0x7024, 0x7018, 0x8002, 0x8003, 0x801A, 0x801B, 0x8012, 0x8013, 0x8014,
            0x8015, 0x8016, 0x8017, 0x8028, 0x8029, 0x802A, 0x802B, 0x802C, 0x802D, 0x8004, 0x8005, 0x800A, 0x800B, 0x8052, 0x8053, 0x8054, 0x8055, 0x8024,
            0x8025, 0x8058, 0x8059, 0x805A, 0x805B, 0x804A, 0x804B, 0x8032, 0x8033, 0x8034, 0x501B, 0x5012, 0x6017, 0x7037, 0x8036, 0x8037, 0x8064, 0x8065,
            0x8068, 0x8067, 0x90CC, 0x90CD, 0x90D2, 0x90D3, 0x90D4, 0x90D5, 0x90D6, 0x90D7, 0x90D8, 0x90D9, 0x90DA, 0x90DB, 0x9098, 0x9099, 0x909A, 0x6018,
            0x909B, 0xB008, 0xB00C, 0xB00D, 0xC012, 0xC013, 0xC014, 0xC015, 0xC016, 0xC017, 0xC01C, 0xC01D, 0xC01E, 0xC01F
        ]
    }
    /// What each thirteen bits start with: how long the code is, and above that the run.
    private static func table(_ isBlack: Bool) -> [UInt16] {
        let codes = codes(isBlack)
        var out = [UInt16](repeating: 0, count: 8192)
        for i in 0..<104 {
            let n = Int(codes[i] &>> 12), from = Int(codes[i] & 0xFFF) &<< (13 &- n), run = i < 64 ? i : (i &- 63) &* 64
            for k in from..<from &+ 1 &<< (13 &- n) { out[k] = UInt16(run &<< 4 | n) }
        }
        return out
    }

    /// Rows of bits, where black is 1. Whatever can't be read stays white.
    static func decode(_ data: Span<UInt8>, _ w: Int, _ h: Int, _ kind: Kind) -> [UInt8] {
        let b = ByteView(data), stride = (w &+ 7) / 8, white = table(false), black = table(true), end = data.count &* 8
        var out = [UInt8](repeating: 0, count: stride &* h), at = 0
        // Where the colour changes, first from white to black, and behind the end for as long as anybody looks.
        var above = [Int](repeating: w, count: w &+ 4), row = above
        func peek(_ n: Int) -> Int {
            let i = at &>> 3
            var v = 0
            for k in 0..<4 { v = v &<< 8 | b.u8(i &+ k) }
            return v &>> (32 &- n &- at & 7) & (1 &<< n &- 1)
        }
        func run(_ isBlack: Bool) -> Int? {
            var sum = 0
            while true {
                let e = Int((isBlack ? black : white)[peek(13)])
                if e == 0 || at >= end { return nil }
                at &+= e & 15; sum &+= e &>> 4
                if e &>> 4 < 64 { return sum }
            }
        }
        for y in 0..<h {
            var isMixed = false
            switch kind {
            case .plain: at = (at &+ 7) & ~7
            case .group4: isMixed = true
            case .group3(let mixed):
                // A row starts with eleven zeros or more and a one.
                while at < end, peek(12) == 0 { at &+= 1 }
                if peek(12) == 1 { at &+= 12; if mixed { isMixed = peek(1) == 0; at &+= 1 } } else { isMixed = false }
            }
            if at >= end { break }
            var x = 0, isBlack = false, n = 0, i = 0, isRight = true
            func change(_ to: Int) {
                x = min(max(to, x), w)
                // Twice at the same place is no change.
                if n > 0, row[n &- 1] == x { n &-= 1 } else if n < w &+ 2 { row[n] = x; n &+= 1 }
                isBlack.toggle()
            }
            while x < w, isRight {
                if !isMixed {
                    guard let r = run(isBlack) else { isRight = false; break }
                    change(x &+ r)
                    continue
                }
                // The next change above that is to the right, and to the other colour.
                i = max(0, i &- 3)
                if i & 1 != (isBlack ? 1 : 0) { i &+= 1 }
                while above[i] < w, above[i] <= x, x > 0 || n > 0 { i &+= 2 }
                let next = above[i], p = peek(7)
                if p &>> 6 == 1 { at &+= 1; change(next) }
                else if p &>> 4 == 3 { at &+= 3; change(next &+ 1) }
                else if p &>> 4 == 2 { at &+= 3; change(next &- 1) }
                else if p &>> 4 == 1 {
                    at &+= 3
                    guard let r = run(isBlack), let s = run(!isBlack) else { isRight = false; break }
                    change(x &+ r); change(x &+ s)
                } else if p &>> 3 == 1 { at &+= 4; x = i &+ 1 < above.count ? above[i &+ 1] : w }
                else if p &>> 1 == 3 { at &+= 6; change(next &+ 2) }
                else if p &>> 1 == 2 { at &+= 6; change(next &- 2) }
                else if p == 3 { at &+= 7; change(next &+ 3) }
                else if p == 2 { at &+= 7; change(next &- 3) }
                else { isRight = false }
            }
            for k in n..<w &+ 4 { row[k] = w }
            var k = 0
            while k < n {
                // From here to the next one it is black.
                for x in row[k]..<max(row[k], row[k &+ 1]) { out[y &* stride &+ x &>> 3] |= 0x80 &>> UInt8(x & 7) }
                k &+= 2
            }
            swap(&above, &row)
            if !isRight {
                if case .group3 = kind { while at < end, peek(12) != 1 { at &+= 1 } } else { break }
            }
        }
        return out
    }
}
