// Raster/Blur.swift
// Soft edges.

import SIMDKit

extension Mask {
    /// The mask with a soft edge, as much larger as that is wide: the bell curve of `deviation`, cut off at twice that.
    public func blurred(_ deviation: Float) -> Mask {
        let r = Int((deviation * 2).rounded(.up))
        if r < 1 || rect.isEmpty { return self }
        var bell = (0...r).map { FloatMath.exp(-Float($0 &* $0) / (2 * deviation * deviation)) }
        let whole = bell.reduce(-bell[0]) { $0 + 2 * $1 }
        for i in bell.indices { bell[i] /= whole }
        let w = rect.width, h = rect.height, size = PixelRect(x: rect.x &- r, y: rect.y &- r, width: w &+ 2 &* r, height: h &+ 2 &* r)
        // Turned on its side both times, so that there is only one direction.
        let across = Self.pass(pixels.map { Float($0) }, w, h, bell), all = Self.pass(across, h, size.width, bell)
        return Mask(rect: size, pixels: all.map { UInt8(min($0 + 0.5, 255)) })
    }
    /// Blurs each row, and writes it as a column.
    private static func pass(_ from: [Float], _ w: Int, _ h: Int, _ bell: [Float]) -> [Float] {
        let r = bell.count &- 1, n = w &+ 2 &* r
        var out = [Float](repeating: 0, count: n &* h), line = [Float](repeating: 0, count: w &+ 4 &* r &+ 8), to = out.mutableSpan
        for y in 0..<h {
            // Rows that are empty stay so.
            var isEmpty = true
            for x in 0..<w { let v = from[y &* w &+ x]; line[x &+ 2 &* r] = v; if v != 0 { isEmpty = false } }
            if isEmpty { continue }
            let all = line.span.bytes, share = bell.span
            var x = 0
            while x < n {
                func eight(_ i: Int) -> SIMD8<Float> { all.load(fromByteOffset: i &* 4, as: SIMD8<Float>.self) }
                var sum = eight(x &+ r) * share[0]
                for k in 1...r { sum += (eight(x &+ r &- k) + eight(x &+ r &+ k)) * share[k] }
                for k in 0..<min(8, n &- x) { to[(x &+ k) &* h &+ y] = sum[k] }
                x &+= 8
            }
        }
        return out
    }
}

extension FloatMath {
    public static func exp(_ v: Float) -> Float {
        let all = Double(v) * 1.4426950408889634, whole = all.rounded(), r = (all - whole) * 0.6931471805599453
        guard whole.magnitude < 126 else { return whole > 0 ? .infinity : 0 }
        let e = 1 + r * (1 + r * (1 / 2.0 + r * (1 / 6.0 + r * (1 / 24.0 + r * (1 / 120.0 + r / 720)))))
        return Float(e * Double(sign: .plus, exponent: Int(whole), significand: 1))
    }
}

extension Bitmap {
    /// How opaque each pixel is.
    public var opacities: [UInt8] { [UInt8](capacity: width &* height) { out in for i in 0..<width &* height { out.append(pixels[i &* 4 &+ 3]) } } }
}
extension DeepBitmap {
    public var opacities: [UInt8] { pixels.map { UInt8(min(max($0.w, 0), 1) * 255 + 0.5) } }
}
