import AppKit
import QuartzCore
import SwiftUI

/// Swift port of `border-beam` 1.4.1 (MIT, © 2026 Jakub Antalik, https://libraries.dev/beam),
/// "md" preset: a glow that rides around the element's border.
///
/// The original is three CSS layers driven by one rotating `--beam-angle`:
///   • stroke: colourful radial blobs + a white highlight, on a 1 px ring, revealed by a conic window;
///   • inner: a soft wash of the same colours near the edges, revealed by the same window;
///   • bloom: a blurred bright spike travelling on the ring;
/// plus a slow ±hue drift, a 0.6 s fade-in and a 0.5 s fade-out.
///
/// Here the same layers are Core Animation layers whose rotation and hue drift are render-server
/// animations, so while the search bar sits focused Hira itself does no per-frame work (the idle
/// CPU budget stays ~0%). Nothing animates while the beam is inactive.
struct BorderBeam: NSViewRepresentable {
    enum ColorVariant: String, CaseIterable { case colorful, mono, ocean, sunset }

    var colorVariant: ColorVariant = .colorful
    /// 0–1 glow intensity (multiplies every layer's opacity).
    var strength: Double = 0.7
    /// Pauses (and fades out) the animation when false.
    var active: Bool
    var dark: Bool
    /// Nil follows the view's height as a capsule.
    var cornerRadius: CGFloat? = nil
    var borderWidth: CGFloat = 1
    /// Seconds per lap (the md preset's 1.96 s).
    var duration: Double = 1.96

    func makeNSView(context: Context) -> BorderBeamView { BorderBeamView() }

    func updateNSView(_ view: BorderBeamView, context: Context) {
        view.configure(BorderBeamView.Configuration(colorVariant: colorVariant, strength: strength, dark: dark,
            cornerRadius: cornerRadius, borderWidth: borderWidth, duration: duration), active: active)
    }
}

final class BorderBeamView: NSView {
    struct Configuration: Equatable {
        var colorVariant: BorderBeam.ColorVariant
        var strength: Double
        var dark: Bool
        var cornerRadius: CGFloat?
        var borderWidth: CGFloat
        var duration: Double
    }

    private var configuration: Configuration?
    private var isActive = false
    private var builtFor: (CGSize, Configuration)?
    /// Size the bitmaps were last drawn for; nil forces a redraw.
    private var artworkSize: CGSize?
    private var artworkRefresh: Task<Void, Never>?

    private let beam = CALayer()
    private let stroke = CALayer(), strokeWindow = CALayer(), blobs = CALayer()
    private let highlight = CAGradientLayer(), strokeWindowMask = CAGradientLayer(), ringMask = CAShapeLayer()
    private let inner = CALayer(), innerWindow = CALayer(), innerWash = CALayer()
    private let innerWindowMask = CAGradientLayer(), vignette = CALayer()
    private let bloom = CALayer(), bloomSpike = CAGradientLayer(), softRing = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        layer?.masksToBounds = true
        beam.opacity = 0
        layer?.addSublayer(beam)
        strokeWindow.addSublayer(blobs)
        strokeWindow.addSublayer(highlight)
        strokeWindow.mask = strokeWindowMask
        stroke.addSublayer(strokeWindow)
        stroke.mask = ringMask
        innerWindow.addSublayer(innerWash)
        innerWindow.mask = innerWindowMask
        inner.addSublayer(innerWindow)
        inner.mask = vignette
        bloom.addSublayer(bloomSpike)
        bloom.mask = softRing
        // CSS z-order: ::before (inner) 1, ::after (stroke) 2, bloom 3.
        [inner, stroke, bloom].forEach(beam.addSublayer)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ configuration: Configuration, active: Bool) {
        let changed = configuration != self.configuration
        self.configuration = configuration
        if changed { needsLayout = true }
        guard active != isActive || changed else { return }
        isActive = active
        layoutSubtreeIfNeeded()
        if active, artworkSize != bounds.size { drawArtwork(configuration) }
        applyActivity(animated: !changed || active)
    }

    /// Size changes (e.g. the capsule growing into the card, a card growing while an answer streams)
    /// only move and stretch layers; the bitmaps are redrawn once the size settles, and only while
    /// the beam is visible. Style changes rebuild everything.
    override func layout() {
        super.layout()
        guard let configuration, bounds.width > 1, bounds.height > 1 else { return }
        if let built = builtFor, built.0 == bounds.size, built.1 == configuration { return }
        let styleChanged = builtFor?.1 != configuration
        builtFor = (bounds.size, configuration)
        layoutGeometry(configuration, resetFilters: styleChanged)
        if styleChanged { artworkSize = nil }
        guard isActive else { return }
        if artworkSize == nil {
            drawArtwork(configuration)
        } else {
            artworkRefresh?.cancel()
            artworkRefresh = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let self, self.isActive, let current = self.configuration,
                      self.artworkSize != self.bounds.size else { return }
                self.drawArtwork(current)
            }
        }
        startMotion()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        builtFor = nil
        artworkSize = nil
        needsLayout = true
    }

    // MARK: Activity

    private func applyActivity(animated: Bool) {
        let target: Float = isActive ? 1 : 0
        if isActive { startMotion() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = beam.presentation()?.opacity ?? beam.opacity
        fade.toValue = target
        fade.duration = animated ? (isActive ? 0.6 : 0.5) : 0
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // Once faded out, stop every animation: an inactive beam costs nothing.
            guard let self, !self.isActive else { return }
            self.stopMotion()
        }
        beam.opacity = target
        beam.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    private func startMotion() {
        guard let configuration else { return }
        let spinners: [CALayer] = [highlight, strokeWindowMask, innerWindowMask, bloomSpike]
        let begin = CACurrentMediaTime()
        for layer in spinners where layer.animation(forKey: "spin") == nil {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi        // clockwise, like the CSS angle
            spin.duration = configuration.duration
            spin.repeatCount = .infinity
            spin.beginTime = begin                // one shared angle, as in the original
            layer.add(spin, forKey: "spin")
        }
        for layer in [stroke, inner] where layer.animation(forKey: "hue") == nil && layer.filters?.isEmpty == false {
            // beam-hue-shift: ±hueRange (30°) over 12 s, ease-in-out.
            let hue = CABasicAnimation(keyPath: "filters.hue.inputAngle")
            hue.fromValue = -Double.pi / 6
            hue.toValue = Double.pi / 6
            hue.duration = 6
            hue.autoreverses = true
            hue.repeatCount = .infinity
            hue.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(hue, forKey: "hue")
        }
    }

    private func stopMotion() {
        [highlight, strokeWindowMask, innerWindowMask, bloomSpike].forEach { $0.removeAnimation(forKey: "spin") }
        [stroke, inner].forEach { $0.removeAnimation(forKey: "hue") }
    }

    // MARK: Geometry and artwork (rebuilt only when size, scale, or style changes)

    private func layoutGeometry(_ c: Configuration, resetFilters: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let size = bounds.size
        let radius = min(c.cornerRadius ?? size.height / 2, size.height / 2)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let tuning = BeamTuning(dark: c.dark, variant: c.colorVariant)
        let full = CGRect(origin: .zero, size: size)
        layer?.cornerRadius = radius
        layer?.contentsScale = scale
        for group in [beam, stroke, strokeWindow, blobs, inner, innerWindow, innerWash, bloom] {
            group.frame = full
            group.contentsScale = scale
        }
        // A square around the centre, large enough that rotating it always covers the element.
        let side = (size.width * size.width + size.height * size.height).squareRoot()
        let spinFrame = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)

        // Stroke (::after): 1 px ring of colourful blobs plus the white highlight, through the window.
        stroke.opacity = Float(tuning.strokeOpacity * c.strength)
        ringMask.frame = full
        ringMask.path = CGPath(roundedRect: full.insetBy(dx: c.borderWidth / 2, dy: c.borderWidth / 2),
                               cornerWidth: max(0, radius - c.borderWidth / 2), cornerHeight: max(0, radius - c.borderWidth / 2),
                               transform: nil)
        ringMask.fillColor = nil
        ringMask.strokeColor = NSColor.black.cgColor
        ringMask.lineWidth = c.borderWidth
        configureConic(highlight, frame: spinFrame, stops: tuning.highlightStops, ink: c.dark ? 1 : 0)
        configureConic(strokeWindowMask, frame: spinFrame, stops: BeamTuning.windowStops)

        // Inner (::before): the same colours as a soft wash near the edges, through the same window.
        inner.opacity = Float(tuning.innerOpacity * c.strength)
        configureConic(innerWindowMask, frame: spinFrame, stops: BeamTuning.windowStops)
        vignette.frame = full
        vignette.contentsScale = scale
        // Until the bitmaps are redrawn for a new size, stretch the previous ones.
        [blobs, innerWash, vignette].forEach { $0.contentsGravity = .resize }

        // Bloom: a bright spike on a blurred ring.
        bloom.opacity = Float(tuning.bloomOpacity * c.strength)
        configureConic(bloomSpike, frame: spinFrame, stops: tuning.bloomStops, ink: c.dark ? 1 : 0)
        softRing.frame = full
        softRing.path = ringMask.path
        softRing.fillColor = nil
        softRing.strokeColor = NSColor.black.cgColor
        softRing.lineWidth = c.borderWidth * 2
        softRing.shadowColor = NSColor.black.cgColor
        softRing.shadowOpacity = 1
        softRing.shadowOffset = .zero
        softRing.shadowRadius = 5

        guard resetFilters else { return }
        // Hue drift, as a Core Image filter animated by Core Animation.
        let hueFilters: (() -> [CIFilter]?) = {
            guard let filter = CIFilter(name: "CIHueAdjust") else { return nil }
            filter.name = "hue"
            filter.setValue(0, forKey: kCIInputAngleKey)
            return [filter]
        }
        stroke.filters = hueFilters()
        inner.filters = hueFilters()
        [stroke, inner].forEach { $0.removeAnimation(forKey: "hue") }
    }

    /// The static bitmaps (colour blobs, inner wash, edge vignette) for the current size.
    private func drawArtwork(_ c: Configuration) {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let radius = min(c.cornerRadius ?? size.height / 2, size.height / 2)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let tuning = BeamTuning(dark: c.dark, variant: c.colorVariant)
        blobs.contents = BeamArtwork.blobs(size: size, scale: scale, blobs: tuning.borderBlobs,
                                           brightness: tuning.brightness, saturation: tuning.saturation)
        innerWash.contents = BeamArtwork.innerWash(size: size, radius: radius, scale: scale, blobs: tuning.innerBlobs,
                                                   insetShadow: tuning.insetShadow, brightness: tuning.brightness,
                                                   saturation: tuning.saturation)
        vignette.contents = BeamArtwork.edgeVignette(size: size, scale: scale, fade: 28)
        artworkSize = size
    }

    /// `ink` 1 = white (dark theme and all masks), 0 = black (light-theme highlight and bloom).
    private func configureConic(_ layer: CAGradientLayer, frame: CGRect, stops: [(Double, Double)], ink: CGFloat = 1) {
        layer.type = .conic
        layer.frame = frame
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 0.5, y: 1)      // 0° points up, as in CSS
        layer.colors = stops.map { CGColor(gray: ink, alpha: $0.1) }
        layer.locations = stops.map { NSNumber(value: $0.0) }
    }
}

/// The md preset's numbers, straight from border-beam.
struct BeamTuning {
    struct Blob {
        let color: (r: Double, g: Double, b: Double, a: Double)
        /// Centre as a fraction of the element (CSS `at x% y%`, y from the top).
        let center: CGPoint
        /// Ellipse radii in points (CSS `ellipse Wpx Hpx`).
        let radii: CGSize
    }

    let strokeOpacity: Double, innerOpacity: Double, bloomOpacity: Double
    let saturation: Double, brightness: Double
    let insetShadow: (white: Double, alpha: Double)
    let borderBlobs: [Blob], innerBlobs: [Blob]
    let highlightStops: [(Double, Double)], bloomStops: [(Double, Double)]

    /// The conic reveal window shared by the stroke and the inner wash.
    static let windowStops: [(Double, Double)] = [(0, 0), (0.30, 0), (0.36, 0.1), (0.44, 0.35), (0.52, 1), (0.80, 1),
                                                  (0.86, 0.35), (0.92, 0.1), (0.95, 0), (1, 0)]

    init(dark: Bool, variant: BorderBeam.ColorVariant) {
        let mono = variant == .mono ? 0.5 : 1
        strokeOpacity = (dark ? 0.26 : 0.12) * mono
        innerOpacity = (dark ? 0.42 : 0.26) * mono
        bloomOpacity = (dark ? 0.24 : 0.34) * mono
        saturation = dark ? 1.2 : 1.5
        brightness = 1.3
        insetShadow = dark ? (1, 0.27) : (0, 0.14)
        let palette = Self.palettes[variant] ?? Self.palettes[.colorful]!
        borderBlobs = palette
        let innerAlpha = variant == .mono ? 0.225 : 0.45
        innerBlobs = palette.map { blob in
            Blob(color: (blob.color.r, blob.color.g, blob.color.b, innerAlpha), center: blob.center,
                 radii: CGSize(width: (blob.radii.width * 0.9).rounded(), height: (blob.radii.height * 0.9).rounded()))
        }
        highlightStops = dark
            ? [(0, 0), (0.54, 0), (0.57, 0.1), (0.60, 0.3), (0.63, 0.6), (0.66, 0.75), (0.69, 0.6), (0.72, 0.3), (0.75, 0.1), (0.78, 0), (1, 0)]
            : [(0, 0), (0.54, 0), (0.57, 0.08), (0.60, 0.2), (0.63, 0.4), (0.66, 0.55), (0.69, 0.4), (0.72, 0.2), (0.75, 0.08), (0.78, 0), (1, 0)]
        bloomStops = dark
            ? [(0, 0), (0.58, 0), (0.62, 0.03), (0.65, 0.08), (0.67, 0.2), (0.69, 0.45), (0.70, 0.85), (0.705, 0.85), (0.715, 0.45), (0.73, 0.2), (0.75, 0.08), (0.78, 0.03), (0.82, 0), (1, 0)]
            : [(0, 0), (0.58, 0), (0.62, 0.02), (0.65, 0.08), (0.67, 0.2), (0.69, 0.4), (0.70, 0.6), (0.705, 0.6), (0.715, 0.4), (0.73, 0.2), (0.75, 0.08), (0.78, 0.02), (0.82, 0), (1, 0)]
    }

    private static func blob(_ r: Double, _ g: Double, _ b: Double, _ x: Double, _ y: Double, _ w: CGFloat, _ h: CGFloat) -> Blob {
        Blob(color: (r / 255, g / 255, b / 255, 1), center: CGPoint(x: x / 100, y: y / 100), radii: CGSize(width: w, height: h))
    }

    /// Same positions and sizes for every palette; only the colours differ.
    private static let layout: [(Double, Double, CGFloat, CGFloat)] = [(33, -7.4, 70, 40), (12, -5, 60, 35), (2.1, 68.3, 40, 70),
        (2.1, 68.3, 20, 35), (74.4, 100, 180, 32), (55, 100, 85, 26), (93.9, 0, 74, 32), (100, 27.1, 26, 42), (100, 27.1, 52, 48)]

    private static func palette(_ colors: [(Double, Double, Double)]) -> [Blob] {
        zip(colors, layout).map { color, place in blob(color.0, color.1, color.2, place.0, place.1, place.2, place.3) }
    }

    static let palettes: [BorderBeam.ColorVariant: [Blob]] = [
        .colorful: palette([(255, 50, 100), (40, 140, 255), (50, 200, 80), (30, 185, 170), (100, 70, 255), (40, 140, 255),
                            (255, 120, 40), (240, 50, 180), (180, 40, 240)]),
        .mono: palette([(180, 180, 180), (140, 140, 140), (160, 160, 160), (130, 130, 130), (170, 170, 170), (150, 150, 150),
                        (190, 190, 190), (145, 145, 145), (165, 165, 165)]),
        .ocean: palette([(100, 80, 220), (60, 120, 255), (80, 100, 200), (50, 140, 220), (120, 80, 255), (70, 130, 255),
                         (140, 100, 240), (90, 110, 230), (130, 70, 255)]),
        .sunset: palette([(255, 80, 50), (255, 160, 40), (255, 120, 60), (255, 200, 50), (255, 100, 80), (255, 180, 60),
                          (255, 60, 60), (255, 140, 50), (255, 90, 70)])
    ]
}

/// Static bitmaps for the beam, drawn once per size/scale/style.
enum BeamArtwork {
    private static func context(_ size: CGSize, _ scale: CGFloat) -> CGContext? {
        let context = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        // Top-left origin, points as units, matching CSS positions.
        context?.translateBy(x: 0, y: size.height * scale)
        context?.scaleBy(x: scale, y: -scale)
        return context
    }

    /// CSS `saturate()` then `brightness()` baked into a colour.
    static func filtered(_ c: (r: Double, g: Double, b: Double, a: Double), brightness: Double, saturation s: Double) -> CGColor {
        let r = (0.213 + 0.787 * s) * c.r + (0.715 - 0.715 * s) * c.g + (0.072 - 0.072 * s) * c.b
        let g = (0.213 - 0.213 * s) * c.r + (0.715 + 0.285 * s) * c.g + (0.072 - 0.072 * s) * c.b
        let b = (0.213 - 0.213 * s) * c.r + (0.715 - 0.715 * s) * c.g + (0.072 + 0.928 * s) * c.b
        func clamp(_ v: Double) -> CGFloat { CGFloat(min(1, max(0, v * brightness))) }
        return CGColor(srgbRed: clamp(r), green: clamp(g), blue: clamp(b), alpha: CGFloat(c.a))
    }

    /// Stacked `radial-gradient(ellipse W H at x y, colour, transparent)` layers (first on top).
    private static func draw(_ blobs: [BeamTuning.Blob], in context: CGContext, size: CGSize, brightness: Double, saturation: Double) {
        for blob in blobs.reversed() {
            let color = filtered(blob.color, brightness: brightness, saturation: saturation)
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                            colors: [color, color.copy(alpha: 0)!] as CFArray, locations: [0, 1]) else { continue }
            context.saveGState()
            context.translateBy(x: blob.center.x * size.width, y: blob.center.y * size.height)
            context.scaleBy(x: blob.radii.width, y: blob.radii.height)
            context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            context.restoreGState()
        }
    }

    static func blobs(size: CGSize, scale: CGFloat, blobs: [BeamTuning.Blob], brightness: Double, saturation: Double) -> CGImage? {
        guard let context = context(size, scale) else { return nil }
        draw(blobs, in: context, size: size, brightness: brightness, saturation: saturation)
        return context.makeImage()
    }

    /// The inner wash plus the original's `box-shadow: inset 0 0 9px 1px`.
    static func innerWash(size: CGSize, radius: CGFloat, scale: CGFloat, blobs: [BeamTuning.Blob],
                          insetShadow: (white: Double, alpha: Double), brightness: Double, saturation: Double) -> CGImage? {
        guard let context = context(size, scale) else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(shape)
        context.clip()
        draw(blobs, in: context, size: size, brightness: brightness, saturation: saturation)
        // Inner shadow: fill everything outside the shape with a shadow cast inward.
        context.setShadow(offset: .zero, blur: 9, color: CGColor(gray: insetShadow.white, alpha: insetShadow.alpha))
        let outside = CGMutablePath()
        outside.addRect(rect.insetBy(dx: -40, dy: -40))
        outside.addPath(CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: max(0, radius - 1),
                               cornerHeight: max(0, radius - 1), transform: nil))
        context.addPath(outside)
        context.setFillColor(CGColor(gray: insetShadow.white, alpha: 1))
        context.fillPath(using: .evenOdd)
        return context.makeImage()
    }

    /// Opaque within `fade` points of any edge, clear in the middle (the md preset's inner mask).
    static func edgeVignette(size: CGSize, scale: CGFloat, fade: CGFloat) -> CGImage? {
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let edge = fade * scale
        for y in 0..<height {
            let dy = CGFloat(min(y, height - 1 - y))
            let vertical = max(0, 1 - dy / edge)
            for x in 0..<width {
                let dx = CGFloat(min(x, width - 1 - x))
                data[y * width + x] = UInt8(max(vertical, max(0, 1 - dx / edge)) * 255)
            }
        }
        return context.makeImage()
    }
}
