# swift-cg

2D drawing on the processor with the API of Core Graphics, and the files that pictures come in: paths and what they have in common, strokes, clips, gradients, shadows, patterns, images, layers and blend modes, into bitmaps with 8, 16 or 32 bits for each number. Written from scratch in memory-safe Swift, works in Embedded Swift, and depends on nothing but [swift-simd](https://github.com/414141x0/swift-simd) and [swift-parallel](https://github.com/414141x0/swift-parallel).

```swift
import CG

let context = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.setFillColor(CGColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 1))
context.addPath(CGPath(roundedRect: CGRect(x: 20, y: 20, width: 160, height: 160), cornerWidth: 24, cornerHeight: 24, transform: nil))
context.fillPath()
let pixels = context.data        // [UInt8]
```

| Module | |
|---|---|
| `CG` | `CGContext`, `CGPath`, `CGColor`, `CGColorSpace`, `CGGradient`, `CGShading`, `CGFunction`, `CGPattern`, `CGLayer`, `CGImage`, `CGFont`, `CGAffineTransform` and the geometry types, with Apple's names, parameters and results |
| `Raster` | What is underneath, to use directly: `Path`, `Stroker`, `CoverageBuilder`, `Canvas`, `DeepCanvas`, gradients and 32 ways to blend, in `Float` with y pointing down |
| `CGImageIO` | `CGImageSource` and `CGImageDestination`: pictures from files and into them, with what a camera says about them, and small versions |
| `ImageCodecs` | PNG, JPEG, WebP, TIFF, GIF, BMP and thirteen others, to use directly |
| `ByteCodecs` | Deflate and Brotli, both ways, streams of messages (`ZlibStream`), ZIP archives, and checksums |

## Files

```swift
import CGImageIO

let source = CGImageSource(data: bytes)!                    // [UInt8]
let picture = source.image(), small = source.thumbnail(size: 200)
source.info()?.orientation                                  // 6
source.info()?.tags[.exif, 0x829D]                          // .numbers([1.8])

let file = CGImageDestination(type: "public.jpeg")!
file.add(source, quality: 0.9) { $0.tags = [] }             // The same picture without where it was taken
let copy = file.finalize()
```

| | Reads | Writes |
|---|---|---|
| PNG | all kinds, interlaced too, with movement | 8 and 16 bits, with movement |
| JPEG | baseline, progressive and lossless up to 16 bits, grey, RGB and CMYK | baseline, with the smallest codes |
| WebP | with loss and without, opacity, movement | without loss, a third smaller than PNG |
| TIFF | 1 to 32 bits, fractions of 16 to 64, strips and tiles, several pages, files of more than 4 GB, brightness apart from colour; unpacked, PackBits, LZW, Deflate, JPEG and fax | 8 and 16 bits, Deflate |
| GIF | everything, with movement | movement, each picture with its own 256 colours |
| BMP, ICO, CUR | 1 to 32 bits, PNG inside | 24 and 32 bits; PNG inside |
| QOI, Targa, PBM, PGM, PPM, PAM | everything | 8 bits |
| ICNS, DDS (BC1 to BC5), Radiance HDR, farbfeld, PCX, SGI, WBMP, OTB, XBM, XPM, OpenRaster | what is common | |

Colour profiles, orientation, density and EXIF come along where a format has them. HEIC is in a package of its own, with the codec of films that it stands on (`swift-media`). There is no AVIF or JPEG XL, no arithmetic coding or 12 bits in JPEG with loss, and WebP isn't written with loss. What a file says is an `ImageInfo` instead of a dictionary of anything.

Large pictures can be shared among cores, with the same result: `try await file.pixels(concurrentlyAt: 0)` for JPEG and WebP, `await JPEG.encode(concurrently: bitmap, quality: 0.9)` and `await PNG.encode(concurrently: bitmap)`.

## Colour

`CGColorSpace` has Apple's named spaces: sRGB, Display P3, Adobe RGB, ROMM, ACEScg, BT.709, BT.2020 and BT.2100 with PQ and HLG, Lab, XYZ and grey, their linear and extended kinds, indexed ones, and what an ICC profile describes. A context with floating-point numbers and an extended space keeps colours that are brighter than white or outside of sRGB:

```swift
let hdr = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 16, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue)!
```

## Where it differs from Apple's

- Memory is an array instead of a pointer: `context.data` and `CGDataProvider` use `[UInt8]`, arrays of colours are `[CGColor]`, and the element of `CGPath.applyWithBlock` has its points in place. `CGPattern` and `CGFunction` take closures instead of functions for C.
- Coverage is exact to about a thousandth of a pixel, so edges can differ from Apple's by a few levels out of 255.
- Boolean operations on paths are done with whole numbers on a fine grid, so they can't fail for shapes that nearly touch, and give back curves. `lineSubtracting` keeps lines that are entirely outside of the shape; Apple's gives back nothing then.
- Gradients are mixed in their own colour space whatever that of the context is, and functions of shadings are sampled at 257 places.
- There is no CMYK drawing, only colours that are given so, and nothing for PDF or printing. Text is left to [swift-font](https://github.com/414141x0/swift-font), which draws into these contexts.

## What isn't there

| Of Apple's names, without those for C | Here |
| --- | ---: |
| Drawing: contexts, paths, colours, gradients, pictures, fonts | 437 of 580 |
| Light brighter than white: tone mapping, headroom | 4 of 89 |
| PDF and PostScript, read or written | none |
| Windows, displays, mouse and keyboard | none, and there won't be: only the system can do that |

What is missing of the first is mostly ways to describe the bytes of a picture (`CGBitmapLayout`, `CGColorDataFormat`), the values of a `CGFont` that [swift-font](https://github.com/414141x0/swift-font) has under other names, and the switches for smoothing text.

## Speed

One thread of an M4 Pro, into 1000 × 1000 pixels:

| | ms |
|---|---|
| A big curved shape | 0.06 |
| 10,000 small rectangles | 1.4 |
| 400 small curved shapes | 1.0 |
| Clipping to a path and filling it with a gradient | 1.9 |
| A linear gradient over everything | 1.4 |
| An image, enlarged to fill everything | 1.4 |
| A translucent layer over everything | 2.3 |
| A shadow with a blur of 30 under a shape of 800 × 800 | 8.5 |

Files of photos, and in brackets with all cores. What Apple's ImageIO needs is next to it; it reads JPEG with a part of the chip that does nothing else.

| | Reading | Apple's | Writing | Apple's |
|---|---|---|---|---|
| JPEG, 2048 × 2048, much detail | 17 (5.6) | 8.8 | 25 (4.3), 2.3 MB | 53, 3.0 MB |
| JPEG, 3000 × 3000 | 13 (3.2) | 15 | 26 (3.8), 0.5 MB | 29, 0.7 MB |
| PNG, 3000 × 3000 | 51 | 65 | 113 (16), 3.6 MB | 236, 4.5 MB |
| PNG of an app's window | 3.1 | 3.6 | 7.3 (4.3), 0.30 MB | 7.9, 0.38 MB |
| TIFF, 3000 × 3000 | 4.2 | 5.8 | | |
| WebP, 3000 × 3000 | 24 (13) | 19 | | |
| WebP, 2048 × 2048, much detail | 62 (50) | 52 | | |
| WebP without loss, 3000 × 3000 | 81 (45) | 76 | 243, 2.7 MB | |
| WebP without loss, an app's window | 3.3 (2.4) | 3.4 | 12, 0.24 MB | |

Shapes go from their edges straight to pixels, eight at a time, without a mask in between.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-cg.git", from: "0.4.0")
```

and `.product(name: "CG", package: "swift-cg")` to the target. Needs Swift 6.4.

`Tools/audit.sh` compiles all of it as Embedded Swift and checks that none of it is unsafe. `swift test` runs the tests, which on a Mac draw 33 scenes into six kinds of pixels with Apple's framework too and compare them, and exchange files with its ImageIO.

## Licence

MIT, see [LICENSE](LICENSE). The words that Brotli starts with come from its authors, see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
