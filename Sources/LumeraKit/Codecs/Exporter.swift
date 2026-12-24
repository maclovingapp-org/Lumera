import Foundation
import CoreGraphics
import CoreImage
import UniformTypeIdentifiers
import AVFoundation

/// Export formats offered by Lumera. Availability of ImageIO-backed formats is checked at runtime.
public enum ExportFormat: String, CaseIterable, Sendable, Identifiable, Codable {
    case png, jpeg, heic, tiff, gif, animatedGIF, bmp, tga, webp, avif, jpeg2000, exr, pdf, svg, psd, mp4, mov

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .gif: return "GIF"
        case .animatedGIF: return String(localized: "Animated GIF")
        case .bmp: return "BMP"
        case .tga: return "TGA"
        case .webp: return "WebP"
        case .avif: return "AVIF"
        case .jpeg2000: return "JPEG 2000"
        case .exr: return "OpenEXR"
        case .pdf: return "PDF"
        case .svg: return "SVG"
        case .psd: return "Photoshop (PSD)"
        case .mp4: return "MPEG-4 Video"
        case .mov: return "QuickTime Movie"
        }
    }

    public var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        case .gif, .animatedGIF: return .gif
        case .bmp: return .bmp
        case .tga: return UTType("com.truevision.tga-image") ?? .image
        case .webp: return .webP
        case .avif: return UTType("public.avif") ?? .image
        case .jpeg2000: return UTType("public.jpeg-2000") ?? .image
        case .exr: return UTType("com.ilm.openexr-image") ?? .image
        case .pdf: return .pdf
        case .svg: return .svg
        case .psd: return UTType("com.adobe.photoshop-image") ?? .image
        case .mp4: return .mpeg4Movie
        case .mov: return .quickTimeMovie
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .animatedGIF: return "gif"
        case .jpeg2000: return "jp2"
        case .tga: return "tga"
        default: return utType.preferredFilenameExtension ?? rawValue
        }
    }

    public var isRasterImageIO: Bool { ![.pdf, .svg, .psd, .mp4, .mov].contains(self) }
    public var isVideo: Bool { self == .mp4 || self == .mov }

    /// Whether this Mac can write the format (ImageIO formats are checked live).
    public var isAvailable: Bool {
        if isRasterImageIO { return ImageCodec.canWrite(utType) }
        return true
    }

    public var supportsQuality: Bool { ImageCodec.isLossy(utType) }
    public var supportsTransparency: Bool { self == .pdf || self == .svg || self == .psd || (isRasterImageIO && ImageCodec.supportsAlpha(utType)) }
    public var supports16Bit: Bool { self == .psd || (isRasterImageIO && ImageCodec.supports16Bit(utType)) }
    public var preservesVectors: Bool { self == .pdf || self == .svg }
    public var preservesLayers: Bool { self == .psd }

    public static var available: [ExportFormat] { allCases.filter(\.isAvailable) }
}

public enum ExportScope: String, CaseIterable, Sendable, Codable {
    case document, artboards, slices, selectedLayers
    public var displayName: String {
        switch self {
        case .document: return String(localized: "Whole Document")
        case .artboards: return String(localized: "Each Artboard")
        case .slices: return String(localized: "Each Slice")
        case .selectedLayers: return String(localized: "Each Selected Layer")
        }
    }
}

public struct ExportOptions: Sendable, Codable, Hashable {
    public var format: ExportFormat = .png
    public var scales: [Double] = [1]
    /// Optional fixed output width (overrides scale; height follows aspect).
    public var width: Int?
    public var resampling: String = RasterRender.Resampling.lanczos.rawValue
    public var quality: Double = 0.9
    public var includeMetadata = true
    /// nil = keep the document profile.
    public var colorProfile: ColorProfile?
    public var intent: RenderingIntent = .perceptual
    public var bitDepth: BitDepth = .eight
    public var transparency = true
    public var background: LColor = .white
    public var scope: ExportScope = .document
    public var textAsOutlines = false
    public var progressive = false
    public var videoCodec: String = VideoCodec.Codec.h264.rawValue
    public var frameRate: Double = 30
    public var includeAudio = true
    public var gifFrameDelay: Double = 0.1
    public var fileNameSuffixForScale = true

    public init() {}

    public var resamplingMethod: RasterRender.Resampling { RasterRender.Resampling(rawValue: resampling) ?? .lanczos }
}

/// A named preset of export options.
public struct ExportPreset: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var options: ExportOptions
    public init(id: UUID = UUID(), name: String, options: ExportOptions) { self.id = id; self.name = name; self.options = options }

    public static let builtIn: [ExportPreset] = {
        func p(_ n: String, _ f: (inout ExportOptions) -> Void) -> ExportPreset { var o = ExportOptions(); f(&o); return ExportPreset(name: n, options: o) }
        return [
            p(String(localized: "Web — PNG 1× & 2×")) { $0.format = .png; $0.scales = [1, 2]; $0.includeMetadata = false; $0.colorProfile = .sRGB },
            p(String(localized: "Web — JPEG 80%")) { $0.format = .jpeg; $0.quality = 0.8; $0.includeMetadata = false; $0.colorProfile = .sRGB; $0.progressive = true },
            p(String(localized: "Web — WebP")) { $0.format = .webp; $0.quality = 0.82; $0.includeMetadata = false; $0.colorProfile = .sRGB },
            p(String(localized: "App Icons — PNG 1×, 2×, 3×")) { $0.format = .png; $0.scales = [1, 2, 3]; $0.scope = .artboards },
            p(String(localized: "Print — TIFF 16-bit")) { $0.format = .tiff; $0.bitDepth = .sixteen; $0.transparency = false },
            p(String(localized: "Photo — HEIC")) { $0.format = .heic; $0.quality = 0.9 },
            p(String(localized: "Vector — PDF")) { $0.format = .pdf },
            p(String(localized: "Vector — SVG")) { $0.format = .svg },
            p(String(localized: "Layered — PSD")) { $0.format = .psd },
            p(String(localized: "Video — MP4 (H.264)")) { $0.format = .mp4 },
        ]
    }()
}

/// Result of an export.
public struct ExportResult: Sendable {
    public var files: [URL]
    public var warnings: [String]
    public var bytes: Int
}

/// Renders and encodes documents. All work happens off the main actor; callers pass an
/// immutable snapshot.
public enum Exporter {
    /// One output item: a region of the canvas plus naming.
    struct Item { var name: String; var rect: CGRect; var hidden: Set<LayerID>; var solo: LayerID? }

    static func items(_ snap: DocumentSnapshot, _ o: ExportOptions, baseName: String, selected: [LayerID]) -> [Item] {
        let canvasRect = CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height)
        switch o.scope {
        case .document:
            return [Item(name: baseName, rect: canvasRect, hidden: [], solo: nil)]
        case .artboards:
            let abs = snap.rootLayers.compactMap { id -> Item? in
                guard let l = snap.layers[id], case .artboard(let ab) = l.content, l.isVisible else { return nil }
                return Item(name: l.name, rect: ab.frame.intersection(canvasRect), hidden: [], solo: id)
            }
            return abs.isEmpty ? [Item(name: baseName, rect: canvasRect, hidden: [], solo: nil)] : abs
        case .slices:
            let s = snap.canvas.slices.map { Item(name: $0.name, rect: $0.rect.intersection(canvasRect), hidden: [], solo: nil) }
            return s.isEmpty ? [Item(name: baseName, rect: canvasRect, hidden: [], solo: nil)] : s
        case .selectedLayers:
            return selected.compactMap { id in
                guard let l = snap.layers[id] else { return nil }
                let img = Compositor.shared.renderLayer(id, snap: snap)
                let r = img.extent.intersection(canvasRect).integral
                return r.isEmpty ? nil : Item(name: l.name, rect: r, hidden: [], solo: id)
            }
        }
    }

    /// Items that cover part of the canvas, each scale once, with the file name each one gets.
    /// Names are unique within the export, ignoring case as the Mac's file system does.
    static func imagePlan(_ items: [Item], _ o: ExportOptions) -> [(item: Item, scale: Double, file: String)] {
        var scales: [Double] = []
        for s in o.width != nil ? [1.0] : o.scales where !scales.contains(s) { scales.append(s) }
        var used = Set<String>()
        var out: [(Item, Double, String)] = []
        for item in items where !item.rect.isNull && item.rect.width >= 1 && item.rect.height >= 1 {
            for s in scales {
                let suffix = (o.scales.count > 1 || s != 1) && o.fileNameSuffixForScale && o.width == nil ? "@\(s == s.rounded() ? String(Int(s)) : String(s))x" : ""
                let name = sanitize(item.name)
                var file = "\(name)\(suffix).\(o.format.fileExtension)", n = 2
                while !used.insert(file.lowercased()).inserted { file = "\(name) \(n)\(suffix).\(o.format.fileExtension)"; n += 1 }
                out.append((item, s, file))
            }
        }
        return out
    }

    /// The files an export will write, so the app can ask before replacing existing ones.
    public static func plannedFileNames(_ snap: DocumentSnapshot, options o: ExportOptions, baseName: String, selectedLayers: [LayerID] = []) -> [String] {
        switch o.format {
        case .pdf, .svg, .psd, .mp4, .mov, .animatedGIF: return ["\(sanitize(baseName)).\(o.format.fileExtension)"]
        default: return imagePlan(items(snap, o, baseName: sanitize(baseName), selected: selectedLayers), o).map(\.file)
        }
    }

    static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        // Leave room in the 255-byte limit of a file name for a scale suffix and the extension.
        var short = String(cleaned.prefix(200))
        while short.utf8.count > 220 { short.removeLast() }
        return short.isEmpty ? "Untitled" : short
    }

    /// Renders an item at a scale into a CGImage in the export color space.
    static func renderImage(_ snap: DocumentSnapshot, _ item: Item, scale s: Double, _ o: ExportOptions, context: CIContext = RenderDevice.shared.backgroundContext) -> CGImage? {
        let signpost = LumeraTrace.signposter.beginInterval("ExportRender")
        defer { LumeraTrace.signposter.endInterval("ExportRender", signpost) }
        var img: CIImage
        if let solo = item.solo, o.scope == .selectedLayers {
            img = Compositor.shared.renderLayer(solo, snap: snap, RenderRequest(scale: 1))
        } else if let solo = item.solo {
            img = Compositor.shared.render(snap, RenderRequest(scale: 1, soloLayer: solo))
        } else {
            img = Compositor.shared.render(snap, RenderRequest(scale: 1, hiddenLayers: item.hidden))
        }
        img = img.cropped(to: item.rect).transformed(by: CGAffineTransform(translationX: -item.rect.minX, y: -item.rect.minY))
        var w = item.rect.width * s, h = item.rect.height * s
        if let fixed = o.width, fixed > 0 { let k = CGFloat(fixed) / item.rect.width; w = CGFloat(fixed); h = item.rect.height * k }
        let sx = w / item.rect.width, sy = h / item.rect.height
        if abs(sx - 1) > 1e-6 || abs(sy - 1) > 1e-6 { img = RasterRender.scale(img, sx: sx, sy: sy, method: o.resamplingMethod) }
        let outRect = CGRect(x: 0, y: 0, width: max(1, w.rounded()), height: max(1, h.rounded()))
        if !o.transparency || !(o.format.supportsTransparency) {
            img = img.composited(over: CIImage(color: o.background.ciColor).cropped(to: outRect))
        }
        let docSpace = snap.canvas.colorProfile.storageColorSpace
        guard let rendered = RasterRender.cgImage(from: img.cropped(to: outRect), rect: outRect, colorSpace: docSpace, depth: o.bitDepth == .sixteen && o.format.supports16Bit ? .sixteen : .eight, context: context) else { return nil }
        if let target = o.colorProfile, target != snap.canvas.colorProfile || o.bitDepth == .eight {
            return ImageCodec.convert(rendered, to: target, intent: o.intent, depth: o.format.supports16Bit ? o.bitDepth : .eight, alpha: o.transparency && o.format.supportsTransparency) ?? rendered
        }
        return rendered
    }

    /// Exports into `directory` (multi-file) or to `file` (single output).
    @concurrent
    public static func export(_ snap: DocumentSnapshot, options o: ExportOptions, baseName: String, directory: URL, selectedLayers: [LayerID] = [],
                              progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ExportResult {
        let signpost = LumeraTrace.signposter.beginInterval("Export")
        defer { LumeraTrace.signposter.endInterval("Export", signpost) }
        guard o.format.isAvailable else { throw LumeraError.unsupportedFormat(typeIdentifier: o.format.utType.identifier) }
        var files: [URL] = [], warnings: [String] = [], bytes = 0
        let meta: [String: String] = o.includeMetadata ? ["author": snap.metadata.author ?? "", "copyright": snap.metadata.copyright ?? "", "title": snap.metadata.title ?? ""].filter { !$0.value.isEmpty } : [:]
        func write(_ data: Data, _ name: String) throws {
            let url = directory.appendingPathComponent(name)
            do { try data.write(to: url, options: .atomic) } catch { throw DocumentPackage.mapWriteError(error) }
            files.append(url); bytes += data.count
        }
        let items = items(snap, o, baseName: sanitize(baseName), selected: selectedLayers)
        switch o.format {
        case .pdf:
            var popts = PDFCodec.ExportOptions(); popts.textAsOutlines = o.textAsOutlines; popts.onePagePerArtboard = o.scope == .artboards
            let (data, w) = PDFCodec.write(snap, options: popts, rasterize: { layerRaster(snap, $0) }, rasterizeAll: { r in renderImage(snap, Item(name: "", rect: r, hidden: [], solo: nil), scale: 1, o) })
            warnings += w
            try write(data, "\(sanitize(baseName)).pdf")
        case .svg:
            var sopts = SVGCodec.WriteOptions(); sopts.textAsOutlines = o.textAsOutlines
            let (text, w) = SVGCodec.write(snap, options: sopts, rasterize: { layerRaster(snap, $0) })
            warnings += w
            try write(Data(text.utf8), "\(sanitize(baseName)).svg")
        case .psd:
            let (data, w) = PSDExport.make(snap, depth16: o.bitDepth == .sixteen)
            warnings += w
            try write(data, "\(sanitize(baseName)).psd")
        case .mp4, .mov:
            let url = directory.appendingPathComponent("\(sanitize(baseName)).\(o.format.fileExtension)")
            // Write next to the destination first: a failed or cancelled export leaves an existing file alone.
            let fm = FileManager.default
            let tmpDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? fm.removeItem(at: tmpDir) }
            let tmp = tmpDir.appendingPathComponent(url.lastPathComponent)
            do {
                try await exportVideo(snap, o, to: tmp, progress: progress)
                if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: url) }
            } catch { throw DocumentPackage.mapWriteError(error) }
            files.append(url)
            bytes += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        case .animatedGIF:
            let frames = try await animationFrames(snap, o)
            let data = try ImageCodec.encode(frames, options: .init(type: .gif, includeMetadata: false), frameDelay: o.gifFrameDelay)
            try write(data, "\(sanitize(baseName)).gif")
        default:
            let plan = imagePlan(items, o)
            guard !plan.isEmpty else { throw LumeraError.nothingToOperateOn(detail: String(localized: "The export regions are outside the canvas.")) }
            for (i, entry) in plan.enumerated() {
                let (item, s, file) = entry
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let cg = renderImage(snap, item, scale: s, o) else { throw LumeraError.renderFailed(detail: String(localized: "The image could not be rendered.")) }
                    let data = try ImageCodec.encode([cg], options: .init(type: o.format.utType, quality: o.quality, includeMetadata: o.includeMetadata, metadata: meta,
                                                                          dpi: snap.canvas.resolution * s, progressive: o.progressive))
                    try write(data, file)
                }
                progress(Double(i + 1) / Double(plan.count))
            }
        }
        progress(1)
        return ExportResult(files: files, warnings: Array(Set(warnings)).sorted(), bytes: bytes)
    }

    /// A layer rendered with effects, as (image, canvas rect) for PDF/SVG embedding.
    static func layerRaster(_ snap: DocumentSnapshot, _ id: LayerID) -> (CGImage, CGRect)? {
        let img = Compositor.shared.renderLayer(id, snap: snap)
        let canvasRect = CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height)
        let r = img.extent.intersection(canvasRect.insetBy(dx: -canvasRect.width, dy: -canvasRect.height)).integral
        guard !r.isEmpty, r.width * r.height < 400_000_000 else { return nil }
        guard let cg = RasterRender.cgImage(from: img, rect: r, colorSpace: snap.canvas.colorProfile.storageColorSpace) else { return nil }
        return (cg, r)
    }

    /// Estimates the encoded size by encoding a downscaled render and scaling by area.
    @concurrent
    public static func estimateSize(_ snap: DocumentSnapshot, options o: ExportOptions) async -> Int? {
        guard o.format.isRasterImageIO, o.format.isAvailable, o.format != .animatedGIF else { return nil }
        let rect = CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height)
        let full = Double(rect.width * rect.height) * pow(o.scales.first ?? 1, 2)
        let probeScale = min(1, sqrt(1_000_000 / max(full, 1)))
        var po = o; po.width = nil
        guard let cg = renderImage(snap, Item(name: "", rect: rect, hidden: [], solo: nil), scale: (o.scales.first ?? 1) * probeScale, po),
              let data = try? ImageCodec.encode([cg], options: .init(type: o.format.utType, quality: o.quality, includeMetadata: o.includeMetadata)) else { return nil }
        let ratio = full / Double(max(1, cg.width * cg.height))
        return Int(Double(data.count) * ratio) * max(1, o.scales.count)
    }

    // MARK: Animation & video

    static func timelineDuration(_ snap: DocumentSnapshot) -> Double {
        var d = snap.canvas.timelineDuration
        for l in snap.layers.values { if case .video(let v) = l.content { d = max(d, v.timelineStart + v.trimmedDuration) } }
        return d
    }

    static func videoFrames(_ snap: DocumentSnapshot, at t: Double, source: VideoFrameSource) async -> [AssetID: CGImage] {
        var out: [AssetID: CGImage] = [:]
        for l in snap.layers.values where l.isVisible {
            guard case .video(let v) = l.content, let rec = snap.assets[v.asset], let st = v.sourceTime(forTimeline: t) else { continue }
            guard let url = try? snap.assetStore.fileURL(for: rec) else { continue }
            let accessing = url.startAccessingSecurityScopedResource()
            if let img = try? await source.frame(url: url, time: st) { out[v.asset] = img }
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        return out
    }

    static func renderFrame(_ snap: DocumentSnapshot, _ o: ExportOptions, time t: Double, frames: [AssetID: CGImage]) -> CGImage? {
        var req = RenderRequest(scale: o.scales.first ?? 1, time: t)
        req.videoFrameOverrides = frames
        let s = req.scale
        let rect = CGRect(x: 0, y: 0, width: CGFloat(snap.canvas.width) * s, height: CGFloat(snap.canvas.height) * s).integral
        let img = Compositor.shared.render(snap, req).composited(over: CIImage(color: o.background.ciColor).cropped(to: rect))
        return RasterRender.cgImage(from: img, rect: rect, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
    }

    static func animationFrames(_ snap: DocumentSnapshot, _ o: ExportOptions) async throws -> [CGImage] {
        let duration = timelineDuration(snap)
        if duration <= 0 {
            // Without a timeline, each visible top-level layer becomes a frame (frame-by-frame animation).
            var frames: [CGImage] = []
            for id in snap.rootLayers {
                guard let cg = renderImage(snap, Item(name: "", rect: CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height), hidden: [], solo: id), scale: o.scales.first ?? 1, o) else { continue }
                frames.append(cg)
            }
            return frames
        }
        let fps = 1 / max(o.gifFrameDelay, 0.02)
        let count = min(600, max(1, Int(duration * fps)))
        var out: [CGImage] = []
        let source = VideoFrameSource()
        for i in 0..<count {
            try Task.checkCancellation()
            let t = Double(i) / fps
            let frames = await videoFrames(snap, at: t, source: source)
            if let f = renderFrame(snap, o, time: t, frames: frames) { out.append(f) }
        }
        return out
    }

    static func exportVideo(_ snap: DocumentSnapshot, _ o: ExportOptions, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let duration = max(timelineDuration(snap), 1 / max(o.frameRate, 1))
        var settings = VideoCodec.ExportSettings(duration: duration)
        settings.codec = VideoCodec.Codec(rawValue: o.videoCodec) ?? .h264
        settings.fileType = o.format == .mov ? .mov : .mp4
        settings.frameRate = max(o.frameRate, 1)
        settings.includeAudio = o.includeAudio
        // Audio comes from the top-most unmuted video layer at normal speed.
        var audio: VideoCodec.AudioSource?
        for l in snap.allLayersRenderOrder.reversed() where l.isVisible {
            if case .video(let v) = l.content, !v.isMuted, abs(v.playbackRate - 1) < 0.001, let rec = snap.assets[v.asset], let u = try? snap.assetStore.fileURL(for: rec) {
                audio = .init(url: u, start: v.inPoint, timelineStart: v.timelineStart, duration: v.trimmedDuration, volume: v.volume); break
            }
        }
        let s = o.scales.first ?? 1
        let size = CGSize(width: CGFloat(snap.canvas.width) * s, height: CGFloat(snap.canvas.height) * s)
        let source = VideoFrameSource()
        try await VideoCodec.export(to: url, size: size, settings: settings, audioSource: audio, progress: progress) { t in
            let frames = await videoFrames(snap, at: t, source: source)
            guard let img = renderFrame(snap, o, time: t, frames: frames) else { throw LumeraError.renderFailed(detail: "frame \(t)") }
            return img
        }
    }
}

/// Converts a Lumera document into PSD layers.
enum PSDExport {
    static func make(_ snap: DocumentSnapshot, depth16: Bool) -> (Data, [String]) {
        var warnings = Set<String>()
        var out: [PSDCodec.WriteLayer] = []
        let canvasRect = CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height)
        let layout: PixelLayout = depth16 ? .rgba16f : .rgba8
        let space = snap.canvas.colorProfile.storageColorSpace
        func emit(_ id: LayerID, parentT: CGAffineTransform) {
            guard let l = snap.layers[id] else { return }
            let t = l.transform.concatenating(parentT)
            switch l.content {
            case .group, .artboard:
                if case .artboard = l.content { warnings.insert(String(localized: "Artboards were exported as groups.")) }
                out.append(.init(name: "</Layer group>", rect: .zero, pixels: nil, opacity: 1, blendMode: .normal, isVisible: true, isClipping: false, kind: .groupDivider))
                for c in l.children { emit(c, parentT: t) }
                out.append(.init(name: l.name, rect: .zero, pixels: nil, opacity: l.opacity, blendMode: l.blendMode, isVisible: l.isVisible, isClipping: false, kind: .groupFolder(open: l.isExpanded)))
                return
            case .adjustment:
                warnings.insert(String(localized: "Adjustment layers can’t be written to PSD by Lumera and were omitted; flatten first to keep their look."))
                return
            case .raster:
                if !l.effects.isEmpty || !l.adjustments.isEmpty { warnings.insert(String(localized: "Layer effects and per-layer adjustments were baked into pixels.")) }
            default:
                warnings.insert(String(localized: "Text, shape, fill, placed, RAW and video layers were rasterized for PSD."))
            }
            // Render the layer's pixels (without the mask, which is written separately).
            var probe = l
            let maskRaster = l.mask.flatMap { $0.bitmap }.flatMap { snap.rasters[$0] }
            if maskRaster != nil { probe.mask = nil }
            var s2 = snap
            s2.layers[id] = probe
            let img = Compositor.shared.renderLayer(id, snap: s2)
            var r = IntRect(enclosing: img.extent.intersection(canvasRect))
            var px: PixelBuffer?
            if !r.isEmpty {
                // Store only the layer's non-transparent bounds, as Photoshop does.
                let full = RasterRender.buffer(from: img, rect: r.cgRect, layout: layout, colorSpace: space)
                let tight = RasterImage(buffer: full).contentBounds()
                if tight.isEmpty { r = .zero } else {
                    px = RasterImage(buffer: full).read(region: tight)
                    r = IntRect(x: r.x + tight.x, y: r.y + tight.y, width: tight.width, height: tight.height)
                }
            }
            var mask: (PixelBuffer, IntRect, UInt8)?
            if let mr = maskRaster {
                // Masks are exported in canvas space covering the layer's canvas bounds.
                let mimg = mr.ciImage(colorSpace: nil).yDown(height: CGFloat(mr.height)).transformed(by: t)
                    .composited(over: CIImage(color: CIColor(red: CGFloat(mr.defaultValue) / 255, green: CGFloat(mr.defaultValue) / 255, blue: CGFloat(mr.defaultValue) / 255)))
                let mrect = r.isEmpty ? IntRect(enclosing: canvasRect) : r
                mask = (RasterRender.buffer(from: mimg, rect: mrect.cgRect, layout: .gray8, colorSpace: nil), mrect, mr.defaultValue)
                if l.mask?.vector != nil { warnings.insert(String(localized: "Vector masks were omitted from PSD.")) }
            }
            out.append(.init(name: l.name, rect: r, pixels: px, mask: mask, opacity: l.opacity, blendMode: l.blendMode == .passThrough ? .normal : l.blendMode,
                             isVisible: l.isVisible, isClipping: l.isClippingMask))
        }
        for id in snap.rootLayers { emit(id, parentT: .identity) }
        let comp = Compositor.shared.render(snap)
        let compBuf = RasterRender.buffer(from: comp, rect: canvasRect, layout: layout, colorSpace: space)
        let data = PSDCodec.write(width: snap.canvas.width, height: snap.canvas.height, depth16: depth16, layers: out, composite: compBuf,
                                  icc: snap.canvas.colorProfile.iccData, resolution: snap.canvas.resolution)
        return (data, warnings.sorted())
    }
}
