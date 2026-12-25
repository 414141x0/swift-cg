# swift-cg

2D drawing on the processor with the API of Core Graphics: paths, strokes, clips, gradients, images, layers and blend modes into bitmaps. Written from scratch in memory-safe Swift, works in Embedded Swift, and depends on nothing but [swift-simd](https://github.com/414141x0/swift-simd).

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
| `CG` | `CGContext`, `CGPath`, `CGColor`, `CGColorSpace`, `CGGradient`, `CGImage`, `CGFont`, `CGAffineTransform` and the geometry types, with Apple's names, parameters and results |
| `Raster` | What is underneath, to use directly: `Path`, `Stroker`, `CoverageBuilder`, `Canvas`, gradients and 32 ways to blend, in `Float` with y pointing down |

## Where it differs from Apple's

- Memory is an array instead of a pointer: `context.data` and `CGDataProvider` use `[UInt8]`, arrays of colours are `[CGColor]`, and the element of `CGPath.applyWithBlock` has its points in place.
- Coverage is exact to about a thousandth of a pixel, so edges can differ from Apple's by a few levels out of 255.
- Pixels have 8 bits per component, in RGB, BGR or grey.
- There are no shadows, patterns, PDF contexts or boolean operations on paths, and text is left to [swift-font](https://github.com/414141x0/swift-font), which draws into these contexts.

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

Shapes go from their edges straight to pixels, eight at a time, without a mask in between.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-cg.git", from: "0.1.0")
```

and `.product(name: "CG", package: "swift-cg")` to the target. Needs Swift 6.4.

`Tools/audit.sh` compiles all of it as Embedded Swift and checks that none of it is unsafe. `swift test` runs the tests.

## Licence

MIT, see [LICENSE](LICENSE).
