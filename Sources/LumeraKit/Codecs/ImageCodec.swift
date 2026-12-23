import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreImage

/// A decoded raster image with its provenance.
public struct DecodedImage: @unchecked Sendable {
    // @unchecked: CGImage is immutable; the dictionary contains only property-list values.
    public var image: CGImage
    public var profile: ColorProfile
    public var metadata: [String: Any]
    public var frameCount: Int
    public var typeIdentifier: String
    public var dpi: Double
    public var bitsPerComponent: Int
}

/// Raster import/export through ImageIO. Supported types are queried from the running
/// system, so the capability matrix reflects what this Mac can actually read and write.
public enum ImageCodec {
    /// Uniform type identifiers ImageIO can decode on this system.
    public static var readableTypes: [String] { (CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [] }
    /// Uniform type identifiers ImageIO can encode on this system.
    public static var writableTypes: [String] { (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [] }

    public static func canRead(_ type: UTType) -> Bool { readableTypes.contains(type.identifier) }
    public static func canWrite(_ type: UTType) -> Bool { writableTypes.contains(type.identifier) }

    /// Decodes an image file (frame `index`), refusing hostile dimensions.
    public static func decode(url: URL, frame index: Int = 0, maxPixels: Int = 40_000 * 40_000) throws -> DecodedImage {
        try LumeraTrace.interval("Decode") {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                throw LumeraError.decodeFailed(detail: String(localized: "The file could not be opened as an image."))
            }
            return try decode(source: src, frame: index, maxPixels: maxPixels)
        }
    }

    public static func decode(data: Data, frame index: Int = 0, maxPixels: Int = 40_000 * 40_000) throws -> DecodedImage {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw LumeraError.decodeFailed(detail: String(localized: "The data is not a recognized image."))
        }
        return try decode(source: src, frame: index, maxPixels: maxPixels)
    }

    static func decode(source src: CGImageSource, frame index: Int, maxPixels: Int) throws -> DecodedImage {
        let status = CGImageSourceGetStatus(src)
        guard status == .statusComplete || status == .statusIncomplete else {
            throw LumeraError.decodeFailed(detail: String(localized: "The image data is damaged or truncated."))
        }
        let count = CGImageSourceGetCount(src)
        guard count > 0, index < count else { throw LumeraError.decodeFailed(detail: String(localized: "The file contains no images.")) }
        let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [String: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        if w > 0, h > 0, w * h > maxPixels || w > 100_000 || h > 100_000 {
            throw LumeraError.dimensionsTooLarge(width: w, height: h, limit: RenderDevice.shared.maxCanvasDimension)
        }
        // Apply EXIF orientation by using the thumbnail API at full size when needed.
        let orientation = props[kCGImagePropertyOrientation as String] as? UInt32 ?? 1
        var image: CGImage?
        if orientation != 1, w > 0, h > 0 {
            image = CGImageSourceCreateThumbnailAtIndex(src, index, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                      kCGImageSourceThumbnailMaxPixelSize: max(w, h), kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        if image == nil { image = CGImageSourceCreateImageAtIndex(src, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
        guard let img = image else { throw LumeraError.decodeFailed(detail: String(localized: "The image data is damaged or truncated.")) }
        let dpi = props[kCGImagePropertyDPIWidth as String] as? Double ?? 72
        let type = CGImageSourceGetType(src) as String? ?? UTType.image.identifier
        return DecodedImage(image: img, profile: ColorProfile.from(colorSpace: img.colorSpace), metadata: props, frameCount: count,
                            typeIdentifier: type, dpi: dpi > 0 && dpi < 10_000 ? dpi : 72, bitsPerComponent: img.bitsPerComponent)
    }

    // MARK: Export

    public struct EncodeOptions: Sendable {
        public var type: UTType
        /// 0…1 lossy quality (JPEG, HEIC, WebP, AVIF, JPEG 2000).
        public var quality: Double
        public var includeMetadata: Bool
        public var metadata: [String: String]
        public var dpi: Double
        public var progressive: Bool
        public var lossless: Bool

        public init(type: UTType, quality: Double = 0.9, includeMetadata: Bool = true, metadata: [String: String] = [:], dpi: Double = 72, progressive: Bool = false, lossless: Bool = false) {
            self.type = type; self.quality = quality; self.includeMetadata = includeMetadata; self.metadata = metadata; self.dpi = dpi; self.progressive = progressive; self.lossless = lossless
        }
    }

    /// Encodes one or more frames. Returns the encoded bytes.
    public static func encode(_ frames: [CGImage], options o: EncodeOptions, frameDelay: Double = 0.1) throws -> Data {
        guard canWrite(o.type) else { throw LumeraError.unsupportedFormat(typeIdentifier: o.type.identifier) }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, o.type.identifier as CFString, frames.count, nil) else {
            throw LumeraError.encodeFailed(format: o.type.preferredFilenameExtension ?? o.type.identifier, detail: "")
        }
        var quality = o.lossless ? 1.0 : o.quality
        // The system AVIF encoder has no lossless mode and rejects a quality of exactly 1.0.
        if o.type.identifier == "public.avif" { quality = min(quality, 0.99) }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality,
                                      kCGImagePropertyDPIWidth: o.dpi, kCGImagePropertyDPIHeight: o.dpi]
        if o.type == .jpeg && o.progressive { props[kCGImagePropertyJFIFDictionary] = [kCGImagePropertyJFIFIsProgressive: true] }
        if o.includeMetadata {
            var tiff: [CFString: Any] = [kCGImagePropertyTIFFSoftware: "Lumera"]
            var iptc: [CFString: Any] = [:]
            if let a = o.metadata["author"] { tiff[kCGImagePropertyTIFFArtist] = a; iptc[kCGImagePropertyIPTCByline] = [a] }
            if let c = o.metadata["copyright"] { tiff[kCGImagePropertyTIFFCopyright] = c; iptc[kCGImagePropertyIPTCCopyrightNotice] = c }
            if let t = o.metadata["title"] { tiff[kCGImagePropertyTIFFImageDescription] = t; iptc[kCGImagePropertyIPTCObjectName] = t }
            props[kCGImagePropertyTIFFDictionary] = tiff
            if !iptc.isEmpty { props[kCGImagePropertyIPTCDictionary] = iptc }
        } else {
            // Explicitly remove metadata ImageIO might otherwise carry over.
            props[kCGImageMetadataShouldExcludeGPS] = true
            props[kCGImageDestinationMetadata] = CGImageMetadataCreateMutable()
        }
        if frames.count > 1, o.type == .gif {
            CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            props[kCGImagePropertyGIFDictionary] = [kCGImagePropertyGIFDelayTime: frameDelay]
        }
        for f in frames { CGImageDestinationAddImage(dest, f, props as CFDictionary) }
        guard CGImageDestinationFinalize(dest) else {
            throw LumeraError.encodeFailed(format: o.type.preferredFilenameExtension ?? o.type.identifier, detail: String(localized: "The encoder rejected the image."))
        }
        return data as Data
    }

    /// Converts an image into `profile` using ColorSync with the given intent (and
    /// black-point compensation through the relative-colorimetric path).
    public static func convert(_ image: CGImage, to profile: ColorProfile, intent: RenderingIntent, depth: BitDepth, alpha: Bool) -> CGImage? {
        let space = profile.cgColorSpace
        let isGray = space.model == .monochrome
        let bpc = depth == .sixteen && !isGray ? 16 : 8
        let info: UInt32
        if isGray { info = CGImageAlphaInfo.none.rawValue }
        else if bpc == 16 { info = (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue | CGBitmapInfo.byteOrder16Little.rawValue }
        else { info = (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue }
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: bpc, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        ctx.setRenderingIntent(intent.cgIntent)
        if !alpha && !isGray { ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
        if isGray && alpha { ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// Whether a type supports an alpha channel when written.
    public static func supportsAlpha(_ t: UTType) -> Bool {
        [UTType.png, .tiff, .heic, .heif, .gif, .webP, UTType("public.avif"), UTType("com.ilm.openexr-image"), UTType("public.jpeg-2000"), UTType("com.truevision.tga-image"), .pdf]
            .compactMap { $0 }.contains(t)
    }

    /// Whether a type can store 16 bits per channel.
    public static func supports16Bit(_ t: UTType) -> Bool {
        [UTType.png, .tiff, .heic, UTType("com.ilm.openexr-image"), UTType("public.jpeg-2000"), UTType("public.avif")].compactMap { $0 }.contains(t)
    }

    public static func isLossy(_ t: UTType) -> Bool {
        [UTType.jpeg, .heic, .heif, .webP, UTType("public.avif"), UTType("public.jpeg-2000")].compactMap { $0 }.contains(t)
    }
}
