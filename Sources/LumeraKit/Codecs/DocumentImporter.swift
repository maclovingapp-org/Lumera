import Foundation
import CoreGraphics
import UniformTypeIdentifiers

/// Content decoded from a file, ready to become a document or layers.
public enum ImportedContent: @unchecked Sendable {
    // @unchecked: payloads are immutable decoded values (CGImage, Data, parsed trees).
    case raster(frames: [DecodedImage])
    case raw(url: URL, data: Data, size: CGSize, metadata: CameraMetadata)
    case psd(PSDCodec.Document)
    case svg(SVGDocument, data: Data)
    case pdf(data: Data, pages: [PDFCodec.PageInfo])
    case video(url: URL, info: VideoCodec.Info)
    case lumera(DocumentPackage.ReadResult)

    public var warnings: [String] {
        switch self {
        case .psd(let d): return d.warnings
        case .svg(let s, _): return s.warnings
        case .lumera(let r): return r.warnings
        default: return []
        }
    }
}

/// Turns files into documents or layers.
public enum DocumentImporter {
    /// Recognized import families for UI filtering.
    public static let importableTypes: [UTType] = {
        var t: [UTType] = [.image, .rawImage, .pdf, .svg, .movie, .mpeg4Movie, .quickTimeMovie]
        if let psd = UTType("com.adobe.photoshop-image") { t.append(psd) }
        if let ai = UTType("com.adobe.illustrator.ai-image") { t.append(ai) }
        if let eps = UTType("com.adobe.encapsulated-postscript") { t.append(eps) }
        if let l = UTType(DocumentPackage.typeIdentifier) { t.append(l) }
        return t
    }()

    /// Decodes a file off the main actor. Reads are bounded and validated.
    @concurrent
    public static func load(url: URL, allFrames: Bool = false) async throws -> ImportedContent {
        let signpost = LumeraTrace.signposter.beginInterval("ImportDecode")
        defer { LumeraTrace.signposter.endInterval("ImportDecode", signpost) }
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        if ext == DocumentPackage.fileExtension { return .lumera(try DocumentPackage.read(from: url)) }
        if let t = type, t.conforms(to: .movie) || t.conforms(to: .audiovisualContent) {
            return .video(url: url, info: try await VideoCodec.probe(url: url))
        }
        if RawCodec.isRaw(url) && ext != "dng" || (ext == "dng" && CIRAWFilterCheck.isRawDNG(url)) {
            let (size, meta) = try RawCodec.probe(url: url)
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return .raw(url: url, data: data, size: size, metadata: meta)
        }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw LumeraError.decodeFailed(detail: error.localizedDescription) }
        try Task.checkCancellation()
        if ext == "psd" || ext == "psb" || data.prefix(4) == Data("8BPS".utf8) { return .psd(try PSDCodec.read(data)) }
        if ext == "svg" || ext == "svgz" { return .svg(try SVGCodec.parse(data), data: data) }
        if ext == "ai" {
            guard PDFCodec.isPDFCompatible(data) else {
                throw LumeraError.featureUnavailable(feature: String(localized: "Illustrator import"), reason: String(localized: "This .ai file has no PDF-compatible content. Save it from Illustrator with “Create PDF Compatible File” enabled."))
            }
            return .pdf(data: data, pages: try PDFCodec.pages(data))
        }
        if ext == "pdf" || data.prefix(4) == Data("%PDF".utf8) { return .pdf(data: data, pages: try PDFCodec.pages(data)) }
        if ext == "eps" || ext == "epsf" || ext == "ps" {
            if let preview = PDFCodec.epsPreview(data) {
                return .raster(frames: [DecodedImage(image: preview, profile: .sRGB, metadata: ["LumeraEPSPreview": true], frameCount: 1, typeIdentifier: "com.adobe.encapsulated-postscript", dpi: 72, bitsPerComponent: 8)])
            }
            throw LumeraError.featureUnavailable(feature: String(localized: "EPS import"), reason: String(localized: "macOS no longer includes a PostScript interpreter, and this EPS file has no embedded preview image. Convert it to PDF or SVG first."))
        }
        let first = try ImageCodec.decode(data: data)
        var frames = [first]
        if allFrames, first.frameCount > 1 {
            for i in 1..<min(first.frameCount, 200) { try Task.checkCancellation(); if let f = try? ImageCodec.decode(data: data, frame: i) { frames.append(f) } }
        }
        return .raster(frames: frames)
    }

    // MARK: Documents

    /// Creates a new document from decoded content.
    @MainActor
    public static func makeDocument(_ content: ImportedContent, name: String, sourceURL: URL?) -> DocumentModel {
        switch content {
        case .lumera(let r):
            let m = DocumentModel(snapshot: r.snapshot)
            if let a = r.activeLayer { m.select([a]) }
            return m
        case .raster(let frames):
            let f = frames[0]
            var canvas = CanvasSpec(width: f.image.width, height: f.image.height, resolution: f.dpi, colorProfile: f.profile, bitDepth: f.bitsPerComponent > 8 ? .sixteen : .eight)
            if canvas.colorProfile.isGrayscale { canvas.colorProfile = .sRGB }
            let m = DocumentModel(canvas: canvas)
            m.perform("Import") { _ = addLayers(content, to: m, name: name, sourceURL: sourceURL, link: false, at: .zero) }
            if let exif = f.metadata["{Exif}"] as? [String: Any] {
                var md = m.metadata
                for (k, v) in exif { if let s = v as? String { md.sourceEXIF[k] = .string(s) } else if let d = v as? Double, d.isFinite { md.sourceEXIF[k] = .number(d) } }
                m.perform("Metadata") { m.setMetadata(md) }
            }
            m.clearHistory()
            return m
        case .raw(_, _, let size, _):
            let m = DocumentModel(canvas: CanvasSpec(width: Int(size.width), height: Int(size.height), resolution: 300, colorProfile: .displayP3, bitDepth: .sixteen))
            m.perform("Import") { _ = addLayers(content, to: m, name: name, sourceURL: sourceURL, link: false, at: .zero) }
            m.clearHistory()
            return m
        case .psd(let psd):
            let profile = psd.iccProfile.flatMap { CGColorSpace(iccData: $0 as CFData) }.map { ColorProfile.from(colorSpace: $0) } ?? .sRGB
            let m = DocumentModel(canvas: CanvasSpec(width: psd.width, height: psd.height, resolution: psd.resolution, colorProfile: profile.isGrayscale ? .sRGB : profile, bitDepth: psd.depth > 8 ? .sixteen : .eight))
            m.perform("Import") { _ = addLayers(content, to: m, name: name, sourceURL: sourceURL, link: false, at: .zero) }
            m.clearHistory()
            return m
        case .svg(let svg, _):
            let m = DocumentModel(canvas: CanvasSpec(width: Int(ceil(svg.size.width)), height: Int(ceil(svg.size.height))))
            m.perform("Import") { _ = addLayers(content, to: m, name: name, sourceURL: sourceURL, link: false, at: .zero) }
            m.clearHistory()
            return m
        case .pdf(_, let pages):
            let size = pages.first?.size ?? CGSize(width: 612, height: 792)
            let scale = min(150.0 / 72.0, Double(RenderDevice.shared.maxCanvasDimension) / max(size.width, size.height, 1))
            let m = DocumentModel(canvas: CanvasSpec(width: max(1, Int(size.width * scale)), height: max(1, Int(size.height * scale)), resolution: 150))
            m.perform("Import") { _ = addLayers(content, to: m, name: name, sourceURL: sourceURL, link: false, at: .zero) }
            m.clearHistory()
            return m
        case .video(_, let info):
            var canvas = CanvasSpec(width: max(2, Int(info.naturalSize.width)), height: max(2, Int(info.naturalSize.height)))
            canvas.timelineDuration = info.duration; canvas.frameRate = info.frameRate
            let m = DocumentModel(canvas: canvas)
            m.perform("Import") { _ = addLayers(content, to: m, name: name, sourceURL: sourceURL, link: true, at: .zero) }
            m.clearHistory()
            return m
        }
    }

    // MARK: Layers

    /// Registers an asset (embedded bytes or a linked bookmark).
    @MainActor
    static func registerAsset(_ model: DocumentModel, name: String, type: String, data: Data?, url: URL?, link: Bool) -> AssetID {
        let id = UUID()
        let record: AssetRecord
        if link, let url, let bm = try? AssetStore.makeBookmark(for: url) {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            record = AssetRecord(id: id, displayName: name, typeIdentifier: type,
                                 storage: .linked(bookmark: bm, lastKnownPath: url.path, fileSize: Int64(vals?.fileSize ?? 0), modified: vals?.contentModificationDate), byteCount: Int64(vals?.fileSize ?? 0))
        } else {
            let filename = url?.lastPathComponent ?? "\(name).bin"
            if let data {
                // Large files are kept on disk; if that fails (a full disk), memory still has them.
                let staged = data.count > 32 << 20 ? try? stage(data, name: filename) : nil
                model.assetStore.set(staged.map { .file($0) } ?? .data(data), for: id)
            } else if let url {
                model.assetStore.set(.file(DocumentPackage.stageAsset(url, id: id)), for: id)
            }
            let size = Int64(data?.count ?? ((try? url?.resourceValues(forKeys: [.fileSizeKey]))??.fileSize ?? 0))
            record = AssetRecord(id: id, displayName: name, typeIdentifier: type, storage: .embedded(filename: filename), byteCount: size)
        }
        model.setAsset(record, id: id)
        return id
    }

    static func stage(_ data: Data, name: String) throws -> URL {
        let u = try AssetStaging.newFile(named: name)
        try data.write(to: u)
        return u
    }

    /// Adds decoded content to an existing document as new layers. `at` is the canvas
    /// position of the content's top-left (nil = centered). Must be called inside a transaction.
    @MainActor
    public static func addLayers(_ content: ImportedContent, to m: DocumentModel, name: String, sourceURL: URL?, link: Bool, at: CGPoint?) -> [LayerID] {
        func origin(_ size: CGSize) -> CGPoint {
            at ?? CGPoint(x: ((CGFloat(m.canvas.width) - size.width) / 2).rounded(), y: ((CGFloat(m.canvas.height) - size.height) / 2).rounded())
        }
        var created: [LayerID] = []
        switch content {
        case .raster(let frames):
            for (i, f) in frames.enumerated() {
                let o = origin(CGSize(width: f.image.width, height: f.image.height))
                let id = m.addImageLayer(f.image, name: frames.count > 1 ? "\(name) \(i + 1)" : name, at: o)
                if i > 0 { m.updateLayer(id) { $0.isVisible = false } }
                created.append(id)
            }
        case .raw(let url, let data, let size, let meta):
            let aid = registerAsset(m, name: url.lastPathComponent, type: UTType.rawImage.identifier, data: link ? nil : data, url: url, link: link)
            var l = Layer(name: name, content: .raw(RawContent(asset: aid, naturalSize: size, metadata: meta)))
            let o = origin(size)
            l.transform = CGAffineTransform(translationX: o.x, y: o.y)
            created.append(m.addLayer(l))
        case .psd(let psd):
            var stack: [[LayerID]] = [[]]
            let layout = m.canvas.pixelLayout
            let off = at ?? .zero
            for rec in psd.layers {
                switch rec.kind {
                case .groupDivider:
                    stack.append([])
                case .groupFolder(let open):
                    let kids = stack.count > 1 ? stack.removeLast() : []
                    var g = Layer(name: rec.name, content: .group(GroupContent(isPassThrough: rec.blendMode == .passThrough)))
                    g.children = kids; g.isVisible = rec.isVisible; g.opacity = rec.opacity; g.blendMode = rec.blendMode; g.isExpanded = open
                    m.setLayer(g)
                    stack[stack.count - 1].append(g.id)
                case .pixel:
                    let rid = UUID()
                    var raster: RasterImage
                    if let px = rec.pixels, rec.rect.width > 0 {
                        raster = RasterImage(buffer: px.layout == layout ? px : px.converted(to: layout))
                    } else {
                        raster = RasterImage(width: max(1, psd.width), height: max(1, psd.height), layout: layout)
                    }
                    m.addRaster(raster, id: rid)
                    var l = Layer(name: rec.name, content: .raster(RasterContent(raster: rid)))
                    l.transform = CGAffineTransform(translationX: CGFloat(rec.pixels == nil ? 0 : rec.rect.x) + off.x, y: CGFloat(rec.pixels == nil ? 0 : rec.rect.y) + off.y)
                    l.opacity = rec.opacity; l.blendMode = rec.blendMode == .passThrough ? .normal : rec.blendMode
                    l.isVisible = rec.isVisible; l.isClippingMask = rec.isClipping
                    if let mk = rec.mask {
                        var mr = RasterImage(width: raster.width, height: raster.height, layout: .gray8, defaultValue: mk.defaultValue)
                        mr.write(mk.buffer, at: (mk.rect.x - rec.rect.x, mk.rect.y - rec.rect.y))
                        let mid = UUID()
                        m.addRaster(mr, id: mid)
                        l.mask = LayerMask(bitmap: mid)
                    }
                    m.setLayer(l)
                    stack[stack.count - 1].append(l.id)
                }
            }
            // Flatten any unbalanced groups into the root.
            var roots = stack.first ?? []
            for extra in stack.dropFirst() { roots.append(contentsOf: extra) }
            if roots.isEmpty, let comp = psd.composite {
                let rid = UUID()
                m.addRaster(RasterImage(buffer: comp.layout == layout ? comp : comp.converted(to: layout)), id: rid)
                let l = Layer(name: name, content: .raster(RasterContent(raster: rid)))
                m.setLayer(l); roots = [l.id]
            }
            var top = m.childIDs(of: nil)
            top.append(contentsOf: roots)
            m.setRootLayers(top)
            created = roots
            m.select(Set(roots.suffix(1)))
        case .svg(let svg, _):
            let o = origin(svg.size)
            let base = CGAffineTransform(translationX: o.x, y: o.y)
            func make(_ n: SVGDocument.Node, _ i: Int) -> LayerID? {
                switch n {
                case .shape(let s):
                    let path = VectorPath(cgPath: s.path, fillRule: s.fillRule)
                    var fills: [FillStyle] = []
                    if let f = s.fill { fills.append(FillStyle(paint: f, opacity: s.fillOpacity)) }
                    var l = Layer(name: s.id ?? String(localized: "Shape \(i + 1)"), content: .vector(VectorContent(shape: s.isOpen ? .path : .path, frame: path.bounds, customPath: path, fills: fills, strokes: s.stroke.map { [$0] } ?? [])))
                    l.opacity = s.opacity; l.transform = base
                    m.setLayer(l); return l.id
                case .text(let t):
                    var l = Layer(name: t.id ?? String(t.text.prefix(24)), content: .text(t.content))
                    l.transform = t.transform.concatenating(base); l.opacity = t.opacity
                    m.setLayer(l); return l.id
                case .image(let img):
                    let rid = UUID()
                    var raster = RasterImage(cgImage: img.image, layout: m.canvas.pixelLayout, colorSpace: m.canvas.colorProfile.storageColorSpace)
                    raster.compact()
                    m.addRaster(raster, id: rid)
                    var l = Layer(name: img.id ?? String(localized: "Image"), content: .raster(RasterContent(raster: rid)))
                    let sx = img.rect.width / CGFloat(max(img.image.width, 1)), sy = img.rect.height / CGFloat(max(img.image.height, 1))
                    l.transform = CGAffineTransform(scaleX: sx, y: sy).concatenating(CGAffineTransform(translationX: img.rect.minX, y: img.rect.minY)).concatenating(img.transform).concatenating(base)
                    l.opacity = img.opacity
                    m.setLayer(l); return l.id
                case .group(let id, let op, let children):
                    var g = Layer(name: id ?? String(localized: "Group"), content: .group(GroupContent()))
                    g.children = children.enumerated().compactMap { make($0.element, $0.offset) }
                    g.opacity = op
                    if op < 0.999 { g.blendMode = .normal }
                    m.setLayer(g); return g.id
                }
            }
            let ids = svg.nodes.enumerated().compactMap { make($0.element, $0.offset) }
            if ids.count > 1 && at != nil {
                var g = Layer(name: name, content: .group(GroupContent()))
                g.children = ids
                m.setLayer(g)
                m.setRootLayers(m.childIDs(of: nil) + [g.id]); created = [g.id]
            } else {
                m.setRootLayers(m.childIDs(of: nil) + ids); created = ids
            }
            m.select(Set(created.suffix(1)))
        case .pdf(let data, let pages):
            let aid = registerAsset(m, name: sourceURL?.lastPathComponent ?? "\(name).pdf", type: UTType.pdf.identifier, data: data, url: sourceURL, link: link)
            let page = pages.first ?? PDFCodec.PageInfo(index: 0, size: CGSize(width: 612, height: 792))
            // Fit the page to the canvas at the document resolution.
            let scale = min(1, min(CGFloat(m.canvas.width) / (page.size.width * m.canvas.resolution / 72), CGFloat(m.canvas.height) / (page.size.height * m.canvas.resolution / 72))) * m.canvas.resolution / 72
            let size = CGSize(width: page.size.width * scale, height: page.size.height * scale)
            var l = Layer(name: name, content: .placed(PlacedContent(asset: aid, kind: .pdf, naturalSize: size, pageIndex: page.index)))
            let o = origin(size)
            l.transform = CGAffineTransform(translationX: o.x, y: o.y)
            created.append(m.addLayer(l))
        case .video(let url, let info):
            let aid = registerAsset(m, name: url.lastPathComponent, type: UTType.movie.identifier, data: nil, url: url, link: link)
            var l = Layer(name: name, content: .video(VideoContent(asset: aid, naturalSize: info.naturalSize, duration: info.duration)))
            let o = origin(info.naturalSize)
            l.transform = CGAffineTransform(translationX: o.x, y: o.y)
            created.append(m.addLayer(l))
            if m.canvas.timelineDuration < info.duration { var c = m.canvas; c.timelineDuration = info.duration; c.frameRate = info.frameRate; m.setCanvas(c) }
        case .lumera(let r):
            // Place another Lumera document as a flattened placed image.
            let img = Compositor.shared.render(r.snapshot)
            let rect = CGRect(x: 0, y: 0, width: r.snapshot.canvas.width, height: r.snapshot.canvas.height)
            if let cg = RasterRender.cgImage(from: img, rect: rect, colorSpace: r.snapshot.canvas.colorProfile.storageColorSpace) {
                created.append(m.addImageLayer(cg, name: name, at: origin(rect.size)))
            }
        }
        return created
    }

    /// Places an image/PDF/SVG as smart-object-like placed content (link or embed).
    @MainActor
    public static func place(url: URL, into m: DocumentModel, link: Bool) throws -> LayerID {
        let ext = url.pathExtension.lowercased()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let kind: PlacedKind
        var size: CGSize
        if ext == "pdf" || ext == "ai" { kind = .pdf; size = try PDFCodec.pages(data).first?.size ?? CGSize(width: 600, height: 600) }
        else if ext == "svg" { kind = .svg; size = try SVGCodec.parse(data).size }
        else { kind = .image; let d = try ImageCodec.decode(data: data); size = CGSize(width: d.image.width, height: d.image.height) }
        let fit = min(1, min(CGFloat(m.canvas.width) * 0.8 / size.width, CGFloat(m.canvas.height) * 0.8 / size.height))
        size = CGSize(width: size.width * fit, height: size.height * fit)
        return m.perform(link ? String(localized: "Place Linked") : String(localized: "Place Embedded")) {
            let aid = registerAsset(m, name: url.lastPathComponent, type: UTType(filenameExtension: ext)?.identifier ?? "public.data", data: link ? nil : data, url: url, link: link)
            var l = Layer(name: url.deletingPathExtension().lastPathComponent, content: .placed(PlacedContent(asset: aid, kind: kind, naturalSize: size)))
            l.transform = CGAffineTransform(translationX: ((CGFloat(m.canvas.width) - size.width) / 2).rounded(), y: ((CGFloat(m.canvas.height) - size.height) / 2).rounded())
            return m.addLayer(l)
        }
    }

    /// Replaces the source of a placed layer (mockup slots, relinking).
    @MainActor
    public static func replaceContents(of id: LayerID, in m: DocumentModel, with url: URL, link: Bool) throws {
        guard let l = m.layer(id), case .placed(var pc) = l.content else { return }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { pc.kind = .pdf } else if ext == "svg" { pc.kind = .svg } else { _ = try ImageCodec.decode(data: data); pc.kind = .image }
        m.perform(String(localized: "Replace Contents")) {
            let aid = registerAsset(m, name: url.lastPathComponent, type: UTType(filenameExtension: ext)?.identifier ?? "public.data", data: link ? nil : data, url: url, link: link)
            pc.asset = aid
            m.updateLayer(id) { $0.content = .placed(pc) }
        }
        AssetImageCache.shared.invalidate(pc.asset)
    }

    /// Points a missing linked asset at a new file.
    @MainActor
    public static func relink(_ assetID: AssetID, in m: DocumentModel, to url: URL) throws {
        guard var rec = m.assets[assetID] else { return }
        let bm = try AssetStore.makeBookmark(for: url)
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        rec.storage = .linked(bookmark: bm, lastKnownPath: url.path, fileSize: Int64(vals?.fileSize ?? 0), modified: vals?.contentModificationDate)
        m.assetStore.forgetResolvedLink(assetID)
        AssetImageCache.shared.invalidate(assetID)
        RawCodec.invalidate(assetID)
        VideoFrameCache.shared.clearFailures()
        m.perform(String(localized: "Relink")) { m.setAsset(rec, id: assetID) }
    }

    /// Converts a linked asset into an embedded one.
    @MainActor
    public static func embed(_ assetID: AssetID, in m: DocumentModel) throws {
        guard var rec = m.assets[assetID], rec.isLinked else { return }
        let url = try m.assetStore.resolveLink(rec)
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        m.assetStore.set(.file(DocumentPackage.stageAsset(url, id: assetID)), for: assetID)
        rec.storage = .embedded(filename: url.lastPathComponent)
        m.perform(String(localized: "Embed")) { m.setAsset(rec, id: assetID) }
    }
}

/// DNG files can be either camera RAW or already-rendered images; route by content.
enum CIRAWFilterCheck {
    static func isRawDNG(_ url: URL) -> Bool { RawCodec.isRaw(url) && (try? RawCodec.probe(url: url)) != nil }
}
