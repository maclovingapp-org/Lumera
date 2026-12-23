import AppKit
import LumeraKit
import CoreImage

/// Routes canvas input to the active tool and holds in-progress gesture state.
@MainActor
final class CanvasInteraction {
    let state: EditorState
    weak var canvas: CanvasView?
    var model: DocumentModel { state.model }

    // Gesture state
    var dragStart: CGPoint?
    var dragCurrent: CGPoint?
    var lastViewPoint: CGPoint?
    var panStart: (view: CGPoint, pan: CGPoint)?
    var stroke: BrushStroke?
    var moveTargets: [LayerID] = []
    var moveAccumulated: CGVector = .zero
    var lassoPoints: [CGPoint] = []
    var polygonPoints: [CGPoint] = []
    var edgeMap: EdgeMap?
    var sampleCache: (revision: UInt64, buffer: PixelBuffer)?
    var quickSelection: RasterImage?
    var handle: TransformHandle?
    var transformStart: (layers: [LayerID: Layer], bounds: CGRect)?
    var penPath: VectorPath?
    var penDragging = false
    var penLayer: LayerID?
    var freeformPoints: [CGPoint] = []
    var selectedNode: (sub: Int, index: Int, part: NodePart)?
    var nodeDragStart: VectorPath?
    var cropHandle: Int?
    var cropStartRect: CGRect?
    var horizonLine: (CGPoint, CGPoint)?
    var removeMask: RasterImage?
    var removeSession: [CGPoint] = []
    var smartGuideLines: [(CGPoint, CGPoint)] = []
    var liquifyLast: CGPoint?
    var warpPointIndex: Int?
    var splitDragging = false

    enum NodePart { case anchor, inHandle, outHandle }

    init(state: EditorState) { self.state = state }

    // MARK: Cursor

    func cursor() -> NSCursor {
        switch state.tool {
        case .hand: return panStart == nil ? .openHand : .closedHand
        case .zoom: return NSEvent.modifierFlags.contains(.option) ? zoomOutCursor : zoomInCursor
        case .text: return .iBeam
        case .eyedropper, .colorSelect, .magicWand, .fill: return .crosshair
        case .move: return .arrow
        default: return state.tool.isBrushLike ? .crosshair : .crosshair
        }
    }

    lazy var zoomInCursor: NSCursor = symbolCursor("plus.magnifyingglass")
    lazy var zoomOutCursor: NSCursor = symbolCursor("minus.magnifyingglass")
    func symbolCursor(_ name: String) -> NSCursor {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 16, weight: .medium)) else { return .crosshair }
        return NSCursor(image: img, hotSpot: NSPoint(x: 7, y: 7))
    }

    func hover(_ doc: CGPoint, event: NSEvent) {}

    // MARK: Mouse

    func beginPan(_ vp: CGPoint) { panStart = (vp, state.pan); NSCursor.closedHand.set() }
    func beginSplitDrag() { splitDragging = true }

    func mouseDown(_ s: StrokeSample, viewPoint vp: CGPoint, event e: NSEvent) {
        let p = s.point
        dragStart = p; dragCurrent = p; lastViewPoint = vp
        let flags = e.modifierFlags
        if state.selectMask != nil { selectMaskBrush(p, event: e, begin: true); return }
        switch state.tool {
        case .hand: beginPan(vp)
        case .zoom:
            if e.clickCount == 2 { canvas?.zoomToFit(); return }
        case .move: moveDown(p, event: e)
        case .artboard, .slice: break
        case .marqueeRect, .marqueeEllipse:
            if model.selection != nil, flags.isDisjoint(with: [.shift, .option]), let sel = model.selection, sel.pixel(x: Int(p.x), y: Int(p.y)).x > 0.5, state.tool == .marqueeRect || state.tool == .marqueeEllipse {
                // Dragging inside an existing selection moves the selection outline.
                moveTargets = []; handle = .moveSelection
            }
        case .marqueeRow: commitSelection(SelectionEngine.row(y: Int(p.y), canvas: model.canvas.size), flags: flags)
        case .marqueeColumn: commitSelection(SelectionEngine.column(x: Int(p.x), canvas: model.canvas.size), flags: flags)
        case .lasso: lassoPoints = [p]
        case .magneticLasso:
            if edgeMap == nil { edgeMap = EdgeMap(source: sampleBuffer()) }
            lassoPoints = [edgeMap?.snap(p, radius: 12) ?? p]
        case .polygonLasso:
            if let first = polygonPoints.first, hypot((toView(first).x - vp.x), (toView(first).y - vp.y)) < 8 && polygonPoints.count > 2 || e.clickCount == 2 {
                commitSelection(SelectionEngine.polygon(polygonPoints, canvas: model.canvas.size, antialias: state.antialias, feather: state.selectionFeather), flags: flags)
                polygonPoints = []
            } else { polygonPoints.append(p) }
        case .magicWand:
            let buf = sampleBuffer()
            let sel = SelectionEngine.magicWand(buf, seed: (Int(p.x), Int(p.y)), tolerance: state.wandTolerance, contiguous: state.wandContiguous, antialias: state.antialias)
            commitSelection(sel, flags: flags)
        case .colorSelect:
            let buf = sampleBuffer()
            let c = buf.pixel(x: Int(p.x), y: Int(p.y))
            commitSelection(SelectionEngine.colorRange(buf, color: c, tolerance: state.wandTolerance, fuzziness: 0.4), flags: flags)
        case .quickSelect:
            quickSelection = model.selection
            quickSelectDab(p, subtract: flags.contains(.option))
        case .crop: cropDown(p, viewPoint: vp, event: e)
        case .eyedropper:
            let c = sampleColor(p)
            if flags.contains(.option) { state.background = c } else { state.setForeground(c) }
            if flags.contains(.command) { model.neutralBalance(sample: sampleBuffer().pixel(x: Int(p.x), y: Int(p.y))) }
        case .fill: fill(at: p)
        case .gradient: break
        case .clone, .heal:
            if flags.contains(.option) {
                state.cloneSource = p; state.cloneOffset = nil
                state.showToast(String(localized: "Source set. Paint to copy from here."), symbol: "scope")
                return
            }
            guard let src = state.cloneSource else {
                state.showToast(String(localized: "⌥-click to set a source point first."), symbol: "exclamationmark.triangle", style: .warning); return
            }
            if state.cloneOffset == nil { state.cloneOffset = CGVector(dx: src.x - p.x, dy: src.y - p.y) }
            beginStroke(s)
        case .brush, .pencil, .pixel, .eraser, .smudge, .dodge, .burn, .sponge, .sharpenBrush, .softenBrush, .colorReplace:
            if flags.contains(.shift), let prev = lastStrokeEnd { beginStroke(StrokeSample(point: prev)); stroke?.line(to: p, pressure: s.pressure); return }
            if flags.contains(.option) && state.tool != .eraser { state.setForeground(sampleColor(p)); return }
            beginStroke(s)
        case .remove:
            removeMask = RasterImage(width: model.canvas.width, height: model.canvas.height, layout: .gray8)
            removeSession = [p]
            paintRemoveMask(p)
        case .redEye: redEye(at: p)
        case .liquify:
            ensureLiquifyField(); liquifyLast = p
        case .warp: warpDown(p)
        case .shape: break
        case .pen: penDown(p, event: e)
        case .freeformPen: freeformPoints = [p]
        case .nodeEdit: nodeDown(p, event: e)
        case .text: textDown(p, event: e)
        }
        canvas?.overlay.needsDisplay = true
    }

    var lastStrokeEnd: CGPoint?

    func mouseDragged(_ s: StrokeSample, viewPoint vp: CGPoint, event e: NSEvent) {
        let p = s.point
        defer { dragCurrent = p; lastViewPoint = vp }
        if splitDragging, let c = canvas { state.splitPosition = min(max(Double(vp.x / c.bounds.width), 0.02), 0.98); c.redraw(); return }
        if let ps = panStart {
            state.pan = CGPoint(x: ps.pan.x + vp.x - ps.view.x, y: ps.pan.y + vp.y - ps.view.y)
            canvas?.redraw(); return
        }
        if state.selectMask != nil { selectMaskBrush(p, event: e, begin: false); return }
        switch state.tool {
        case .move: moveDragged(p, event: e)
        case .lasso: lassoPoints.append(p)
        case .magneticLasso:
            if let last = lassoPoints.last, hypot(p.x - last.x, p.y - last.y) > 4 / CGFloat(state.zoom) { lassoPoints.append(edgeMap?.snap(p, radius: 10) ?? p) }
        case .quickSelect: quickSelectDab(p, subtract: e.modifierFlags.contains(.option))
        case .crop: cropDragged(p, event: e)
        case .brush, .pencil, .pixel, .eraser, .smudge, .dodge, .burn, .sponge, .sharpenBrush, .softenBrush, .colorReplace, .clone, .heal:
            stroke?.add(s)
        case .remove:
            removeSession.append(p); paintRemoveMask(p)
        case .liquify: liquifyDrag(p, pressure: s.pressure)
        case .warp: warpDrag(p)
        case .pen: penDrag(p)
        case .freeformPen: freeformPoints.append(p)
        case .nodeEdit: nodeDrag(p, event: e)
        case .eyedropper:
            state.setForeground(sampleColor(p))
        default: break
        }
        if state.tool == .marqueeRect || state.tool == .marqueeEllipse, handle == .moveSelection, let start = dragStart, let sel = model.selection {
            _ = sel; _ = start // moved on mouse up; overlay previews the offset
        }
        canvas?.overlay.needsDisplay = true
    }

    func mouseUp(_ s: StrokeSample, viewPoint vp: CGPoint, event e: NSEvent) {
        let p = s.point
        defer { dragStart = nil; dragCurrent = nil; handle = nil; smartGuideLines = []; canvas?.overlay.needsDisplay = true }
        if splitDragging { splitDragging = false; return }
        if panStart != nil { panStart = nil; cursor().set(); return }
        if state.selectMask != nil { return }
        let flags = e.modifierFlags
        switch state.tool {
        case .zoom:
            if let start = dragStart, hypot(p.x - start.x, p.y - start.y) * CGFloat(state.zoom) > 6 {
                canvas?.zoom(to: CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)))
            } else { canvas?.zoomStep(flags.contains(.option) ? -1 : 1, anchor: vp) }
        case .move: moveUp()
        case .marqueeRect, .marqueeEllipse:
            guard let start = dragStart else { return }
            if handle == .moveSelection, let sel = model.selection {
                let d = CGVector(dx: (p.x - start.x).rounded(), dy: (p.y - start.y).rounded())
                if d != .zero { model.perform(String(localized: "Move Selection")) { model.setSelection(SelectionEngine.transform(sel, CGAffineTransform(translationX: d.dx, y: d.dy))) } }
                return
            }
            var r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            if flags.contains(.shift) && flags.isDisjoint(with: [.option]) { let m = max(r.width, r.height); r.size = CGSize(width: m, height: m) }
            if r.width < 1 || r.height < 1 {
                if state.selectionOp == .replace && flags.isDisjoint(with: [.shift, .option]) { deselect() }
                return
            }
            let sel = state.tool == .marqueeRect ? SelectionEngine.rect(r, canvas: model.canvas.size, feather: state.selectionFeather)
                                                  : SelectionEngine.ellipse(r, canvas: model.canvas.size, antialias: state.antialias, feather: state.selectionFeather)
            commitSelection(sel, flags: flags)
        case .lasso, .magneticLasso:
            if lassoPoints.count > 2 {
                commitSelection(SelectionEngine.polygon(lassoPoints, canvas: model.canvas.size, antialias: state.antialias, feather: state.selectionFeather), flags: flags)
            }
            lassoPoints = []
        case .quickSelect:
            model.endCoalescing()
            quickSelection = nil
        case .crop: cropUp()
        case .gradient:
            guard let start = dragStart, hypot(p.x - start.x, p.y - start.y) > 2 else { return }
            applyGradient(from: start, to: p)
        case .brush, .pencil, .pixel, .eraser, .smudge, .dodge, .burn, .sponge, .sharpenBrush, .softenBrush, .colorReplace, .clone, .heal:
            stroke?.finish(); stroke = nil; lastStrokeEnd = p
        case .remove: finishRemove()
        case .liquify: model.endCoalescing(); liquifyLast = nil
        case .warp: model.endCoalescing(); warpPointIndex = nil
        case .shape:
            guard let start = dragStart else { return }
            createShape(from: start, to: p, event: e)
        case .pen: penUp(p)
        case .freeformPen: finishFreeform()
        case .nodeEdit: model.endCoalescing(); nodeDragStart = nil
        case .artboard:
            guard let start = dragStart else { return }
            let r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).integral
            guard r.width > 4, r.height > 4 else { return }
            model.addLayer(Layer(name: model.uniqueName(for: String(localized: "Artboard")), content: .artboard(ArtboardContent(frame: r))), name: String(localized: "Add Artboard"))
        case .slice:
            guard let start = dragStart else { return }
            let r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).integral
            guard r.width > 2, r.height > 2 else { return }
            var c = model.canvas
            c.slices.append(ExportSlice(name: String(localized: "Slice \(c.slices.count + 1)"), rect: r))
            model.perform(String(localized: "Add Slice")) { model.setCanvas(c) }
        default: break
        }
    }

    // MARK: Keyboard

    func keyDown(_ e: NSEvent) -> Bool {
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch e.keyCode {
        case 53: // escape
            if state.tool == .pen { finishPen(); return true }
            if !polygonPoints.isEmpty { polygonPoints = []; canvas?.overlay.needsDisplay = true; return true }
            if state.cropState != nil && state.tool == .crop { state.tool = .move; return true }
            return false
        case 36, 76: // return
            if state.tool == .pen { finishPen(); return true }
            if state.tool == .crop { applyCrop(); return true }
            if state.tool == .polygonLasso, polygonPoints.count > 2 {
                commitSelection(SelectionEngine.polygon(polygonPoints, canvas: model.canvas.size), flags: []); polygonPoints = []; return true
            }
            return false
        case 51, 117: // delete
            if state.tool == .nodeEdit, let n = selectedNode, let id = model.activeLayerID, case .vector(var v)? = model.layer(id)?.content {
                v.convertToPath(); var path = v.customPath; path.removeNode(sub: n.sub, index: n.index); v.customPath = path
                model.perform(String(localized: "Delete Point")) { model.updateLayer(id) { $0.content = .vector(v) } }
                selectedNode = nil; return true
            }
            if model.selection != nil, let id = model.activeLayerID { model.clearSelection(id) } else { model.removeLayers(model.orderedSelection) }
            return true
        case 123, 124, 125, 126: // arrows nudge
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            let d: CGVector = e.keyCode == 123 ? CGVector(dx: -step, dy: 0) : e.keyCode == 124 ? CGVector(dx: step, dy: 0) : e.keyCode == 125 ? CGVector(dx: 0, dy: step) : CGVector(dx: 0, dy: -step)
            model.translate(model.orderedSelection, by: d, live: true)
            return true
        default: break
        }
        guard flags.isDisjoint(with: [.command, .control]) else { return false }
        switch chars {
        case "[": adjustBrushSize(flags.contains(.shift) ? 0 : -1, hardness: flags.contains(.shift) ? -0.1 : 0); return true
        case "]": adjustBrushSize(flags.contains(.shift) ? 0 : 1, hardness: flags.contains(.shift) ? 0.1 : 0); return true
        case "x": state.swapColors(); return true
        case "d": state.resetColors(); return true
        case "q": state.quickMask.toggle(); canvas?.redraw(); return true
        case "f": if flags.contains(.shift) { return false }; state.distractionFree.toggle(); return true
        default: break
        }
        if let c = chars.first, flags.isDisjoint(with: [.option]) {
            if let group = ToolGroup.all.first(where: { $0.tools.contains { $0.effectiveShortcut == c } }) {
                let members = group.tools
                if flags.contains(.shift), let i = members.firstIndex(of: state.tool) { state.tool = members[(i + 1) % members.count] }
                else { state.tool = state.lastInGroup[group.id] ?? members.first { $0.effectiveShortcut == c } ?? members[0] }
                return true
            }
        }
        return false
    }

    func adjustBrushSize(_ dir: Int, hardness: Double) {
        var b = state.brush
        if dir != 0 { b.size = max(1, min(5000, dir > 0 ? b.size * 1.15 + 1 : b.size / 1.15 - 1)) }
        if hardness != 0 { b.hardness = min(1, max(0, b.hardness + hardness)) }
        state.brush = b
        canvas?.overlay.needsDisplay = true
    }

    // MARK: Helpers

    func toView(_ p: CGPoint) -> CGPoint { canvas?.toView(p) ?? p }

    /// Composite (or active layer) pixels for sampling tools, cached per document revision.
    func sampleBuffer() -> PixelBuffer {
        if let c = sampleCache, c.revision == model.renderRevision { return c.buffer }
        let b = model.sampleBuffer(layer: model.activeLayerID, allLayers: state.sampleAllLayers)
        sampleCache = (model.renderRevision, b)
        return b
    }

    func sampleColor(_ p: CGPoint) -> LColor {
        let v = sampleBuffer().pixel(x: Int(p.x), y: Int(p.y))
        guard v.w > 0 else { return state.foreground }
        let space = model.canvas.colorProfile.storageColorSpace
        let cg = CGColor(colorSpace: space, components: [CGFloat(v.x / v.w), CGFloat(v.y / v.w), CGFloat(v.z / v.w), 1]) ?? CGColor(gray: 0, alpha: 1)
        return LColor(cgColor: cg) ?? state.foreground
    }

    func effectiveOp(_ flags: NSEvent.ModifierFlags) -> SelectionOp {
        if flags.contains(.shift) && flags.contains(.option) { return .intersect }
        if flags.contains(.shift) { return .add }
        if flags.contains(.option) { return .subtract }
        return state.selectionOp
    }

    func commitSelection(_ sel: RasterImage, flags: NSEvent.ModifierFlags) {
        let combined = SelectionEngine.combine(model.selection, sel, op: effectiveOp(flags))
        model.perform(String(localized: "Select")) { model.setSelection(SelectionEngine.isEmpty(combined) ? nil : combined) }
        canvas?.redraw()
    }

    func deselect() {
        guard model.selection != nil else { return }
        model.perform(String(localized: "Deselect")) { model.setSelection(nil) }
        canvas?.redraw()
    }

    func quickSelectDab(_ p: CGPoint, subtract: Bool) {
        let buf = sampleBuffer()
        quickSelection = SelectionEngine.quickSelect(buf, existing: quickSelection, center: p, radius: state.brushByTool[.quickSelect]?.size ?? 30, subtract: subtract)
        // Show progress live through the model's selection preview.
        if let q = quickSelection { model.perform(String(localized: "Quick Selection"), coalesce: "quickselect") { model.setSelection(q) } }
    }

    func activeRasterLayer(allowMask: Bool = true) -> LayerID? {
        guard let id = model.activeLayerID, let l = model.layer(id) else {
            state.showToast(String(localized: "Select a layer first."), symbol: "exclamationmark.triangle", style: .warning); return nil
        }
        if state.paintOnMask && allowMask, l.mask?.bitmap != nil { return id }
        guard l.canHoldPixels else {
            state.alert = EditorAlert(title: String(localized: "This layer can’t be painted"),
                                      message: String(localized: "“\(l.name)” is a \(l.content.kindName.lowercased()) layer. Rasterize it or add a new pixel layer to paint."),
                                      recovery: String(localized: "Choose Layer ▸ Rasterize, or press ⇧⌘N for a new layer."))
            return nil
        }
        if l.isLocked || l.lockPixels { state.showToast(String(localized: "“\(l.name)” is locked."), symbol: "lock", style: .warning); return nil }
        return id
    }

    func beginStroke(_ s: StrokeSample) {
        guard let id = activeRasterLayer(), var mode = state.tool.brushMode else { return }
        if state.tool == .sponge && state.spongeDesaturate { mode = .desaturate }
        var composite: PixelBuffer?
        if state.brush.sampleAllLayers && (mode == .clone || mode == .heal || mode == .smudge) { composite = sampleBuffer() }
        let color = state.tool == .eraser ? state.background : state.foreground
        stroke = BrushStroke(model: model, layerID: id, mode: mode, settings: state.brush, color: color, symmetry: state.symmetry,
                             cloneOffset: state.cloneOffset ?? .zero, paintMask: state.paintOnMask, sampledComposite: composite)
        stroke?.add(s)
    }

    // MARK: Move & transform

    enum TransformHandle: Equatable { case moveSelection, move, corner(Int), edge(Int), rotate, perspective(Int) }

    func selectionBounds() -> CGRect {
        model.orderedSelection.reduce(CGRect.null) { $0.union(model.layerBounds($1)) }
    }

    func hitHandle(_ vp: CGPoint) -> TransformHandle? {
        guard state.transformHandles, !model.orderedSelection.isEmpty else { return nil }
        let b = selectionBounds()
        guard !b.isNull else { return nil }
        let pts = CanvasOverlayView.handlePoints(b)
        for (i, pt) in pts.enumerated() {
            let v = toView(pt)
            if hypot(v.x - vp.x, v.y - vp.y) < 7 { return i % 2 == 0 ? .corner(i / 2) : .edge(i / 2) }
        }
        let vb = CGRect.bounding([b.origin, CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)].map { toView($0) })
        if vb.insetBy(dx: -22, dy: -22).contains(vp) && !vb.insetBy(dx: -4, dy: -4).contains(vp) { return .rotate }
        return nil
    }

    func moveDown(_ p: CGPoint, event: NSEvent) {
        let vp = lastViewPoint ?? .zero
        if let h = hitHandle(vp) {
            handle = event.modifierFlags.contains(.command) ? {
                if case .corner(let i) = h { return .perspective(i) }; return h
            }() : h
            transformStart = (Dictionary(uniqueKeysWithValues: model.orderedSelection.compactMap { id in model.layer(id).map { (id, $0) } }), selectionBounds())
            return
        }
        if state.autoSelectLayer, let hit = hitTest(p) {
            if event.modifierFlags.contains(.shift) { model.toggleSelection(hit) }
            else if !model.selectedLayerIDs.contains(hit) { model.select([hit]) }
        }
        if event.modifierFlags.contains(.option), !model.orderedSelection.isEmpty {
            // ⌥-drag duplicates.
            _ = model.duplicateLayers(model.orderedSelection)
        }
        moveTargets = model.orderedSelection
        moveAccumulated = .zero
        handle = .move
    }

    /// Top-most visible layer with opaque pixels (or shape coverage) under a point.
    func hitTest(_ p: CGPoint) -> LayerID? {
        let snap = model.snapshot()
        for id in model.allLayerIDs.reversed() {
            guard let l = model.layer(id), model.isEffectivelyVisible(id), !l.isContainer, !l.isAdjustmentLayer, !l.isLocked else { continue }
            if case .fill = l.content { continue }
            let b = model.layerBounds(id)
            guard b.contains(p) else { continue }
            switch l.content {
            case .raster(let rc):
                let local = p.applying(model.canvasTransform(of: id).inverted())
                if let r = snap.rasters[rc.raster], r.pixel(x: Int(local.x), y: Int(local.y)).w > 0.05 { return topAncestor(id) }
            case .vector(let v):
                let local = p.applying(model.canvasTransform(of: id).inverted())
                let tol = 4 / CGFloat(state.zoom)
                if v.path.cgPath.contains(local) || v.path.cgPath.copy(strokingWithWidth: tol + CGFloat(v.strokes.first?.width ?? 0), lineCap: .round, lineJoin: .round, miterLimit: 4).contains(local) { return topAncestor(id) }
            default:
                return topAncestor(id)
            }
        }
        return nil
    }

    /// When clicking a layer inside a collapsed group, select the group.
    func topAncestor(_ id: LayerID) -> LayerID {
        var cur = id
        for a in model.ancestors(of: id) { if let l = model.layer(a), l.isGroup, !l.isExpanded { cur = a } }
        return cur
    }

    func moveDragged(_ p: CGPoint, event: NSEvent) {
        guard let start = dragStart, let current = dragCurrent else { return }
        switch handle {
        case .move?:
            var d = CGVector(dx: p.x - start.x, dy: p.y - start.y)
            if event.modifierFlags.contains(.shift) { if abs(d.dx) > abs(d.dy) { d.dy = 0 } else { d.dx = 0 } }
            d = snapMove(d)
            let delta = CGVector(dx: (d.dx - moveAccumulated.dx).rounded(), dy: (d.dy - moveAccumulated.dy).rounded())
            if delta != .zero {
                model.translate(moveTargets, by: delta, live: true)
                moveAccumulated.dx += delta.dx; moveAccumulated.dy += delta.dy
            }
        case .corner(let i)?, .edge(let i)?:
            guard let ts = transformStart else { return }
            scaleLayers(ts, handleIndex: i, isCorner: { if case .corner = handle { return true }; return false }(), to: p, event: event)
        case .rotate?:
            guard let ts = transformStart else { return }
            let c = CGPoint(x: ts.bounds.midX, y: ts.bounds.midY)
            var a = atan2(p.y - c.y, p.x - c.x) - atan2(start.y - c.y, start.x - c.x)
            if event.modifierFlags.contains(.shift) { a = (a / (.pi / 12)).rounded() * (.pi / 12) }
            let t = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: a)).concatenating(CGAffineTransform(translationX: c.x, y: c.y))
            model.perform(String(localized: "Rotate"), coalesce: "rotate") {
                for (id, l) in ts.layers { var nl = l; nl.transform = l.transform.concatenating(parentAware(id, t)); model.setLayer(nl) }
            }
        case .perspective(let i)?:
            guard let ts = transformStart else { return }
            perspectiveDrag(ts, corner: i, to: p)
        default: break
        }
        _ = current
    }

    /// Converts a canvas-space transform into the equivalent change in a layer's parent space.
    func parentAware(_ id: LayerID, _ t: CGAffineTransform) -> CGAffineTransform {
        let pt = model.canvasTransform(of: id).concatenating((model.layer(id)?.transform ?? .identity).inverted())
        return pt.concatenating(t).concatenating(pt.inverted())
    }

    func scaleLayers(_ ts: (layers: [LayerID: Layer], bounds: CGRect), handleIndex i: Int, isCorner: Bool, to p: CGPoint, event: NSEvent) {
        let b = ts.bounds
        guard b.width > 0, b.height > 0 else { return }
        // Handle positions: corners 0 TL,1 TR,2 BR,3 BL; edges 0 top,1 right,2 bottom,3 left.
        let fromCenter = event.modifierFlags.contains(.option)
        var anchor: CGPoint
        var sx: CGFloat = 1, sy: CGFloat = 1
        if isCorner {
            let corners = [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)]
            anchor = fromCenter ? CGPoint(x: b.midX, y: b.midY) : corners[(i + 2) % 4]
            let orig = corners[i]
            sx = (p.x - anchor.x) / max(abs(orig.x - anchor.x), 1e-3) * (orig.x >= anchor.x ? 1 : -1)
            sy = (p.y - anchor.y) / max(abs(orig.y - anchor.y), 1e-3) * (orig.y >= anchor.y ? 1 : -1)
            let keepAspect = event.modifierFlags.contains(.shift) != UserDefaults.standard.bool(forKey: "LumeraFreeTransformDefault")
            if keepAspect { let s = max(abs(sx), abs(sy)); sx = s * (sx < 0 ? -1 : 1); sy = s * (sy < 0 ? -1 : 1) }
        } else {
            let edges = [CGPoint(x: b.midX, y: b.minY), CGPoint(x: b.maxX, y: b.midY), CGPoint(x: b.midX, y: b.maxY), CGPoint(x: b.minX, y: b.midY)]
            anchor = fromCenter ? CGPoint(x: b.midX, y: b.midY) : edges[(i + 2) % 4]
            let orig = edges[i]
            if i % 2 == 1 { sx = (p.x - anchor.x) / max(abs(orig.x - anchor.x), 1e-3) * (orig.x >= anchor.x ? 1 : -1) }
            else { sy = (p.y - anchor.y) / max(abs(orig.y - anchor.y), 1e-3) * (orig.y >= anchor.y ? 1 : -1) }
        }
        if abs(sx) < 0.01 { sx = sx < 0 ? -0.01 : 0.01 }
        if abs(sy) < 0.01 { sy = sy < 0 ? -0.01 : 0.01 }
        let t = CGAffineTransform(translationX: -anchor.x, y: -anchor.y).concatenating(CGAffineTransform(scaleX: sx, y: sy)).concatenating(CGAffineTransform(translationX: anchor.x, y: anchor.y))
        model.perform(String(localized: "Scale"), coalesce: "scale") {
            for (id, l) in ts.layers {
                var nl = l
                if case .artboard(var ab) = l.content { ab.frame = ab.frame.applying(t).standardized.integral; nl.content = .artboard(ab) }
                else { nl.transform = l.transform.concatenating(parentAware(id, t)) }
                model.setLayer(nl)
            }
        }
    }

    func perspectiveDrag(_ ts: (layers: [LayerID: Layer], bounds: CGRect), corner i: Int, to p: CGPoint) {
        guard ts.layers.count == 1, let (id, l) = ts.layers.first else {
            state.showToast(String(localized: "Perspective works on one layer at a time."), symbol: "info.circle"); return
        }
        let size: CGSize
        switch l.content {
        case .raster(let rc): size = model.rasters[rc.raster]?.size ?? .zero
        case .placed(let pc): size = pc.naturalSize
        case .raw(let rc): size = rc.naturalSize
        case .video(let vc): size = vc.naturalSize
        default:
            state.showToast(String(localized: "Perspective applies to image, placed, RAW and video layers. Rasterize this layer first."), symbol: "info.circle"); return
        }
        var pin = l.cornerPin ?? CornerPin(rect: CGRect(origin: .zero, size: size))
        let local = p.applying(model.canvasTransform(of: id).inverted())
        switch i { case 0: pin.topLeft = local; case 1: pin.topRight = local; case 2: pin.bottomRight = local; default: pin.bottomLeft = local }
        model.perform(String(localized: "Perspective"), coalesce: "perspective") { model.updateLayer(id) { $0.cornerPin = pin } }
    }

    /// Snaps a move delta to canvas edges/center, guides and other layers (smart guides).
    func snapMove(_ d: CGVector) -> CGVector {
        smartGuideLines = []
        guard state.snapping, let ts0 = moveTargets.first.map({ _ in selectionBounds() }), !ts0.isNull else { return d }
        let b = ts0.offsetBy(dx: d.dx - moveAccumulated.dx, dy: d.dy - moveAccumulated.dy)
        let threshold = 6 / CGFloat(state.zoom)
        var xs: [CGFloat] = [0, CGFloat(model.canvas.width) / 2, CGFloat(model.canvas.width)]
        var ys: [CGFloat] = [0, CGFloat(model.canvas.height) / 2, CGFloat(model.canvas.height)]
        for g in model.canvas.guides { if g.axis == .vertical { xs.append(g.position) } else { ys.append(g.position) } }
        if state.smartGuides {
            for id in model.allLayerIDs where !moveTargets.contains(id) && model.isEffectivelyVisible(id) {
                guard let l = model.layer(id), !l.isContainer, !l.isAdjustmentLayer else { continue }
                if case .fill = l.content { continue }
                let lb = model.layerBounds(id); if lb.isNull { continue }
                xs += [lb.minX, lb.midX, lb.maxX]; ys += [lb.minY, lb.midY, lb.maxY]
            }
        }
        var out = d
        var bestX: (CGFloat, CGFloat)?, bestY: (CGFloat, CGFloat)?
        for edge in [b.minX, b.midX, b.maxX] { for x in xs where abs(x - edge) < threshold && (bestX.map { abs(x - edge) < abs($0.0) } ?? true) { bestX = (x - edge, x) } }
        for edge in [b.minY, b.midY, b.maxY] { for y in ys where abs(y - edge) < threshold && (bestY.map { abs(y - edge) < abs($0.0) } ?? true) { bestY = (y - edge, y) } }
        if let bx = bestX { out.dx += bx.0; smartGuideLines.append((CGPoint(x: bx.1, y: -10000), CGPoint(x: bx.1, y: 10000))) }
        if let by = bestY { out.dy += by.0; smartGuideLines.append((CGPoint(x: -10000, y: by.1), CGPoint(x: 10000, y: by.1))) }
        return out
    }

    func moveUp() {
        model.endCoalescing()
        moveTargets = []; transformStart = nil
    }

    // MARK: Crop

    func cropDown(_ p: CGPoint, viewPoint vp: CGPoint, event e: NSEvent) {
        guard var cs = state.cropState else { state.cropState = CropState(rect: model.canvas.rect); return }
        if e.modifierFlags.contains(.command) { horizonLine = (p, p); return }
        let pts = CanvasOverlayView.handlePoints(cs.rect)
        cropHandle = pts.firstIndex { hypot(toView($0).x - vp.x, toView($0).y - vp.y) < 9 }
        cropStartRect = cs.rect
        if cropHandle == nil && !cs.rect.contains(p) { cs.rect = CGRect(origin: p, size: .zero); cropHandle = 4; cropStartRect = cs.rect }
        state.cropState = cs
    }

    func cropDragged(_ p: CGPoint, event e: NSEvent) {
        if let hl = horizonLine { horizonLine = (hl.0, p); return }
        guard var cs = state.cropState, let start = dragStart, let r0 = cropStartRect else { return }
        var r = r0
        if let h = cropHandle {
            switch h {
            case 0: r = CGRect(x: p.x, y: p.y, width: r0.maxX - p.x, height: r0.maxY - p.y)
            case 1: r = CGRect(x: r0.minX, y: p.y, width: r0.width, height: r0.maxY - p.y)
            case 2: r = CGRect(x: r0.minX, y: p.y, width: p.x - r0.minX, height: r0.maxY - p.y)
            case 3: r = CGRect(x: r0.minX, y: r0.minY, width: p.x - r0.minX, height: r0.height)
            case 4: r = CGRect(x: r0.minX, y: r0.minY, width: p.x - r0.minX, height: p.y - r0.minY)
            case 5: r = CGRect(x: r0.minX, y: r0.minY, width: r0.width, height: p.y - r0.minY)
            case 6: r = CGRect(x: p.x, y: r0.minY, width: r0.maxX - p.x, height: p.y - r0.minY)
            default: r = CGRect(x: p.x, y: r0.minY, width: r0.maxX - p.x, height: r0.height)
            }
            r = r.standardized
            if let a = cs.aspect, a > 0 { r.size.height = r.width / CGFloat(a) }
        } else {
            r = r0.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
        }
        cs.rect = r
        state.cropState = cs
    }

    func cropUp() {
        if let (a, b) = horizonLine, hypot(b.x - a.x, b.y - a.y) > 10 {
            var ang = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
            if ang > 45 { ang -= 180 } else if ang < -45 { ang += 180 }
            if var cs = state.cropState { cs.angle = Double(ang); state.cropState = cs }
        }
        horizonLine = nil; cropHandle = nil
    }

    func applyCrop() {
        guard let cs = state.cropState else { return }
        do {
            try model.crop(to: cs.rect.intersection(model.canvas.rect.insetBy(dx: -CGFloat(model.canvas.width), dy: -CGFloat(model.canvas.height))), deletePixels: cs.deletePixels, angle: cs.angle)
            state.cropState = CropState(rect: model.canvas.rect)
            state.tool = .move
            canvas?.zoomToFit()
        } catch { state.show(error: error, context: String(localized: "Crop")) }
    }

    // MARK: Fill, gradient, retouch

    func fill(at p: CGPoint) {
        guard let id = activeRasterLayer(allowMask: false) else { return }
        let buf = sampleBuffer()
        var region = SelectionEngine.magicWand(buf, seed: (Int(p.x), Int(p.y)), tolerance: state.fillTolerance, contiguous: state.wandContiguous, antialias: state.antialias)
        if let sel = model.selection { region = SelectionEngine.combine(sel, region, op: .intersect) ?? region }
        let saved = model.selection
        model.perform(String(localized: "Fill")) {
            model.setSelection(region)
            model.fillSelection(id, color: state.foreground)
            model.setSelection(saved)
        }
    }

    func applyGradient(from a: CGPoint, to b: CGPoint) {
        var g = state.gradientSpec
        g.type = state.gradientType
        if let id = model.activeLayerID, model.layer(id)?.canHoldPixels == true, !(model.layer(id)?.isLocked ?? true) {
            model.fillGradient(id, g, from: a, to: b)
        } else {
            g.start = CGPoint(x: a.x / CGFloat(model.canvas.width), y: a.y / CGFloat(model.canvas.height))
            g.end = CGPoint(x: b.x / CGFloat(model.canvas.width), y: b.y / CGFloat(model.canvas.height))
            model.addLayer(Layer(name: String(localized: "Gradient Fill"), content: .fill(.gradient(g))), name: String(localized: "Add Gradient Fill"))
        }
    }

    func paintRemoveMask(_ p: CGPoint) {
        guard var m = removeMask else { return }
        let r = (state.brushByTool[.remove]?.size ?? 40) / 2
        let rect = IntRect(x: Int(p.x - CGFloat(r)), y: Int(p.y - CGFloat(r)), width: Int(r * 2) + 1, height: Int(r * 2) + 1).intersection(m.bounds)
        guard !rect.isEmpty else { return }
        for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX where hypot(CGFloat(x) - p.x, CGFloat(y) - p.y) <= CGFloat(r) { m.setPixel(x: x, y: y, SIMD4(repeating: 1)) } }
        removeMask = m
    }

    func finishRemove() {
        guard let mask = removeMask, !SelectionEngine.isEmpty(mask) else { removeMask = nil; return }
        removeMask = nil
        let saved = model.selection
        model.perform(String(localized: "Remove Object")) { model.setSelection(mask) }
        state.run(String(localized: "Remove Object")) { [weak self] task in
            guard let self else { return }
            _ = try await self.model.contentAwareFill(sampleAllLayers: true) { p in Task { @MainActor in task.progress = p } }
            if let saved { self.model.perform(String(localized: "Restore Selection")) { self.model.setSelection(saved) } }
        }
    }

    func redEye(at p: CGPoint) {
        guard let id = activeRasterLayer(allowMask: false), let rid = model.layer(id)?.content.rasterID, var r = model.rasters[rid] else { return }
        let local = p.applying(model.canvasTransform(of: id).inverted())
        let radius = max(6, (state.brushByTool[.brush]?.size ?? 30) / 2)
        let rect = IntRect(x: Int(local.x - CGFloat(radius)), y: Int(local.y - CGFloat(radius)), width: Int(radius * 2), height: Int(radius * 2)).intersection(r.bounds)
        var changed = 0
        r.freezeAll()
        for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX {
            let px = r.pixel(x: x, y: y)
            guard px.w > 0 else { continue }
            let c = px / px.w
            let redness = c.x - max(c.y, c.z)
            if redness > 0.15 && c.x > 0.3 && hypot(CGFloat(x) - local.x, CGFloat(y) - local.y) <= CGFloat(radius) {
                let v = (c.y + c.z) / 2 * 0.8
                r.setPixel(x: x, y: y, SIMD4(v, v * 0.95, v * 0.95, 1) * px.w)
                changed += 1
            }
        } }
        guard changed > 0 else { state.showToast(String(localized: "No red-eye found at that spot."), symbol: "eye"); return }
        model.perform(String(localized: "Red Eye")) { model.setRaster(rid, r) }
    }

    // MARK: Liquify & warp

    func ensureLiquifyField() {
        guard let id = model.activeLayerID, let l = model.layer(id) else { return }
        guard l.liquify == nil else { return }
        let size: CGSize
        switch l.content {
        case .raster(let rc): size = model.rasters[rc.raster]?.size ?? model.canvas.size
        case .placed(let pc): size = pc.naturalSize
        case .raw(let rc): size = rc.naturalSize
        case .video(let vc): size = vc.naturalSize
        default:
            state.showToast(String(localized: "Liquify works on image, placed, RAW and video layers."), symbol: "info.circle", style: .warning); return
        }
        let spacing = max(6, Double(max(size.width, size.height)) / 256)
        model.perform(String(localized: "Liquify"), coalesce: "liquify:\(id)") { model.updateLayer(id) { $0.liquify = LiquifyField(extent: CGRect(origin: .zero, size: size), spacing: spacing) } }
    }

    func liquifyDrag(_ p: CGPoint, pressure: Double) {
        guard let id = model.activeLayerID, var field = model.layer(id)?.liquify, let last = liquifyLast else { return }
        let inv = model.canvasTransform(of: id).inverted()
        let lp = p.applying(inv), ll = last.applying(inv)
        let b = state.brushByTool[.liquify] ?? BrushSettings()
        let steps = max(1, Int(hypot(lp.x - ll.x, lp.y - ll.y) / max(2, CGFloat(b.size) * 0.1)))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let c = CGPoint(x: ll.x + (lp.x - ll.x) * t, y: ll.y + (lp.y - ll.y) * t)
            Liquify.dab(&field, brush: state.liquifyBrush, center: c, delta: CGVector(dx: (lp.x - ll.x) / CGFloat(steps), dy: (lp.y - ll.y) / CGFloat(steps)), radius: b.size / 2, pressure: b.strength * pressure)
        }
        liquifyLast = p
        model.perform(String(localized: "Liquify"), coalesce: "liquify:\(id)") { model.updateLayer(id) { $0.liquify = field } }
    }

    func warpDown(_ p: CGPoint) {
        guard let id = model.activeLayerID, let l = model.layer(id) else { return }
        var mesh = l.warp
        if mesh == nil {
            let b = model.layerBounds(id)
            guard !b.isNull else { return }
            let local = b.applying(model.canvasTransform(of: id).inverted())
            mesh = WarpMesh(rect: local, columns: 4, rows: 4)
            model.perform(String(localized: "Mesh Warp"), coalesce: "warp:\(id)") { model.updateLayer(id) { $0.warp = mesh } }
        }
        guard let m = mesh else { return }
        let t = model.canvasTransform(of: id)
        warpPointIndex = m.points.enumerated().min { hypot($0.element.applying(t).x - p.x, $0.element.applying(t).y - p.y) < hypot($1.element.applying(t).x - p.x, $1.element.applying(t).y - p.y) }
            .flatMap { hypot($0.element.applying(t).x - p.x, $0.element.applying(t).y - p.y) * CGFloat(state.zoom) < 14 ? $0.offset : nil }
    }

    func warpDrag(_ p: CGPoint) {
        guard let id = model.activeLayerID, var mesh = model.layer(id)?.warp, let i = warpPointIndex else { return }
        mesh.points[i] = p.applying(model.canvasTransform(of: id).inverted())
        model.perform(String(localized: "Mesh Warp"), coalesce: "warp:\(id)") { model.updateLayer(id) { $0.warp = mesh } }
    }

    // MARK: Shapes & paths

    func createShape(from a: CGPoint, to b: CGPoint, event e: NSEvent) {
        var r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        if e.modifierFlags.contains(.shift) { let m = max(r.width, r.height); r.size = CGSize(width: m, height: m) }
        if e.modifierFlags.contains(.option) { r = CGRect(x: a.x - r.width, y: a.y - r.height, width: r.width * 2, height: r.height * 2) }
        if r.width < 3 && r.height < 3 { r = CGRect(x: a.x - 50, y: a.y - 50, width: 100, height: 100) }
        let isLine: Bool = { if case .line = state.shapeKind { return true }; return false }()
        if isLine { r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: 0.001) }
        var v = VectorContent(shape: state.shapeKind, frame: r)
        if isLine {
            v = VectorContent(shape: .path, frame: r, customPath: VectorPath(subpaths: [SubPath(nodes: [PathNode(a), PathNode(b)], isClosed: false)]),
                              strokes: [LumeraKit.StrokeStyle(paint: .color(state.foreground), width: 4)])
        } else {
            v.fills = [FillStyle(paint: .color(state.foreground))]
        }
        model.addLayer(Layer(name: model.uniqueName(for: state.shapeKind.displayName), content: .vector(v)), name: String(localized: "Add Shape"))
    }

    func penDown(_ p: CGPoint, event e: NSEvent) {
        if penPath == nil { penPath = VectorPath(subpaths: [SubPath(nodes: [], isClosed: false)]) }
        guard var path = penPath, var sp = path.subpaths.last else { return }
        if let first = sp.nodes.first, sp.nodes.count > 1, hypot(toView(first.point).x - (lastViewPoint?.x ?? 0), toView(first.point).y - (lastViewPoint?.y ?? 0)) < 8 {
            sp.isClosed = true
            path.subpaths[path.subpaths.count - 1] = sp
            penPath = path
            finishPen()
            return
        }
        sp.nodes.append(PathNode(p))
        path.subpaths[path.subpaths.count - 1] = sp
        penPath = path
        penDragging = true
    }

    func penDrag(_ p: CGPoint) {
        guard penDragging, var path = penPath, var sp = path.subpaths.last, var n = sp.nodes.last else { return }
        n.kind = .symmetric
        n.setOutControl(p)
        sp.nodes[sp.nodes.count - 1] = n
        path.subpaths[path.subpaths.count - 1] = sp
        penPath = path
    }

    func penUp(_ p: CGPoint) { penDragging = false }

    func finishPen() {
        defer { penPath = nil; canvas?.overlay.needsDisplay = true }
        guard let path = penPath, path.nodeCount >= 2 else { return }
        let closed = path.subpaths.last?.isClosed ?? false
        let v = VectorContent(shape: .path, frame: path.bounds, customPath: path,
                              fills: closed && state.penShapeFill ? [FillStyle(paint: .color(state.foreground))] : [],
                              strokes: closed && state.penShapeFill ? [] : [LumeraKit.StrokeStyle(paint: .color(state.foreground), width: 3)])
        model.addLayer(Layer(name: model.uniqueName(for: String(localized: "Path")), content: .vector(v)), name: String(localized: "Add Path"))
    }

    func finishFreeform() {
        defer { freeformPoints = [] }
        guard freeformPoints.count > 3 else { return }
        let simplified = PathSmoothing.simplify(freeformPoints, tolerance: 1.5 / max(CGFloat(state.zoom), 0.05))
        let path = PathSmoothing.smooth(simplified)
        let v = VectorContent(shape: .path, frame: path.bounds, customPath: path, strokes: [LumeraKit.StrokeStyle(paint: .color(state.foreground), width: max(1, state.brushByTool[.brush]?.size ?? 4) / 4)])
        model.addLayer(Layer(name: model.uniqueName(for: String(localized: "Freeform")), content: .vector(v)), name: String(localized: "Add Freeform Path"))
    }

    func activeVector() -> (LayerID, VectorContent, CGAffineTransform)? {
        guard let id = model.activeLayerID, case .vector(let v)? = model.layer(id)?.content else { return nil }
        return (id, v, model.canvasTransform(of: id))
    }

    func nodeDown(_ p: CGPoint, event e: NSEvent) {
        guard let (id, v, t) = activeVector() else {
            if let hit = hitTest(p) { model.select([hit]) }
            return
        }
        let local = p.applying(t.inverted())
        let tol = 8 / CGFloat(state.zoom)
        var path = v.path
        // Handles first.
        for (s, sp) in path.subpaths.enumerated() {
            for (i, n) in sp.nodes.enumerated() {
                if let h = n.inControl, hypot(h.x - local.x, h.y - local.y) < tol { selectedNode = (s, i, .inHandle); nodeDragStart = path; return }
                if let h = n.outControl, hypot(h.x - local.x, h.y - local.y) < tol { selectedNode = (s, i, .outHandle); nodeDragStart = path; return }
            }
        }
        if let n = path.nearestNode(to: local, tolerance: tol) {
            selectedNode = (n.sub, n.index, .anchor); nodeDragStart = path
            if e.clickCount == 2 {
                // Double-click toggles corner/smooth.
                var vv = v; vv.convertToPath()
                var node = vv.customPath.subpaths[n.sub].nodes[n.index]
                if node.inControl == nil && node.outControl == nil {
                    let prev = vv.customPath.subpaths[n.sub].nodes[(n.index - 1 + vv.customPath.subpaths[n.sub].nodes.count) % vv.customPath.subpaths[n.sub].nodes.count].point
                    let next = vv.customPath.subpaths[n.sub].nodes[(n.index + 1) % vv.customPath.subpaths[n.sub].nodes.count].point
                    let dir = CGPoint(x: (next.x - prev.x) / 4, y: (next.y - prev.y) / 4)
                    node.inControl = CGPoint(x: node.point.x - dir.x, y: node.point.y - dir.y); node.outControl = CGPoint(x: node.point.x + dir.x, y: node.point.y + dir.y); node.kind = .smooth
                } else { node.inControl = nil; node.outControl = nil; node.kind = .corner }
                vv.customPath.subpaths[n.sub].nodes[n.index] = node
                model.perform(String(localized: "Convert Point")) { model.updateLayer(id) { $0.content = .vector(vv) } }
            }
            return
        }
        if e.modifierFlags.contains(.option), let seg = path.nearestSegment(to: local, tolerance: tol) {
            var vv = v; vv.convertToPath(); path = vv.customPath
            path.insertNode(sub: seg.sub, segment: seg.segment, t: seg.t)
            vv.customPath = path
            model.perform(String(localized: "Add Point")) { model.updateLayer(id) { $0.content = .vector(vv) } }
            selectedNode = (seg.sub, seg.segment + 1, .anchor)
            return
        }
        selectedNode = nil
        if let hit = hitTest(p), hit != id { model.select([hit]) }
    }

    func nodeDrag(_ p: CGPoint, event e: NSEvent) {
        guard let (id, v, t) = activeVector(), let sel = selectedNode else { return }
        let local = p.applying(t.inverted())
        var vv = v; vv.convertToPath()
        guard vv.customPath.subpaths.indices.contains(sel.sub), vv.customPath.subpaths[sel.sub].nodes.indices.contains(sel.index) else { return }
        var n = vv.customPath.subpaths[sel.sub].nodes[sel.index]
        switch sel.part {
        case .anchor: n.translate(dx: local.x - n.point.x, dy: local.y - n.point.y)
        case .inHandle: if e.modifierFlags.contains(.option) { n.kind = .disconnected }; n.setInControl(local)
        case .outHandle: if e.modifierFlags.contains(.option) { n.kind = .disconnected }; n.setOutControl(local)
        }
        vv.customPath.subpaths[sel.sub].nodes[sel.index] = n
        model.perform(String(localized: "Edit Path"), coalesce: "node:\(id)") { model.updateLayer(id) { $0.content = .vector(vv) } }
    }

    // MARK: Text

    func textDown(_ p: CGPoint, event e: NSEvent) {
        if let hit = hitTest(p), case .text = model.layer(hit)?.content {
            model.select([hit]); state.editingTextLayer = hit; return
        }
        let attrs = state.textDefaults
        var a = attrs; a.color = state.foreground
        let content = TextContent(runs: [TextRun(String(localized: "Text"), a)], mode: .point(origin: p))
        let id = model.addLayer(Layer(name: String(localized: "Text"), content: .text(content)), name: String(localized: "Add Text"))
        state.editingTextLayer = id
    }

    // MARK: Select and Mask brush

    func selectMaskBrush(_ p: CGPoint, event: NSEvent, begin: Bool) {
        guard let sm = state.selectMask, var work = sm.working ?? sm.original else { return }
        let r = sm.brushSize / 2
        let rect = IntRect(x: Int(p.x - CGFloat(r)), y: Int(p.y - CGFloat(r)), width: Int(r * 2) + 1, height: Int(r * 2) + 1).intersection(work.bounds)
        guard !rect.isEmpty else { return }
        switch sm.brush {
        case .add, .subtract:
            let v: Float = sm.brush == .add && !event.modifierFlags.contains(.option) ? 1 : 0
            for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX {
                let d = hypot(CGFloat(x) - p.x, CGFloat(y) - p.y) / CGFloat(r)
                guard d <= 1 else { continue }
                let cur = work.pixel(x: x, y: y).x
                let k = Float(1 - d * d)
                work.setPixel(x: x, y: y, SIMD4(repeating: cur + (v - cur) * k))
            } }
        case .refine:
            // Edge-aware refinement confined to the brushed area.
            let buf = sampleBuffer()
            let grown = IntRect(x: rect.x - 8, y: rect.y - 8, width: rect.width + 16, height: rect.height + 16).intersection(work.bounds)
            var localMask = RasterImage(width: grown.width, height: grown.height, layout: .gray8)
            localMask.write(work.read(region: grown), at: (0, 0))
            var guide = PixelBuffer(width: grown.width, height: grown.height, layout: buf.layout)
            for y in 0..<grown.height { for x in 0..<grown.width { guide.setPixel(x: x, y: y, buf.pixel(x: grown.x + x, y: grown.y + y)) } }
            let refined = SelectionEngine.refine(localMask, guide: guide, radius: max(2, Int(sm.radius)), epsilon: 5e-4)
            for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX where hypot(CGFloat(x) - p.x, CGFloat(y) - p.y) <= CGFloat(r) {
                work.setPixel(x: x, y: y, refined.pixel(x: x - grown.x, y: y - grown.y))
            } }
        }
        sm.working = work
        canvas?.redraw()
    }
}

/// Path simplification (Ramer–Douglas–Peucker) and Catmull-Rom → Bézier smoothing.
enum PathSmoothing {
    static func simplify(_ pts: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        func perp(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let len = hypot(dx, dy)
            return len < 1e-6 ? hypot(p.x - a.x, p.y - a.y) : abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / len
        }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        var stack = [(0, pts.count - 1)]
        while let (s, e) = stack.popLast() {
            var maxD: CGFloat = 0, idx = s
            for i in (s + 1)..<e { let d = perp(pts[i], pts[s], pts[e]); if d > maxD { maxD = d; idx = i } }
            if maxD > tolerance { keep[idx] = true; stack.append((s, idx)); stack.append((idx, e)) }
        }
        return pts.enumerated().filter { keep[$0.offset] }.map(\.element)
    }

    static func smooth(_ pts: [CGPoint]) -> VectorPath {
        guard pts.count > 2 else { return VectorPath(subpaths: [SubPath(nodes: pts.map { PathNode($0) }, isClosed: false)]) }
        var nodes = pts.map { PathNode($0, kind: .smooth) }
        for i in 0..<pts.count {
            let p0 = pts[max(0, i - 1)], p2 = pts[min(pts.count - 1, i + 1)]
            let t = CGPoint(x: (p2.x - p0.x) / 6, y: (p2.y - p0.y) / 6)
            if i > 0 { nodes[i].inControl = CGPoint(x: pts[i].x - t.x, y: pts[i].y - t.y) }
            if i < pts.count - 1 { nodes[i].outControl = CGPoint(x: pts[i].x + t.x, y: pts[i].y + t.y) }
        }
        return VectorPath(subpaths: [SubPath(nodes: nodes, isClosed: false)])
    }
}
