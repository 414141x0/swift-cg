// Raster/Compositing.swift
// Putting one picture on top of another, in all the ways of the W3C's Compositing and Blending recommendation.

import SIMDKit

/// What a gradient looks like past its ends.
public enum ColorExtendMode: UInt8, Sendable { case pad, `repeat`, reflect }

/// How a layer goes together with what is below it.
public enum ColorCompositeMode: UInt8, Sendable {
    case clear, src, dest, srcOver, destOver, srcIn, destIn, srcOut, destOut, srcAtop, destAtop, xor, plus
    case screen, overlay, darken, lighten, colorDodge, colorBurn, hardLight, softLight, difference, exclusion, multiply
    case hue, saturation, color, luminosity
    /// Not in the recommendation, but in Core Graphics. The last three are like those above, except that light isn't cut off before the opacity is applied, and that there is no sharp bend in the soft one.
    case plusDarker, openDodge, openBurn, smoothLight
}

extension ColorCompositeMode {
    /// The colour of a pixel after putting `s` on `b`. All colours are multiplied by their opacity.
    /// - Parameter isOpen: Whether colours can be brighter than white.
    @inline(__always) func composite(_ s: SIMD4<Float>, over b: SIMD4<Float>, isOpen: Bool = false) -> SIMD4<Float> {
        let sa = s.w, ba = b.w
        switch self {
        case .clear: return .zero
        case .src: return s
        case .dest: return b
        case .srcOver: return s + b * (1 - sa)
        case .destOver: return b + s * (1 - ba)
        case .srcIn: return s * ba
        case .destIn: return b * sa
        case .srcOut: return s * (1 - ba)
        case .destOut: return b * (1 - sa)
        case .srcAtop: return s * ba + b * (1 - sa)
        case .destAtop: return b * sa + s * (1 - ba)
        case .xor: return s * (1 - ba) + b * (1 - sa)
        case .plus: return (s + b).lesser(isOpen ? SIMD4(.infinity, .infinity, .infinity, 1) : SIMD4(repeating: 1))
        case .plusDarker:
            // As much darker as both are together.
            let sum = s + b, a = min(1, sum.w)
            return (sum - (sum.w - a)).greater(.zero).replacing(with: a, where: SIMDMask([false, false, false, true]))
        case .screen: return s + b - s * b
        case .multiply: return s * b + s * (1 - ba) + b * (1 - sa)
        default: break
        }
        // The others mix the bare colours where both are, and leave them alone elsewhere.
        let outside = s * (1 - ba) + b * (1 - sa)
        if sa == 0 || ba == 0 { return outside }
        let cs = s / sa, cb = b / ba
        var m = SIMD4<Float>()
        switch self {
        case .hue: m = Self.setLuminosity(Self.setSaturation(cs, Self.saturation(cb)), Self.luminosity(cb), isOpen)
        case .saturation: m = Self.setLuminosity(Self.setSaturation(cb, Self.saturation(cs)), Self.luminosity(cb), isOpen)
        case .color: m = Self.setLuminosity(cs, Self.luminosity(cb), isOpen)
        case .luminosity: m = Self.setLuminosity(cb, Self.luminosity(cs), isOpen)
        default: for i in 0..<3 { m[i] = blend(cs[i], cb[i]) }
        }
        m.w = 1
        let all = outside + m * (sa * ba)
        // Dividing by nearly nothing makes any amount of light.
        return isOpen && (self == .openDodge || self == .openBurn) ? all.lesser(SIMD4(repeating: 1)).greater(.zero) : all
    }

    private func blend(_ s: Float, _ b: Float) -> Float {
        func hardLight(_ s: Float, _ b: Float) -> Float { s <= 0.5 ? b * 2 * s : b + (2 * s - 1) - b * (2 * s - 1) }
        switch self {
        case .overlay: return hardLight(b, s)
        case .hardLight: return hardLight(s, b)
        case .darken: return min(s, b)
        case .lighten: return max(s, b)
        case .colorDodge: return b == 0 ? 0 : s >= 1 ? 1 : min(1, b / (1 - s))
        case .openDodge: return b == 0 ? 0 : b / max(1 - s, 1e-6)
        case .openBurn: return b >= 1 ? 1 : 1 - (1 - b) / max(s, 1e-6)
        case .smoothLight: return b * (b + 2 * s * (1 - b))
        case .colorBurn: return b >= 1 ? 1 : s <= 0 ? 0 : 1 - min(1, (1 - b) / s)
        case .softLight:
            if s <= 0.5 { return b - (1 - 2 * s) * b * (1 - b) }
            let d = b <= 0.25 ? ((16 * b - 12) * b + 4) * b : b.squareRoot()
            return b + (2 * s - 1) * (d - b)
        case .difference: return (s - b).magnitude
        case .exclusion: return s + b - 2 * s * b
        default: return s
        }
    }

    private static func luminosity(_ c: SIMD4<Float>) -> Float { 0.3 * c.x + 0.59 * c.y + 0.11 * c.z }
    private static func saturation(_ c: SIMD4<Float>) -> Float { max(c.x, c.y, c.z) - min(c.x, c.y, c.z) }
    private static func setLuminosity(_ c: SIMD4<Float>, _ l: Float, _ isOpen: Bool) -> SIMD4<Float> {
        let d = l - luminosity(c)
        var r = c + d
        if isOpen { return r }
        let low = min(r.x, r.y, r.z), high = max(r.x, r.y, r.z)
        if low < 0 { r = (r - l) * (l / (l - low)) + l }
        if high > 1 { r = (r - l) * ((1 - l) / (high - l)) + l }
        return r
    }
    private static func setSaturation(_ c: SIMD4<Float>, _ s: Float) -> SIMD4<Float> {
        let low = min(c.x, c.y, c.z), range = saturation(c)
        return range > 0 ? (c - low) * (s / range) : .zero
    }
}
