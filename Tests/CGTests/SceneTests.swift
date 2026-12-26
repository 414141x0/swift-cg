import AppleScenes
import OwnScenes
import Testing

@Suite struct SceneTests {
    /// The numbers of a picture, where 1 is as much as 255 in others.
    static func numbers(_ b: [UInt8], _ k: OwnScenes.Kind) -> [Double] {
        switch k {
        case .bytes, .blueFirst, .gray: b.map { Double($0) }
        case .words: stride(from: 0, to: b.count, by: 2).map { Double(UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8) / 257 }
        case .halves: stride(from: 0, to: b.count, by: 2).map { i in
            let v = UInt16(b[i]) | UInt16(b[i + 1]) << 8, e = Int(v >> 10 & 31), m = Double(v & 1023) / 1024
            return (v >> 15 == 1 ? -255 : 255) * (e == 0 ? m * 0x1p-14 : (1 + m) * Double(sign: .plus, exponent: e - 15, significand: 1))
        }
        case .floats: stride(from: 0, to: b.count, by: 4).map { i in 255 * Double(Float(bitPattern: (0..<4).reduce(0) { $0 | UInt32(b[i + $1]) << UInt32(8 * $1) })) }
        }
    }
    @Test(arguments: OwnScenes.scenes.indices, OwnScenes.Kind.allCases) func `looks like Apple's`(_ i: Int, _ k: OwnScenes.Kind) {
        let a = Self.numbers(AppleScenes.Kind(rawValue: k.rawValue)!.bytes(AppleScenes.scenes[i]), k), b = Self.numbers(k.bytes(OwnScenes.scenes[i]), k)
        var sum = 0.0, worst = 0.0, many = 0
        for (x, y) in zip(a, b) { let d = (x - y).magnitude; sum += d; worst = max(worst, d); if d > 30 { many += 1 } }
        let mean = sum / Double(a.count)
        #expect(a.count == b.count && mean < 1 && many * 150 < a.count, "\(OwnScenes.scenes[i].name), \(k): mean \(mean), worst \(worst), \(many) far off")
    }
    @Test func `colours are Apple's`() {
        for (a, b) in zip(AppleScenes.colors(), OwnScenes.colors()) {
            let d = zip(a.values, b.values).map { ($0 - $1).magnitude }.max()!, most = a.values.map(\.magnitude).max()!
            #expect(a.values.count == b.values.count && d < 0.007 * max(most, 1), "\(b.name): \(b.values) instead of \(a.values)")
        }
    }
}
