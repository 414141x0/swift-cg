// ImageCodecs/JPEGLossless.swift
// JPEG pictures that lose nothing, with up to 16 bits, as cameras and hospitals make them. All they have in common with the others are the codes.

import ByteCodecs
import Raster

extension JPEG {
    /// The samples of a scan, all components of a pixel together, and where the scan ends.
    /// - Parameters:
    ///   - predictor: What a sample is compared with, from 1 to 7.
    ///   - low: How many of the lowest bits are missing.
    static func lossless(_ data: Span<UInt8>, at: Int, _ picture: borrowing Picture, predictor: Int, low: Int) -> ([UInt16], Int) {
        let n = picture.parts.count, width = picture.width, stride = width &* n
        var out = [UInt16](repeating: 0, count: stride &* picture.height), bits = Bits(data, at: at), left = picture.interval, isFirst = true
        let half: Int32 = 1 &<< Int32(max(picture.depth &- low &- 1, 0)), codes = picture.parts.map { $0.dc }
        var o = out.mutableSpan
        for y in 0..<picture.height {
            for x in 0..<width {
                if picture.interval > 0 { if left == 0 { bits.restart(); left = picture.interval; isFirst = true }; left &-= 1 }
                let row = y &* stride &+ x &* n
                for c in 0..<n {
                    let i = row &+ c, size = bits.symbol(picture.codes[codes[c]])
                    let new = size == 16 ? 32768 : bits.number(min(size, 15))
                    let a = x > 0 ? Int32(o[i &- n]) : 0, b = y > 0 ? Int32(o[i &- stride]) : 0
                    let guess: Int32
                    if isFirst { guess = x > 0 ? a : half } else if x == 0 { guess = b } else {
                        let d = Int32(o[i &- stride &- n])
                        guess = switch predictor {
                        case 1: a
                        case 2: b
                        case 3: d
                        case 4: a &+ b &- d
                        case 5: a &+ (b &- d) &>> 1
                        case 6: b &+ (a &- d) &>> 1
                        default: (a &+ b) &>> 1
                        }
                    }
                    o[i] = UInt16(truncatingIfNeeded: guess &+ new)
                }
            }
            // The first row has nothing above, and what comes after it has.
            isFirst = false
        }
        if low > 0 { for i in o.indices { o[i] &<<= UInt16(low) } }
        return (out, end(data, bits.at))
    }

    /// The pixels of such a picture.
    static func pixels(_ samples: [UInt16], _ picture: borrowing Picture, isDeep: Bool) -> ImagePixels {
        let n = picture.parts.count, s = samples.span, count = picture.width &* picture.height, most = Int(1 &<< picture.depth &- 1), isGray = n < 3
        if isDeep, picture.depth > 8 {
            let k = 1 / Float(most)
            return .deep(DeepBitmap(width: picture.width, height: picture.height, pixels: (0..<count).map { i in
                let r = Float(s[i &* n]) * k
                return isGray ? SIMD4(r, r, r, 1) : SIMD4(r, Float(s[i &* n &+ 1]) * k, Float(s[i &* n &+ 2]) * k, 1)
            }))
        }
        var out: [UInt8] = []
        out.reserveCapacity(count &* 4)
        for i in 0..<count {
            for k in 0..<3 { out.append(UInt8(truncatingIfNeeded: (Int(s[i &* n &+ (isGray ? 0 : k)]) &* 255 &+ most / 2) / most)) }
            out.append(255)
        }
        return .plain(Bitmap(width: picture.width, height: picture.height, pixels: out))
    }
}
