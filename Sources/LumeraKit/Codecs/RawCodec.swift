import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Synchronization

/// Camera RAW development through the system RAW pipeline (`CIRAWFilter`). Lumera never
/// claims a fixed camera count; `supportedCameraCount` reports the installed system's list.
public enum RawCodec {
    public static func isRaw(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        if t.conforms(to: .rawImage) { return true }
        return ["dng", "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq", "erf", "mrw", "dcr", "kdc", "mos", "raw", "rwl"].contains(url.pathExtension.lowercased())
    }

    /// Number of camera models the installed RAW decoder supports.
    public static var supportedCameraCount: Int { CIRAWFilter.supportedCameraModels.count }

    /// Opens a RAW file and returns (natural size, camera metadata).
    public static func probe(url: URL) throws -> (CGSize, CameraMetadata) {
        guard let f = CIRAWFilter(imageURL: url) else {
            throw LumeraError.featureUnavailable(feature: String(localized: "RAW decoding"), reason: String(localized: "This camera or RAW variant isn’t supported by the RAW decoder installed on this Mac."))
        }
        let size = f.nativeSize
        var meta = CameraMetadata()
        // Manual lenses can report 0/0, which can't be saved in a document.
        func finite(_ v: Double) -> Double? { v.isFinite ? v : nil }
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            let tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            let exif = p[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            meta.make = tiff[kCGImagePropertyTIFFMake as String] as? String
            meta.model = tiff[kCGImagePropertyTIFFModel as String] as? String
            meta.lens = exif[kCGImagePropertyExifLensModel as String] as? String
            meta.iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Double])?.first.flatMap(finite)
            meta.exposureTime = (exif[kCGImagePropertyExifExposureTime as String] as? Double).flatMap(finite)
            meta.fNumber = (exif[kCGImagePropertyExifFNumber as String] as? Double).flatMap(finite)
            meta.focalLength = (exif[kCGImagePropertyExifFocalLength as String] as? Double).flatMap(finite)
        }
        return (size, meta)
    }

    /// Capabilities reported by the decoder for a specific file.
    public struct Capabilities: Sendable {
        public var lensCorrection, highlightRecovery, luminanceNR, colorNR, sharpness, contrast, detail, moire, localToneMap: Bool
    }

    public static func capabilities(url: URL) -> Capabilities? {
        guard let f = CIRAWFilter(imageURL: url) else { return nil }
        return Capabilities(lensCorrection: f.isLensCorrectionSupported, highlightRecovery: f.isHighlightRecoverySupported,
                            luminanceNR: f.isLuminanceNoiseReductionSupported, colorNR: f.isColorNoiseReductionSupported,
                            sharpness: f.isSharpnessSupported, contrast: f.isContrastSupported, detail: f.isDetailSupported,
                            moire: f.isMoireReductionSupported, localToneMap: f.isLocalToneMapSupported)
    }

    /// Developed images cached by (asset, settings, scale). CIImage is immutable and thread-safe.
    private static let cache = Mutex<[String: CIImage]>([:])

    /// Forgets developed images of an asset whose file was replaced or closed.
    static func invalidate(_ id: AssetID) { cache.withLock { c in for k in c.keys where k.hasPrefix("\(id):") { c[k] = nil } } }

    /// Develops a RAW asset with settings into a y-down CIImage in layer-local pixels.
    public static func develop(url: URL, assetID: AssetID, settings s: RawSettings, draftScale: Double) -> CIImage? {
        var h = Hasher(); h.combine(s); h.combine(draftScale)
        let key = "\(assetID):\(h.finalize())"
        if let c = cache.withLock({ $0[key] }) { return c }
        let signpost = LumeraTrace.signposter.beginInterval("RawDevelop")
        defer { LumeraTrace.signposter.endInterval("RawDevelop", signpost) }
        guard let f = CIRAWFilter(imageURL: url) else { return nil }
        let native = f.nativeSize
        // Amounts are offsets from the decoder's per-camera defaults, so "0" means "as the
        // camera profile intends".
        f.exposure = Float(s.exposure)
        if let t = s.temperature { f.neutralTemperature = Float(t) }
        if let t = s.tint { f.neutralTint = Float(t) }
        if f.isContrastSupported { f.contrastAmount = max(0, f.contrastAmount + Float(s.contrast)) }
        f.boostAmount = Float(min(max(s.boostAmount, 0), 1))
        f.boostShadowAmount = max(0, f.boostShadowAmount + Float(s.shadowBoost))
        if f.isHighlightRecoverySupported { f.isHighlightRecoveryEnabled = s.highlightRecovery }
        if f.isLocalToneMapSupported { f.localToneMapAmount = max(0, f.localToneMapAmount + Float(s.localToneMap)) }
        if f.isLuminanceNoiseReductionSupported { f.luminanceNoiseReductionAmount = max(0, f.luminanceNoiseReductionAmount + Float(s.luminanceNoiseReduction)) }
        if f.isColorNoiseReductionSupported { f.colorNoiseReductionAmount = max(0, f.colorNoiseReductionAmount + Float(s.colorNoiseReduction)) }
        if f.isSharpnessSupported { f.sharpnessAmount = max(0, f.sharpnessAmount + Float(s.sharpness)) }
        if f.isDetailSupported { f.detailAmount = max(0, f.detailAmount + Float(s.detail)) }
        if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = s.lensCorrection }
        if f.isMoireReductionSupported { f.moireReductionAmount = max(0, f.moireReductionAmount + Float(s.moireReduction)) }
        if draftScale < 0.99 { f.scaleFactor = Float(max(0.1, draftScale)); f.isDraftModeEnabled = true }
        guard var out = f.outputImage else { return nil }
        // Normalize to native pixel size (draft renders are scaled back up) and y-down space.
        let ext = out.extent
        out = out.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
        if ext.width > 0, abs(ext.width - native.width) > 1 {
            out = out.transformed(by: CGAffineTransform(scaleX: native.width / ext.width, y: native.height / ext.height))
        }
        out = out.yDown(height: native.height)
        cache.withLock { c in
            if c.count > 12 { c.removeAll() }
            c[key] = out
        }
        return out
    }
}
