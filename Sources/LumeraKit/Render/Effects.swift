import Foundation
import CoreImage

/// Definition of a nondestructive layer effect.
public struct EffectDefinition: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let category: EffectCategory
    public let symbol: String
    public let params: [ParamSpec]
    public let keywords: [String]
    let apply: @Sendable (CIImage, ParamSet, FilterContext) -> CIImage

    public var defaultParams: ParamSet { ParamSet(Dictionary(uniqueKeysWithValues: params.map { ($0.key, $0.defaultValue) })) }

    public func render(_ image: CIImage, _ params: ParamSet, _ ctx: FilterContext) -> CIImage {
        var clean = ParamSet()
        for spec in self.params { clean[spec.key] = spec.validate(params[spec.key]) }
        let out = apply(image, clean, ctx)
        // Never let an effect produce an infinite image: bound to the canvas plus a margin.
        let bound = ctx.canvasRect.insetBy(dx: -ctx.canvasRect.width, dy: -ctx.canvasRect.height)
        return out.extent.isInfinite ? out.cropped(to: ctx.canvasRect) : out.cropped(to: bound)
    }
}

public enum EffectCategory: String, CaseIterable, Sendable, Identifiable {
    case blur, sharpen, distortion, tile, stylize, halftone, color, generator, style, keying
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .blur: return String(localized: "Blur")
        case .sharpen: return String(localized: "Sharpen")
        case .distortion: return String(localized: "Distortion")
        case .tile: return String(localized: "Tile")
        case .stylize: return String(localized: "Stylize")
        case .halftone: return String(localized: "Halftone")
        case .color: return String(localized: "Color")
        case .generator: return String(localized: "Generator")
        case .style: return String(localized: "Fills, Strokes & Shadows")
        case .keying: return String(localized: "Keying & Masking")
        }
    }
    public var symbol: String {
        switch self {
        case .blur: return "drop"
        case .sharpen: return "triangle"
        case .distortion: return "tornado"
        case .tile: return "square.grid.2x2"
        case .stylize: return "paintbrush.pointed"
        case .halftone: return "circle.grid.3x3"
        case .color: return "paintpalette"
        case .generator: return "wand.and.stars"
        case .style: return "square.on.square.dashed"
        case .keying: return "person.crop.rectangle"
        }
    }
}

/// Registry of all effects. Implementations use Core Image system filters where they are
/// sufficient and Lumera's own Metal kernels otherwise (bilateral, high pass, chroma key,
/// star field, spin blur, gradient map ramps).
public enum EffectRegistry {
    public static func definition(_ id: String) -> EffectDefinition? { byID[id] }

    public static func makeInstance(_ id: String) -> EffectInstance? {
        guard let d = definition(id) else { return nil }
        return EffectInstance(effectID: id, params: d.defaultParams)
    }

    public static func search(_ q: String) -> [EffectDefinition] {
        let t = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(t) || $0.category.displayName.lowercased().contains(t) || $0.keywords.contains { $0.contains(t) } }
    }

    /// Applies an effect stack to a layer image.
    public static func apply(_ effects: [EffectInstance], to image: CIImage, ctx: FilterContext) -> CIImage {
        var img = image
        for e in effects where e.isEnabled {
            guard let d = definition(e.effectID) else { continue }
            let out = d.render(img, e.params, ctx)
            if e.opacity >= 0.999 && e.blendMode == .normal { img = out }
            else if d.category == .style {
                img = out.blended(onto: img, mode: e.blendMode, opacity: e.opacity, space: .perceptual)
            } else {
                // Cross-fade between the input and the effect result: out·a + base·(1−a).
                let base = img
                let faded = out.withOpacity(e.opacity).applyingFilter("CIAdditionCompositing", parameters: ["inputBackgroundImage": base.withOpacity(1 - e.opacity)])
                img = e.blendMode == .normal ? faded : out.blended(onto: base, mode: e.blendMode, opacity: e.opacity, space: .perceptual)
            }
        }
        return img
    }

    // MARK: Helpers

    static func p(_ ctx: FilterContext, _ params: ParamSet, _ key: String, _ def: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CIVector {
        CIVector(cgPoint: ctx.point(params.point(key, def)))
    }

    static func sizeRef(_ ctx: FilterContext) -> Double {
        let b = ctx.layerBounds.isEmpty || ctx.layerBounds.isInfinite ? ctx.canvasRect : ctx.layerBounds
        return Double(max(b.width, b.height))
    }

    static func bounds(_ ctx: FilterContext) -> CGRect {
        ctx.layerBounds.isEmpty || ctx.layerBounds.isInfinite ? ctx.canvasRect : ctx.layerBounds
    }

    /// A 256×1 color ramp image for gradient-based effects.
    static func ramp(_ g: GradientSpec) -> CIImage {
        var buf = PixelBuffer(width: 256, height: 1, layout: .rgba8)
        for i in 0..<256 {
            let c = g.color(at: Double(i) / 255)
            buf.setPixel(x: i, y: 0, SIMD4(Float(c.red * c.alpha), Float(c.green * c.alpha), Float(c.blue * c.alpha), Float(c.alpha)))
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cg = buf.makeCGImage(colorSpace: cs) else { return CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 1)) }
        return CIImage(cgImage: cg)
    }

    /// Renders a gradient covering `rect` (points normalized to `rect`).
    public static func gradientImage(_ g: GradientSpec, in rect: CGRect) -> CIImage {
        let start = CGPoint(x: rect.minX + g.start.x * rect.width, y: rect.minY + g.start.y * rect.height)
        let end = CGPoint(x: rect.minX + g.end.x * rect.width, y: rect.minY + g.end.y * rect.height)
        let kinds: [GradientType: Double] = [.linear: 0, .radial: 1, .angle: 2, .reflected: 3, .diamond: 4]
        let r = ramp(g)
        guard let k = Kernels.gradient else { return CIImage(color: g.color(at: 0.5).ciColor).cropped(to: rect) }
        return k.apply(extent: rect, roiCallback: { _, _ in r.extent }, arguments: [r, CIVector(cgPoint: start), CIVector(cgPoint: end), kinds[g.type] ?? 0]) ?? CIImage.empty()
    }

    static func alphaMask(_ img: CIImage) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    /// Colors the image's alpha with `color` (premultiplied).
    static func tintAlpha(_ img: CIImage, _ color: LColor) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: color.alpha),
            "inputBiasVector": CIVector(x: color.red, y: color.green, z: color.blue, w: 0)]).applyingFilter("CIPremultiply")
    }

    static func spinBlur(_ img: CIImage, center: CGPoint, angle: Double) -> CIImage {
        let n = 24
        var acc: CIImage?
        for i in 0..<n {
            let a = (Double(i) / Double(n - 1) - 0.5) * angle * .pi / 180
            let t = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: a).translatedBy(x: -center.x, y: -center.y)
            let layer = img.transformed(by: t).withOpacity(1.0 / Double(n))
            acc = acc.map { layer.applyingFilter("CIAdditionCompositing", parameters: ["inputBackgroundImage": $0]) } ?? layer
        }
        return (acc ?? img).cropped(to: img.extent.insetBy(dx: -img.extent.width * 0.2, dy: -img.extent.height * 0.2))
    }

    static func fractalNoise(_ rect: CGRect, scale: Double, octaves: Int, seed: Double) -> CIImage {
        guard let tex = NoiseTexture.shared.image else { return CIImage(color: .gray).cropped(to: rect) }
        var acc: CIImage?
        var amp = 0.5, freq = max(scale, 1)
        for o in 0..<max(1, octaves) {
            let n = CIImage(cgImage: tex).clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: CGFloat(seed * 13.7 + Double(o) * 91), y: CGFloat(seed * 7.1)).scaledBy(x: CGFloat(freq / 16), y: CGFloat(freq / 16)))
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": freq / 24])
                .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: amp, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: amp, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: amp, w: 0)])
            acc = acc.map { n.applyingFilter("CIAdditionCompositing", parameters: ["inputBackgroundImage": $0]) } ?? n
            amp *= 0.5; freq /= 2
        }
        return (acc ?? CIImage(color: .gray)).applyingFilter("CIColorControls", parameters: ["inputContrast": 2.2, "inputSaturation": 0, "inputBrightness": -0.05]).cropped(to: rect)
    }

    // MARK: Catalog

    public static let all: [EffectDefinition] = blur + sharpen + distortion + tile + stylize + halftone + colorEffects + generators + styles + keying

    static let blur: [EffectDefinition] = [
        EffectDefinition(id: "gaussianBlur", name: String(localized: "Gaussian Blur"), category: .blur, symbol: "drop", params: [.slider("radius", String(localized: "Radius"), 0, 200, 10, spatial: true, unit: "px")], keywords: ["soften", "smooth"]) { img, p, ctx in
            img.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": ctx.px(p.number("radius", 10)) / 2])
        },
        EffectDefinition(id: "boxBlur", name: String(localized: "Box Blur"), category: .blur, symbol: "square.dashed", params: [.slider("radius", String(localized: "Radius"), 1, 100, 10, spatial: true, unit: "px")], keywords: ["mean"]) { img, p, ctx in
            img.applyingFilter("CIBoxBlur", parameters: ["inputRadius": max(1, ctx.px(p.number("radius", 10)))])
        },
        EffectDefinition(id: "motionBlur", name: String(localized: "Motion Blur"), category: .blur, symbol: "wind", params: [.slider("radius", String(localized: "Distance"), 0, 200, 20, spatial: true, unit: "px"), .angle("angle", String(localized: "Angle"), 0)], keywords: ["speed", "directional"]) { img, p, ctx in
            // Canvas space is y-down, so negate the angle to match on-screen direction.
            img.applyingFilter("CIMotionBlur", parameters: ["inputRadius": ctx.px(p.number("radius", 20)), "inputAngle": -p.number("angle") * .pi / 180])
        },
        EffectDefinition(id: "zoomBlur", name: String(localized: "Zoom Blur"), category: .blur, symbol: "scope", params: [.slider("amount", String(localized: "Amount"), 0, 100, 20, spatial: true), .point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5))], keywords: ["radial", "burst"]) { img, p, ctx in
            img.applyingFilter("CIZoomBlur", parameters: ["inputAmount": ctx.px(p.number("amount", 20)), "inputCenter": EffectRegistry.p(ctx, p, "center")])
        },
        EffectDefinition(id: "spinBlur", name: String(localized: "Spin Blur"), category: .blur, symbol: "arrow.clockwise.circle", params: [.slider("angle", String(localized: "Angle"), 0, 90, 12, unit: "°"), .point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5))], keywords: ["rotate", "radial"]) { img, p, ctx in
            EffectRegistry.spinBlur(img, center: ctx.point(p.point("center", CGPoint(x: 0.5, y: 0.5))), angle: p.number("angle", 12))
        },
        EffectDefinition(id: "discBlur", name: String(localized: "Disc (Bokeh) Blur"), category: .blur, symbol: "circle.hexagonpath", params: [.slider("radius", String(localized: "Radius"), 0, 100, 12, spatial: true, unit: "px"), .slider("ring", String(localized: "Ring Amount"), 0, 1, 0.2), .slider("ringSize", String(localized: "Ring Size"), 0, 0.2, 0.1), .slider("softness", String(localized: "Softness"), 0, 10, 1)], keywords: ["lens", "bokeh"]) { img, p, ctx in
            img.applyingFilter("CIBokehBlur", parameters: ["inputRadius": ctx.px(p.number("radius", 12)), "inputRingAmount": p.number("ring", 0.2), "inputRingSize": p.number("ringSize", 0.1), "inputSoftness": p.number("softness", 1)])
        },
        EffectDefinition(id: "medianBlur", name: String(localized: "Median"), category: .blur, symbol: "square.grid.3x3", params: [.slider("passes", String(localized: "Strength"), 1, 10, 2)], keywords: ["noise", "despeckle"]) { img, p, _ in
            var o = img
            for _ in 0..<Int(p.number("passes", 2)) { o = o.applyingFilter("CIMedianFilter") }
            return o
        },
        EffectDefinition(id: "surfaceBlur", name: String(localized: "Surface Blur (Edge-Preserving)"), category: .blur, symbol: "circle.lefthalf.filled", params: [.slider("radius", String(localized: "Radius"), 1, 30, 6, spatial: true, unit: "px"), .slider("threshold", String(localized: "Threshold"), 0.01, 0.5, 0.1)], keywords: ["bilateral", "skin", "smooth"]) { img, p, ctx in
            let r = max(1, min(ctx.px(p.number("radius", 6)), 30))
            guard let k = Kernels.bilateral else { return img }
            return k.apply(extent: img.extent, roiCallback: { _, rect in rect.insetBy(dx: -CGFloat(r) - 1, dy: -CGFloat(r) - 1) }, arguments: [img, r, p.number("threshold", 0.1)]) ?? img
        },
        EffectDefinition(id: "noiseReduction", name: String(localized: "Noise Reduction"), category: .blur, symbol: "aqi.low", params: [.slider("level", String(localized: "Noise Level"), 0, 0.1, 0.02), .slider("sharpness", String(localized: "Sharpness"), 0, 2, 0.4)], keywords: ["denoise", "grain"]) { img, p, _ in
            img.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": p.number("level", 0.02), "inputSharpness": p.number("sharpness", 0.4)])
        },
    ]

    static let sharpen: [EffectDefinition] = [
        EffectDefinition(id: "unsharpMask", name: String(localized: "Unsharp Mask"), category: .sharpen, symbol: "triangle", params: [.slider("radius", String(localized: "Radius"), 0.3, 50, 2.5, spatial: true, unit: "px"), .slider("amount", String(localized: "Amount"), 0, 4, 0.5)], keywords: ["sharpen", "detail"]) { img, p, ctx in
            img.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": max(0.3, ctx.px(p.number("radius", 2.5))), "inputIntensity": p.number("amount", 0.5)])
        },
        EffectDefinition(id: "luminanceSharpen", name: String(localized: "Luminance Sharpen"), category: .sharpen, symbol: "circle.lefthalf.striped.horizontal", params: [.slider("sharpness", String(localized: "Sharpness"), 0, 2, 0.4), .slider("radius", String(localized: "Radius"), 0.5, 10, 1.7, spatial: true, unit: "px")], keywords: ["sharpen"]) { img, p, ctx in
            img.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": p.number("sharpness", 0.4), "inputRadius": max(0.5, ctx.px(p.number("radius", 1.7)))])
        },
        EffectDefinition(id: "highPass", name: String(localized: "High Pass"), category: .sharpen, symbol: "waveform", params: [.slider("radius", String(localized: "Radius"), 0.5, 50, 4, spatial: true, unit: "px")], keywords: ["frequency", "detail"]) { img, p, ctx in
            let blur = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": max(0.5, ctx.px(p.number("radius", 4)))]).cropped(to: img.extent)
            return img.inGamma { g in g.apply(Kernels.highPass, [g, blur.applyingFilter("CILinearToSRGBToneCurve")]) }
        },
    ]

    static let distortion: [EffectDefinition] = [
        EffectDefinition(id: "bump", name: String(localized: "Bump"), category: .distortion, symbol: "circle.circle", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.3), .slider("scale", String(localized: "Scale"), -1, 1, 0.5)], keywords: ["bulge"]) { img, p, ctx in
            img.applyingFilter("CIBumpDistortion", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.3), "inputScale": p.number("scale", 0.5)])
        },
        EffectDefinition(id: "pinch", name: String(localized: "Pinch"), category: .distortion, symbol: "arrow.down.right.and.arrow.up.left", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.3), .slider("scale", String(localized: "Scale"), 0, 2, 0.5)], keywords: ["squeeze"]) { img, p, ctx in
            img.applyingFilter("CIPinchDistortion", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.3), "inputScale": p.number("scale", 0.5)])
        },
        EffectDefinition(id: "twirl", name: String(localized: "Twirl"), category: .distortion, symbol: "hurricane", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.3), .slider("angle", String(localized: "Angle"), -720, 720, 180, unit: "°")], keywords: ["swirl", "spiral"]) { img, p, ctx in
            img.applyingFilter("CITwirlDistortion", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.3), "inputAngle": -p.number("angle", 180) * .pi / 180])
        },
        EffectDefinition(id: "vortex", name: String(localized: "Vortex"), category: .distortion, symbol: "tornado", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.3), .slider("angle", String(localized: "Angle"), -1000, 1000, 56, unit: "°")], keywords: ["spiral"]) { img, p, ctx in
            img.applyingFilter("CIVortexDistortion", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.3), "inputAngle": p.number("angle", 56)])
        },
        EffectDefinition(id: "displacement", name: String(localized: "Displacement"), category: .distortion, symbol: "water.waves", params: [.slider("scale", String(localized: "Amount"), 0, 200, 30, spatial: true), .slider("size", String(localized: "Texture Size"), 4, 400, 60, spatial: true), .slider("seed", String(localized: "Seed"), 0, 100, 3)], keywords: ["ripple", "noise"]) { img, p, ctx in
            let map = EffectRegistry.fractalNoise(img.extent.insetBy(dx: -50, dy: -50), scale: ctx.px(p.number("size", 60)), octaves: 3, seed: p.number("seed", 3))
            return img.applyingFilter("CIDisplacementDistortion", parameters: ["inputDisplacementImage": map, "inputScale": ctx.px(p.number("scale", 30))])
        },
        EffectDefinition(id: "glass", name: String(localized: "Glass"), category: .distortion, symbol: "square.stack.3d.down.forward", params: [.slider("scale", String(localized: "Distortion"), 0, 400, 80, spatial: true), .slider("size", String(localized: "Texture Size"), 4, 400, 40, spatial: true)], keywords: ["refraction", "frosted"]) { img, p, ctx in
            let tex = EffectRegistry.fractalNoise(img.extent.insetBy(dx: -50, dy: -50), scale: ctx.px(p.number("size", 40)), octaves: 2, seed: 11)
            return img.applyingFilter("CIGlassDistortion", parameters: ["inputTexture": tex, "inputCenter": CIVector(cgPoint: CGPoint(x: img.extent.midX, y: img.extent.midY)), "inputScale": ctx.px(p.number("scale", 80))])
        },
        EffectDefinition(id: "stretch", name: String(localized: "Linear Bump (Stretch)"), category: .distortion, symbol: "arrow.left.and.right", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.3), .angle("angle", String(localized: "Angle"), 0), .slider("scale", String(localized: "Scale"), -1, 1, 0.5)], keywords: ["stretch"]) { img, p, ctx in
            img.applyingFilter("CIBumpDistortionLinear", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.3), "inputAngle": -p.number("angle") * .pi / 180, "inputScale": p.number("scale", 0.5)])
        },
        EffectDefinition(id: "circleSplash", name: String(localized: "Circle Splash"), category: .distortion, symbol: "sun.max.circle", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.2)], keywords: ["streak"]) { img, p, ctx in
            img.applyingFilter("CICircleSplashDistortion", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.2)])
        },
        EffectDefinition(id: "hole", name: String(localized: "Hole"), category: .distortion, symbol: "circle.dashed", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.1)], keywords: ["tunnel"]) { img, p, ctx in
            img.applyingFilter("CIHoleDistortion", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.1)])
        },
        EffectDefinition(id: "lightTunnel", name: String(localized: "Light Tunnel"), category: .distortion, symbol: "circle.circle.fill", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.1), .slider("rotation", String(localized: "Rotation"), -10, 10, 1.5)], keywords: ["tunnel", "spiral"]) { img, p, ctx in
            img.applyingFilter("CILightTunnel", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.1), "inputRotation": p.number("rotation", 1.5)])
        },
        EffectDefinition(id: "perspective", name: String(localized: "Perspective"), category: .distortion, symbol: "trapezoid.and.line.vertical", params: [.slider("horizontal", String(localized: "Horizontal"), -1, 1, 0), .slider("vertical", String(localized: "Vertical"), -1, 1, 0.2)], keywords: ["keystone", "tilt"]) { img, p, ctx in
            let b = img.extent.isInfinite ? ctx.canvasRect : img.extent
            let h = p.number("horizontal") * b.width * 0.25, v = p.number("vertical") * b.width * 0.25, vv = p.number("vertical") * b.height * 0.0
            _ = vv
            // y-down space: CI "top" is our bottom.
            return img.applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": CIVector(x: b.minX + max(0, -v), y: b.maxY + max(0, h)),
                "inputTopRight": CIVector(x: b.maxX - max(0, -v), y: b.maxY + max(0, -h)),
                "inputBottomRight": CIVector(x: b.maxX - max(0, v), y: b.minY - max(0, -h)),
                "inputBottomLeft": CIVector(x: b.minX + max(0, v), y: b.minY - max(0, h))])
        },
        EffectDefinition(id: "torusLens", name: String(localized: "Torus Lens"), category: .distortion, symbol: "circle.circle", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("radius", String(localized: "Radius"), 0.01, 1, 0.25), .slider("width", String(localized: "Ring Width"), 0.01, 0.5, 0.08), .slider("refraction", String(localized: "Refraction"), -5, 5, 1.7)], keywords: ["lens", "ring"]) { img, p, ctx in
            img.applyingFilter("CITorusLensDistortion", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputRadius": EffectRegistry.sizeRef(ctx) * p.number("radius", 0.25), "inputWidth": EffectRegistry.sizeRef(ctx) * p.number("width", 0.08), "inputRefraction": p.number("refraction", 1.7)])
        },
    ]

    static let tile: [EffectDefinition] = [
        EffectDefinition(id: "affineTile", name: String(localized: "Affine Tile"), category: .tile, symbol: "square.grid.2x2", params: [.slider("scale", String(localized: "Scale"), 0.05, 1, 0.25), .angle("angle", String(localized: "Angle"), 0)], keywords: ["repeat", "pattern"]) { img, p, ctx in
            let t = CGAffineTransform(rotationAngle: CGFloat(p.number("angle") * .pi / 180)).scaledBy(x: CGFloat(p.number("scale", 0.25)), y: CGFloat(p.number("scale", 0.25)))
            return img.cropped(to: EffectRegistry.bounds(ctx)).applyingFilter("CIAffineTile", parameters: ["inputTransform": NSValue(caTransform3D: CATransform3DMakeAffineTransform(t))]).cropped(to: ctx.canvasRect)
        },
        EffectDefinition(id: "kaleidoscope", name: String(localized: "Kaleidoscope"), category: .tile, symbol: "snowflake", params: [.slider("count", String(localized: "Segments"), 2, 32, 6), .point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .angle("angle", String(localized: "Angle"), 0)], keywords: ["mirror", "symmetry"]) { img, p, ctx in
            img.applyingFilter("CIKaleidoscope", parameters: ["inputCount": Int(p.number("count", 6)), "inputCenter": EffectRegistry.p(ctx, p, "center"), "inputAngle": p.number("angle") * .pi / 180]).cropped(to: ctx.canvasRect)
        },
        EffectDefinition(id: "triangleTile", name: String(localized: "Triangle Tile"), category: .tile, symbol: "triangle.fill", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("width", String(localized: "Width"), 10, 1000, 200, spatial: true), .angle("angle", String(localized: "Angle"), 0)], keywords: ["pattern"]) { img, p, ctx in
            img.applyingFilter("CITriangleTile", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputWidth": ctx.px(p.number("width", 200)), "inputAngle": p.number("angle") * .pi / 180]).cropped(to: ctx.canvasRect)
        },
        EffectDefinition(id: "mirrorTile", name: String(localized: "Mirrored Tile"), category: .tile, symbol: "rectangle.split.2x2", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("width", String(localized: "Width"), 10, 1000, 200, spatial: true), .angle("angle", String(localized: "Angle"), 0), .slider("acute", String(localized: "Acute Angle"), 0, 180, 90, unit: "°")], keywords: ["reflect", "pattern"]) { img, p, ctx in
            img.applyingFilter("CIFourfoldReflectedTile", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputWidth": ctx.px(p.number("width", 200)), "inputAngle": p.number("angle") * .pi / 180, "inputAcuteAngle": p.number("acute", 90) * .pi / 180]).cropped(to: ctx.canvasRect)
        },
        EffectDefinition(id: "sixfoldTile", name: String(localized: "Sixfold Rotated Tile"), category: .tile, symbol: "hexagon", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("width", String(localized: "Width"), 10, 1000, 200, spatial: true), .angle("angle", String(localized: "Angle"), 0)], keywords: ["hexagon"]) { img, p, ctx in
            img.applyingFilter("CISixfoldRotatedTile", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputWidth": ctx.px(p.number("width", 200)), "inputAngle": p.number("angle") * .pi / 180]).cropped(to: ctx.canvasRect)
        },
        EffectDefinition(id: "opTile", name: String(localized: "Op Tile"), category: .tile, symbol: "circle.grid.cross", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("scale", String(localized: "Scale"), 0.1, 10, 2.8), .slider("width", String(localized: "Width"), 10, 1000, 65, spatial: true), .angle("angle", String(localized: "Angle"), 0)], keywords: ["op art"]) { img, p, ctx in
            img.applyingFilter("CIOpTile", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center"), "inputScale": p.number("scale", 2.8), "inputWidth": ctx.px(p.number("width", 65)), "inputAngle": p.number("angle") * .pi / 180]).cropped(to: ctx.canvasRect)
        },
    ]

    static let stylize: [EffectDefinition] = [
        EffectDefinition(id: "bloom", name: String(localized: "Bloom"), category: .stylize, symbol: "sun.max", params: [.slider("radius", String(localized: "Radius"), 0, 100, 10, spatial: true), .slider("intensity", String(localized: "Intensity"), 0, 2, 0.8)], keywords: ["glow", "dreamy"]) { img, p, ctx in
            img.applyingFilter("CIBloom", parameters: ["inputRadius": ctx.px(p.number("radius", 10)), "inputIntensity": p.number("intensity", 0.8)])
        },
        EffectDefinition(id: "glow", name: String(localized: "Glow"), category: .stylize, symbol: "sun.max.fill", params: [.slider("radius", String(localized: "Radius"), 1, 100, 16, spatial: true), .slider("intensity", String(localized: "Intensity"), 0, 2, 0.7), .slider("threshold", String(localized: "Threshold"), 0, 1, 0.6)], keywords: ["light", "halo"]) { img, p, ctx in
            let bright = img.inGamma { $0.apply(Kernels.levels, [$0, p.number("threshold", 0.6), 1.0, 1.0, 0.0, 1.0]) }
            let halo = bright.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": ctx.px(p.number("radius", 16)) / 2]).withOpacity(p.number("intensity", 0.7))
            return halo.blended(onto: img, mode: .screen, opacity: 1, space: .perceptual)
        },
        EffectDefinition(id: "comic", name: String(localized: "Comic"), category: .stylize, symbol: "text.bubble", params: [], keywords: ["cartoon", "ink"]) { img, _, _ in img.applyingFilter("CIComicEffect") },
        EffectDefinition(id: "crystallize", name: String(localized: "Crystallize"), category: .stylize, symbol: "diamond", params: [.slider("radius", String(localized: "Size"), 1, 100, 20, spatial: true)], keywords: ["voronoi", "cells"]) { img, p, ctx in
            img.applyingFilter("CICrystallize", parameters: ["inputRadius": max(1, ctx.px(p.number("radius", 20))), "inputCenter": CIVector(x: 150, y: 150)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "edges", name: String(localized: "Edges"), category: .stylize, symbol: "square.dashed.inset.filled", params: [.slider("intensity", String(localized: "Intensity"), 0, 10, 2)], keywords: ["outline", "detect"]) { img, p, _ in
            img.applyingFilter("CIEdges", parameters: ["inputIntensity": p.number("intensity", 2)])
        },
        EffectDefinition(id: "edgeWork", name: String(localized: "Edge Work"), category: .stylize, symbol: "pencil.and.outline", params: [.slider("radius", String(localized: "Radius"), 0, 20, 3, spatial: true)], keywords: ["woodcut", "stencil"]) { img, p, ctx in
            img.applyingFilter("CIEdgeWork", parameters: ["inputRadius": ctx.px(p.number("radius", 3))]).cropped(to: img.extent)
        },
        EffectDefinition(id: "lineOverlay", name: String(localized: "Line Overlay"), category: .stylize, symbol: "scribble", params: [.slider("noise", String(localized: "Noise Level"), 0, 0.1, 0.07), .slider("sharpness", String(localized: "Sharpness"), 0, 2, 0.71), .slider("edge", String(localized: "Edge Intensity"), 0, 200, 1), .slider("threshold", String(localized: "Threshold"), 0, 1, 0.1), .slider("contrast", String(localized: "Contrast"), 0.25, 200, 50)], keywords: ["sketch", "drawing"]) { img, p, _ in
            img.applyingFilter("CILineOverlay", parameters: ["inputNRNoiseLevel": p.number("noise", 0.07), "inputNRSharpness": p.number("sharpness", 0.71), "inputEdgeIntensity": p.number("edge", 1), "inputThreshold": p.number("threshold", 0.1), "inputContrast": p.number("contrast", 50)])
        },
        EffectDefinition(id: "posterize", name: String(localized: "Posterize"), category: .stylize, symbol: "square.stack.3d.up", params: [.slider("levels", String(localized: "Levels"), 2, 30, 6)], keywords: ["poster", "flat"]) { img, p, _ in
            img.inGamma { $0.applyingFilter("CIColorPosterize", parameters: ["inputLevels": p.number("levels", 6)]) }
        },
        EffectDefinition(id: "pixellate", name: String(localized: "Pixellate"), category: .stylize, symbol: "square.grid.4x3.fill", params: [.slider("scale", String(localized: "Cell Size"), 1, 200, 16, spatial: true)], keywords: ["mosaic", "8-bit"]) { img, p, ctx in
            img.applyingFilter("CIPixellate", parameters: ["inputScale": max(1, ctx.px(p.number("scale", 16))), "inputCenter": CIVector(x: 0, y: 0)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "hexPixellate", name: String(localized: "Hexagonal Pixellate"), category: .stylize, symbol: "hexagon.fill", params: [.slider("scale", String(localized: "Cell Size"), 1, 200, 16, spatial: true)], keywords: ["mosaic"]) { img, p, ctx in
            img.applyingFilter("CIHexagonalPixellate", parameters: ["inputScale": max(1, ctx.px(p.number("scale", 16))), "inputCenter": CIVector(x: 0, y: 0)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "pointillize", name: String(localized: "Pointillize"), category: .stylize, symbol: "circle.grid.3x3.fill", params: [.slider("radius", String(localized: "Dot Size"), 1, 100, 12, spatial: true)], keywords: ["dots", "seurat"]) { img, p, ctx in
            img.applyingFilter("CIPointillize", parameters: ["inputRadius": max(1, ctx.px(p.number("radius", 12))), "inputCenter": CIVector(x: 150, y: 150)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "emboss", name: String(localized: "Emboss"), category: .stylize, symbol: "square.3.layers.3d", params: [.slider("radius", String(localized: "Height"), 1, 50, 6, spatial: true)], keywords: ["relief", "bevel"]) { img, p, ctx in
            let height = EffectRegistry.alphaMask(img).applyingFilter("CIHeightFieldFromMask", parameters: ["inputRadius": max(1, ctx.px(p.number("radius", 6)))])
            let sphere = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 128)).applyingFilter("CIRadialGradient", parameters: ["inputCenter": CIVector(x: 64, y: 64), "inputRadius0": 0, "inputRadius1": 64, "inputColor0": CIColor.white, "inputColor1": CIColor(red: 0.2, green: 0.2, blue: 0.2)]).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 128))
            let shaded = height.applyingFilter("CIShadedMaterial", parameters: ["inputShadingImage": sphere, "inputScale": 10]).cropped(to: img.extent)
            return shaded.blended(onto: img, mode: .overlay, opacity: 0.9, space: .perceptual).applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": img])
        },
        EffectDefinition(id: "spotlight", name: String(localized: "Spotlight"), category: .stylize, symbol: "light.overhead.right", params: [.point("center", String(localized: "Target"), CGPoint(x: 0.5, y: 0.5)), .slider("brightness", String(localized: "Brightness"), 0, 10, 3), .slider("concentration", String(localized: "Focus"), 0.001, 1.5, 0.1), .color("color", String(localized: "Color"), .white)], keywords: ["light", "stage"]) { img, p, ctx in
            let c = ctx.point(p.point("center", CGPoint(x: 0.5, y: 0.5)))
            return img.applyingFilter("CISpotLight", parameters: ["inputLightPosition": CIVector(x: c.x, y: c.y, z: EffectRegistry.sizeRef(ctx) * 0.6),
                                                             "inputLightPointsAt": CIVector(x: c.x, y: c.y, z: 0), "inputBrightness": p.number("brightness", 3),
                                                             "inputConcentration": p.number("concentration", 0.1), "inputColor": p.color("color", .white).ciColor])
        },
    ]

    static let halftone: [EffectDefinition] = [
        EffectDefinition(id: "dotScreen", name: String(localized: "Dot Screen"), category: .halftone, symbol: "circle.grid.3x3", params: [.slider("width", String(localized: "Dot Size"), 2, 100, 8, spatial: true), .angle("angle", String(localized: "Angle"), 45), .slider("sharpness", String(localized: "Sharpness"), 0, 1, 0.7)], keywords: ["newspaper", "print"]) { img, p, ctx in
            img.applyingFilter("CIDotScreen", parameters: ["inputWidth": max(1, ctx.px(p.number("width", 8))), "inputAngle": p.number("angle", 45) * .pi / 180, "inputSharpness": p.number("sharpness", 0.7), "inputCenter": CIVector(x: 0, y: 0)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "lineScreen", name: String(localized: "Line Screen"), category: .halftone, symbol: "line.3.horizontal", params: [.slider("width", String(localized: "Line Width"), 2, 100, 8, spatial: true), .angle("angle", String(localized: "Angle"), 0), .slider("sharpness", String(localized: "Sharpness"), 0, 1, 0.7)], keywords: ["engraving"]) { img, p, ctx in
            img.applyingFilter("CILineScreen", parameters: ["inputWidth": max(1, ctx.px(p.number("width", 8))), "inputAngle": p.number("angle") * .pi / 180, "inputSharpness": p.number("sharpness", 0.7), "inputCenter": CIVector(x: 0, y: 0)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "circularScreen", name: String(localized: "Circular Screen"), category: .halftone, symbol: "circle.circle", params: [.slider("width", String(localized: "Ring Width"), 2, 100, 8, spatial: true), .point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5)), .slider("sharpness", String(localized: "Sharpness"), 0, 1, 0.7)], keywords: ["rings"]) { img, p, ctx in
            img.applyingFilter("CICircularScreen", parameters: ["inputWidth": max(1, ctx.px(p.number("width", 8))), "inputCenter": EffectRegistry.p(ctx, p, "center"), "inputSharpness": p.number("sharpness", 0.7)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "hatchedScreen", name: String(localized: "Hatched Screen"), category: .halftone, symbol: "square.grid.3x1.below.line.grid.1x2", params: [.slider("width", String(localized: "Width"), 2, 100, 6, spatial: true), .angle("angle", String(localized: "Angle"), 45), .slider("sharpness", String(localized: "Sharpness"), 0, 1, 0.7)], keywords: ["cross hatch"]) { img, p, ctx in
            img.applyingFilter("CIHatchedScreen", parameters: ["inputWidth": max(1, ctx.px(p.number("width", 6))), "inputAngle": p.number("angle", 45) * .pi / 180, "inputSharpness": p.number("sharpness", 0.7), "inputCenter": CIVector(x: 0, y: 0)]).cropped(to: img.extent)
        },
        EffectDefinition(id: "cmykHalftone", name: String(localized: "CMYK Halftone"), category: .halftone, symbol: "printer", params: [.slider("width", String(localized: "Dot Size"), 2, 100, 6, spatial: true), .angle("angle", String(localized: "Angle"), 0), .slider("sharpness", String(localized: "Sharpness"), 0, 1, 0.7), .slider("gcr", String(localized: "Gray Replacement"), 0, 1, 1), .slider("ucr", String(localized: "Under Color Removal"), 0, 1, 0.5)], keywords: ["print", "pop art"]) { img, p, ctx in
            img.applyingFilter("CICMYKHalftone", parameters: ["inputWidth": max(1, ctx.px(p.number("width", 6))), "inputAngle": p.number("angle") * .pi / 180, "inputSharpness": p.number("sharpness", 0.7), "inputGCR": p.number("gcr", 1), "inputUCR": p.number("ucr", 0.5), "inputCenter": CIVector(x: 0, y: 0)]).cropped(to: img.extent)
        },
    ]

    static let colorEffects: [EffectDefinition] = [
        EffectDefinition(id: "falseColor", name: String(localized: "False Color"), category: .color, symbol: "circle.lefthalf.filled", params: [.color("color0", String(localized: "Shadows"), LColor(red: 0.1, green: 0.05, blue: 0.4)), .color("color1", String(localized: "Highlights"), LColor(red: 1, green: 0.8, blue: 0.3))], keywords: ["duotone", "two tone"]) { img, p, _ in
            img.applyingFilter("CIFalseColor", parameters: ["inputColor0": p.color("color0").ciColor, "inputColor1": p.color("color1", .white).ciColor])
        },
        EffectDefinition(id: "gradientMap", name: String(localized: "Gradient Map"), category: .color, symbol: "rectangle.fill.on.rectangle.fill", params: [ParamSpec("gradient", String(localized: "Gradient"), .gradient, .gradient(.twoColor(LColor(red: 0.08, green: 0.05, blue: 0.3), LColor(red: 1, green: 0.85, blue: 0.5))))], keywords: ["duotone", "map"]) { img, p, _ in
            guard let g = p.gradient("gradient") else { return img }
            return img.inGamma { $0.applyingFilter("CIColorMap", parameters: ["inputGradientImage": EffectRegistry.ramp(g)]) }
        },
        EffectDefinition(id: "colorControls", name: String(localized: "Color Controls"), category: .color, symbol: "slider.horizontal.3", params: [.slider("saturation", String(localized: "Saturation"), 0, 3, 1), .slider("brightness", String(localized: "Brightness"), -1, 1, 0), .slider("contrast", String(localized: "Contrast"), 0.25, 4, 1)], keywords: ["basic"]) { img, p, _ in
            img.inGamma { $0.applyingFilter("CIColorControls", parameters: ["inputSaturation": p.number("saturation", 1), "inputBrightness": p.number("brightness"), "inputContrast": p.number("contrast", 1)]) }
        },
        EffectDefinition(id: "toneCurve", name: String(localized: "Tone Curve"), category: .color, symbol: "point.topleft.down.to.point.bottomright.curvepath", params: [.slider("p1", String(localized: "Shadows"), 0, 1, 0.25), .slider("p2", String(localized: "Midtones"), 0, 1, 0.5), .slider("p3", String(localized: "Highlights"), 0, 1, 0.75)], keywords: ["curve", "contrast"]) { img, p, _ in
            img.applyingFilter("CIToneCurve", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: p.number("p1", 0.25)), "inputPoint2": CIVector(x: 0.5, y: p.number("p2", 0.5)), "inputPoint3": CIVector(x: 0.75, y: p.number("p3", 0.75)), "inputPoint4": CIVector(x: 1, y: 1)])
        },
        EffectDefinition(id: "colorMatrix", name: String(localized: "Color Matrix"), category: .color, symbol: "tablecells", params: [.slider("r", String(localized: "Red Gain"), 0, 2, 1), .slider("g", String(localized: "Green Gain"), 0, 2, 1), .slider("b", String(localized: "Blue Gain"), 0, 2, 1), .slider("bias", String(localized: "Bias"), -0.5, 0.5, 0)], keywords: ["channels"]) { img, p, _ in
            let bb = p.number("bias")
            return img.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: p.number("r", 1), y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: p.number("g", 1), z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: p.number("b", 1), w: 0), "inputBiasVector": CIVector(x: bb, y: bb, z: bb, w: 0)])
        },
        EffectDefinition(id: "sepia", name: String(localized: "Sepia"), category: .color, symbol: "photo.artframe", params: [.slider("intensity", String(localized: "Intensity"), 0, 1, 0.8)], keywords: ["vintage", "old"]) { img, p, _ in
            img.applyingFilter("CISepiaTone", parameters: ["inputIntensity": p.number("intensity", 0.8)])
        },
        EffectDefinition(id: "photoEffect", name: String(localized: "Photo Look"), category: .color, symbol: "camera.filters", params: [.choice("style", String(localized: "Style"), ["Chrome", "Fade", "Instant", "Mono", "Noir", "Process", "Tonal", "Transfer"], "Chrome")], keywords: ["film", "look", "preset"]) { img, p, _ in
            img.applyingFilter("CIPhotoEffect\(p.string("style", "Chrome"))")
        },
        EffectDefinition(id: "colorMonochrome", name: String(localized: "Tint"), category: .color, symbol: "drop.fill", params: [.color("color", String(localized: "Color"), LColor(red: 0.3, green: 0.6, blue: 0.9)), .slider("intensity", String(localized: "Intensity"), 0, 1, 1)], keywords: ["monochrome", "colorize"]) { img, p, _ in
            img.applyingFilter("CIColorMonochrome", parameters: ["inputColor": p.color("color").ciColor, "inputIntensity": p.number("intensity", 1)])
        },
        EffectDefinition(id: "deband", name: String(localized: "Deband"), category: .color, symbol: "rectangle.split.3x1", params: [.slider("strength", String(localized: "Smoothing"), 0, 30, 8, spatial: true), .slider("dither", String(localized: "Dither"), 0, 4, 1.5)], keywords: ["banding", "gradient", "artifacts", "compression"]) { img, p, ctx in
            // Edge-preserving smoothing removes steps in gradients; dither prevents re-banding on 8-bit export.
            let r = max(1, min(ctx.px(p.number("strength", 8)), 30))
            let smoothed = Kernels.bilateral?.apply(extent: img.extent, roiCallback: { _, rect in rect.insetBy(dx: -CGFloat(r) - 1, dy: -CGFloat(r) - 1) }, arguments: [img, r, 0.04]) ?? img
            return smoothed.inGamma { $0.apply(Kernels.dither, [$0, p.number("dither", 1.5)]) }
        },
    ]

    static let generators: [EffectDefinition] = [
        EffectDefinition(id: "checkerboard", name: String(localized: "Checkerboard"), category: .generator, symbol: "checkerboard.rectangle", params: [.slider("size", String(localized: "Square Size"), 2, 400, 40, spatial: true), .color("color0", String(localized: "Color 1"), .white), .color("color1", String(localized: "Color 2"), .black)], keywords: ["pattern", "chess"]) { img, p, ctx in
            let g = CIFilter(name: "CICheckerboardGenerator", parameters: ["inputWidth": max(1, ctx.px(p.number("size", 40))), "inputColor0": p.color("color0", .white).ciColor, "inputColor1": p.color("color1").ciColor, "inputCenter": CIVector(x: 0, y: 0), "inputSharpness": 1])?.outputImage ?? CIImage.empty()
            return g.cropped(to: EffectRegistry.bounds(ctx)).composited(over: img)
        },
        EffectDefinition(id: "stripes", name: String(localized: "Stripes"), category: .generator, symbol: "line.3.horizontal", params: [.slider("width", String(localized: "Stripe Width"), 2, 400, 30, spatial: true), .color("color0", String(localized: "Color 1"), .white), .color("color1", String(localized: "Color 2"), LColor(red: 0.2, green: 0.4, blue: 0.9)), .angle("angle", String(localized: "Angle"), 0)], keywords: ["pattern", "lines"]) { img, p, ctx in
            let g = (CIFilter(name: "CIStripesGenerator", parameters: ["inputWidth": max(1, ctx.px(p.number("width", 30))), "inputColor0": p.color("color0", .white).ciColor, "inputColor1": p.color("color1").ciColor, "inputCenter": CIVector(x: 0, y: 0), "inputSharpness": 1])?.outputImage ?? CIImage.empty())
                .transformed(by: CGAffineTransform(rotationAngle: CGFloat(p.number("angle") * .pi / 180)))
            return g.cropped(to: EffectRegistry.bounds(ctx)).composited(over: img)
        },
        EffectDefinition(id: "noise", name: String(localized: "Noise"), category: .generator, symbol: "aqi.medium", params: [.slider("amount", String(localized: "Amount"), 0, 1, 0.3), .toggle("mono", String(localized: "Monochrome"), true)], keywords: ["grain", "static"]) { img, p, ctx in
            let n = (CIFilter(name: "CIRandomGenerator")?.outputImage ?? CIImage.empty())
            let nn = p.bool("mono", true) ? n.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0]) : n
            return nn.cropped(to: img.extent).withOpacity(p.number("amount", 0.3)).blended(onto: img, mode: .overlay, opacity: 1, space: .perceptual).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": img])
        },
        EffectDefinition(id: "starField", name: String(localized: "Star Field"), category: .generator, symbol: "sparkles", params: [.slider("density", String(localized: "Density"), 0, 0.5, 0.08), .slider("seed", String(localized: "Seed"), 0, 100, 1), .color("color", String(localized: "Color"), .white)], keywords: ["space", "night", "sky"]) { img, p, ctx in
            let c = p.color("color", .white)
            let stars = Kernels.starField?.apply(extent: EffectRegistry.bounds(ctx), arguments: [p.number("density", 0.08), p.number("seed", 1), CIVector(x: c.red, y: c.green, z: c.blue, w: 1)]) ?? CIImage.empty()
            return stars.composited(over: img)
        },
        EffectDefinition(id: "gradientFill", name: String(localized: "Gradient"), category: .generator, symbol: "square.fill.and.line.vertical.and.square", params: [ParamSpec("gradient", String(localized: "Gradient"), .gradient, .gradient(.twoColor(.lumeraCyan, .lumeraViolet)))], keywords: ["fill", "ramp"]) { img, p, ctx in
            guard let g = p.gradient("gradient") else { return img }
            return EffectRegistry.gradientImage(g, in: EffectRegistry.bounds(ctx)).composited(over: img)
        },
        EffectDefinition(id: "clouds", name: String(localized: "Clouds"), category: .generator, symbol: "cloud", params: [.slider("scale", String(localized: "Scale"), 8, 1000, 200, spatial: true), .slider("seed", String(localized: "Seed"), 0, 100, 4), .color("color", String(localized: "Tint"), .white)], keywords: ["fractal", "texture", "procedural"]) { img, p, ctx in
            let n = EffectRegistry.fractalNoise(EffectRegistry.bounds(ctx), scale: ctx.px(p.number("scale", 200)), octaves: 5, seed: p.number("seed", 4))
            return n.applyingFilter("CIColorMonochrome", parameters: ["inputColor": p.color("color", .white).ciColor, "inputIntensity": 1]).composited(over: img)
        },
        EffectDefinition(id: "sunbeams", name: String(localized: "Sunbeams"), category: .generator, symbol: "sun.max.fill", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.3)), .color("color", String(localized: "Color"), LColor(red: 1, green: 0.85, blue: 0.5)), .slider("radius", String(localized: "Sun Size"), 0, 400, 40, spatial: true), .slider("stria", String(localized: "Striation"), 0, 5, 0.5)], keywords: ["light", "rays"]) { img, p, ctx in
            let g = CIFilter(name: "CISunbeamsGenerator", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center", CGPoint(x: 0.5, y: 0.3)), "inputColor": p.color("color").ciColor, "inputSunRadius": ctx.px(p.number("radius", 40)), "inputMaxStriationRadius": 2.58, "inputStriationStrength": p.number("stria", 0.5), "inputStriationContrast": 1.375, "inputTime": 0])?.outputImage ?? CIImage.empty()
            return g.cropped(to: EffectRegistry.bounds(ctx)).blended(onto: img, mode: .screen, opacity: 1, space: .perceptual)
        },
        EffectDefinition(id: "lensHalo", name: String(localized: "Lens Halo"), category: .generator, symbol: "circle.dashed.inset.filled", params: [.point("center", String(localized: "Center"), CGPoint(x: 0.6, y: 0.4)), .slider("radius", String(localized: "Radius"), 0, 1000, 120, spatial: true), .slider("width", String(localized: "Width"), 0, 300, 40, spatial: true)], keywords: ["flare", "light"]) { img, p, ctx in
            let g = CIFilter(name: "CILenticularHaloGenerator", parameters: ["inputCenter": EffectRegistry.p(ctx, p, "center", CGPoint(x: 0.6, y: 0.4)), "inputHaloRadius": ctx.px(p.number("radius", 120)), "inputHaloWidth": ctx.px(p.number("width", 40)), "inputColor": CIColor(red: 1, green: 0.9, blue: 0.8), "inputHaloOverlap": 0.77, "inputStriationStrength": 0.5, "inputStriationContrast": 1, "inputTime": 0])?.outputImage ?? CIImage.empty()
            return g.cropped(to: EffectRegistry.bounds(ctx)).blended(onto: img, mode: .screen, opacity: 1, space: .perceptual)
        },
    ]

    static let styles: [EffectDefinition] = [
        EffectDefinition(id: "dropShadow", name: String(localized: "Drop Shadow"), category: .style, symbol: "shadow", params: [.color("color", String(localized: "Color"), LColor(white: 0, alpha: 0.6)), .slider("blur", String(localized: "Blur"), 0, 100, 12, spatial: true), .slider("distance", String(localized: "Distance"), 0, 200, 10, spatial: true), .angle("angle", String(localized: "Angle"), 90)], keywords: ["shadow", "depth"]) { img, p, ctx in
            let a = p.number("angle", 90) * .pi / 180, d = ctx.px(p.number("distance", 10))
            let shadow = EffectRegistry.tintAlpha(img, p.color("color", LColor(white: 0, alpha: 0.6)))
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": ctx.px(p.number("blur", 12)) / 2])
                .transformed(by: CGAffineTransform(translationX: CGFloat(cos(a) * d), y: CGFloat(sin(a) * d)))
            return img.composited(over: shadow)
        },
        EffectDefinition(id: "innerShadow", name: String(localized: "Inner Shadow"), category: .style, symbol: "square.inset.filled", params: [.color("color", String(localized: "Color"), LColor(white: 0, alpha: 0.6)), .slider("blur", String(localized: "Blur"), 0, 100, 8, spatial: true), .slider("distance", String(localized: "Distance"), 0, 200, 6, spatial: true), .angle("angle", String(localized: "Angle"), 90)], keywords: ["shadow", "inset"]) { img, p, ctx in
            let a = p.number("angle", 90) * .pi / 180, d = ctx.px(p.number("distance", 6))
            let inverse = EffectRegistry.alphaMask(img).applyingFilter("CIColorInvert").cropped(to: img.extent.insetBy(dx: -200, dy: -200))
            let invAlpha = inverse.applyingFilter("CIMaskToAlpha")
            let shadow = EffectRegistry.tintAlpha(invAlpha, p.color("color", LColor(white: 0, alpha: 0.6)))
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": ctx.px(p.number("blur", 8)) / 2])
                .transformed(by: CGAffineTransform(translationX: CGFloat(cos(a) * d), y: CGFloat(sin(a) * d)))
                .applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": img])
            return shadow.composited(over: img)
        },
        EffectDefinition(id: "outerGlow", name: String(localized: "Outer Glow"), category: .style, symbol: "circle.dotted.circle", params: [.color("color", String(localized: "Color"), LColor(red: 0.3, green: 0.85, blue: 1, alpha: 0.8)), .slider("radius", String(localized: "Size"), 0, 150, 18, spatial: true), .slider("spread", String(localized: "Spread"), 0, 50, 2, spatial: true)], keywords: ["glow", "neon"]) { img, p, ctx in
            var a = EffectRegistry.tintAlpha(img, p.color("color", .lumeraCyan))
            let spread = ctx.px(p.number("spread", 2))
            if spread > 0.5 { a = a.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": spread]) }
            let glow = a.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": ctx.px(p.number("radius", 18)) / 2])
            return img.composited(over: glow)
        },
        EffectDefinition(id: "innerGlow", name: String(localized: "Inner Glow"), category: .style, symbol: "circle.inset.filled", params: [.color("color", String(localized: "Color"), LColor(red: 1, green: 0.95, blue: 0.7, alpha: 0.8)), .slider("radius", String(localized: "Size"), 0, 150, 12, spatial: true)], keywords: ["glow"]) { img, p, ctx in
            let inverse = EffectRegistry.alphaMask(img).applyingFilter("CIColorInvert").cropped(to: img.extent.insetBy(dx: -200, dy: -200)).applyingFilter("CIMaskToAlpha")
            let glow = EffectRegistry.tintAlpha(inverse, p.color("color", .white)).applyingFilter("CIGaussianBlur", parameters: ["inputRadius": ctx.px(p.number("radius", 12)) / 2])
                .applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": img])
            return glow.blended(onto: img, mode: .screen, opacity: 1, space: .perceptual)
        },
        EffectDefinition(id: "stroke", name: String(localized: "Stroke"), category: .style, symbol: "square.dashed", params: [.color("color", String(localized: "Color"), .white), .slider("width", String(localized: "Width"), 1, 100, 6, spatial: true), .choice("position", String(localized: "Position"), ["Outside", "Inside", "Center"], "Outside")], keywords: ["outline", "border"]) { img, p, ctx in
            let w = max(0.5, ctx.px(p.number("width", 6)))
            let alpha = EffectRegistry.alphaMask(img).applyingFilter("CIMaskToAlpha")
            let pos = p.string("position", "Outside")
            let grown = alpha.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": pos == "Inside" ? 0.01 : (pos == "Center" ? w / 2 : w)])
            let shrunk = alpha.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": pos == "Outside" ? 0.01 : (pos == "Center" ? w / 2 : w)])
            let ring = grown.applyingFilter("CISourceOutCompositing", parameters: ["inputBackgroundImage": shrunk])
            let colored = EffectRegistry.tintAlpha(ring, p.color("color", .white))
            return pos == "Outside" ? img.composited(over: colored) : colored.composited(over: img)
        },
        EffectDefinition(id: "colorOverlay", name: String(localized: "Color Fill"), category: .style, symbol: "paintbrush.fill", params: [.color("color", String(localized: "Color"), .lumeraViolet)], keywords: ["overlay", "fill"]) { img, p, _ in
            CIImage(color: p.color("color", .lumeraViolet).ciColor).cropped(to: img.extent).applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": img])
        },
        EffectDefinition(id: "gradientOverlay", name: String(localized: "Gradient Fill"), category: .style, symbol: "square.fill.and.line.vertical.and.square", params: [ParamSpec("gradient", String(localized: "Gradient"), .gradient, .gradient(.twoColor(.lumeraCyan, .lumeraViolet)))], keywords: ["overlay", "fill"]) { img, p, ctx in
            guard let g = p.gradient("gradient") else { return img }
            return EffectRegistry.gradientImage(g, in: EffectRegistry.bounds(ctx)).applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": img])
        },
        EffectDefinition(id: "patternOverlay", name: String(localized: "Pattern Fill"), category: .style, symbol: "square.grid.3x3.fill", params: [.slider("size", String(localized: "Size"), 2, 200, 16, spatial: true), .color("color0", String(localized: "Color 1"), .white), .color("color1", String(localized: "Color 2"), LColor(white: 0.85))], keywords: ["overlay", "texture"]) { img, p, ctx in
            let g = CIFilter(name: "CICheckerboardGenerator", parameters: ["inputWidth": max(1, ctx.px(p.number("size", 16))), "inputColor0": p.color("color0", .white).ciColor, "inputColor1": p.color("color1").ciColor, "inputCenter": CIVector(x: 0, y: 0), "inputSharpness": 1])?.outputImage ?? CIImage.empty()
            return g.cropped(to: img.extent).applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": img])
        },
    ]

    static let keying: [EffectDefinition] = [
        EffectDefinition(id: "chromaKey", name: String(localized: "Chroma Key"), category: .keying, symbol: "person.crop.rectangle", params: [.color("key", String(localized: "Key Color"), LColor(red: 0.1, green: 0.8, blue: 0.2)), .slider("tolerance", String(localized: "Tolerance"), 0, 0.5, 0.12), .slider("softness", String(localized: "Softness"), 0, 0.5, 0.08), .slider("spill", String(localized: "Spill Suppression"), 0, 1, 0.6)], keywords: ["green screen", "blue screen", "key"]) { img, p, _ in
            let k = p.color("key")
            return img.inGamma { $0.apply(Kernels.chromaKey, [$0, CIVector(x: k.red, y: k.green, z: k.blue, w: 1), p.number("tolerance", 0.12), p.number("softness", 0.08), p.number("spill", 0.6)]) }
        },
        EffectDefinition(id: "gradientFade", name: String(localized: "Blend with Gradient Mask"), category: .keying, symbol: "square.bottomhalf.filled", params: [.choice("type", String(localized: "Type"), ["Linear", "Radial"], "Linear"), .angle("angle", String(localized: "Angle"), 90), .slider("start", String(localized: "Start"), 0, 1, 0.4), .slider("end", String(localized: "End"), 0, 1, 1)], keywords: ["fade", "mask", "transparency"]) { img, p, ctx in
            let b = EffectRegistry.bounds(ctx)
            let s = p.number("start", 0.4), e = p.number("end", 1)
            let g: GradientSpec
            if p.string("type", "Linear") == "Radial" {
                g = GradientSpec(type: .radial, stops: [GradientStop(location: s, color: .white), GradientStop(location: max(e, s + 0.001), color: .black)], start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 1, y: 0.5))
            } else {
                let a = p.number("angle", 90) * .pi / 180
                let d = CGPoint(x: cos(a) * 0.5, y: sin(a) * 0.5)
                g = GradientSpec(type: .linear, stops: [GradientStop(location: s, color: .white), GradientStop(location: max(e, s + 0.001), color: .black)],
                                 start: CGPoint(x: 0.5 - d.x, y: 0.5 - d.y), end: CGPoint(x: 0.5 + d.x, y: 0.5 + d.y))
            }
            let mask = EffectRegistry.gradientImage(g, in: b)
            return img.masked(by: mask)
        },
    ]

    static let byID: [String: EffectDefinition] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
}

import QuartzCore
