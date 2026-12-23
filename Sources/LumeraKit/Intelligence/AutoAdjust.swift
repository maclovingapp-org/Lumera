import Foundation
import CoreImage
import CoreGraphics
import simd

/// Image statistics computed on a downsampled copy (never on the full image synchronously).
public struct ImageStatistics: Sendable {
    public var meanLinearLuminance: Double
    public var logAverageLuminance: Double
    public var channelMeans: SIMD3<Double>      // gamma space
    public var channelStd: SIMD3<Double>
    public var neutralEstimate: SIMD3<Double>   // gamma space average of near-neutral bright pixels
    public var lowPercentile: Double            // luminance 0.5%
    public var highPercentile: Double           // luminance 99.5%
    public var histogram: [Int]                 // 256-bin luminance
    public var noiseEstimate: Double

    /// Computes statistics from a canvas-space buffer, sampling at most ~250k pixels.
    public static func compute(_ buf: PixelBuffer) -> ImageStatistics {
        let step = max(1, Int(sqrt(Double(buf.width * buf.height) / 250_000)))
        var n = 0.0, sum = SIMD3<Double>.zero, sq = SIMD3<Double>.zero, lumSum = 0.0, logSum = 0.0
        var neutral = SIMD3<Double>.zero, neutralN = 0.0
        var hist = [Int](repeating: 0, count: 256)
        var noise = 0.0, noiseN = 0.0
        for y in stride(from: 0, to: buf.height, by: step) {
            for x in stride(from: 0, to: buf.width, by: step) {
                let p = buf.pixel(x: x, y: y)
                guard p.w > 0.5 else { continue }
                let c = SIMD3(Double(p.x), Double(p.y), Double(p.z)) / Double(p.w)
                n += 1; sum += c; sq += c * c
                let lin = 0.2126 * ColorMath.srgbToLinear(c.x) + 0.7152 * ColorMath.srgbToLinear(c.y) + 0.0722 * ColorMath.srgbToLinear(c.z)
                lumSum += lin; logSum += log(max(lin, 1e-4))
                let l = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
                hist[min(255, max(0, Int(l * 255)))] += 1
                let mx = max(c.x, c.y, c.z), mn = min(c.x, c.y, c.z)
                if mx - mn < 0.15 && l > 0.35 && l < 0.97 { neutral += c; neutralN += 1 }
                if x + 1 < buf.width {
                    let q = buf.pixel(x: x + 1, y: y)
                    if q.w > 0.5 { let d = Double(abs(p.x / p.w - q.x / q.w)); if d < 0.08 { noise += d; noiseN += 1 } }
                }
            }
        }
        n = max(n, 1)
        let mean = sum / n
        let variance = simd_max(sq / n - mean * mean, SIMD3(repeating: 0))
        func percentile(_ f: Double) -> Double {
            let total = hist.reduce(0, +)
            var acc = 0
            for (i, c) in hist.enumerated() { acc += c; if Double(acc) >= Double(total) * f { return Double(i) / 255 } }
            return 1
        }
        return ImageStatistics(meanLinearLuminance: lumSum / n, logAverageLuminance: exp(logSum / n), channelMeans: mean, channelStd: variance.squareRoot(),
                               neutralEstimate: neutralN > 20 ? neutral / neutralN : mean, lowPercentile: percentile(0.005), highPercentile: percentile(0.995),
                               histogram: hist, noiseEstimate: noiseN > 0 ? noise / noiseN : 0)
    }
}

/// Automatic, explainable corrections. Each returns ordinary nondestructive adjustments
/// that users can inspect and tweak.
public enum AutoAdjust {
    /// Core Image's auto-enhancement analysis mapped to Lumera adjustments.
    public static func enhance(_ image: CIImage) -> [AdjustmentInstance] {
        let filters = image.autoAdjustmentFilters(options: [.redEye: false, .enhance: true, .level: false])
        var out: [AdjustmentInstance] = []
        for f in filters {
            switch f.name {
            case "CIVibrance":
                if var a = AdjustmentRegistry.makeInstance("vibrance") { a.params.set("amount", min(1, max(-1, (f.value(forKey: "inputAmount") as? Double) ?? 0.2))); out.append(a) }
            case "CIHighlightShadowAdjust":
                if var a = AdjustmentRegistry.makeInstance("highlightsShadows") {
                    let h = (f.value(forKey: "inputHighlightAmount") as? Double) ?? 1
                    let s = (f.value(forKey: "inputShadowAmount") as? Double) ?? 0
                    a.params.set("highlights", -(1 - h)); a.params.set("shadows", s); out.append(a)
                }
            case "CIToneCurve":
                if var a = AdjustmentRegistry.makeInstance("curves") {
                    let pts = (0...4).compactMap { i -> CurvePoint? in (f.value(forKey: "inputPoint\(i)") as? CIVector).map { CurvePoint(Double($0.x), Double($0.y)) } }
                    if pts.count == 5 { a.params["rgb"] = .curve(pts); out.append(a) }
                }
            case "CITemperatureAndTint":
                if var a = AdjustmentRegistry.makeInstance("whiteBalance"),
                   let target = f.value(forKey: "inputTargetNeutral") as? CIVector, let neutral = f.value(forKey: "inputNeutral") as? CIVector {
                    // Express the correction relative to D65.
                    a.params.set("temperature", min(12000, max(2000, 6500 + (Double(target.x) - Double(neutral.x)))))
                    a.params.set("tint", Double(target.y) - Double(neutral.y))
                    out.append(a)
                }
            case "CIFaceBalance":
                if var a = AdjustmentRegistry.makeInstance("vibrance") { a.params.set("amount", 0.1); out.append(a) }
            default:
                continue
            }
        }
        if out.isEmpty, var a = AdjustmentRegistry.makeInstance("vibrance") { a.params.set("amount", 0.15); out.append(a) }
        return out
    }

    /// Neutral balance: per-channel gains that map `neutral` (gamma space) to gray.
    public static func whiteBalance(neutral: SIMD3<Double>) -> AdjustmentInstance? {
        let g = (neutral.x + neutral.y + neutral.z) / 3
        guard neutral.x > 0.02, neutral.y > 0.02, neutral.z > 0.02, var a = AdjustmentRegistry.makeInstance("channelMixer") else { return nil }
        a.params.set("rr", min(2, g / neutral.x)); a.params.set("gg", min(2, g / neutral.y)); a.params.set("bb", min(2, g / neutral.z))
        return a
    }

    public static func autoWhiteBalance(_ s: ImageStatistics) -> AdjustmentInstance? { whiteBalance(neutral: s.neutralEstimate) }

    /// Exposure so the log-average luminance lands at 18% gray.
    public static func autoExposure(_ s: ImageStatistics) -> AdjustmentInstance? {
        guard var a = AdjustmentRegistry.makeInstance("exposure") else { return nil }
        let ev = log2(0.18 / max(s.logAverageLuminance, 1e-4))
        a.params.set("ev", min(3, max(-3, ev)))
        return a
    }

    /// Levels that stretch the 0.5–99.5% luminance range to full scale.
    public static func autoLevels(_ s: ImageStatistics) -> AdjustmentInstance? {
        guard var a = AdjustmentRegistry.makeInstance("levels") else { return nil }
        a.params.set("inBlack", min(0.4, s.lowPercentile))
        a.params.set("inWhite", max(0.6, s.highPercentile))
        return a
    }

    /// Transfers the reference image's per-channel mean/contrast to the target (Reinhard-style).
    public static func colorMatch(target t: ImageStatistics, reference r: ImageStatistics) -> AdjustmentInstance? {
        guard var a = AdjustmentRegistry.makeInstance("channelMixer") else { return nil }
        func gain(_ i: Int) -> Double { min(2, max(0.3, r.channelStd[i] / max(t.channelStd[i], 1e-3))) }
        let gr = gain(0), gg = gain(1), gb = gain(2)
        a.params.set("rr", gr); a.params.set("gg", gg); a.params.set("bb", gb)
        a.params.set("rc", max(-1, min(1, r.channelMeans.x - t.channelMeans.x * gr)))
        a.params.set("gc", max(-1, min(1, r.channelMeans.y - t.channelMeans.y * gg)))
        a.params.set("bc", max(-1, min(1, r.channelMeans.z - t.channelMeans.z * gb)))
        return a
    }

    /// Estimated denoise effect parameters from the measured noise level.
    public static func denoiseEffect(_ s: ImageStatistics) -> EffectInstance? {
        guard var e = EffectRegistry.makeInstance("noiseReduction") else { return nil }
        e.params.set("level", min(0.1, max(0.005, s.noiseEstimate * 1.5)))
        e.params.set("sharpness", 0.4)
        return e
    }
}
