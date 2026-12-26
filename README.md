# swift-cg

2D drawing on the processor with the API of Core Graphics, and the files that pictures come in: paths and what they have in common, strokes, clips, gradients, shadows, patterns, images, layers and blend modes, into bitmaps with 8, 16 or 32 bits for each number. Written from scratch in memory-safe Swift, works in Embedded Swift, and depends on nothing but [swift-simd](https://github.com/414141x0/swift-simd).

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
| `ImageCodecs` | PNG, JPEG, TIFF, GIF and BMP, to use directly |
| `ByteCodecs` | Deflate and Brotli, both ways, and checksums |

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
| PNG | all kinds, interlaced too | 8 and 16 bits |
| JPEG | baseline and progressive, grey, RGB and CMYK | baseline, with the smallest codes |
| TIFF | 1 to 16 bits, strips and tiles, several pages, unpacked, PackBits, LZW and Deflate | 8 and 16 bits, Deflate |
| GIF | everything, with movement | movement, each picture with its own 256 colours |
| BMP | 1 to 32 bits | 24 and 32 bits |

Colour profiles, orientation, density and EXIF come along where a format has them. There is no HEIC, WebP or moving PNG. What a file says is an `ImageInfo` instead of a dictionary of anything.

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

A photo of 3000 × 1687 pixels, and what Apple's ImageIO needs for the same:

| | Reading | Apple's | Writing | Apple's |
|---|---|---|---|---|
| JPEG | 17 | 10 | 32, 0.6 MB | 26, 1.1 MB |
| JPEG, an eighth of the size | 7 | | | |
| PNG | 73 | 50 | 198, 5.9 MB | 178, 6.4 MB |

Shapes go from their edges straight to pixels, eight at a time, without a mask in between.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-cg.git", from: "0.3.0")
```

and `.product(name: "CG", package: "swift-cg")` to the target. Needs Swift 6.4.

`Tools/audit.sh` compiles all of it as Embedded Swift and checks that none of it is unsafe. `swift test` runs the tests, which on a Mac draw 33 scenes into six kinds of pixels with Apple's framework too and compare them, and exchange files with its ImageIO.

## Licence

MIT, see [LICENSE](LICENSE). The words that Brotli starts with come from its authors, see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
