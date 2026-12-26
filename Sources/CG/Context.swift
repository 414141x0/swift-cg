// CG/Context.swift
// Draws into a picture. Its y axis points up.

import Raster

public enum CGBlendMode: Int32, Sendable {
    case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight, difference, exclusion, hue, saturation, color, luminosity
    case clear, copy, sourceIn, sourceOut, sourceAtop, destinationOver, destinationIn, destinationOut, destinationAtop, xor, plusDarker, plusLighter

    var raster: ColorCompositeMode {
        switch self {
        case .normal: .srcOver
        case .multiply: .multiply
        case .screen: .screen
        case .overlay: .overlay
        case .darken: .darken
        case .lighten: .lighten
        case .colorDodge: .openDodge
        case .colorBurn: .openBurn
        case .softLight: .smoothLight
        case .hardLight: .hardLight
        case .difference: .difference
        case .exclusion: .exclusion
        case .hue: .hue
        case .saturation: .saturation
        case .color: .color
        case .luminosity: .luminosity
        case .clear: .clear
        case .copy: .src
        case .sourceIn: .srcIn
        case .sourceOut: .srcOut
        case .sourceAtop: .srcAtop
        case .destinationOver: .destOver
        case .destinationIn: .destIn
        case .destinationOut: .destOut
        case .destinationAtop: .destAtop
        case .xor: .xor
        case .plusDarker: .plusDarker
        case .plusLighter: .plus
        }
    }
}

/// What letters are drawn with.
public enum CGTextDrawingMode: Int32, Sendable { case fill, stroke, fillStroke, invisible, fillClip, strokeClip, fillStrokeClip, clip }

public final class CGContext {
    /// What `saveGState` keeps.
    fileprivate struct State {
        var matrix = CGAffineTransform.identity
        var fill = RGBA(0, 0, 0, 1), stroke = RGBA(0, 0, 0, 1)
        var alpha: CGFloat = 1, mode = CGBlendMode.normal, quality = CGInterpolationQuality.default
        var width: CGFloat = 1, cap = CGLineCap.butt, join = CGLineJoin.miter, miterLimit: CGFloat = 10
        var phase: CGFloat = 0, dashes: [CGFloat] = []
        var isSmooth = true, clips = 1
        var shadow: Shadow?, fillPattern: CGPattern?, strokePattern: CGPattern?, patternPhase = CGSize.zero
        var textMode = CGTextDrawingMode.fill, spacing: CGFloat = 0
        /// The spaces of colours that are only numbers.
        var fillSpace: CGColorSpace?, strokeSpace: CGColorSpace?
    }
    fileprivate struct Shadow { var x: Int, y: Int, blur: Float, color: RGBA }
    private struct Layer { var state: State, saved: Int, clips: Int, isLimited: Bool }

    fileprivate var canvas: Board
    fileprivate var state = State()
    private var saved: [State] = []
    private var layers: [Layer] = []
    /// In the units of the picture, so that later changes of `ctm` don't move it.
    private let current = CGMutablePath()
    /// The path that is being drawn. It is here to use its memory again.
    private var shape = Path(), outline = Path(), stroker = Stroker()
    private var allowsSmooth = true
    /// Pictures as they were drawn, in the colours and the size of these pixels, since they are mostly drawn again. The last one used is at the end.
    private struct Drawn { var image: CGImage, picture: Board.Pixels, isOpaque: Bool }
    private var drawn: [Drawn] = []
    fileprivate let layout: PixelLayout, space: CGColorSpace
    /// Whether what is drawn is only a shape, whose colour somebody else has chosen.
    private var hasFixedColor = false

    public let width: Int, height: Int, bytesPerRow: Int
    /// Turns glyphs and says where the next one goes.
    public var textMatrix = CGAffineTransform.identity
    public var textPosition: CGPoint {
        get { CGPoint(x: textMatrix.tx, y: textMatrix.ty) }
        set { textMatrix.tx = newValue.x; textMatrix.ty = newValue.y }
    }

    /// Pixels have 8 or 16 bits for each number, or are floating-point numbers of 16 or 32 bits, and their colours are multiplied by the opacity. `nil` for others. In an extended colour space,
    /// floating-point numbers can be less than 0 and more than 1. There is no way to draw into your own memory; get what was drawn with `makeImage` or `data`.
    public init?(data: Never?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) {
        guard width > 0, height > 0, width < 1 << 22, height < 1 << 22, let layout = PixelLayout(bitmapInfo, space, bits: bitsPerComponent), space.supportsOutput,
              layout.components != 3, layout.isGray || layout.components != 2, layout.alpha != .last, layout.alpha != .first, bytesPerRow == 0 || bytesPerRow >= width * layout.bytes else { return nil }
        self.width = width; self.height = height; self.layout = layout; self.space = space
        self.bytesPerRow = bytesPerRow == 0 ? (width * layout.bytes + 31) & ~31 : bytesPerRow
        canvas = Board(PixelRect(x: 0, y: 0, width: width, height: height), isDeep: layout.isDeep)
    }

    /// Another one with the same kind of pixels.
    func similar(width: Int, height: Int) -> CGContext? { CGContext(data: nil, width: width, height: height, bitsPerComponent: layout.bits, bytesPerRow: 0, space: space, bitmapInfo: layout.isGray && !layout.hasOpacity ? layout.info & ~0x1F | 1 : layout.drawable) }

    // MARK: - The picture

    public var bitsPerComponent: Int { layout.bits }
    public var bitsPerPixel: Int { layout.bytes * 8 }
    public var colorSpace: CGColorSpace? { space }
    public var alphaInfo: CGImageAlphaInfo { layout.alpha }
    public var bitmapInfo: CGBitmapInfo { CGBitmapInfo(rawValue: layout.info) }
    /// A copy of the pixels, with the top row first.
    public var data: [UInt8]? { layout.encode(canvas.picture, bytesPerRow: bytesPerRow) }
    public func makeImage() -> CGImage? { CGImage(layout.opaque(canvas.picture), layout, space, bytesPerRow: bytesPerRow) }
    /// Everything is drawn at once, so there is nothing to wait for.
    public func flush() {}
    public func synchronize() {}

    // MARK: - State

    public func saveGState() { state.clips = canvas.clipCount; saved.append(state) }
    public func restoreGState() {
        guard saved.count > layers.last?.saved ?? 0, let s = saved.popLast() else { return }
        canvas.popClips(to: s.clips)
        state = s
        canvas.mode = s.mode.raster; canvas.opacity = Float(s.alpha)
        canvas.sampling = s.quality == .none ? .nearest : .smooth
        canvas.isSmooth = s.isSmooth && allowsSmooth
    }
    public func setAlpha(_ alpha: CGFloat) { state.alpha = min(max(alpha, 0), 1); canvas.opacity = Float(state.alpha) }
    public func setBlendMode(_ mode: CGBlendMode) { state.mode = mode; canvas.mode = mode.raster }
    public var interpolationQuality: CGInterpolationQuality {
        get { state.quality }
        set { state.quality = newValue; canvas.sampling = newValue == .none ? .nearest : .smooth }
    }
    public func setShouldAntialias(_ v: Bool) { state.isSmooth = v; canvas.isSmooth = v && allowsSmooth }
    public func setAllowsAntialiasing(_ v: Bool) { allowsSmooth = v; canvas.isSmooth = v && state.isSmooth }
    public func setLineWidth(_ width: CGFloat) { state.width = width }
    public func setLineCap(_ cap: CGLineCap) { state.cap = cap }
    public func setLineJoin(_ join: CGLineJoin) { state.join = join }
    public func setMiterLimit(_ limit: CGFloat) { state.miterLimit = limit }
    public func setLineDash(phase: CGFloat, lengths: [CGFloat]) { state.phase = phase; state.dashes = lengths }

    public func setFillColor(_ color: CGColor) { if !hasFixedColor { state.fill = color.pixel(in: space); state.fillPattern = color.pattern } }
    public func setStrokeColor(_ color: CGColor) { if !hasFixedColor { state.stroke = color.pixel(in: space); state.strokePattern = color.pattern } }
    private func setFill(_ c: RGBA) { if !hasFixedColor { state.fill = c; state.fillPattern = nil } }
    private func setStroke(_ c: RGBA) { if !hasFixedColor { state.stroke = c; state.strokePattern = nil } }
    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { setFill(Self.device(red, green, blue, alpha, space)) }
    public func setStrokeColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { setStroke(Self.device(red, green, blue, alpha, space)) }
    public func setFillColor(gray: CGFloat, alpha: CGFloat) { setFill(Self.device(gray, gray, gray, alpha, space)) }
    public func setStrokeColor(gray: CGFloat, alpha: CGFloat) { setStroke(Self.device(gray, gray, gray, alpha, space)) }
    public func setFillColor(cyan: CGFloat, magenta: CGFloat, yellow: CGFloat, black: CGFloat, alpha: CGFloat) {
        setFillColor(CGColor(genericCMYKCyan: cyan, magenta: magenta, yellow: yellow, black: black, alpha: alpha))
    }
    public func setStrokeColor(cyan: CGFloat, magenta: CGFloat, yellow: CGFloat, black: CGFloat, alpha: CGFloat) {
        setStrokeColor(CGColor(genericCMYKCyan: cyan, magenta: magenta, yellow: yellow, black: black, alpha: alpha))
    }
    /// The space of the numbers for `setFillColor(_:)` and of the colour of patterns. The colour is black afterwards.
    public func setFillColorSpace(_ s: CGColorSpace) { state.fillSpace = s; setFill(RGBA(0, 0, 0, 1)) }
    public func setStrokeColorSpace(_ s: CGColorSpace) { state.strokeSpace = s; setStroke(RGBA(0, 0, 0, 1)) }
    /// As many numbers as the colour space has, and the opacity.
    public func setFillColor(_ components: [CGFloat]) { if let c = CGColor(colorSpace: state.fillSpace ?? space, components: components) { setFillColor(c) } }
    public func setStrokeColor(_ components: [CGFloat]) { if let c = CGColor(colorSpace: state.strokeSpace ?? space, components: components) { setStrokeColor(c) } }
    /// - Parameter colorComponents: The colour for a pattern without colours, in the base of the space that was set, and then the opacity.
    public func setFillPattern(_ pattern: CGPattern, colorComponents: [CGFloat]) { if let c = Self.color(pattern, state.fillSpace, colorComponents) { setFillColor(c) } }
    public func setStrokePattern(_ pattern: CGPattern, colorComponents: [CGFloat]) { if let c = Self.color(pattern, state.strokeSpace, colorComponents) { setStrokeColor(c) } }
    private static func color(_ p: CGPattern, _ s: CGColorSpace?, _ components: [CGFloat]) -> CGColor? {
        guard let s = s ?? CGColorSpace(patternBaseSpace: p.isColored ? nil : .srgb) else { return nil }
        return CGColor(patternSpace: s, pattern: p, components: components)
    }
    /// Moves where patterns begin, in pixels.
    public func setPatternPhase(_ phase: CGSize) { state.patternPhase = phase }

    /// Everything that is drawn from now on throws a shadow, each by itself. Neither `offset` nor `blur` are scaled or turned with what is drawn.
    /// - Parameter blur: How far the soft edge reaches to both sides.
    public func setShadow(offset: CGSize, blur: CGFloat, color: CGColor?) {
        guard let c = color, c.alpha > 0, offset.width.magnitude < 1e6, offset.height.magnitude < 1e6 else { state.shadow = nil; return }
        state.shadow = Shadow(x: Int(offset.width.rounded()), y: -Int(offset.height.rounded()), blur: Float(min(max(blur, 0), 1000)), color: c.pixel(in: space))
    }
    public func setShadow(offset: CGSize, blur: CGFloat) { setShadow(offset: offset, blur: blur, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1 / 3)) }

    /// For those who draw letters: what with, and how much farther apart than usual.
    public func setTextDrawingMode(_ mode: CGTextDrawingMode) { state.textMode = mode }
    public func setCharacterSpacing(_ spacing: CGFloat) { state.spacing = spacing }
    /// Numbers without a colour space go into the picture as they are.
    private static func device(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat, _ space: CGColorSpace) -> RGBA {
        if space.model == .monochrome, r != g || g != b { return CGColor(srgbRed: r, green: g, blue: b, alpha: a).pixel(in: space) }
        return RGBA(Float(r), Float(g), Float(b), Float(a)).clamped(lowerBound: .zero, upperBound: RGBA(repeating: 1))
    }

    // MARK: - Drawing

    /// Draws something, and the shadow of it first if there is one.
    /// - Parameter bounds: Where it can be at most, in pixels.
    private func draw(in bounds: Rect2D?, _ body: (inout Board) -> Void) {
        guard let s = state.shadow else { return body(&canvas) }
        // What is outside of the clip can throw a shadow into it.
        let r = Int(s.blur.rounded(.up)), clip = canvas.clipRect
        var area = PixelRect(x: clip.x - s.x - r, y: clip.y - s.y - r, width: clip.width + 2 * r, height: clip.height + 2 * r).union(clip)
        if let b = bounds { area = area.intersection(PixelRect(around: b)) }
        if area.isEmpty { return }
        var apart = Board(area, isDeep: layout.isDeep)
        apart.sampling = canvas.sampling; apart.isSmooth = canvas.isSmooth
        body(&apart)
        put(apart.picture, area, s)
    }
    /// A picture made of pixels at their places, and its shadow.
    private func put(_ picture: Board.Pixels, _ area: PixelRect, _ s: Shadow) {
        var mask = Mask(rect: area, pixels: picture.opacities).blurred(s.blur / 2)
        mask.rect.x += s.x; mask.rect.y += s.y
        canvas.fill(mask, .color(s.color))
        canvas.draw(picture, .translation(dx: Float(area.x), dy: Float(area.y)))
    }
    private func fill(_ path: Path, _ rule: FillRule, _ color: RGBA, _ pattern: CGPattern?) {
        draw(in: state.shadow == nil ? nil : path.bounds()) { board in
            guard let p = pattern else { return board.fill(path, rule, .color(color)) }
            let count = board.clipCount
            board.pushClip(path, rule)
            draw(p, color, into: &board)
            board.popClips(to: count)
        }
    }
    /// Fills everything inside the clip with a pattern. It is fixed to the picture and doesn't move with what is drawn.
    private func draw(_ p: CGPattern, _ color: RGBA, into board: inout Board) {
        let t = p.matrix.concatenating(CGAffineTransform(translationX: state.patternPhase.width, y: state.patternPhase.height)).concatenating(flip), r = board.clipRect
        let box = CGRect(CGFloat(r.x), CGFloat(r.y), CGFloat(r.x + r.width), CGFloat(r.y + r.height)).applying(t.inverted()), b = p.bounds, dx = p.xStep.magnitude, dy = p.yStep.magnitude
        guard !r.isEmpty, dx > 0, dy > 0, !b.isEmpty, (t.a * t.d - t.b * t.c).magnitude > 1e-12 else { return }
        let columns = ((box.minX - b.maxX) / dx).rounded(.down)...((box.maxX - b.minX) / dx).rounded(.up), rows = ((box.minY - b.maxY) / dy).rounded(.down)...((box.maxY - b.minY) / dy).rounded(.up)
        guard (columns.upperBound - columns.lowerBound) * (rows.upperBound - rows.lowerBound) < 4e6 else { return }
        // One cell, as large as it will be seen. Turned ones are drawn larger, since they are drawn as pictures.
        let isUpright = t.b == 0 && t.c == 0, more: CGFloat = isUpright ? 1 : 2
        let sx = (t.a * t.a + t.b * t.b).squareRoot() * more, sy = (t.c * t.c + t.d * t.d).squareRoot() * more
        let w = min(Int((b.width * sx).rounded(.up)), 4096), h = min(Int((b.height * sy).rounded(.up)), 4096)
        guard w > 0, h > 0, let cell = similar(width: w, height: h) else { return }
        cell.scaleBy(x: sx, y: sy); cell.translateBy(x: -b.minX, y: -b.minY)
        if !p.isColored { cell.state.fill = color; cell.state.fill.w = 1; cell.state.stroke = cell.state.fill; cell.hasFixedColor = true }
        p.draw(cell)
        // All cells together are one thing.
        let picture = cell.canvas.picture, opacity = board.opacity, isApart = board.mode != .srcOver
        if isApart { board.pushGroup(); board.mode = .srcOver; board.opacity = 1 }
        board.opacity *= color.w
        let isWhole = isUpright && p.tiling != .noDistortion
        for y in stride(from: rows.lowerBound, through: rows.upperBound, by: 1) {
            for x in stride(from: columns.lowerBound, through: columns.upperBound, by: 1) {
                var at = CGAffineTransform(a: 1 / sx, b: 0, c: 0, d: -1 / sy, tx: b.minX + x * p.xStep, ty: b.minY + y * p.yStep + CGFloat(h) / sy).concatenating(t).raster
                if isWhole { at = .translation(dx: at.dx.rounded(), dy: at.dy.rounded()) }
                board.draw(picture, at)
            }
        }
        board.opacity = opacity
        if isApart { board.mode = state.mode.raster; board.popGroup(state.mode.raster, opacity: opacity) }
    }

    // MARK: - Transforms

    public var ctm: CGAffineTransform { state.matrix }
    public func concatenate(_ t: CGAffineTransform) { state.matrix = t.concatenating(state.matrix) }
    public func translateBy(x: CGFloat, y: CGFloat) { state.matrix = state.matrix.translatedBy(x: x, y: y) }
    public func scaleBy(x: CGFloat, y: CGFloat) { state.matrix = state.matrix.scaledBy(x: x, y: y) }
    public func rotate(by angle: CGFloat) { state.matrix = state.matrix.rotated(by: angle) }
    /// To the pixels, whose first row is at the top.
    private var flip: CGAffineTransform { CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(height)) }
    public var userSpaceToDeviceSpaceTransform: CGAffineTransform { state.matrix.concatenating(flip) }
    public func convertToDeviceSpace(_ p: CGPoint) -> CGPoint { p.applying(userSpaceToDeviceSpaceTransform) }
    public func convertToDeviceSpace(_ s: CGSize) -> CGSize { s.applying(userSpaceToDeviceSpaceTransform) }
    public func convertToDeviceSpace(_ r: CGRect) -> CGRect { r.applying(userSpaceToDeviceSpaceTransform) }
    public func convertToUserSpace(_ p: CGPoint) -> CGPoint { p.applying(userSpaceToDeviceSpaceTransform.inverted()) }
    public func convertToUserSpace(_ s: CGSize) -> CGSize { s.applying(userSpaceToDeviceSpaceTransform.inverted()) }
    public func convertToUserSpace(_ r: CGRect) -> CGRect { r.applying(userSpaceToDeviceSpaceTransform.inverted()) }

    // MARK: - The path

    public func beginPath() { current.removeAll() }
    public func move(to p: CGPoint) { current.move(to: p, transform: ctm) }
    public func addLine(to p: CGPoint) { current.addLine(to: p, transform: ctm) }
    public func addLines(between points: [CGPoint]) { current.addLines(between: points, transform: ctm) }
    public func addQuadCurve(to p: CGPoint, control: CGPoint) { current.addQuadCurve(to: p, control: control, transform: ctm) }
    public func addCurve(to p: CGPoint, control1: CGPoint, control2: CGPoint) { current.addCurve(to: p, control1: control1, control2: control2, transform: ctm) }
    public func closePath() { current.closeSubpath() }
    public func addRect(_ rect: CGRect) { current.addRect(rect, transform: ctm) }
    public func addRects(_ rects: [CGRect]) { current.addRects(rects, transform: ctm) }
    public func addEllipse(in rect: CGRect) { current.addEllipse(in: rect, transform: ctm) }
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        current.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: clockwise, transform: ctm)
    }
    public func addArc(tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat) { current.addArc(tangent1End: tangent1End, tangent2End: tangent2End, radius: radius, transform: ctm) }
    public func addPath(_ path: CGPath) { current.addPath(path, transform: ctm) }
    /// Takes the area that `strokePath` would cover as the path.
    public func replacePathWithStrokedPath() {
        let t = ctm, path = current.raster(t.inverted()).stroked(style, scale: scale)
        current.removeAll()
        current.addPath(CGPath(path), transform: t)
    }
    public var isPathEmpty: Bool { current.isEmpty }
    public var path: CGPath? { current.isEmpty ? nil : current.copy(using: ctm.inverted()) }
    public var currentPointOfPath: CGPoint { current.isEmpty ? .zero : current.currentPoint.applying(ctm.inverted()) }
    public var boundingBoxOfPath: CGRect { path?.boundingBox ?? .null }
    /// Whether drawing the path would paint a point.
    public func pathContains(_ point: CGPoint, mode: CGPathDrawingMode) -> Bool {
        guard let p = path else { return false }
        if mode != .stroke, p.contains(point, using: mode == .eoFill || mode == .eoFillStroke ? .evenOdd : .winding) { return true }
        return mode != .fill && mode != .eoFill && CGPath(p.raster(.identity).stroked(style, scale: scale)).contains(point)
    }

    // MARK: - Shapes

    /// How many pixels a unit has.
    private var scale: Float { let t = ctm; return Float((t.a * t.d - t.b * t.c).magnitude.squareRoot()) }
    private var style: StrokeStyle {
        StrokeStyle(width: Float(state.width), cap: state.cap.raster, join: state.join.raster, miterLimit: Float(state.miterLimit), dashes: state.dashes.map { Float($0) }, dashOffset: Float(state.phase))
    }
    private func fillCurrent(_ rule: CGPathFillRule) {
        current.write(into: &shape, flip)
        fill(shape, rule.raster, state.fill, state.fillPattern)
    }
    private func stroke(_ path: CGPath, from t: CGAffineTransform) {
        path.write(into: &shape, t.concatenating(ctm.inverted()))
        strokeShape()
    }
    /// The pen is turned and stretched like everything else.
    private func strokeShape() {
        if state.width == 0 { return }
        outline.removeAll()
        stroker.stroke(shape, style, scale: scale, into: &outline)
        outline.apply(userSpaceToDeviceSpaceTransform.raster)
        fill(outline, .nonZero, state.stroke, state.strokePattern)
    }

    public func drawPath(using mode: CGPathDrawingMode) {
        if mode != .stroke { fillCurrent(mode == .eoFill || mode == .eoFillStroke ? .evenOdd : .winding) }
        if mode != .fill, mode != .eoFill { stroke(current, from: .identity) }
        current.removeAll()
    }
    public func fillPath(using rule: CGPathFillRule = .winding) { drawPath(using: rule == .winding ? .fill : .eoFill) }
    public func strokePath() { drawPath(using: .stroke) }

    public func fill(_ rect: CGRect) {
        let t = userSpaceToDeviceSpaceTransform
        if t.isUpright, state.shadow == nil, state.fillPattern == nil { canvas.fill(rect.applying(t).raster, .color(state.fill)); return }
        CGPath(rect: rect, transform: nil).write(into: &shape, t)
        fill(shape, .nonZero, state.fill, state.fillPattern)
    }
    public func fill(_ rects: [CGRect]) { for r in rects { fill(r) } }
    public func clear(_ rect: CGRect) {
        CGPath(rect: rect, transform: nil).write(into: &shape, userSpaceToDeviceSpaceTransform)
        canvas.mode = .clear; canvas.opacity = 1
        canvas.fill(shape, .nonZero, .color(.zero))
        canvas.mode = state.mode.raster; canvas.opacity = Float(state.alpha)
    }
    public func stroke(_ rect: CGRect) {
        let t = userSpaceToDeviceSpaceTransform, r = state.width / 2
        if state.join == .miter, state.miterLimit > 1.5, state.shadow == nil, state.strokePattern == nil, state.dashes.isEmpty, t.isUpright, canvas.isSmooth, r > 0 {
            // A frame whose sides are whole pixels is four boxes.
            let a = rect.standardized.insetBy(dx: -r, dy: -r).applying(t), b = rect.insetBy(dx: r, dy: r).applying(t)
            if !b.isEmpty, a.isWhole, b.isWhole {
                let paint = Paint.color(state.stroke)
                canvas.fill(CGRect(a.minX, a.minY, a.maxX, b.minY).raster, paint); canvas.fill(CGRect(a.minX, b.maxY, a.maxX, a.maxY).raster, paint)
                canvas.fill(CGRect(a.minX, b.minY, b.minX, b.maxY).raster, paint); canvas.fill(CGRect(b.maxX, b.minY, a.maxX, b.maxY).raster, paint)
                return
            }
        }
        shape.removeAll(); shape.addRect(rect.raster); strokeShape()
    }
    public func stroke(_ rect: CGRect, width: CGFloat) { let old = state.width; state.width = width; stroke(rect); state.width = old }
    public func fillEllipse(in rect: CGRect) {
        ellipse(rect, userSpaceToDeviceSpaceTransform)
        fill(shape, .nonZero, state.fill, state.fillPattern)
    }
    public func strokeEllipse(in rect: CGRect) { ellipse(rect, .identity); strokeShape() }
    private func ellipse(_ r: CGRect, _ t: CGAffineTransform) {
        shape.removeAll()
        shape.addEllipse(center: CGPoint(x: r.midX, y: r.midY).raster, rx: Float(r.width / 2), ry: Float(r.height / 2))
        if !t.isIdentity { shape.apply(t.raster) }
    }
    /// Lines between the first and second point, the third and fourth and so on.
    public func strokeLineSegments(between points: [CGPoint]) {
        let p = CGMutablePath()
        for i in stride(from: 0, to: points.count - 1, by: 2) { p.move(to: points[i]); p.addLine(to: points[i + 1]) }
        stroke(p, from: ctm)
    }

    // MARK: - Clips

    public func clip(using rule: CGPathFillRule = .winding) {
        current.write(into: &shape, flip)
        canvas.pushClip(shape, rule.raster)
        current.removeAll()
    }
    public func clip(to rect: CGRect) {
        let t = userSpaceToDeviceSpaceTransform
        if t.isUpright { canvas.pushClip(rect.applying(t).raster); return }
        CGPath(rect: rect, transform: nil).write(into: &shape, t)
        canvas.pushClip(shape, .nonZero)
    }
    public func clip(to rects: [CGRect]) {
        let p = CGMutablePath()
        p.addRects(rects)
        p.write(into: &shape, userSpaceToDeviceSpaceTransform)
        canvas.pushClip(shape, .nonZero)
    }
    /// Where a grey picture is white, or where one with opacity is opaque, all is seen.
    public func clip(to rect: CGRect, mask: CGImage) { canvas.pushClip(mask.picture.bitmap, placement(mask, rect), usesBrightness: !mask.isMask && mask.colorSpace?.model == .monochrome) }
    public func resetClip() { canvas.popClips(to: layers.last?.clips ?? 1) }
    public var boundingBoxOfClipPath: CGRect {
        let r = canvas.clipBounds
        return r.isEmpty ? .null : convertToUserSpace(CGRect(CGFloat(r.minX), CGFloat(r.minY), CGFloat(r.maxX), CGFloat(r.maxY)))
    }

    // MARK: - Gradients and pictures

    fileprivate func paint(_ g: CGGradient, _ s: Gradient.Shape, _ options: CGGradientDrawingOptions) {
        let g = g.raster(s, options, userSpaceToDeviceSpaceTransform.raster, in: space)
        draw(in: nil) { $0.paint(.gradient(g)) }
    }
    /// Paints everything inside the clip.
    public func drawShading(_ s: CGShading) { paint(s.gradient, s.shape, s.options) }
    public func drawLinearGradient(_ gradient: CGGradient, start: CGPoint, end: CGPoint, options: CGGradientDrawingOptions) { paint(gradient, .linear(start.raster, end.raster), options) }
    public func drawRadialGradient(_ gradient: CGGradient, startCenter: CGPoint, startRadius: CGFloat, endCenter: CGPoint, endRadius: CGFloat, options: CGGradientDrawingOptions) {
        paint(gradient, .radial(startCenter.raster, Float(startRadius), endCenter.raster, Float(endRadius)), options)
    }

    /// From the pixels of a picture to the rectangle that it fills.
    private func placement(_ image: CGImage, _ r: CGRect) -> AffineTransform2D {
        CGAffineTransform(a: r.width / CGFloat(image.width), b: 0, c: 0, d: -r.height / CGFloat(image.height), tx: r.minX, ty: r.maxY).concatenating(userSpaceToDeviceSpaceTransform).raster
    }
    public func draw(_ image: CGImage, in rect: CGRect, byTiling: Bool = false) {
        if !image.shouldInterpolate { canvas.sampling = .nearest }
        defer { canvas.sampling = state.quality == .none ? .nearest : .smooth }
        if !byTiling { draw(image, placement(image, rect)); return }
        let box = boundingBoxOfClipPath, w = rect.width, h = rect.height
        guard !box.isNull, w > 0, h > 0 else { return }
        for y in Int(((box.minY - rect.minY) / h).rounded(.down))..<Int(((box.maxY - rect.minY) / h).rounded(.up)) {
            for x in Int(((box.minX - rect.minX) / w).rounded(.down))..<Int(((box.maxX - rect.minX) / w).rounded(.up)) {
                draw(image, placement(image, rect.offsetBy(dx: CGFloat(x) * w, dy: CGFloat(y) * h)))
            }
        }
    }

    private func draw(_ image: CGImage, _ t: AffineTransform2D) {
        if image.isMask {
            // Only a shape, which is filled.
            let count = canvas.clipCount
            canvas.pushClip(image.picture.bitmap, t, usesBrightness: false)
            draw(in: nil) { board in if let p = state.fillPattern { draw(p, state.fill, into: &board) } else { board.paint(.color(state.fill)) } }
            canvas.popClips(to: count)
            return
        }
        let w = t.xx * Float(image.width), h = t.yy * Float(image.height), bounds = state.shadow.map { _ in Path(Rect2D(minX: 0, minY: 0, maxX: Float(image.width), maxY: Float(image.height))).bounds(t) }
        // Pictures that get smaller are kept in their new size, if that is a whole number of pixels.
        if t.xy == 0, t.yx == 0, t.xx > 0, t.yy > 0, t.xx <= 1, t.yy <= 1, canvas.sampling == .smooth, w >= 1, h >= 1, w == w.rounded(), h == h.rounded(), t.dx == t.dx.rounded(), t.dy == t.dy.rounded() {
            let d = remember(image, Int(w), Int(h))
            return draw(in: bounds) { $0.draw(d.picture, .translation(dx: t.dx, dy: t.dy), isOpaque: d.isOpaque) }
        }
        let d = remember(image, image.width, image.height)
        draw(in: bounds) { $0.draw(d.picture, t) }
    }
    /// A layer, with its lower left corner at a point.
    public func draw(_ layer: CGLayer, at point: CGPoint) { draw(layer, in: CGRect(origin: point, size: layer.size)) }
    public func draw(_ layer: CGLayer, in rect: CGRect) { if let i = layer.context?.makeImage() { draw(i, in: rect) } }
    private func remember(_ image: CGImage, _ w: Int, _ h: Int) -> Drawn {
        if let i = drawn.lastIndex(where: { $0.image === image && $0.picture.width == w && $0.picture.height == h }) {
            if i != drawn.count - 1 { drawn.append(drawn.remove(at: i)) }
            return drawn[drawn.count - 1]
        }
        let p = image.drawn(in: space, width: w, height: h, isDeep: layout.isDeep), d = Drawn(image: image, picture: p.pixels, isOpaque: p.isOpaque)
        // At most eight, and none that is very big, unless it is the picture itself.
        if w * h > 1 << 20, w != image.width || h != image.height { return d }
        if drawn.count == 8 { drawn.removeFirst() }
        drawn.append(d)
        return d
    }

    // MARK: - Layers

    /// Draws what follows apart from what is there, and then all of it at once with the opacity and blend mode there are now.
    public func beginTransparencyLayer(auxiliaryInfo: Never?) { begin(nil) }
    /// Only what is in the rectangle is kept.
    public func beginTransparencyLayer(in rect: CGRect, auxiliaryInfo: Never?) { begin(rect) }
    private func begin(_ rect: CGRect?) {
        let count = canvas.clipCount, old = state
        if let r = rect { clip(to: r) }
        layers.append(Layer(state: old, saved: saved.count, clips: canvas.clipCount, isLimited: canvas.clipCount != count))
        canvas.pushGroup()
        setAlpha(1); setBlendMode(.normal); state.shadow = nil
    }
    public func endTransparencyLayer() {
        guard let l = layers.popLast() else { return }
        saved.removeLast(max(0, saved.count - l.saved))
        canvas.popClips(to: l.clips)
        state = l.state
        if let s = state.shadow {
            let g = canvas.takeGroup()
            if l.isLimited { canvas.popClips(to: l.clips - 1) }
            setAlpha(state.alpha); setBlendMode(state.mode)
            put(g.picture, g.rect, s)
        } else {
            canvas.popGroup(state.mode.raster, opacity: Float(state.alpha))
            if l.isLimited { canvas.popClips(to: l.clips - 1) }
            setAlpha(state.alpha); setBlendMode(state.mode)
        }
        interpolationQuality = state.quality; setShouldAntialias(state.isSmooth)
    }
}

// MARK: - For those who draw with the rasterizer's own types

/// The colours of a context, as they are in its pixels, and what else somebody who draws letters has to know.
public struct CanvasColors: Sendable {
    let space: CGColorSpace, isPlain: Bool
    /// What shapes are filled with.
    public let fill: RGBA
    public let stroke: RGBA, strokeStyle: StrokeStyle, textMode: CGTextDrawingMode, characterSpacing: Float
    /// The same colour in the context's colour space.
    public func callAsFunction(sRGB c: RGBA) -> RGBA {
        isPlain ? c : CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(c.w)).pixel(in: space)
    }
}

extension CGContext {
    /// Lends the canvas under the context, with the context's transform, clip, opacity and blend mode. Leave its stacks as they were.
    public func withCanvas(_ body: (inout Canvas, CanvasColors) -> Void) {
        let colors = CanvasColors(space: space, isPlain: space.matches(.srgb), fill: state.fill, stroke: state.stroke, strokeStyle: style, textMode: state.textMode, characterSpacing: Float(state.spacing))
        let t = userSpaceToDeviceSpaceTransform.raster
        if state.shadow == nil, !layout.isDeep {
            canvas.plain.push(t)
            body(&canvas.plain, colors)
            return canvas.plain.popTransform()
        }
        // Deep pixels, and what has a shadow, are drawn apart first.
        draw(in: nil) { board in
            var apart = Canvas(board.rect, transform: t)
            apart.isSmooth = board.isSmooth; apart.sampling = board.sampling
            body(&apart, colors)
            board.draw(.plain(apart.bitmap()), .translation(dx: Float(board.rect.x), dy: Float(board.rect.y)))
        }
    }
}

/// Colours go around `center` once, counter-clockwise from `angle`. This one isn't a method, as it isn't in Apple's framework.
public func CGContextDrawConicGradient(_ c: CGContext, _ gradient: CGGradient, _ center: CGPoint, _ angle: CGFloat) {
    c.paint(gradient, .sweep(center.raster, from: Float(angle), to: Float(angle + 2 * .pi)), [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

extension CGPathFillRule { var raster: FillRule { self == .evenOdd ? .evenOdd : .nonZero } }
extension CGPoint { var raster: Point2D { Point2D(x: Float(x), y: Float(y)) } }
extension CGRect {
    /// Whether all sides are whole numbers.
    var isWhole: Bool { minX == minX.rounded() && minY == minY.rounded() && maxX == maxX.rounded() && maxY == maxY.rounded() }
    var raster: Rect2D { Rect2D(minX: Float(minX), minY: Float(minY), maxX: Float(maxX), maxY: Float(maxY)) }
}
extension CGAffineTransform {
    var raster: AffineTransform2D { AffineTransform2D(xx: Float(a), yx: Float(b), xy: Float(c), yy: Float(d), dx: Float(tx), dy: Float(ty)) }
    /// Whether rectangles stay rectangles.
    var isUpright: Bool { b == 0 && c == 0 || a == 0 && d == 0 }
}
