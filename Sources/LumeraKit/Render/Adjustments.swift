import Foundation
import CoreImage

/// Geometry and color information passed to adjustments and effects.
public struct FilterContext: Sendable {
    /// Render scale relative to full resolution (spatial params are multiplied by this).
    public var scale: Double
    /// Canvas rectangle in render space.
    public var canvasRect: CGRect
    /// Bounds of the layer content in render space.
    public var layerBounds: CGRect
    /// Document color space.
    public var colorSpace: CGColorSpace
    /// Timeline time (seconds) for animated effects.
    public var time: Double

    public init(scale: Double, canvasRect: CGRect, layerBounds: CGRect, colorSpace: CGColorSpace, time: Double = 0) {
        self.scale = scale; self.canvasRect = canvasRect; self.layerBounds = layerBounds; self.colorSpace = colorSpace; self.time = time
    }

    /// Converts a normalized (0…1) point relative to the layer bounds to render space.
    public func point(_ p: CGPoint) -> CGPoint {
        let b = layerBounds.isEmpty || layerBounds.isInfinite ? canvasRect : layerBounds
        return CGPoint(x: b.minX + p.x * b.width, y: b.minY + p.y * b.height)
    }

    public func px(_ v: Double) -> Double { v * scale }
}

/// Definition of an adjustment type: parameters and the Core Image implementation.
public struct AdjustmentDefinition: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let category: String
    public let symbol: String
    public let params: [ParamSpec]
    let apply: @Sendable (CIImage, ParamSet, FilterContext) -> CIImage

    public var defaultParams: ParamSet {
        ParamSet(Dictionary(uniqueKeysWithValues: params.map { ($0.key, $0.defaultValue) }))
    }

    /// Validates parameters then applies the adjustment.
    public func render(_ image: CIImage, _ params: ParamSet, _ ctx: FilterContext) -> CIImage {
        var clean = ParamSet()
        for spec in self.params { clean[spec.key] = spec.validate(params[spec.key]) }
        return apply(image, clean, ctx).cropped(to: image.extent)
    }
}

extension CIImage {
    /// Runs `body` in sRGB gamma-encoded space (for tone operations defined perceptually).
    func inGamma(_ body: (CIImage) -> CIImage) -> CIImage {
        body(applyingFilter("CILinearToSRGBToneCurve")).applyingFilter("CISRGBToneCurveToLinear")
    }
}

/// Registry of every nondestructive color adjustment Lumera provides.
public enum AdjustmentRegistry {
    public static func definition(_ id: String) -> AdjustmentDefinition? { byID[id] }

    public static var categories: [String] {
        var seen: [String] = []
        for d in all where !seen.contains(d.category) { seen.append(d.category) }
        return seen
    }

    public static func makeInstance(_ id: String) -> AdjustmentInstance? {
        guard let d = definition(id) else { return nil }
        return AdjustmentInstance(kind: id, params: d.defaultParams)
    }

    /// Applies a stack of adjustments (respecting enable, amount and constraints).
    public static func apply(_ stack: [AdjustmentInstance], to image: CIImage, ctx: FilterContext) -> CIImage {
        var img = image
        for adj in stack where adj.isEnabled {
            guard let d = definition(adj.kind) else { continue }
            let adjusted = d.render(img, adj.params, ctx)
            var weight: CIImage?
            switch adj.constraint {
            case .luminosity(let lo, let hi, let f)?:
                weight = img.inGammaWeight { Kernels.luminosityWeight?.apply(extent: $0.extent, arguments: [$0, lo, hi, f]) }
            case .colorRange(let c, let tol, let f)?:
                weight = img.inGammaWeight { Kernels.colorRangeWeight?.apply(extent: $0.extent, arguments: [$0, CIVector(x: c.red, y: c.green, z: c.blue, w: 1), tol, f]) }
            case nil: break
            }
            if let w = weight {
                img = img.mixed(with: adjusted, mask: w, amount: adj.amount)
            } else if adj.amount < 0.999 {
                img = img.mixed(with: adjusted, mask: CIImage(color: .white).cropped(to: img.extent), amount: adj.amount)
            } else {
                img = adjusted
            }
        }
        return img
    }

    // MARK: Definitions

    static let tone = String(localized: "Tone")
    static let color = String(localized: "Color")
    static let detail = String(localized: "Detail")
    static let creative = String(localized: "Creative")

    public static let all: [AdjustmentDefinition] = [
        AdjustmentDefinition(id: "exposure", name: String(localized: "Exposure"), category: tone, symbol: "plusminus.circle",
            params: [.slider("ev", String(localized: "Exposure"), -5, 5, 0, unit: "EV"), .slider("offset", String(localized: "Offset"), -0.5, 0.5, 0),
                     .slider("gamma", String(localized: "Gamma"), 0.2, 3, 1)]) { img, p, _ in
                var o = img.applyingFilter("CIExposureAdjust", parameters: ["inputEV": p.number("ev")])
                if abs(p.number("offset")) > 1e-4 {
                    let off = p.number("offset")
                    o = o.applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: off, y: off, z: off, w: 0)])
                }
                if abs(p.number("gamma", 1) - 1) > 1e-4 { o = o.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / p.number("gamma", 1)]) }
                return o
            },
        AdjustmentDefinition(id: "brightnessContrast", name: String(localized: "Brightness & Contrast"), category: tone, symbol: "sun.max",
            params: [.slider("brightness", String(localized: "Brightness"), -1, 1, 0), .slider("contrast", String(localized: "Contrast"), -1, 1, 0)]) { img, p, _ in
                img.inGamma { $0.applyingFilter("CIColorControls", parameters: ["inputBrightness": p.number("brightness") * 0.5, "inputContrast": 1 + p.number("contrast"), "inputSaturation": 1]) }
            },
        AdjustmentDefinition(id: "tone", name: String(localized: "Black Point, Whites & Blacks"), category: tone, symbol: "circle.lefthalf.filled",
            params: [.slider("blackPoint", String(localized: "Black Point"), 0, 0.5, 0), .slider("whites", String(localized: "Whites"), -1, 1, 0),
                     .slider("blacks", String(localized: "Blacks"), -1, 1, 0)]) { img, p, _ in
                img.inGamma { $0.apply(Kernels.tone, [$0, p.number("blackPoint"), p.number("whites"), p.number("blacks")]) }
            },
        AdjustmentDefinition(id: "highlightsShadows", name: String(localized: "Highlights & Shadows"), category: tone, symbol: "circle.righthalf.filled",
            params: [.slider("highlights", String(localized: "Highlights"), -1, 1, 0), .slider("shadows", String(localized: "Shadows"), -1, 1, 0),
                     .slider("radius", String(localized: "Radius"), 1, 100, 20, spatial: true, unit: "px")]) { img, p, ctx in
                let h = p.number("highlights"), s = p.number("shadows")
                // CIHighlightShadowAdjust: highlightAmount 1 = unchanged (lower recovers); shadowAmount >0 lifts.
                var o = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                    "inputHighlightAmount": 1 - max(0, -h), "inputShadowAmount": s, "inputRadius": ctx.px(p.number("radius", 20))])
                if h > 0 { o = o.inGamma { $0.apply(Kernels.tone, [$0, 0.0, h, 0.0]) } }
                return o
            },
        AdjustmentDefinition(id: "whiteBalance", name: String(localized: "White Balance"), category: color, symbol: "thermometer.medium",
            params: [.slider("temperature", String(localized: "Temperature"), 2000, 12000, 6500, unit: "K"), .slider("tint", String(localized: "Tint"), -150, 150, 0)]) { img, p, _ in
                img.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0),
                                                                        "inputTargetNeutral": CIVector(x: p.number("temperature", 6500), y: p.number("tint"))])
            },
        AdjustmentDefinition(id: "hsl", name: String(localized: "Hue, Saturation & Lightness"), category: color, symbol: "paintpalette",
            params: [.slider("hue", String(localized: "Hue"), -180, 180, 0, unit: "°"), .slider("saturation", String(localized: "Saturation"), -1, 1, 0),
                     .slider("lightness", String(localized: "Lightness"), -1, 1, 0), .toggle("colorize", String(localized: "Colorize"), false)]) { img, p, _ in
                var o = img
                if p.bool("colorize") {
                    let hue = (p.number("hue") + 180) / 360
                    let c = LColor(hsb: .init(hue: hue, saturation: 0.25 + max(0, p.number("saturation")) * 0.75, brightness: 1, alpha: 1))
                    o = o.applyingFilter("CIColorMonochrome", parameters: ["inputColor": c.ciColor, "inputIntensity": 1])
                } else {
                    if abs(p.number("hue")) > 0.01 { o = o.applyingFilter("CIHueAdjust", parameters: ["inputAngle": p.number("hue") * .pi / 180]) }
                    if abs(p.number("saturation")) > 1e-4 { o = o.applyingFilter("CIColorControls", parameters: ["inputSaturation": 1 + p.number("saturation"), "inputBrightness": 0, "inputContrast": 1]) }
                }
                let l = p.number("lightness")
                if abs(l) > 1e-4 {
                    let k = 1 - abs(l), bias = l > 0 ? l : 0
                    o = o.inGamma { g in
                        g.applyingFilter("CIColorMatrix", parameters: [
                            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)])
                    }
                }
                return o
            },
        AdjustmentDefinition(id: "vibrance", name: String(localized: "Vibrance"), category: color, symbol: "sparkles",
            params: [.slider("amount", String(localized: "Vibrance"), -1, 1, 0.3)]) { img, p, _ in
                img.inGamma { $0.apply(Kernels.vibrance, [$0, p.number("amount")]) }
            },
        AdjustmentDefinition(id: "selectiveColor", name: String(localized: "Selective Color"), category: color, symbol: "eyedropper.halffull",
            params: [.choice("family", String(localized: "Colors"), ["Reds", "Yellows", "Greens", "Cyans", "Blues", "Magentas", "Whites", "Neutrals", "Blacks"], "Reds"),
                     .slider("cyan", String(localized: "Cyan"), -1, 1, 0), .slider("magenta", String(localized: "Magenta"), -1, 1, 0),
                     .slider("yellow", String(localized: "Yellow"), -1, 1, 0), .slider("black", String(localized: "Black"), -1, 1, 0),
                     .toggle("relative", String(localized: "Relative"), true)]) { img, p, _ in
                let fams = ["Reds", "Yellows", "Greens", "Cyans", "Blues", "Magentas", "Whites", "Neutrals", "Blacks"]
                let f = Double(fams.firstIndex(of: p.string("family", "Reds")) ?? 0)
                return img.inGamma { $0.apply(Kernels.selectiveColor, [$0, f, CIVector(x: p.number("cyan"), y: p.number("magenta"), z: p.number("yellow"), w: p.number("black")), p.bool("relative", true) ? 1.0 : 0.0]) }
            },
        AdjustmentDefinition(id: "colorBalance", name: String(localized: "Color Balance"), category: color, symbol: "scale.3d",
            params: [.slider("sCR", String(localized: "Shadows Cyan–Red"), -1, 1, 0), .slider("sMG", String(localized: "Shadows Magenta–Green"), -1, 1, 0), .slider("sYB", String(localized: "Shadows Yellow–Blue"), -1, 1, 0),
                     .slider("mCR", String(localized: "Midtones Cyan–Red"), -1, 1, 0), .slider("mMG", String(localized: "Midtones Magenta–Green"), -1, 1, 0), .slider("mYB", String(localized: "Midtones Yellow–Blue"), -1, 1, 0),
                     .slider("hCR", String(localized: "Highlights Cyan–Red"), -1, 1, 0), .slider("hMG", String(localized: "Highlights Magenta–Green"), -1, 1, 0), .slider("hYB", String(localized: "Highlights Yellow–Blue"), -1, 1, 0),
                     .toggle("preserve", String(localized: "Preserve Luminosity"), true)]) { img, p, _ in
                func v(_ a: String, _ b: String, _ c: String) -> CIVector { CIVector(x: p.number(a), y: p.number(b), z: p.number(c), w: 0) }
                return img.inGamma { $0.apply(Kernels.colorBalance, [$0, v("sCR", "sMG", "sYB"), v("mCR", "mMG", "mYB"), v("hCR", "hMG", "hYB"), p.bool("preserve", true) ? 1.0 : 0.0]) }
            },
        AdjustmentDefinition(id: "channelMixer", name: String(localized: "Channel Mixer"), category: color, symbol: "slider.vertical.3",
            params: [.slider("rr", String(localized: "Red ← Red"), -2, 2, 1), .slider("rg", String(localized: "Red ← Green"), -2, 2, 0), .slider("rb", String(localized: "Red ← Blue"), -2, 2, 0),
                     .slider("gr", String(localized: "Green ← Red"), -2, 2, 0), .slider("gg", String(localized: "Green ← Green"), -2, 2, 1), .slider("gb", String(localized: "Green ← Blue"), -2, 2, 0),
                     .slider("br", String(localized: "Blue ← Red"), -2, 2, 0), .slider("bg", String(localized: "Blue ← Green"), -2, 2, 0), .slider("bb", String(localized: "Blue ← Blue"), -2, 2, 1),
                     .slider("rc", String(localized: "Red Constant"), -1, 1, 0), .slider("gc", String(localized: "Green Constant"), -1, 1, 0), .slider("bc", String(localized: "Blue Constant"), -1, 1, 0),
                     .toggle("mono", String(localized: "Monochrome"), false)]) { img, p, _ in
                img.inGamma { $0.apply(Kernels.channelMix, [$0,
                    CIVector(x: p.number("rr", 1), y: p.number("rg"), z: p.number("rb"), w: p.number("rc")),
                    CIVector(x: p.number("gr"), y: p.number("gg", 1), z: p.number("gb"), w: p.number("gc")),
                    CIVector(x: p.number("br"), y: p.number("bg"), z: p.number("bb", 1), w: p.number("bc")), p.bool("mono") ? 1.0 : 0.0]) }
            },
        AdjustmentDefinition(id: "levels", name: String(localized: "Levels"), category: tone, symbol: "chart.bar.xaxis",
            params: [.slider("inBlack", String(localized: "Input Black"), 0, 1, 0), .slider("inWhite", String(localized: "Input White"), 0, 1, 1),
                     .slider("gamma", String(localized: "Midtones (Gamma)"), 0.1, 5, 1), .slider("outBlack", String(localized: "Output Black"), 0, 1, 0),
                     .slider("outWhite", String(localized: "Output White"), 0, 1, 1)]) { img, p, _ in
                img.inGamma { $0.apply(Kernels.levels, [$0, p.number("inBlack"), max(p.number("inWhite", 1), p.number("inBlack") + 0.004), p.number("gamma", 1), p.number("outBlack"), p.number("outWhite", 1)]) }
            },
        AdjustmentDefinition(id: "curves", name: String(localized: "Curves"), category: tone, symbol: "point.topleft.down.to.point.bottomright.curvepath",
            params: [ParamSpec("rgb", String(localized: "RGB"), .curve, .curve(CurvePoint.identity)), ParamSpec("red", String(localized: "Red"), .curve, .curve(CurvePoint.identity)),
                     ParamSpec("green", String(localized: "Green"), .curve, .curve(CurvePoint.identity)), ParamSpec("blue", String(localized: "Blue"), .curve, .curve(CurvePoint.identity))]) { img, p, _ in
                applyCurves(img, master: p.curve("rgb"), r: p.curve("red"), g: p.curve("green"), b: p.curve("blue"))
            },
        AdjustmentDefinition(id: "parametricCurve", name: String(localized: "Parametric Curve"), category: tone, symbol: "waveform.path",
            params: [.slider("highlights", String(localized: "Highlights"), -1, 1, 0), .slider("lights", String(localized: "Lights"), -1, 1, 0),
                     .slider("darks", String(localized: "Darks"), -1, 1, 0), .slider("shadows", String(localized: "Shadows"), -1, 1, 0)]) { img, p, _ in
                let pts = [CurvePoint(0, 0), CurvePoint(0.125, 0.125 + p.number("shadows") * 0.1), CurvePoint(0.375, 0.375 + p.number("darks") * 0.12),
                           CurvePoint(0.625, 0.625 + p.number("lights") * 0.12), CurvePoint(0.875, 0.875 + p.number("highlights") * 0.1), CurvePoint(1, 1)]
                return applyCurves(img, master: pts, r: CurvePoint.identity, g: CurvePoint.identity, b: CurvePoint.identity)
            },
        AdjustmentDefinition(id: "colorWheels", name: String(localized: "Color Wheels"), category: color, symbol: "circle.circle",
            params: [.point("shadowsWheel", String(localized: "Shadows"), .zero), .slider("shadowsLum", String(localized: "Shadows Level"), -1, 1, 0),
                     .point("midsWheel", String(localized: "Midtones"), .zero), .slider("midsLum", String(localized: "Midtones Level"), -1, 1, 0),
                     .point("highsWheel", String(localized: "Highlights"), .zero), .slider("highsLum", String(localized: "Highlights Level"), -1, 1, 0)]) { img, p, _ in
                // Wheels store a point in the unit disk: angle = hue, radius = strength.
                func tint(_ key: String) -> SIMD3<Double> {
                    let pt = p.point(key)
                    let r = min(1, hypot(pt.x, pt.y)), a = atan2(pt.y, pt.x)
                    let c = LColor(hsb: .init(hue: (a / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1), saturation: 1, brightness: 1, alpha: 1))
                    return SIMD3(c.red - 0.5, c.green - 0.5, c.blue - 0.5) * r * 0.4
                }
                let s = tint("shadowsWheel"), m = tint("midsWheel"), h = tint("highsWheel")
                let lift = CIVector(x: s.x + p.number("shadowsLum") * 0.2, y: s.y + p.number("shadowsLum") * 0.2, z: s.z + p.number("shadowsLum") * 0.2, w: 0)
                let gamma = CIVector(x: 1 + m.x + p.number("midsLum") * 0.4, y: 1 + m.y + p.number("midsLum") * 0.4, z: 1 + m.z + p.number("midsLum") * 0.4, w: 1)
                let gain = CIVector(x: 1 + h.x + p.number("highsLum") * 0.4, y: 1 + h.y + p.number("highsLum") * 0.4, z: 1 + h.z + p.number("highsLum") * 0.4, w: 1)
                return img.inGamma { $0.apply(Kernels.liftGammaGain, [$0, lift, gamma, gain]) }
            },
        AdjustmentDefinition(id: "liftGammaGain", name: String(localized: "Lift, Gamma & Gain"), category: color, symbol: "dial.medium",
            params: [.slider("lift", String(localized: "Lift"), -0.5, 0.5, 0), .slider("gamma", String(localized: "Gamma"), 0.2, 3, 1), .slider("gain", String(localized: "Gain"), 0, 3, 1),
                     .color("liftTint", String(localized: "Lift Tint"), LColor(white: 0.5)), .color("gainTint", String(localized: "Gain Tint"), LColor(white: 0.5))]) { img, p, _ in
                let lt = p.color("liftTint", LColor(white: 0.5)), gt = p.color("gainTint", LColor(white: 0.5))
                let l = p.number("lift"), g = p.number("gamma", 1), gn = p.number("gain", 1)
                let lift = CIVector(x: l + (lt.red - 0.5) * 0.3, y: l + (lt.green - 0.5) * 0.3, z: l + (lt.blue - 0.5) * 0.3, w: 0)
                let gain = CIVector(x: gn * (1 + (gt.red - 0.5) * 0.5), y: gn * (1 + (gt.green - 0.5) * 0.5), z: gn * (1 + (gt.blue - 0.5) * 0.5), w: 1)
                return img.inGamma { $0.apply(Kernels.liftGammaGain, [$0, lift, CIVector(x: g, y: g, z: g, w: 1), gain]) }
            },
        AdjustmentDefinition(id: "clarity", name: String(localized: "Clarity"), category: detail, symbol: "circle.dashed",
            params: [.slider("amount", String(localized: "Clarity"), -1, 1, 0.3)]) { img, p, ctx in
                let a = p.number("amount")
                if a >= 0 { return img.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": ctx.px(40), "inputIntensity": a * 0.8]) }
                let blurred = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": ctx.px(12)]).cropped(to: img.extent)
                return img.mixed(with: blurred, mask: CIImage(color: .white).cropped(to: img.extent), amount: -a * 0.6)
            },
        AdjustmentDefinition(id: "texture", name: String(localized: "Texture"), category: detail, symbol: "square.grid.3x3.topleft.filled",
            params: [.slider("amount", String(localized: "Texture"), -1, 1, 0.3)]) { img, p, ctx in
                let a = p.number("amount")
                if a >= 0 { return img.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": ctx.px(3), "inputIntensity": a * 1.2]) }
                return img.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": -a * 0.06, "inputSharpness": 0.2])
            },
        AdjustmentDefinition(id: "definition", name: String(localized: "Definition"), category: detail, symbol: "circle.hexagongrid",
            params: [.slider("amount", String(localized: "Definition"), 0, 1, 0.3)]) { img, p, ctx in
                img.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": ctx.px(14), "inputIntensity": p.number("amount") * 0.9])
            },
        AdjustmentDefinition(id: "dehaze", name: String(localized: "Dehaze"), category: detail, symbol: "sun.haze",
            params: [.slider("amount", String(localized: "Dehaze"), 0, 1, 0.4)]) { img, p, ctx in
                img.inGamma { g in
                    let dark = g.apply(Kernels.minChannel, [g]).clampedToExtent()
                        .applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": max(1, ctx.px(12))])
                        .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": max(1, ctx.px(20))]).cropped(to: g.extent)
                    return g.apply(Kernels.dehaze, [g, dark, p.number("amount"), CIVector(x: 0.95, y: 0.95, z: 0.95, w: 1)])
                }
            },
        AdjustmentDefinition(id: "sharpen", name: String(localized: "Sharpen"), category: detail, symbol: "triangle",
            params: [.slider("amount", String(localized: "Amount"), 0, 3, 0.6), .slider("radius", String(localized: "Radius"), 0.3, 10, 1.5, spatial: true, unit: "px")]) { img, p, ctx in
                img.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": max(0.3, ctx.px(p.number("radius", 1.5))), "inputIntensity": p.number("amount", 0.6)])
            },
        AdjustmentDefinition(id: "grain", name: String(localized: "Grain"), category: creative, symbol: "circle.grid.cross",
            params: [.slider("amount", String(localized: "Amount"), 0, 1, 0.25), .slider("size", String(localized: "Size"), 0.5, 6, 1.2, spatial: true, unit: "px"),
                     .slider("seed", String(localized: "Seed"), 0, 1000, 7)]) { img, p, ctx in
                let s = max(0.25, ctx.px(p.number("size", 1.2)))
                let seed = p.number("seed", 7)
                guard let tex = NoiseTexture.shared.image else { return img }
                let noise = CIImage(cgImage: tex).clampedToExtent()
                    .transformed(by: CGAffineTransform(translationX: CGFloat(seed * 37.1), y: CGFloat(seed * 11.3)).scaledBy(x: CGFloat(s), y: CGFloat(s)))
                    .applyingFilter("CIColorControls", parameters: ["inputSaturation": 0, "inputContrast": 1])
                    .cropped(to: img.extent)
                let amt = p.number("amount", 0.25)
                return img.inGamma { g in
                    let grain = noise.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: amt)])
                    return grain.blended(onto: g, mode: .overlay, opacity: 1, space: .linear).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": g])
                }
            },
        AdjustmentDefinition(id: "fade", name: String(localized: "Fade"), category: creative, symbol: "circle.bottomhalf.filled",
            params: [.slider("amount", String(localized: "Fade"), 0, 1, 0.3)]) { img, p, _ in
                img.inGamma { $0.apply(Kernels.fade, [$0, p.number("amount")]) }
            },
        AdjustmentDefinition(id: "vignette", name: String(localized: "Vignette"), category: creative, symbol: "circle.dotted",
            params: [.slider("intensity", String(localized: "Intensity"), -1, 1, 0.5), .slider("radius", String(localized: "Size"), 0.1, 2, 0.8),
                     .slider("falloff", String(localized: "Softness"), 0, 1, 0.5), .point("center", String(localized: "Center"), CGPoint(x: 0.5, y: 0.5))]) { img, p, ctx in
                let c = ctx.point(p.point("center", CGPoint(x: 0.5, y: 0.5)))
                let r = max(ctx.canvasRect.width, ctx.canvasRect.height) * 0.5 * p.number("radius", 0.8)
                let v = img.applyingFilter("CIVignetteEffect", parameters: ["inputCenter": CIVector(cgPoint: c), "inputRadius": r,
                                                                            "inputIntensity": p.number("intensity", 0.5), "inputFalloff": p.number("falloff", 0.5)])
                return v
            },
        AdjustmentDefinition(id: "monochrome", name: String(localized: "Black & White"), category: creative, symbol: "circle.lefthalf.striped.horizontal",
            params: [.slider("red", String(localized: "Red"), -2, 3, 0.4), .slider("green", String(localized: "Green"), -2, 3, 0.4), .slider("blue", String(localized: "Blue"), -2, 3, 0.2),
                     .color("tint", String(localized: "Tint"), LColor(white: 1)), .slider("tintAmount", String(localized: "Tint Amount"), 0, 1, 0)]) { img, p, _ in
                let r = p.number("red", 0.4), g = p.number("green", 0.4), b = p.number("blue", 0.2)
                var o = img.inGamma { $0.apply(Kernels.channelMix, [$0, CIVector(x: r, y: g, z: b, w: 0), CIVector(x: r, y: g, z: b, w: 0), CIVector(x: r, y: g, z: b, w: 0), 1.0]) }
                if p.number("tintAmount") > 0.001 {
                    o = o.applyingFilter("CIColorMonochrome", parameters: ["inputColor": p.color("tint", .white).ciColor, "inputIntensity": p.number("tintAmount")])
                }
                return o
            },
        AdjustmentDefinition(id: "invert", name: String(localized: "Invert"), category: creative, symbol: "circle.righthalf.filled.inverse",
            params: []) { img, _, _ in img.inGamma { $0.applyingFilter("CIColorInvert") } },
        AdjustmentDefinition(id: "threshold", name: String(localized: "Threshold"), category: creative, symbol: "square.lefthalf.filled",
            params: [.slider("level", String(localized: "Level"), 0, 1, 0.5)]) { img, p, _ in
                img.inGamma { $0.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": p.number("level", 0.5)]) }
            },
        AdjustmentDefinition(id: "replaceColor", name: String(localized: "Replace Color"), category: color, symbol: "arrow.triangle.swap",
            params: [.color("target", String(localized: "Color"), LColor(red: 0.9, green: 0.2, blue: 0.2)), .slider("tolerance", String(localized: "Tolerance"), 0.02, 1, 0.25),
                     .slider("hue", String(localized: "Hue Shift"), -180, 180, 60, unit: "°"), .slider("saturation", String(localized: "Saturation"), -1, 1, 0),
                     .slider("lightness", String(localized: "Lightness"), -1, 1, 0)]) { img, p, _ in
                let t = p.color("target")
                return img.inGamma { $0.apply(Kernels.replaceColor, [$0, CIVector(x: t.red, y: t.green, z: t.blue, w: 1), p.number("tolerance", 0.25), p.number("hue", 60) / 360, p.number("saturation"), p.number("lightness")]) }
            },
        AdjustmentDefinition(id: "removeColor", name: String(localized: "Remove Color"), category: color, symbol: "drop.degreesign.slash",
            params: [.color("target", String(localized: "Color"), .white), .slider("tolerance", String(localized: "Tolerance"), 0, 1, 0.1),
                     .slider("softness", String(localized: "Softness"), 0, 1, 0.1)]) { img, p, _ in
                let t = p.color("target", .white)
                return img.inGamma { $0.apply(Kernels.removeColor, [$0, CIVector(x: t.red, y: t.green, z: t.blue, w: 1), p.number("tolerance", 0.1), p.number("softness", 0.1)]) }
            },
        AdjustmentDefinition(id: "lut", name: String(localized: "Color LUT"), category: creative, symbol: "cube",
            params: [ParamSpec("cube", String(localized: "LUT File"), .lutData, .data(Data())), .slider("intensity", String(localized: "Intensity"), 0, 1, 1)]) { img, p, _ in
                guard let d = p.data("cube"), !d.isEmpty, let text = String(data: d, encoding: .utf8), let lut = try? CubeLUT.parse(text) else { return img }
                let applied = img.inGamma { lut.apply(to: $0) }
                let k = p.number("intensity", 1)
                return k >= 0.999 ? applied : img.mixed(with: applied, mask: CIImage(color: .white).cropped(to: img.extent), amount: k)
            },
        AdjustmentDefinition(id: "saturation", name: String(localized: "Saturation"), category: color, symbol: "drop.halffull",
            params: [.slider("amount", String(localized: "Saturation"), -1, 1, 0.2)]) { img, p, _ in
                img.applyingFilter("CIColorControls", parameters: ["inputSaturation": 1 + p.number("amount", 0.2), "inputBrightness": 0, "inputContrast": 1])
            },
    ]

    static let byID: [String: AdjustmentDefinition] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// Applies master + per-channel curves using a 1D color-curve lookup in sRGB space.
    static func applyCurves(_ img: CIImage, master: [CurvePoint], r: [CurvePoint], g: [CurvePoint], b: [CurvePoint]) -> CIImage {
        let n = 256
        let m = MonotoneCurve(points: master).lut(count: n)
        let cr = MonotoneCurve(points: r), cg = MonotoneCurve(points: g), cb = MonotoneCurve(points: b)
        var table = [Float](repeating: 0, count: n * 3)
        for i in 0..<n {
            let v = Double(m[i])
            table[i * 3] = Float(min(max(cr.value(at: v), 0), 1))
            table[i * 3 + 1] = Float(min(max(cg.value(at: v), 0), 1))
            table[i * 3 + 2] = Float(min(max(cb.value(at: v), 0), 1))
        }
        let data = table.withUnsafeBufferPointer { Data(buffer: $0) }
        return img.applyingFilter("CIColorCurves", parameters: [
            "inputCurvesData": data, "inputCurvesDomain": CIVector(x: 0, y: 1),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB) as Any])
    }
}

extension CIImage {
    /// Builds a weight map in gamma space using a kernel closure.
    func inGammaWeight(_ make: (CIImage) -> CIImage?) -> CIImage? {
        make(applyingFilter("CILinearToSRGBToneCurve"))
    }
}

/// A tileable 256×256 noise texture generated once (deterministic).
final class NoiseTexture: Sendable {
    static let shared = NoiseTexture()
    let image: CGImage?

    private init() {
        var buf = PixelBuffer(width: 256, height: 256, layout: .rgba8)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        buf.withMutableBytes { p in
            let b = p.assumingMemoryBound(to: UInt8.self)
            for i in 0..<(256 * 256) {
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                let v = UInt8(truncatingIfNeeded: state >> 24)
                b[i * 4] = v; b[i * 4 + 1] = v; b[i * 4 + 2] = v; b[i * 4 + 3] = 255
            }
        }
        image = buf.makeCGImage(colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
    }
}
