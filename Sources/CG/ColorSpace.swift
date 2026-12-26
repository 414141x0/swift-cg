// CG/ColorSpace.swift
// What the numbers of a colour mean.

import Raster

public enum CGColorSpaceModel: Int32, Sendable { case unknown = -1, monochrome, rgb, cmyk, lab, deviceN, indexed, pattern, XYZ }
public enum CGColorRenderingIntent: Int32, Sendable { case defaultIntent, absoluteColorimetric, relativeColorimetric, perceptual, saturation }

/// From the numbers of a colour to amounts of light, and back.
enum ColorCurve: Equatable, Sendable {
    case linear, sRGB, gamma(Double)
    /// `(a * v + b) ^ g` from `d` on, and `c * v` before that.
    case bent(g: Double, a: Double, b: Double, c: Double, d: Double)
    case table([Float])
    /// Those of HDR video. 1 is the white of paper, 203 cd/m².
    case pq, hlg

    func decoded(_ v: Double) -> Double {
        switch self {
        case .linear: v
        case .sRGB: v <= 0.04045 ? v / 12.92 : Maths.power((v + 0.055) / 1.055, 2.4)
        case .gamma(let g): Maths.power(v, g)
        case .bent(let g, let a, let b, let c, let d): v >= d ? Maths.power(a * v + b, g) : c * v
        case .table(let t): Self.look(t, v)
        case .pq:
            { let p = Maths.power(v, 32 / 2523.0); return Maths.power(max(p - 0.8359375, 0) / (18.8515625 - 18.6875 * p), 8192 / 1305.0) * (10_000 / 203) }()
        case .hlg: v <= 0.5 ? v * v / 3 : (Maths.exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12
        }
    }
    func encoded(_ v: Double) -> Double {
        switch self {
        case .linear: v
        case .sRGB: v <= 0.0031308 ? v * 12.92 : 1.055 * Maths.power(v, 1 / 2.4) - 0.055
        case .gamma(let g): Maths.power(v, 1 / g)
        case .bent(let g, let a, let b, let c, let d): c > 0 && v < c * d ? v / c : (Maths.power(v, 1 / g) - b) / a
        case .table(let t): Self.find(t, v)
        case .pq:
            { let p = Maths.power(min(v * (203 / 10_000), 1), 1305 / 8192.0); return Maths.power((0.8359375 + 18.8515625 * p) / (1 + 18.6875 * p), 2523 / 32.0) }()
        case .hlg: v <= 1 / 12.0 ? (3 * v).squareRoot() : 0.17883277 * Maths.log(12 * v - 0.28466892) + 0.55991073
        }
    }
    private static func look(_ t: [Float], _ v: Double) -> Double {
        let at = min(max(v, 0), 1) * Double(t.count - 1), i = min(Int(at), t.count - 2), k = at - Double(i)
        return Double(t[i]) * (1 - k) + Double(t[i + 1]) * k
    }
    private static func find(_ t: [Float], _ v: Double) -> Double {
        var low = 0, high = t.count - 1
        while high - low > 1 { let m = (low + high) / 2; if Double(t[m]) <= v { low = m } else { high = m } }
        let a = Double(t[low]), b = Double(t[high])
        return (Double(low) + (b > a ? min(max((v - a) / (b - a), 0), 1) : 0)) / Double(t.count - 1)
    }
}

public final class CGColorSpace: Sendable {
    public static let sRGB = "kCGColorSpaceSRGB", linearSRGB = "kCGColorSpaceLinearSRGB", extendedSRGB = "kCGColorSpaceExtendedSRGB", extendedLinearSRGB = "kCGColorSpaceExtendedLinearSRGB"
    public static let displayP3 = "kCGColorSpaceDisplayP3", linearDisplayP3 = "kCGColorSpaceLinearDisplayP3", extendedDisplayP3 = "kCGColorSpaceExtendedDisplayP3", extendedLinearDisplayP3 = "kCGColorSpaceExtendedLinearDisplayP3"
    public static let displayP3_PQ = "kCGColorSpaceDisplayP3_PQ", displayP3_HLG = "kCGColorSpaceDisplayP3_HLG", dcip3 = "kCGColorSpaceDCIP3"
    public static let itur_709 = "kCGColorSpaceITUR_709", itur_709_PQ = "kCGColorSpaceITUR_709_PQ", itur_709_HLG = "kCGColorSpaceITUR_709_HLG", coreMedia709 = "kCGColorSpaceCoreMedia709"
    public static let itur_2020 = "kCGColorSpaceITUR_2020", itur_2020_sRGBGamma = "kCGColorSpaceITUR_2020_sRGBGamma", linearITUR_2020 = "kCGColorSpaceLinearITUR_2020", extendedITUR_2020 = "kCGColorSpaceExtendedITUR_2020"
    public static let extendedLinearITUR_2020 = "kCGColorSpaceExtendedLinearITUR_2020", itur_2100_PQ = "kCGColorSpaceITUR_2100_PQ", itur_2100_HLG = "kCGColorSpaceITUR_2100_HLG"
    public static let adobeRGB1998 = "kCGColorSpaceAdobeRGB1998", rommrgb = "kCGColorSpaceROMMRGB", acescgLinear = "kCGColorSpaceACESCGLinear", genericRGBLinear = "kCGColorSpaceGenericRGBLinear"
    public static let genericGrayGamma2_2 = "kCGColorSpaceGenericGrayGamma2_2", linearGray = "kCGColorSpaceLinearGray", extendedGray = "kCGColorSpaceExtendedGray", extendedLinearGray = "kCGColorSpaceExtendedLinearGray"
    public static let genericCMYK = "kCGColorSpaceGenericCMYK", genericLab = "kCGColorSpaceGenericLab", genericXYZ = "kCGColorSpaceGenericXYZ"

    /// The XYZ values of red, green and blue under D50.
    struct Primaries: Equatable, Sendable {
        var r: SIMD3<Double>, g: SIMD3<Double>, b: SIMD3<Double>
        static let sRGB = Primaries(r: [0.436065673828125, 0.2224884033203125, 0.013916015625], g: [0.3851470947265625, 0.7168731689453125, 0.097076416015625], b: [0.14306640625, 0.06060791015625, 0.7140960693359375])
        static let p3 = Primaries(r: [0.5151214599609375, 0.2411956787109375, -0.0010528564453125], g: [0.2919769287109375, 0.6922454833984375, 0.0418853759765625], b: [0.1571044921875, 0.0665740966796875, 0.7840728759765625])
        static let rec2020 = Primaries(r: [0.6734771728515625, 0.2790374755859375, -0.0019378662109375], g: [0.1656646728515625, 0.6753387451171875, 0.0299835205078125], b: [0.1250457763671875, 0.0456085205078125, 0.796844482421875])
        static let generic = Primaries(r: [0.4542999267578125, 0.2425994873046875, 0.014801025390625], g: [0.353302001953125, 0.6743927001953125, 0.09039306640625], b: [0.1566009521484375, 0.083404541015625, 0.7194976806640625])
        static let adobe = Primaries(r: [0.6097412109375, 0.3111114501953125, 0.01947021484375], g: [0.2052764892578125, 0.62567138671875, 0.0608673095703125], b: [0.1491851806640625, 0.0632171630859375, 0.74456787109375])
        static let cinema = Primaries(r: [0.4861602783203125, 0.2266845703125, -0.0008087158203125], g: [0.3238525390625, 0.7103271484375, 0.0432281494140625], b: [0.1541900634765625, 0.06298828125, 0.782470703125])
        static let romm = Primaries(r: [0.79766845703125, 0.2880401611328125, 0], g: [0.13519287109375, 0.711883544921875, 0], b: [0.0313568115234375, 9.1552734375e-05, 0.8251953125])
        static let aces = Primaries(r: [0.68988037109375, 0.284515380859375, -0.00604248046875], g: [0.1497650146484375, 0.67169189453125, 0.010009765625], b: [0.1245574951171875, 0.043792724609375, 0.8209381103515625])

        func light(_ c: SIMD3<Double>) -> SIMD3<Double> { r * c.x + g * c.y + b * c.z }
        /// How much of each makes this light. `nil` if they can't make every colour.
        var inverse: Primaries? {
            func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
            let x = cross(g, b), y = cross(b, r), z = cross(r, g), d = (r * x).sum()
            if d.magnitude < 1e-9 { return nil }
            return Primaries(r: SIMD3(x.x, y.x, z.x) / d, g: SIMD3(x.y, y.y, z.y) / d, b: SIMD3(x.z, y.z, z.z) / d)
        }
    }
    static let white = SIMD3(0.9642028808593750, 1, 0.8249053955078125)
    enum Kind: Sendable {
        case gray, cmyk, xyz, rgb(Primaries, inverse: Primaries)
        /// The least and most of `a` and `b`.
        case lab(SIMD4<Double>)
        case indexed(CGColorSpace, last: Int, table: [UInt8]), pattern(CGColorSpace?)
    }
    let kind: Kind, curve: ColorCurve
    /// Whether numbers less than 0 and more than 1 mean something, too.
    let isExtended: Bool
    public let name: String?

    private init(_ name: String?, _ kind: Kind, _ curve: ColorCurve = .linear, isExtended: Bool = false) { self.name = name; self.kind = kind; self.curve = curve; self.isExtended = isExtended }
    private static func rgb(_ name: String?, _ p: Primaries, _ curve: ColorCurve, isExtended: Bool = false) -> CGColorSpace { CGColorSpace(name, .rgb(p, inverse: p.inverse ?? p), curve, isExtended: isExtended) }

    static let srgb = rgb(sRGB, .sRGB, .sRGB), flat = rgb(extendedLinearSRGB, .sRGB, .linear, isExtended: true), generic = rgb("kCGColorSpaceGenericRGB", .generic, .gamma(1.8007813))
    static let gray = CGColorSpace(genericGrayGamma2_2, .gray, .sRGB), oldGray = CGColorSpace(nil, .gray, .gamma(1.8007813)), cmyk = CGColorSpace(genericCMYK, .cmyk, .sRGB)
    static let deviceRGB = rgb("kCGColorSpaceDeviceRGB", .sRGB, .sRGB), deviceGray = CGColorSpace("kCGColorSpaceDeviceGray", .gray, .sRGB), deviceCMYK = CGColorSpace("kCGColorSpaceDeviceCMYK", .cmyk, .sRGB)

    /// One of the spaces that have a name. `nil` for others.
    public convenience init?(name: String) {
        let s: CGColorSpace
        switch name {
        case Self.sRGB: s = .srgb
        case Self.linearSRGB: s = .rgb(name, .sRGB, .linear)
        case Self.extendedSRGB: s = .rgb(name, .sRGB, .sRGB, isExtended: true)
        case Self.extendedLinearSRGB: s = .flat
        case Self.displayP3: s = .rgb(name, .p3, .sRGB)
        case Self.linearDisplayP3: s = .rgb(name, .p3, .linear)
        case Self.extendedDisplayP3: s = .rgb(name, .p3, .sRGB, isExtended: true)
        case Self.extendedLinearDisplayP3: s = .rgb(name, .p3, .linear, isExtended: true)
        case Self.displayP3_PQ: s = .rgb(name, .p3, .pq)
        case Self.displayP3_HLG: s = .rgb(name, .p3, .hlg)
        case Self.dcip3: s = .rgb(name, .cinema, .gamma(2.6))
        case Self.itur_709: s = .rgb(name, .sRGB, .gamma(2.4))
        case Self.itur_709_PQ: s = .rgb(name, .sRGB, .pq)
        case Self.itur_709_HLG: s = .rgb(name, .sRGB, .hlg)
        case Self.coreMedia709: s = .rgb(name, .sRGB, .gamma(1.9609375))
        case Self.itur_2020: s = .rgb(name, .rec2020, .gamma(2.4))
        case Self.itur_2020_sRGBGamma: s = .rgb(name, .rec2020, .sRGB)
        case Self.linearITUR_2020: s = .rgb(name, .rec2020, .linear)
        case Self.extendedITUR_2020: s = .rgb(name, .rec2020, .gamma(2.4), isExtended: true)
        case Self.extendedLinearITUR_2020: s = .rgb(name, .rec2020, .linear, isExtended: true)
        case Self.itur_2100_PQ: s = .rgb(name, .rec2020, .pq)
        case Self.itur_2100_HLG: s = .rgb(name, .rec2020, .hlg)
        case Self.adobeRGB1998: s = .rgb(name, .adobe, .gamma(2.19921875))
        case Self.rommrgb: s = .rgb(name, .romm, .bent(g: 1.8, a: 1, b: 0, c: 0.0625, d: 0.001953125))
        case Self.acescgLinear: s = .rgb(name, .aces, .linear)
        case Self.genericRGBLinear: s = .rgb(name, .generic, .linear)
        case "kCGColorSpaceGenericRGB": s = .generic
        case Self.genericGrayGamma2_2: s = .gray
        case Self.linearGray: s = CGColorSpace(name, .gray)
        case Self.extendedGray: s = CGColorSpace(name, .gray, .sRGB, isExtended: true)
        case Self.extendedLinearGray: s = CGColorSpace(name, .gray, isExtended: true)
        case Self.genericCMYK: s = .cmyk
        case Self.genericLab: s = CGColorSpace(name, .lab(SIMD4(-128, 128, -128, 128)))
        case Self.genericXYZ: s = CGColorSpace(name, .xyz, isExtended: true)
        case "kCGColorSpaceDeviceRGB": s = .deviceRGB
        case "kCGColorSpaceDeviceGray": s = .deviceGray
        case "kCGColorSpaceDeviceCMYK": s = .deviceCMYK
        default: return nil
        }
        self.init(name, s.kind, s.curve, isExtended: s.isExtended)
    }
    /// Colours that are numbers in a table of colours of another space, which has `last + 1` of them.
    public convenience init?(indexedBaseSpace base: CGColorSpace, last: Int, colorTable: [UInt8]) {
        guard (0...255).contains(last), colorTable.count >= (last + 1) * base.numberOfComponents else { return nil }
        self.init(nil, .indexed(base, last: last, table: colorTable))
    }
    /// For patterns, and for those of one colour also the space of that.
    public convenience init?(patternBaseSpace: CGColorSpace?) { self.init(nil, .pattern(patternBaseSpace)) }
    /// - Parameters:
    ///   - whitePoint: Its X, Y and Z, which are only known, not used.
    ///   - range: The least and most of `a` and `b`.
    public convenience init?(labWhitePoint whitePoint: [CGFloat], blackPoint: [CGFloat]?, range: [CGFloat]?) {
        guard whitePoint.count == 3 else { return nil }
        let r = range ?? [-100, 100, -100, 100]
        guard r.count == 4 else { return nil }
        self.init(nil, .lab(SIMD4(r[0], r[1], r[2], r[3])))
    }
    public convenience init?(calibratedGrayWhitePoint: [CGFloat], blackPoint: [CGFloat]?, gamma: CGFloat) {
        if calibratedGrayWhitePoint.count != 3 || gamma <= 0 { return nil }
        self.init(nil, .gray, .gamma(gamma))
    }

    public var model: CGColorSpaceModel {
        switch kind { case .gray: .monochrome; case .rgb: .rgb; case .cmyk: .cmyk; case .xyz: .XYZ; case .lab: .lab; case .indexed: .indexed; case .pattern: .pattern }
    }
    public var numberOfComponents: Int { switch kind { case .gray, .indexed: 1; case .cmyk: 4; case .pattern(let base): base?.numberOfComponents ?? 0; default: 3 } }
    public var baseColorSpace: CGColorSpace? { switch kind { case .indexed(let b, _, _): b; case .pattern(let b): b; default: nil } }
    public var colorTable: [UInt8]? { if case .indexed(let b, let last, let t) = kind { Array(t[..<((last + 1) * b.numberOfComponents)]) } else { nil } }
    /// Whether it has more colours than sRGB.
    public var isWideGamutRGB: Bool { if case .rgb(let p, _) = kind { isExtended || p != .sRGB && p != .generic } else { false } }
    public func isHDR() -> Bool { curve == .pq || curve == .hlg }
    public var supportsOutput: Bool { switch kind { case .gray, .rgb, .cmyk: true; default: false } }

    /// Whether numbers mean the same in both.
    func matches(_ o: CGColorSpace) -> Bool {
        if self === o { return true }
        guard curve == o.curve else { return false }
        switch (kind, o.kind) {
        case (.gray, .gray), (.cmyk, .cmyk), (.xyz, .xyz), (.lab, .lab): return true
        case (.rgb(let a, _), .rgb(let b, _)): return a == b
        case (.indexed(let a, let n, let s), .indexed(let b, let m, let t)): return n == m && s == t && a.matches(b)
        case (.pattern(let a), .pattern(let b)): return a == b
        default: return false
        }
    }

    // MARK: Conversions

    private func decoded(_ v: Double) -> Double { v < 0 ? isExtended ? -curve.decoded(-v) : curve.decoded(0) : curve.decoded(isExtended ? v : min(v, 1)) }
    private func encoded(_ v: Double) -> Double { v < 0 ? isExtended ? -curve.encoded(-v) : 0 : isExtended ? curve.encoded(v) : min(curve.encoded(v), 1) }

    /// The light of a colour under D50, where 1 is white.
    func light(_ c: SIMD4<Double>) -> SIMD3<Double> {
        switch kind {
        case .gray: return Self.white * decoded(c.x)
        case .xyz: return SIMD3(c.x, c.y, c.z)
        case .cmyk: return Self.srgb.light(SIMD4((1 - c.x) * (1 - c.w), (1 - c.y) * (1 - c.w), (1 - c.z) * (1 - c.w), 0))
        case .rgb(let p, _):
            let v = SIMD3(decoded(c.x), decoded(c.y), decoded(c.z))
            return p.light(curve == .hlg ? v * Self.brightening(v, p, 0.2) * (1000 / 203) : v)
        case .lab:
            let y = (c.x + 16) / 116, x = y + c.y / 500, z = y - c.z / 200
            func f(_ v: Double) -> Double { v > 6 / 29.0 ? v * v * v : (v - 4 / 29.0) * (108 / 841) }
            return Self.white * SIMD3(f(x), f(y), f(z))
        case .indexed(let base, let last, let table):
            let n = base.numberOfComponents, i = min(max(Int(c.x.rounded()), 0), last) * n
            var v = SIMD4<Double>.zero
            for k in 0..<min(n, 4) { v[k] = Double(table[i + k]) / 255 }
            return base.light(v)
        case .pattern: return .zero
        }
    }
    func color(of light: SIMD3<Double>) -> SIMD4<Double> {
        switch kind {
        case .gray: return SIMD4(encoded(light.y), 0, 0, 0)
        case .xyz: return SIMD4(light, 0)
        case .cmyk:
            let v = Self.srgb.color(of: light), k = 1 - max(v.x, v.y, v.z)
            return k >= 1 ? SIMD4(0, 0, 0, 1) : SIMD4(1 - v.x / (1 - k), 1 - v.y / (1 - k), 1 - v.z / (1 - k), k)
        case .rgb(let p, let inverse):
            var v = inverse.light(light)
            if curve == .hlg { v = SIMD3(max(v.x, 0), max(v.y, 0), max(v.z, 0)) * (203 / 1000); v /= max(Self.brightening(v, p, 1 / 6.0), 1e-9) }
            return SIMD4(encoded(v.x), encoded(v.y), encoded(v.z), 0)
        case .lab(let r):
            let v = light / Self.white
            func f(_ v: Double) -> Double { v > 216 / 24389.0 ? Maths.power(v, 1 / 3.0) : v * (841 / 108) + 4 / 29.0 }
            let y = f(v.y)
            return SIMD4(116 * y - 16, min(max(500 * (f(v.x) - y), r[0]), r[1]), min(max(200 * (y - f(v.z)), r[2]), r[3]), 0)
        case .indexed(let base, let last, let table):
            // The nearest one there is.
            let v = base.color(of: light), n = base.numberOfComponents
            var best = 0, least = Double.infinity
            for i in 0...last {
                var d = 0.0
                for k in 0..<min(n, 4) { let e = Double(table[i * n + k]) / 255 - v[k]; d += e * e }
                if d < least { least = d; best = i }
            }
            return SIMD4(Double(best), 0, 0, 0)
        case .pattern: return .zero
        }
    }
    /// HLG shows bright colours brighter, by how bright the whole colour is.
    private static func brightening(_ v: SIMD3<Double>, _ p: Primaries, _ power: Double) -> Double {
        Maths.power((max(v.x, v.y, v.z) + p.r.y * v.x + p.g.y * v.y + p.b.y * v.z) / 2, power)
    }
    /// The same colour in another space.
    func convert(_ c: SIMD4<Double>, to o: CGColorSpace) -> SIMD4<Double> {
        if matches(o) { return isExtended && !o.isExtended ? c.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1)) : c }
        // Grey is the same amount of everything.
        if case .gray = kind {
            let v = decoded(c.x)
            if case .gray = o.kind { return SIMD4(o.encoded(v), 0, 0, 0) }
            if case .rgb = o.kind, o.curve != .hlg { let e = o.encoded(v); return SIMD4(e, e, e, 0) }
        }
        if case .rgb(let p, _) = kind, case .rgb(let q, _) = o.kind, p == q, curve != .hlg, o.curve != .hlg { return SIMD4(o.encoded(decoded(c.x)), o.encoded(decoded(c.y)), o.encoded(decoded(c.z)), 0) }
        return o.color(of: light(c))
    }
    func convert(_ c: [CGFloat], to o: CGColorSpace) -> [CGFloat] {
        var v = SIMD4<Double>.zero
        for i in 0..<min(c.count, 4) { v[i] = c[i] }
        let r = convert(v, to: o)
        return (0..<min(o.numberOfComponents, 4)).map { r[$0] }
    }

    /// Every pixel of a picture, from one space to another.
    func convert(_ image: Bitmap, to o: CGColorSpace) -> Bitmap {
        if matches(o) { return image }
        var out = image
        if case .rgb(let p, _) = kind, case .rgb(_, let q) = o.kind, curve != .hlg, o.curve != .hlg {
            // Curves are looked up: each byte on the way in, and 4096 steps with what is between them on the way out.
            let first = (0..<256).map { Float(decoded(Double($0) / 255)) }, last = (0...4097).map { Float(o.encoded(Double($0) / 4096)) * 255 }
            func column(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(SIMD3<Float>(q.light(v)), 0) }
            let r = column(p.r), g = column(p.g), b = column(p.b), from = first.span, to = last.span
            var all = out.pixels.mutableSpan
            var bytes = all.mutableBytes, i = 0, old = SIMD4<UInt8>.zero, new = old
            while i &+ 4 <= bytes.byteCount {
                let c = bytes.bytes.load(fromByteOffset: i, as: SIMD4<UInt8>.self)
                if c != old {
                    old = c
                    // Multiplied by the opacity, a colour has to be taken apart first.
                    let a = Int(c.w), k = a == 255 || a == 0 ? 1 : 255 / Float(a)
                    @inline(__always) func one(_ v: UInt8) -> Float { a == 255 ? from[Int(v)] : from[min(Int(Float(v) * k + 0.5), 255)] }
                    let v = r * one(c.x) + g * one(c.y) + b * one(c.z)
                    @inline(__always) func done(_ v: Float) -> UInt8 {
                        let at = min(max(v, 0), 1) * 4096, n = Int(at), f = at - Float(n), e = to[n] * (1 - f) + to[n &+ 1] * f
                        return UInt8(min(e / k + 0.5, 255))
                    }
                    new = SIMD4(done(v.x), done(v.y), done(v.z), c.w)
                }
                bytes.storeBytes(of: new, toByteOffset: i, as: SIMD4<UInt8>.self)
                i &+= 4
            }
            return out
        }
        var old = SIMD4<UInt8>.zero, new = old
        for i in stride(from: 0, to: image.pixels.count, by: 4) {
            let p = SIMD4(image.pixels[i], image.pixels[i + 1], image.pixels[i + 2], image.pixels[i + 3])
            if p != old {
                old = p
                let a = Double(max(p.w, 1)), v = pixel(convert(SIMD4(Double(p.x), Double(p.y), Double(p.z), 0) / a, to: o), in: o) * a
                new = SIMD4(UInt8(v.x + 0.5), UInt8(v.y + 0.5), UInt8(v.z + 0.5), p.w)
            }
            for k in 0..<4 { out.pixels[i + k] = new[k] }
        }
        return out
    }
    func convert(_ image: DeepBitmap, to o: CGColorSpace) -> DeepBitmap {
        if matches(o), !isExtended || o.isExtended { return image }
        var out = image, old = SIMD4<Float>.zero, new = old
        for i in image.pixels.indices {
            let p = image.pixels[i]
            if p != old {
                old = p
                let a = Double(max(p.w, 1e-6))
                new = SIMD4<Float>(pixel(convert(SIMD4<Double>(p) / a, to: o), in: o) * a)
                new.w = p.w
            }
            out.pixels[i] = new
        }
        return out
    }
    /// As it is in the pixels of a picture: in a grey one, all three are the same.
    private func pixel(_ v: SIMD4<Double>, in o: CGColorSpace) -> SIMD4<Double> {
        let c = o.model == .monochrome ? SIMD4(v.x, v.x, v.x, 0) : v
        return o.isExtended ? c : c.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1))
    }
}

public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { .deviceRGB }
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { .deviceGray }
public func CGColorSpaceCreateDeviceCMYK() -> CGColorSpace { .deviceCMYK }
public func CGColorSpaceUsesExtendedRange(_ s: CGColorSpace) -> Bool { s.isExtended }

extension CGColorSpace: Equatable {
    public static func == (a: CGColorSpace, b: CGColorSpace) -> Bool { a.name == b.name && a.isExtended == b.isExtended && a.matches(b) }
}

// MARK: - Profiles

extension CGColorSpace {
    /// From an ICC profile, as pictures bring them. Those of three primaries and a curve for each, and those of grey, are read as they are. `nil` for others, which need tables, except for those of print: they are taken for ours.
    public convenience init?(iccData d: [UInt8]) {
        func number(_ at: Int, _ n: Int = 4) -> Int {
            guard at >= 0, at + n <= d.count else { return 0 }
            return d[at..<at + n].reduce(0) { $0 << 8 | Int($1) }
        }
        func fixed(_ at: Int) -> Double { Double(Int32(truncatingIfNeeded: number(at))) / 65536 }
        guard d.count >= 132, number(36) == 0x6163_7370 else { return nil }
        let count = number(128)
        func tag(_ name: Int) -> Int? {
            for i in 0..<min(count, 100) where number(132 + i * 12) == name { let at = number(136 + i * 12); return at < d.count - 8 ? at : nil }
            return nil
        }
        func curve(_ name: Int) -> ColorCurve? {
            guard let at = tag(name) else { return nil }
            if number(at) == 0x7061_7261 {
                let v = (0..<7).map { fixed(at + 12 + $0 * 4) }
                switch number(at + 8, 2) {
                case 0: return v[0] == 1 ? .linear : .gamma(v[0])
                case 1: return .bent(g: v[0], a: v[1], b: v[2], c: 0, d: -v[2] / v[1])
                case 3, 4:
                    let c = ColorCurve.bent(g: v[0], a: v[1], b: v[2], c: v[3], d: v[4])
                    return (v[0] - 2.4).magnitude < 1e-3 && (v[4] - 0.04045).magnitude < 1e-3 ? .sRGB : c
                default: return nil
                }
            }
            guard number(at) == 0x6375_7276 else { return nil }
            let n = number(at + 8)
            if n == 0 { return .linear }
            if n == 1 { let g = Double(number(at + 12, 2)) / 256; return g == 1 ? .linear : .gamma(g) }
            guard n <= 65536, at + 12 + n * 2 <= d.count else { return nil }
            let t = (0..<n).map { Float(number(at + 12 + $0 * 2, 2)) / 65535 }
            // Most of them are this one.
            let isKnown = stride(from: 0, to: n, by: max(n / 64, 1)).allSatisfy { (Double(t[$0]) - ColorCurve.sRGB.decoded(Double($0) / Double(n - 1))).magnitude < 5e-4 }
            return isKnown ? .sRGB : .table(t)
        }
        switch number(16) {
        case 0x4752_4159: // GRAY
            guard let c = curve(0x6B54_5243) else { return nil }
            self.init(nil, .gray, c)
        case 0x5247_4220: // RGB
            func column(_ name: Int) -> SIMD3<Double>? { tag(name).map { SIMD3(fixed($0 + 8), fixed($0 + 12), fixed($0 + 16)) } }
            guard let c = curve(0x7254_5243), let r = column(0x7258_595A), let g = column(0x6758_595A), let b = column(0x6258_595A) else { return nil }
            let known = [Primaries.sRGB, .p3, .rec2020, .adobe].first { p in [(p.r, r), (p.g, g), (p.b, b)].allSatisfy { let e = $0 - $1; return (e * e).sum() < 1e-6 } }
            let p = known ?? Primaries(r: r, g: g, b: b)
            guard let inverse = p.inverse else { return nil }
            let name: String? = switch (known, c) { case (.sRGB?, .sRGB): Self.sRGB; case (.p3?, .sRGB): Self.displayP3; case (.adobe?, _): Self.adobeRGB1998; default: nil }
            self.init(name, .rgb(p, inverse: inverse), c)
        case 0x434D_594B: self.init(nil, .cmyk, .sRGB)
        default: return nil
        }
    }

    /// A profile for pictures, if primaries and a curve say everything.
    public func copyICCData() -> [UInt8]? {
        let columns: [(String, SIMD3<Double>)], white = Self.white
        switch kind {
        case .rgb(let p, _): columns = [("rXYZ", p.r), ("gXYZ", p.g), ("bXYZ", p.b), ("wtpt", white)]
        case .gray: columns = [("wtpt", white)]
        default: return nil
        }
        func word(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
        func fixed(_ v: Double) -> [UInt8] { word(Int((v * 65536).rounded())) }
        func parameters(_ kind: Int, _ v: [Double]) -> [UInt8] { Array("para".utf8) + word(0) + [0, UInt8(kind), 0, 0] + v.flatMap { fixed($0) } }
        let curve: [UInt8]
        switch self.curve {
        case .linear: curve = parameters(0, [1])
        case .gamma(let g): curve = parameters(0, [g])
        case .sRGB: curve = parameters(3, [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045])
        case .bent(let g, let a, let b, let c, let d): curve = parameters(3, [g, a, b, c, d])
        case .table(let t): curve = Array("curv".utf8) + word(0) + word(t.count) + t.flatMap { v in Array(word(Int(v * 65535 + 0.5))[2...]) }
        case .pq, .hlg: return nil
        }
        func text(_ s: String) -> [UInt8] {
            let u = s.utf16.flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] }
            return Array("mluc".utf8) + word(0) + word(1) + word(12) + Array("enUS".utf8) + word(u.count) + word(28) + u
        }
        var blocks: [([String], [UInt8])] = [(["desc"], text((name ?? "Colours").replacing("kCGColorSpace"))), (["cprt"], text("No copyright"))]
        for (n, v) in columns { blocks.append(([n], Array("XYZ ".utf8) + word(0) + fixed(v.x) + fixed(v.y) + fixed(v.z))) }
        blocks.append((columns.count == 1 ? ["kTRC"] : ["rTRC", "gTRC", "bTRC"], curve))
        let tags = blocks.reduce(0) { $0 + $1.0.count }
        var at = 132 + tags * 12, list = word(tags), body: [UInt8] = []
        for (names, b) in blocks {
            for n in names { list += Array(n.utf8) + word(at) + word(b.count) }
            body += b
            while body.count & 3 != 0 { body.append(0) }
            at = 132 + tags * 12 + body.count
        }
        var head = word(132 + tags * 12 + body.count) + word(0) + word(0x0430_0000) + Array("mntr".utf8) + Array((columns.count == 1 ? "GRAY" : "RGB ").utf8) + Array("XYZ ".utf8)
        head += [UInt8](repeating: 0, count: 12) + Array("acsp".utf8) + [UInt8](repeating: 0, count: 28)
        head += fixed(white.x) + fixed(white.y) + fixed(white.z)
        head += [UInt8](repeating: 0, count: 128 - head.count)
        return head + list + body
    }
}
extension String {
    /// Without what it begins with.
    fileprivate func replacing(_ prefix: String) -> String { utf8.starts(with: prefix.utf8) ? String(decoding: utf8.dropFirst(prefix.utf8.count), as: UTF8.self) : self }
}
