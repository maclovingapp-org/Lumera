import Foundation
import CoreImage

/// Loads Lumera's compiled Core Image kernels from the framework's metallib.
public enum Kernels {
    private final class BundleToken {}

    /// Kernels compiled once from the bundled Core Image Metal source. Compiling at runtime
    /// (`CIKernel.kernels(withMetalString:)`, macOS 12+) avoids requiring the separate Metal
    /// toolchain at build time; `warmUp()` triggers compilation off the main thread at launch.
    static let compiled: [String: CIKernel] = {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: "LumeraKernels", withExtension: "cimetal"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            LumeraTrace.render.error("LumeraKernels.cimetal not found in LumeraKit bundle")
            return [:]
        }
        do {
            let kernels = try LumeraTrace.interval("CompileKernels") { try CIKernel.kernels(withMetalString: source) }
            var out: [String: CIKernel] = [:]
            for k in kernels { out[k.name] = k }
            return out
        } catch {
            LumeraTrace.render.error("Kernel compilation failed: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }()

    /// Compiles kernels ahead of first use.
    public static func warmUp() { _ = compiled.count }
    /// Number of kernels that compiled from the bundled source (used by the launch smoke test).
    public static var compiledCount: Int { compiled.count }

    static func color(_ name: String) -> CIColorKernel? { compiled[name] as? CIColorKernel }
    static func general(_ name: String) -> CIKernel? { compiled[name] }

    static let blend = color("lumeraBlend")
    static let applyMask = color("lumeraApplyMask")
    static let mixByMask = color("lumeraMixByMask")
    static let clipTo = color("lumeraClipTo")
    static let luminosityWeight = color("lumeraLuminosityWeight")
    static let colorRangeWeight = color("lumeraColorRangeWeight")
    static let gradient = general("lumeraGradient")
    static let displace = general("lumeraDisplace")
    static let levels = color("lumeraLevels")
    static let liftGammaGain = color("lumeraLiftGammaGain")
    static let colorBalance = color("lumeraColorBalance")
    static let selectiveColor = color("lumeraSelectiveColor")
    static let vibrance = color("lumeraVibrance")
    static let replaceColor = color("lumeraReplaceColor")
    static let removeColor = color("lumeraRemoveColor")
    static let gamutWarning = color("lumeraGamutWarning")
    static let dither = color("lumeraDither")
    static let channelMix = color("lumeraChannelMix")
    static let fade = color("lumeraFade")
    static let tone = color("lumeraTone")
    static let checkerboard = color("lumeraCheckerboard")
    static let dehaze = color("lumeraDehaze")
    static let minChannel = color("lumeraMinChannel")
    static let bilateral = general("lumeraBilateral")
    static let highPass = color("lumeraHighPass")
    static let chromaKey = color("lumeraChromaKey")
    static let starField = color("lumeraStarField")

    /// True when every kernel compiled (checked by tests and diagnostics).
    public static var allLoaded: Bool {
        [blend, applyMask, mixByMask, clipTo, luminosityWeight, colorRangeWeight, levels, liftGammaGain, colorBalance, selectiveColor,
         vibrance, replaceColor, removeColor, gamutWarning, dither, channelMix, fade, tone, checkerboard, dehaze, minChannel].allSatisfy { $0 != nil }
            && gradient != nil && displace != nil && bilateral != nil && highPass != nil && chromaKey != nil && starField != nil
    }
}

extension CIImage {
    /// Flips a top-left-origin bitmap image (CGImage/provider) into Lumera's y-down canvas space.
    public func yDown(height h: CGFloat) -> CIImage {
        transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h))
    }

    /// Applies a color kernel with an explicit extent.
    func apply(_ k: CIColorKernel?, extent: CGRect? = nil, _ args: [Any]) -> CIImage {
        guard let k else { return self }
        return k.apply(extent: extent ?? self.extent, arguments: args) ?? self
    }

    /// Scales alpha (and therefore premultiplied color) by `opacity`. CIColorMatrix works on
    /// unpremultiplied color, so only the alpha row is scaled; scaling RGB too would apply the
    /// opacity twice.
    public func withOpacity(_ opacity: Double) -> CIImage {
        if opacity >= 0.9999 { return self }
        return applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, opacity))])
    }

    /// Composites `self` (source) onto `backdrop` with a Lumera blend mode.
    public func blended(onto backdrop: CIImage, mode: BlendMode, opacity: Double, space: BlendingSpace) -> CIImage {
        // Normal in linear space is plain source-over; in perceptual space it goes through the
        // blend kernel so opacity and soft edges mix in gamma space like every other mode.
        if (mode == .normal || mode == .passThrough) && space == .linear {
            return withOpacity(opacity).composited(over: backdrop)
        }
        guard let k = Kernels.blend else { return withOpacity(opacity).composited(over: backdrop) }
        let ext = extent.union(backdrop.extent)
        if space == .perceptual {
            let s = applyingFilter("CILinearToSRGBToneCurve")
            let b = backdrop.applyingFilter("CILinearToSRGBToneCurve")
            let out = k.apply(extent: ext, arguments: [b, s, Double(mode.kernelIndex), opacity]) ?? backdrop
            return out.applyingFilter("CISRGBToneCurveToLinear")
        }
        return k.apply(extent: ext, arguments: [backdrop, self, Double(mode.kernelIndex), opacity]) ?? backdrop
    }

    /// Multiplies this image by a gray mask.
    public func masked(by mask: CIImage, density: Double = 1, inverted: Bool = false) -> CIImage {
        guard let k = Kernels.applyMask else { return applyingFilter("CIBlendWithMask", parameters: ["inputMaskImage": mask, "inputBackgroundImage": CIImage.empty()]) }
        return k.apply(extent: extent, arguments: [self, mask, density, inverted ? 1.0 : 0.0]) ?? self
    }

    /// Mixes toward `other` by mask × amount.
    public func mixed(with other: CIImage, mask: CIImage, amount: Double) -> CIImage {
        guard let k = Kernels.mixByMask else { return other }
        return k.apply(extent: extent.union(other.extent), arguments: [self, other, mask, amount]) ?? other
    }
}

extension Kernels {
    /// Paints pixels of `original` gray where `converted` falls outside 0…1 (gamut warning).
    public static func gamutWarning(original: CIImage, converted: CIImage, warn: LColor = LColor(white: 0.5)) -> CIImage {
        guard let k = gamutWarning else { return original }
        return k.apply(extent: original.extent, arguments: [converted, original, CIVector(x: warn.red, y: warn.green, z: warn.blue, w: 1)]) ?? original
    }
}
