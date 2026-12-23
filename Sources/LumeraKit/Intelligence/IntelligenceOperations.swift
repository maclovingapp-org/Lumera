import Foundation
import CoreGraphics
import CoreImage

/// Intelligent editing commands. Analysis runs off the main actor on immutable snapshots;
/// results are applied as ordinary undoable, nondestructive edits (masks, adjustment
/// layers, new layers). Original layers are always preserved.
@MainActor
extension DocumentModel {
    /// Renders the composite (or one layer) as a CGImage off the main actor.
    nonisolated static func renderCG(_ snap: DocumentSnapshot, layer: LayerID?) -> CGImage? {
        let img = layer.map { Compositor.shared.renderLayer($0, snap: snap) } ?? Compositor.shared.render(snap)
        let rect = CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height)
        return RasterRender.cgImage(from: img, rect: rect, colorSpace: snap.canvas.colorProfile.storageColorSpace)
    }

    nonisolated static func renderBuffer(_ snap: DocumentSnapshot, layer: LayerID?) -> PixelBuffer {
        let img = layer.map { Compositor.shared.renderLayer($0, snap: snap) } ?? Compositor.shared.render(snap)
        return RasterRender.buffer(from: img, rect: CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height), layout: .rgba8, colorSpace: snap.canvas.colorProfile.storageColorSpace)
    }

    /// Selects the main subject (Vision foreground instance mask, edge-refined).
    public func selectSubject(layer: LayerID? = nil, background: Bool = false) async throws {
        let snap = snapshot()
        let mask = try await Task.detached(priority: .userInitiated) {
            // Ownership: the task works only on the immutable snapshot and returns a value.
            guard let cg = DocumentModel.renderCG(snap, layer: layer) else { throw LumeraError.renderFailed(detail: "") }
            let guide = DocumentModel.renderBuffer(snap, layer: layer)
            return try await VisionServices.subjectMask(for: cg, refineWith: guide)
        }.value
        let sel = background ? SelectionEngine.invert(mask, canvas: canvas.size) : mask
        perform(background ? String(localized: "Select Background") : String(localized: "Select Subject")) { setSelection(sel) }
    }

    /// Hides the background nondestructively with a layer mask (the original pixels stay).
    public func removeBackground(_ id: LayerID) async throws {
        try await selectSubject(layer: id)
        perform(String(localized: "Remove Background")) {
            if layers[id]?.mask?.bitmap != nil { deleteMask(id) }
            addMask(id, fromSelection: true)
            setSelection(nil)
        }
    }

    /// Adds an "Auto Enhance" adjustment layer derived from Core Image's analysis.
    public func autoEnhance() async {
        let snap = snapshot()
        let adjustments = await Task.detached(priority: .userInitiated) {
            let img = Compositor.shared.render(snap)
            let flipped = img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(snap.canvas.height)))
            return AutoAdjust.enhance(flipped)
        }.value
        addLayer(Layer(name: String(localized: "Auto Enhance"), content: .adjustment(adjustments)), name: String(localized: "Auto Enhance"))
    }

    public enum AutoCorrection: Sendable { case whiteBalance, exposure, levels, denoise }

    /// Computes statistics off the main actor and adds the correction as an adjustment layer
    /// (or an effect on the active layer for denoise).
    public func autoCorrect(_ kind: AutoCorrection) async {
        let snap = snapshot()
        let stats = await Task.detached(priority: .userInitiated) { ImageStatistics.compute(DocumentModel.renderBuffer(snap, layer: nil)) }.value
        switch kind {
        case .whiteBalance:
            if let a = AutoAdjust.autoWhiteBalance(stats) { addLayer(Layer(name: String(localized: "Auto White Balance"), content: .adjustment([a])), name: String(localized: "Auto White Balance")) }
        case .exposure:
            if let a = AutoAdjust.autoExposure(stats) { addLayer(Layer(name: String(localized: "Auto Exposure"), content: .adjustment([a])), name: String(localized: "Auto Exposure")) }
        case .levels:
            if let a = AutoAdjust.autoLevels(stats) { addLayer(Layer(name: String(localized: "Auto Levels"), content: .adjustment([a])), name: String(localized: "Auto Levels")) }
        case .denoise:
            guard let id = activeLayerID, let e = AutoAdjust.denoiseEffect(stats) else { return }
            perform(String(localized: "Denoise")) { updateLayer(id) { $0.effects.append(e) } }
        }
    }

    /// Neutral balance from a sampled color (eyedropper).
    public func neutralBalance(sample: SIMD4<Float>) {
        guard sample.w > 0, let a = AutoAdjust.whiteBalance(neutral: SIMD3(Double(sample.x / sample.w), Double(sample.y / sample.w), Double(sample.z / sample.w))) else { return }
        addLayer(Layer(name: String(localized: "Neutral Balance"), content: .adjustment([a])), name: String(localized: "Neutral Balance"))
    }

    /// Matches the color of `target` to `reference`, clipped to the target layer.
    public func matchColors(target: LayerID, reference: LayerID) async {
        let snap = snapshot()
        let (t, r) = await Task.detached(priority: .userInitiated) {
            (ImageStatistics.compute(DocumentModel.renderBuffer(snap, layer: target)), ImageStatistics.compute(DocumentModel.renderBuffer(snap, layer: reference)))
        }.value
        guard let a = AutoAdjust.colorMatch(target: t, reference: r) else { return }
        var l = Layer(name: String(localized: "Match Color"), content: .adjustment([a]))
        l.isClippingMask = true
        addLayer(l, name: String(localized: "Match Color"), above: target)
    }

    /// Suggests a crop rectangle around the salient content.
    public func suggestCrop(aspect: Double?) async -> CGRect {
        let snap = snapshot()
        let salient = try? await Task.detached(priority: .userInitiated) { () -> CGRect? in
            guard let cg = DocumentModel.renderCG(snap, layer: nil) else { return nil }
            return try await VisionServices.salientRect(for: cg)
        }.value
        return VisionServices.suggestCrop(canvas: canvas.size, salient: salient ?? nil, aspect: aspect)
    }

    /// Detected horizon tilt in degrees (nil when no horizon is found).
    public func detectHorizon() async -> Double? {
        let snap = snapshot()
        return try? await Task.detached(priority: .userInitiated) { () -> Double? in
            guard let cg = DocumentModel.renderCG(snap, layer: nil) else { return nil }
            return try await VisionServices.horizonAngle(for: cg)
        }.value ?? nil
    }

    /// Straightens by rotating content and cropping to the largest upright rectangle.
    public func straighten(angle: Double) throws {
        let a = abs(angle) * .pi / 180
        let w = CGFloat(canvas.width), h = CGFloat(canvas.height)
        // Largest axis-aligned rectangle inside the rotated canvas (same aspect).
        let cosA = CGFloat(cos(a)), sinA = CGFloat(sin(a))
        let scale = min(w / (w * cosA + h * sinA), h / (w * sinA + h * cosA))
        let cw = w * scale, ch = h * scale
        try crop(to: CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch), angle: angle)
    }

    /// Upscales the whole document (pixel layers through MetalFX or the high-quality fallback).
    public func superResolution(factor: Double, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let w = Int(Double(canvas.width) * factor), h = Int(Double(canvas.height) * factor)
        try CanvasSpec.validate(width: w, height: h, depth: canvas.bitDepth)
        let snap = snapshot(freeze: true)
        let rasterLayers = allLayerIDs.filter { layers[$0]?.canHoldPixels ?? false }
        var results: [LayerID: RasterImage] = [:]
        for (i, id) in rasterLayers.enumerated() {
            try Task.checkCancellation()
            let cgT = canvasTransform(of: id)
            let r = try await Task.detached(priority: .userInitiated) { () -> RasterImage in
                guard let l = snap.layers[id], let rid = l.content.rasterID, let raster = snap.rasters[rid] else { throw LumeraError.renderFailed(detail: "") }
                let space = snap.canvas.colorProfile.storageColorSpace
                let img = raster.ciImage(colorSpace: space).yDown(height: CGFloat(raster.height)).transformed(by: cgT)
                let rect = CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height)
                guard let cg = RasterRender.cgImage(from: img, rect: rect, colorSpace: space) else { throw LumeraError.renderFailed(detail: "") }
                let up = try Upscaler.upscale(cg, factor: factor)
                return RasterImage(cgImage: up, layout: snap.canvas.pixelLayout, colorSpace: space)
            }.value
            results[id] = r
            progress(Double(i + 1) / Double(max(1, rasterLayers.count)))
        }
        perform(String(localized: "Super Resolution")) {
            // Scale everything, then replace pixel layers with the upscaled rasters.
            try? resizeImage(width: w, height: h, resolution: canvas.resolution * factor, method: .lanczos)
            for (id, r) in results {
                guard let rid = layers[id]?.content.rasterID else { continue }
                var rr = r; rr.compact()
                setRaster(rid, rr)
                updateLayer(id) { $0.transform = parentTransform(of: id).inverted() }
            }
        }
    }

    /// Content-aware fill of the selection on the active pixel layer (new "Repair" layer,
    /// original preserved underneath).
    public func contentAwareFill(sampleAllLayers: Bool = true, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> LayerID {
        guard let sel = selection, !SelectionEngine.isEmpty(sel) else {
            throw LumeraError.nothingToOperateOn(detail: String(localized: "Select the object or area to remove first."))
        }
        let snap = snapshot(freeze: true)
        let target = activeLayerID
        let (patch, rect) = try await Task.detached(priority: .userInitiated) { () -> (PixelBuffer, IntRect) in
            let img = DocumentModel.renderBuffer(snap, layer: sampleAllLayers ? nil : target)
            let mask = SelectionEngine.expand(sel, by: 2).read(region: IntRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height))
            return try Inpainter.fill(image: img, mask: mask, progress: progress)
        }.value
        // Place the filled region as a new layer masked to the selection.
        var raster = RasterImage(width: canvas.width, height: canvas.height, layout: canvas.pixelLayout)
        raster.write(patch.layout == raster.layout ? patch : patch.converted(to: raster.layout), at: (rect.x, rect.y))
        let rid = UUID()
        let layer = Layer(name: String(localized: "Repair"), content: .raster(RasterContent(raster: rid)))
        return perform(String(localized: "Remove Object")) {
            addRaster(raster, id: rid)
            let id = addLayer(layer)
            addMask(id, fromSelection: true)
            setSelection(nil)
            return id
        }
    }

    /// Adds a new layer from an image file created by Image Playground (or any image URL).
    @discardableResult
    public func insertGeneratedImage(at url: URL, name: String) throws -> LayerID {
        let decoded = try ImageCodec.decode(url: url)
        let img = decoded.image
        let fit = min(1, min(CGFloat(canvas.width) / CGFloat(img.width), CGFloat(canvas.height) / CGFloat(img.height)))
        if fit < 1 {
            let placed = try DocumentImporter.place(url: url, into: self, link: false)
            updateLayer(placed) { $0.name = name }
            return placed
        }
        return addImageLayer(img, name: name)
    }

    /// Adds validated generated shape layers as a group.
    @discardableResult
    public func insertGeneratedShape(_ g: GeneratedShape) -> LayerID? {
        let side = CGFloat(min(canvas.width, canvas.height)) * 0.6
        let rect = CGRect(x: (CGFloat(canvas.width) - side) / 2, y: (CGFloat(canvas.height) - side) / 2, width: side, height: side)
        let shapes = ShapeGenerator.layers(from: g, in: rect)
        guard !shapes.isEmpty else { return nil }
        return perform(String(localized: "Generate Shape")) {
            for s in shapes { setLayer(s) }
            var group = Layer(name: String(g.name.prefix(60)), content: .group(GroupContent()))
            group.children = shapes.map(\.id)
            setLayer(group)
            setRootLayers(rootLayers + [group.id])
            select([group.id])
            return group.id
        }
    }
}
