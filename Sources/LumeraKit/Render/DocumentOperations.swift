import Foundation
import CoreImage
import CoreGraphics

/// Document operations that need rendering: merge, flatten, rasterize, conversions,
/// selection fills, masks, canvas geometry and alignment.
@MainActor
extension DocumentModel {
    var storageSpace: CGColorSpace { canvas.colorProfile.storageColorSpace }

    // MARK: Bounds

    /// Bounds of a layer's visible content in canvas space (without effects).
    public func layerBounds(_ id: LayerID) -> CGRect {
        guard let l = layers[id] else { return .null }
        let t = canvasTransform(of: id)
        switch l.content {
        case .raster(let rc):
            guard let r = rasters[rc.raster] else { return .null }
            let b = r.contentBounds()
            return b.isEmpty ? .null : b.cgRect.applying(t)
        case .vector(let v): return v.path.bounds.applying(t)
        case .text(let tx): return TextEngine.bounds(tx).applying(t)
        case .raw(let rc): return CGRect(origin: .zero, size: rc.naturalSize).applying(t)
        case .video(let vc): return CGRect(origin: .zero, size: vc.naturalSize).applying(t)
        case .placed(let pc):
            if let pin = l.cornerPin { return CGRect.bounding(pin.points).applying(t) }
            return CGRect(origin: .zero, size: pc.naturalSize).applying(t)
        case .group:
            return l.children.reduce(CGRect.null) { $0.union(layerBounds($1)) }
        case .artboard(let ab): return ab.frame.applying(parentTransform(of: id))
        case .adjustment, .fill: return canvas.rect
        }
    }

    func parentTransform(of id: LayerID) -> CGAffineTransform {
        var t = CGAffineTransform.identity
        for a in ancestors(of: id) { t = t.concatenating(layers[a]?.transform ?? .identity) }
        return t
    }

    // MARK: Rasterize & convert

    /// Renders one layer (content, adjustments, effects, mask) into a canvas-sized raster.
    func renderIsolated(_ id: LayerID, includeOpacity: Bool = false) -> RasterImage {
        let snap = snapshot()
        var img = Compositor.shared.renderLayer(id, snap: snap)
        if includeOpacity, let l = layers[id] { img = img.withOpacity(l.opacity) }
        return RasterRender.raster(from: img, size: canvas.size, layout: canvas.pixelLayout, colorSpace: storageSpace)
    }

    /// Converts any layer into a pixel layer. Effects and masks are baked when `bake` is true;
    /// otherwise only the content is rasterized and effects/mask stay editable.
    public func rasterize(_ id: LayerID, bake: Bool = false) {
        guard var l = layers[id], !l.isAdjustmentLayer else { return }
        if case .raster = l.content, !bake { return }
        perform(String(localized: "Rasterize Layer")) {
            var probe = l
            if !bake { probe.effects = []; probe.adjustments = []; probe.mask = nil }
            let saved = layers[id]
            setLayer(probe)
            let r = renderIsolated(id)
            if let saved { setLayer(saved) }
            let rid = UUID()
            addRaster(r, id: rid)
            l.content = .raster(RasterContent(raster: rid))
            l.transform = parentTransform(of: id).inverted()
            l.cornerPin = nil; l.warp = nil; l.liquify = nil
            // Transforms are baked; children (groups) are rendered into the result.
            for c in l.children { removeLayers([c]) }
            l.children = []
            if bake { l.effects = []; l.adjustments = []; l.mask = nil }
            if l.blendMode == .passThrough { l.blendMode = .normal }
            setLayer(l)
        }
    }

    /// Converts text or shape layers to editable vector outlines.
    public func convertToVector(_ id: LayerID) {
        guard var l = layers[id] else { return }
        switch l.content {
        case .text(let t):
            let color = t.runs.first?.attributes.color ?? .black
            let path = VectorPath(cgPath: TextEngine.outlinePath(t), fillRule: .nonZero)
            var strokes: [StrokeStyle] = []
            if let o = t.outline, o.isEnabled { strokes.append(o) }
            l.content = .vector(VectorContent(shape: .path, frame: path.bounds, customPath: path, fills: [FillStyle(paint: .color(color))], strokes: strokes))
            perform(String(localized: "Convert Text to Shape")) { setLayer(l) }
        case .vector(var v):
            v.convertToPath()
            l.content = .vector(v)
            perform(String(localized: "Convert to Path")) { setLayer(l) }
        default: break
        }
    }

    /// Converts a shape's strokes into filled outlines.
    public func outlineStroke(_ id: LayerID) {
        guard var l = layers[id], case .vector(var v) = l.content, let s = v.strokes.first(where: \.isEnabled) else { return }
        let outline = v.path.strokeOutline(width: CGFloat(s.width), cap: s.cap.cg, join: s.join.cg, miterLimit: CGFloat(s.miterLimit))
        v = VectorContent(shape: .path, frame: outline.bounds, customPath: outline, fills: [FillStyle(paint: s.paint, opacity: s.opacity)], strokes: [])
        l.content = .vector(v)
        perform(String(localized: "Convert Stroke to Outline")) { setLayer(l) }
    }

    /// Boolean-combines selected shape layers into one.
    public func combineShapes(_ ids: [LayerID], op: VectorPath.BooleanOp) {
        let shapes = orderedSelection.filter { ids.contains($0) }.compactMap { id -> (Layer, VectorPath)? in
            guard let l = layers[id], case .vector(let v) = l.content else { return nil }
            return (l, v.path.applying(canvasTransform(of: id)))
        }
        guard shapes.count >= 2, let bottom = shapes.first else { return }
        let results = VectorPath.boolean(op, shapes.map(\.1))
        guard case .vector(let baseV) = bottom.0.content else { return }
        perform(op.displayName) {
            var created: [LayerID] = []
            for (i, p) in results.enumerated() {
                var l = Layer(name: results.count > 1 ? "\(bottom.0.name) \(i + 1)" : bottom.0.name,
                              content: .vector(VectorContent(shape: .path, frame: p.bounds, customPath: p, fills: baseV.fills, strokes: baseV.strokes)))
                l.effects = bottom.0.effects
                insertLayer(l, parent: parent(of: bottom.0.id), index: childIDs(of: parent(of: bottom.0.id)).firstIndex(of: bottom.0.id) ?? 0)
                created.append(l.id)
            }
            removeLayers(shapes.map(\.0.id))
            select(Set(created))
        }
    }

    // MARK: Merge & flatten

    /// Merges a layer into the layer directly below it.
    public func mergeDown(_ id: LayerID) {
        let sibs = siblings(of: id)
        guard let i = sibs.firstIndex(of: id), i > 0, let below = layers[sibs[i - 1]], let upper = layers[id], !below.isAdjustmentLayer else { return }
        perform(String(localized: "Merge Down")) {
            let snap = snapshot()
            let scaleReq = RenderRequest()
            var base = Compositor.shared.renderLayer(below.id, snap: snap, scaleReq)
            if upper.isVisible {
                if case .adjustment(let stack) = upper.content {
                    let adjusted = AdjustmentRegistry.apply(stack, to: base, ctx: FilterContext(scale: 1, canvasRect: canvas.rect, layerBounds: canvas.rect, colorSpace: storageSpace))
                    base = base.mixed(with: adjusted, mask: CIImage(color: .white).cropped(to: canvas.rect), amount: upper.opacity)
                } else {
                    let top = Compositor.shared.renderLayer(upper.id, snap: snap, scaleReq)
                    base = top.blended(onto: base, mode: upper.blendMode == .passThrough ? .normal : upper.blendMode, opacity: upper.opacity, space: canvas.blendingSpace)
                }
            }
            let r = RasterRender.raster(from: base, size: canvas.size, layout: canvas.pixelLayout, colorSpace: storageSpace)
            let rid = UUID()
            addRaster(r, id: rid)
            var merged = below
            merged.content = .raster(RasterContent(raster: rid))
            merged.transform = parentTransform(of: below.id).inverted()
            merged.effects = []; merged.adjustments = []; merged.mask = nil; merged.cornerPin = nil; merged.warp = nil; merged.liquify = nil
            merged.children = []
            if merged.blendMode == .passThrough { merged.blendMode = .normal }
            setLayer(merged)
            removeLayers([id])
        }
        select([below.id])
    }

    /// Merges several layers into one pixel layer at the position of the top-most.
    @discardableResult
    public func mergeLayers(_ ids: [LayerID], name: String? = nil) -> LayerID? {
        let ordered = allLayerIDs.filter { ids.contains($0) }
        guard ordered.count >= 1, let top = ordered.last else { return nil }
        let snap = snapshot()
        let hidden = Set(allLayerIDs).subtracting(ordered).subtracting(ordered.flatMap { ancestors(of: $0) })
        let img = Compositor.shared.render(snap, RenderRequest(hiddenLayers: hidden))
        let r = RasterRender.raster(from: img, size: canvas.size, layout: canvas.pixelLayout, colorSpace: storageSpace)
        let rid = UUID()
        var newLayer = Layer(name: name ?? (layers[top]?.name ?? String(localized: "Merged")), content: .raster(RasterContent(raster: rid)))
        return perform(String(localized: "Merge Layers")) {
            addRaster(r, id: rid)
            let p = parent(of: top)
            let idx = childIDs(of: p).firstIndex(of: top) ?? childIDs(of: p).count
            newLayer.transform = parentTransform(of: top).inverted()
            insertLayer(newLayer, parent: p, index: idx + 1)
            removeLayers(ordered)
            select([newLayer.id])
            return newLayer.id
        }
    }

    public func mergeVisible() {
        let visible = allLayerIDs.filter { isEffectivelyVisible($0) && (layers[$0].map { !$0.isContainer } ?? false) }
        guard !visible.isEmpty else { return }
        _ = mergeLayers(visible, name: String(localized: "Merged"))
    }

    /// Flattens the document into a single pixel layer (optionally over an opaque background).
    public func flatten(background: LColor? = nil) {
        let snap = snapshot()
        var img = Compositor.shared.render(snap)
        if let bg = background { img = img.composited(over: CIImage(color: bg.ciColor).cropped(to: canvas.rect)) }
        let r = RasterRender.raster(from: img, size: canvas.size, layout: canvas.pixelLayout, colorSpace: storageSpace)
        perform(String(localized: "Flatten Image")) {
            removeLayers(rootLayers)
            let rid = UUID()
            addRaster(r, id: rid)
            insertLayer(Layer(name: String(localized: "Background"), content: .raster(RasterContent(raster: rid))), parent: nil, index: 0)
        }
        select(Set(rootLayers))
    }

    // MARK: Selection-driven pixel edits

    /// Fills the selection (or whole layer) on a pixel layer with a color.
    public func fillSelection(_ id: LayerID, color: LColor, opacity: Double = 1) {
        guard let l = layers[id], let rid = l.content.rasterID, let r = rasters[rid] else { return }
        let mask = localSelectionImage(for: id, size: r.size)
        let fillColor = CIImage(color: color.withAlpha(color.alpha * opacity).ciColor).cropped(to: CGRect(origin: .zero, size: r.size))
        let current = r.ciImage(colorSpace: storageSpace).yDown(height: CGFloat(r.height))
        let filled = fillColor.masked(by: mask).composited(over: current)
        let out = RasterRender.raster(from: filled, size: r.size, layout: r.layout, colorSpace: storageSpace)
        perform(String(localized: "Fill")) { setRaster(rid, out) }
    }

    /// Clears selected pixels on a pixel layer (or its mask).
    public func clearSelection(_ id: LayerID) {
        guard let l = layers[id], let rid = l.content.rasterID, let r = rasters[rid] else { return }
        let mask = localSelectionImage(for: id, size: r.size)
        let current = r.ciImage(colorSpace: storageSpace).yDown(height: CGFloat(r.height))
        let cleared = current.masked(by: mask, density: 1, inverted: true)
        let out = RasterRender.raster(from: cleared, size: r.size, layout: r.layout, colorSpace: storageSpace)
        perform(String(localized: "Delete")) { setRaster(rid, out) }
    }

    /// Fills the selection with a gradient on a pixel layer.
    public func fillGradient(_ id: LayerID, _ g: GradientSpec, from start: CGPoint, to end: CGPoint) {
        guard let l = layers[id], let rid = l.content.rasterID, let r = rasters[rid] else { return }
        let inv = canvasTransform(of: id).inverted()
        let s = start.applying(inv), e = end.applying(inv)
        let rect = CGRect(origin: .zero, size: r.size)
        var gg = g
        gg.start = CGPoint(x: s.x / rect.width, y: s.y / rect.height)
        gg.end = CGPoint(x: e.x / rect.width, y: e.y / rect.height)
        let grad = EffectRegistry.gradientImage(gg, in: rect)
        let mask = localSelectionImage(for: id, size: r.size)
        let current = r.ciImage(colorSpace: storageSpace).yDown(height: CGFloat(r.height))
        let out = RasterRender.raster(from: grad.masked(by: mask).composited(over: current), size: r.size, layout: r.layout, colorSpace: storageSpace)
        perform(String(localized: "Gradient")) { setRaster(rid, out) }
    }

    /// The canvas selection mapped into a layer's local pixel space (white = selected).
    func localSelectionImage(for id: LayerID, size: CGSize) -> CIImage {
        guard let sel = selection else { return CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size)) }
        // The selection raster covers the canvas (missing tiles read as its default value);
        // outside the canvas nothing is selected.
        let inv = canvasTransform(of: id).inverted()
        return sel.ciImage(colorSpace: nil).yDown(height: CGFloat(sel.height)).transformed(by: inv)
            .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0)))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Copies (optionally cuts) the selected pixels of a layer into a new layer.
    @discardableResult
    public func layerViaSelection(_ id: LayerID, cut: Bool) -> LayerID? {
        guard let l = layers[id], let rid = l.content.rasterID, let r = rasters[rid] else { return nil }
        let mask = localSelectionImage(for: id, size: r.size)
        let current = r.ciImage(colorSpace: storageSpace).yDown(height: CGFloat(r.height))
        let piece = RasterRender.raster(from: current.masked(by: mask), size: r.size, layout: r.layout, colorSpace: storageSpace)
        let nid = UUID()
        var newLayer = Layer(name: cut ? String(localized: "Cut Layer") : String(localized: "Copied Layer"), content: .raster(RasterContent(raster: nid)))
        newLayer.transform = l.transform
        return perform(cut ? String(localized: "Layer via Cut") : String(localized: "Layer via Copy")) {
            addRaster(piece, id: nid)
            if cut { clearSelection(id) }
            return addLayer(newLayer, above: id)
        }
    }

    // MARK: Masks

    /// Adds a bitmap mask from the selection (reveal selection) or reveal-all.
    public func addMask(_ id: LayerID, fromSelection: Bool = true, hideSelection: Bool = false) {
        guard let l = layers[id] else { return }
        let size: CGSize
        if case .raster(let rc) = l.content, let r = rasters[rc.raster] { size = r.size } else { size = canvas.size }
        var mask: RasterImage
        if fromSelection, selection != nil {
            let img = localSelectionImage(for: id, size: size)
            mask = RasterRender.raster(from: hideSelection ? CIImage(color: .white).masked(by: img, density: 1, inverted: true) : img, size: size, layout: .gray8, colorSpace: nil)
        } else {
            mask = RasterImage(width: Int(size.width), height: Int(size.height), layout: .gray8, defaultValue: 255)
        }
        mask.compact()
        perform(String(localized: "Add Mask")) {
            let mid = UUID()
            addRaster(mask, id: mid)
            updateLayer(id) { layer in
                var m = layer.mask ?? LayerMask()
                m.bitmap = mid
                layer.mask = m
            }
        }
    }

    /// Adds a vector mask from a path (canvas coordinates).
    public func addVectorMask(_ id: LayerID, path: VectorPath) {
        let local = path.applying(canvasTransform(of: id).inverted())
        perform(String(localized: "Add Vector Mask")) {
            updateLayer(id) { layer in
                var m = layer.mask ?? LayerMask()
                m.vector = local
                layer.mask = m
            }
        }
    }

    /// Bakes the mask into the layer's pixels.
    public func applyMask(_ id: LayerID) {
        guard let l = layers[id], l.mask != nil, case .raster = l.content else { return }
        rasterize(id, bake: false)
        guard let l2 = layers[id], let rid = l2.content.rasterID, let r = rasters[rid] else { return }
        var withMaskOnly = l2
        withMaskOnly.effects = []; withMaskOnly.adjustments = []
        perform(String(localized: "Apply Mask")) {
            let saved = layers[id]
            setLayer(withMaskOnly)
            let snap = snapshot()
            var img = Compositor.shared.renderLayer(id, snap: snap)
            img = img.transformed(by: canvasTransform(of: id).inverted())
            let out = RasterRender.raster(from: img, size: r.size, layout: r.layout, colorSpace: storageSpace)
            setRaster(rid, out)
            if var s = saved { s.mask = nil; setLayer(s) }
        }
    }

    public func deleteMask(_ id: LayerID) {
        perform(String(localized: "Delete Mask")) { updateLayer(id) { $0.mask = nil } }
    }

    /// Selection from a layer's alpha or mask.
    public func selectFromLayer(_ id: LayerID, useMask: Bool = false, op: SelectionOp = .replace) {
        guard let l = layers[id] else { return }
        let sel: RasterImage
        if useMask, let mid = l.mask?.bitmap, let m = rasters[mid] {
            let img = m.ciImage(colorSpace: nil).yDown(height: CGFloat(m.height)).transformed(by: canvasTransform(of: id))
                .composited(over: CIImage(color: CIColor(red: CGFloat(m.defaultValue) / 255, green: CGFloat(m.defaultValue) / 255, blue: CGFloat(m.defaultValue) / 255)))
            sel = RasterRender.raster(from: img.cropped(to: canvas.rect), size: canvas.size, layout: .gray8, colorSpace: nil)
        } else {
            let img = Compositor.shared.renderLayer(id, snap: snapshot())
            let buf = RasterRender.buffer(from: img, rect: canvas.rect, layout: .rgba8, colorSpace: storageSpace)
            sel = SelectionEngine.fromAlpha(buf)
        }
        let combined = SelectionEngine.combine(selection, sel, op: op)
        perform(String(localized: "Select Layer Pixels")) { setSelection(combined) }
    }

    /// Renders the composite (or one layer) to a canvas-space buffer for sampling tools.
    public func sampleBuffer(layer id: LayerID? = nil, allLayers: Bool = true) -> PixelBuffer {
        let snap = snapshot()
        let img: CIImage
        if let id, !allLayers { img = Compositor.shared.renderLayer(id, snap: snap) } else { img = Compositor.shared.render(snap) }
        return RasterRender.buffer(from: img, rect: canvas.rect, layout: .rgba8, colorSpace: storageSpace)
    }

    // MARK: Canvas geometry

    public enum Anchor: String, CaseIterable, Sendable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
        public var unit: CGPoint {
            switch self {
            case .topLeft: return CGPoint(x: 0, y: 0)
            case .top: return CGPoint(x: 0.5, y: 0)
            case .topRight: return CGPoint(x: 1, y: 0)
            case .left: return CGPoint(x: 0, y: 0.5)
            case .center: return CGPoint(x: 0.5, y: 0.5)
            case .right: return CGPoint(x: 1, y: 0.5)
            case .bottomLeft: return CGPoint(x: 0, y: 1)
            case .bottom: return CGPoint(x: 0.5, y: 1)
            case .bottomRight: return CGPoint(x: 1, y: 1)
            }
        }
    }

    /// Changes canvas size without scaling content. Layers keep their canvas position
    /// relative to the anchor.
    public func resizeCanvas(width: Int, height: Int, anchor: Anchor) throws {
        try CanvasSpec.validate(width: width, height: height, depth: canvas.bitDepth)
        let dx = CGFloat(width - canvas.width) * anchor.unit.x, dy = CGFloat(height - canvas.height) * anchor.unit.y
        perform(String(localized: "Canvas Size")) {
            shiftAll(dx: dx.rounded(), dy: dy.rounded())
            var c = canvas; c.width = width; c.height = height
            c.guides = c.guides.map { var g = $0; g.position += Double($0.axis == .vertical ? dx : dy); return g }
            setCanvas(c)
            setSelection(nil)
        }
    }

    /// Crops the canvas to `rect`. With `deletePixels`, raster layers are trimmed too.
    public func crop(to rect: CGRect, deletePixels: Bool = false, angle: Double = 0) throws {
        let r = rect.standardized.integral
        try CanvasSpec.validate(width: Int(r.width), height: Int(r.height), depth: canvas.bitDepth)
        perform(String(localized: "Crop")) {
            if abs(angle) > 0.01 {
                // Straighten: rotate all content around the crop center before cropping.
                let c = CGPoint(x: r.midX, y: r.midY)
                let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: CGFloat(-angle * .pi / 180)).translatedBy(x: -c.x, y: -c.y)
                transformAll(t)
            }
            shiftAll(dx: -r.minX, dy: -r.minY)
            var c = canvas; c.width = Int(r.width); c.height = Int(r.height)
            setCanvas(c)
            setSelection(nil)
            if deletePixels {
                for id in allLayerIDs { if let l = layers[id], case .raster = l.content { trimRasterToCanvas(id) } }
            }
        }
    }

    func trimRasterToCanvas(_ id: LayerID) {
        guard let l = layers[id], let rid = l.content.rasterID, rasters[rid] != nil else { return }
        let img = Compositor.shared.renderLayer(id, snap: snapshot())
        // Render only content (no effects) positioned in canvas space.
        _ = img
        var probe = l; probe.effects = []; probe.adjustments = []; probe.mask = nil; probe.opacity = 1
        let saved = l
        setLayer(probe)
        let content = Compositor.shared.renderLayer(id, snap: snapshot())
        let out = RasterRender.raster(from: content, size: canvas.size, layout: canvas.pixelLayout, colorSpace: storageSpace)
        var updated = saved
        updated.transform = parentTransform(of: id).inverted()
        updated.cornerPin = nil; updated.warp = nil; updated.liquify = nil
        setRaster(rid, out)
        setLayer(updated)
    }

    func shiftAll(dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        for id in rootLayers { translateTop(id, dx: dx, dy: dy) }
    }

    private func translateTop(_ id: LayerID, dx: CGFloat, dy: CGFloat) {
        guard let l = layers[id] else { return }
        switch l.content {
        case .group:
            for c in l.children { translateTop(c, dx: dx, dy: dy) }
        case .artboard(var ab):
            ab.frame = ab.frame.offsetBy(dx: dx, dy: dy)
            updateLayer(id) { $0.content = .artboard(ab) }
            for c in l.children { translateTop(c, dx: dx, dy: dy) }
        case .adjustment, .fill:
            if l.mask != nil { updateLayer(id) { $0.transform = $0.transform.concatenating(CGAffineTransform(translationX: dx, y: dy)) } }
        default:
            updateLayer(id) { $0.transform = $0.transform.concatenating(CGAffineTransform(translationX: dx, y: dy)) }
        }
    }

    /// Applies a canvas-space transform to every top-level layer.
    func transformAll(_ t: CGAffineTransform) {
        for id in rootLayers { transformTop(id, t) }
    }

    private func transformTop(_ id: LayerID, _ t: CGAffineTransform) {
        guard let l = layers[id] else { return }
        switch l.content {
        case .group:
            for c in l.children { transformTop(c, t) }
        case .artboard(var ab):
            ab.frame = ab.frame.applying(t)
            updateLayer(id) { $0.content = .artboard(ab) }
            for c in l.children { transformTop(c, t) }
        case .fill(.gradient), .fill(.pattern), .adjustment:
            updateLayer(id) { $0.transform = $0.transform.concatenating(t) }
        case .fill(.solid):
            break
        default:
            updateLayer(id) { $0.transform = $0.transform.concatenating(t) }
        }
    }

    /// Resizes the whole image. Pixel layers (and their masks) are resampled; vectors, text,
    /// placed and fill layers scale losslessly through their transforms.
    public func resizeImage(width: Int, height: Int, resolution: Double? = nil, method: RasterRender.Resampling = .lanczos) throws {
        try CanvasSpec.validate(width: width, height: height, depth: canvas.bitDepth)
        let sx = CGFloat(width) / CGFloat(canvas.width), sy = CGFloat(height) / CGFloat(canvas.height)
        let S = CGAffineTransform(scaleX: sx, y: sy)
        let newSize = CGSize(width: width, height: height)
        let newRect = CGRect(origin: .zero, size: newSize)
        perform(String(localized: "Image Size")) {
            for id in allLayerIDs {
                guard var l = layers[id] else { continue }
                let oldCanvasT = canvasTransform(of: id)
                let parentInv = parentTransform(of: id).inverted()
                switch l.content {
                case .group:
                    continue
                case .artboard(var ab):
                    ab.frame = ab.frame.applying(S)
                    l.content = .artboard(ab)
                    setLayer(l)
                case .raster(let rc):
                    guard let r = rasters[rc.raster] else { continue }
                    let img = r.ciImage(colorSpace: storageSpace).yDown(height: CGFloat(r.height)).transformed(by: oldCanvasT)
                    let scaled = RasterRender.scale(img, sx: sx, sy: sy, method: method).cropped(to: newRect)
                    setRaster(rc.raster, RasterRender.raster(from: scaled, size: newSize, layout: r.layout, colorSpace: storageSpace))
                    if let m = l.mask?.bitmap, let mr = rasters[m] {
                        let def = CGFloat(mr.defaultValue) / 255
                        let mimg = mr.ciImage(colorSpace: nil).yDown(height: CGFloat(mr.height)).transformed(by: oldCanvasT)
                            .composited(over: CIImage(color: CIColor(red: def, green: def, blue: def)))
                        let ms = RasterRender.scale(mimg, sx: sx, sy: sy, method: .bilinear).cropped(to: newRect)
                        var mo = RasterRender.raster(from: ms, size: newSize, layout: .gray8, colorSpace: nil)
                        mo.defaultValue = mr.defaultValue
                        setRaster(m, mo)
                    }
                    l.transform = parentInv
                    l.cornerPin = nil; l.warp = nil; l.liquify = nil
                    setLayer(l)
                case .fill(.solid):
                    continue
                default:
                    l.transform = oldCanvasT.concatenating(S).concatenating(parentInv)
                    setLayer(l)
                }
            }
            var c = canvas; c.width = width; c.height = height
            if let resolution { c.resolution = resolution }
            c.guides = c.guides.map { var g = $0; g.position *= Double($0.axis == .vertical ? sx : sy); return g }
            setCanvas(c)
            setSelection(nil)
        }
    }

    public enum CanvasRotation: Sendable { case clockwise, counterclockwise, halfTurn, flipHorizontal, flipVertical }

    /// Rotates or flips the entire canvas and all layers.
    public func rotateCanvas(_ r: CanvasRotation) {
        let w = CGFloat(canvas.width), h = CGFloat(canvas.height)
        let t: CGAffineTransform
        var newW = canvas.width, newH = canvas.height
        switch r {
        case .clockwise: t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0); newW = canvas.height; newH = canvas.width
        case .counterclockwise: t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w); newW = canvas.height; newH = canvas.width
        case .halfTurn: t = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case .flipHorizontal: t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case .flipVertical: t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        }
        perform(String(localized: "Rotate Canvas")) {
            transformAll(t)
            var c = canvas; c.width = newW; c.height = newH; c.guides = []
            setCanvas(c)
            if let s = selection { setSelection(SelectionEngine.transform(s, t)) }
        }
    }

    /// Flips or rotates selected layers around their centers.
    public func transformLayers(_ ids: [LayerID], _ t: CGAffineTransform, name: String) {
        let targets = expandLinked(ids).filter { !(layers[$0]?.isLocked ?? true) }
        let b = targets.reduce(CGRect.null) { $0.union(layerBounds($1)) }
        guard !b.isNull else { return }
        let c = CGPoint(x: b.midX, y: b.midY)
        let around = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(t).concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        perform(name) { for id in targets { transformTop(id, around) } }
    }

    /// Trims transparent edges of the composite.
    public func trimTransparent() throws {
        let buf = sampleBuffer()
        let r = RasterImage(buffer: buf).contentBounds()
        guard !r.isEmpty else { return }
        try crop(to: r.cgRect)
    }

    /// Expands the canvas to show every layer's content.
    public func revealAll() throws {
        let b = allLayerIDs.reduce(CGRect.null) { acc, id in
            guard let l = layers[id], !l.isAdjustmentLayer else { return acc }
            if case .fill = l.content { return acc }
            return acc.union(layerBounds(id))
        }.union(canvas.rect).integral
        guard b != canvas.rect else { return }
        perform(String(localized: "Reveal All")) {
            shiftAll(dx: -b.minX, dy: -b.minY)
            var c = canvas; c.width = Int(b.width); c.height = Int(b.height)
            setCanvas(c)
        }
    }

    // MARK: Align & distribute

    public enum Alignment: String, CaseIterable, Sendable { case left, hCenter, right, top, vCenter, bottom }

    public func align(_ ids: [LayerID], _ a: Alignment, toCanvas: Bool = false) {
        let targets = ids.filter { layers[$0] != nil }
        let bounds = targets.map { layerBounds($0) }
        guard !targets.isEmpty else { return }
        let ref = toCanvas || targets.count == 1 ? canvas.rect : bounds.reduce(CGRect.null) { $0.union($1) }
        perform(String(localized: "Align")) {
            for (id, b) in zip(targets, bounds) where !b.isNull {
                var d = CGVector.zero
                switch a {
                case .left: d.dx = ref.minX - b.minX
                case .hCenter: d.dx = ref.midX - b.midX
                case .right: d.dx = ref.maxX - b.maxX
                case .top: d.dy = ref.minY - b.minY
                case .vCenter: d.dy = ref.midY - b.midY
                case .bottom: d.dy = ref.maxY - b.maxY
                }
                translate([id], by: CGVector(dx: d.dx.rounded(), dy: d.dy.rounded()))
            }
        }
    }

    public enum Distribution: Sendable { case horizontalCenters, verticalCenters, horizontalSpacing, verticalSpacing }

    public func distribute(_ ids: [LayerID], _ how: Distribution) {
        var items = ids.compactMap { id -> (LayerID, CGRect)? in let b = layerBounds(id); return b.isNull ? nil : (id, b) }
        guard items.count >= 3 else { return }
        let horizontal = how == .horizontalCenters || how == .horizontalSpacing
        items.sort { horizontal ? $0.1.midX < $1.1.midX : $0.1.midY < $1.1.midY }
        perform(String(localized: "Distribute")) {
            switch how {
            case .horizontalCenters, .verticalCenters:
                let first = horizontal ? items[0].1.midX : items[0].1.midY
                let last = horizontal ? items[items.count - 1].1.midX : items[items.count - 1].1.midY
                let step = (last - first) / CGFloat(items.count - 1)
                for (i, (id, b)) in items.enumerated() {
                    let target = first + step * CGFloat(i)
                    let d = target - (horizontal ? b.midX : b.midY)
                    translate([id], by: horizontal ? CGVector(dx: d.rounded(), dy: 0) : CGVector(dx: 0, dy: d.rounded()))
                }
            case .horizontalSpacing, .verticalSpacing:
                let total = items.reduce(CGFloat(0)) { $0 + (horizontal ? $1.1.width : $1.1.height) }
                let lastItem = items[items.count - 1].1
                let span = horizontal ? (lastItem.maxX - items[0].1.minX) : (lastItem.maxY - items[0].1.minY)
                let gap = (span - total) / CGFloat(items.count - 1)
                var cursor = horizontal ? items[0].1.minX : items[0].1.minY
                for (id, b) in items {
                    let d = cursor - (horizontal ? b.minX : b.minY)
                    translate([id], by: horizontal ? CGVector(dx: d.rounded(), dy: 0) : CGVector(dx: 0, dy: d.rounded()))
                    cursor += (horizontal ? b.width : b.height) + gap
                }
            }
        }
    }
}
