import AppKit
import MetalKit
import CoreImage
import LumeraKit
import os

/// The artwork canvas. Renders the document composite with Core Image directly into a
/// Metal drawable (on demand, tear-free), and routes input to the active tool.
final class CanvasView: MTKView {
    let state: EditorState
    let overlay: CanvasOverlayView
    let interaction: CanvasInteraction
    private var cached: (key: String, image: CIImage)?
    private var cachedBefore: (key: String, image: CIImage)?
    private var antsTimer: Timer?
    private(set) var antsPhase: CGFloat = 0
    private var hasFitted = false
    /// Keeps re-fitting while the window settles, until the user zooms or pans.
    var userAdjustedView = false
    private var trackingArea: NSTrackingArea?
    private var spaceHeld = false
    private var observers: [any NSObjectProtocol] = []
    var lastFrameMs: Double = 0
    var cursorViewPoint: CGPoint?
    var isInteracting = false

    init(state: EditorState) {
        self.state = state
        overlay = CanvasOverlayView()
        interaction = CanvasInteraction(state: state)
        super.init(frame: .zero, device: RenderDevice.shared.device)
        interaction.canvas = self
        overlay.canvas = self
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        framebufferOnly = false
        colorPixelFormat = .rgba16Float
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
        clearColor = MTLClearColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
        if let layer = layer as? CAMetalLayer {
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            layer.wantsExtendedDynamicRangeContent = false
            layer.isOpaque = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("canvas")
        state.requestRedraw = { [weak self] in self?.redraw() }
        state.zoomToFitHandler = { [weak self] in self?.zoomToFit() }
        state.zoomToRectHandler = { [weak self] r in self?.zoom(to: r) }
        observers.append(NotificationCenter.default.addObserver(forName: VideoFrameCache.frameReady, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateComposite() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .lumeraApplyCrop, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.window?.isKeyWindow ?? false { self?.interaction.applyCrop() } }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .lumeraFinishPen, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.window?.isKeyWindow ?? false { self?.interaction.finishPen() } }
        })
        registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType("public.jpeg")])
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityLabel() -> String? { state.canvasAccessibilityDescription }
    override func accessibilityHelp() -> String? { state.tool.helpText }

    // MARK: Invalidation

    func invalidateComposite() { cached = nil; cachedBefore = nil; redraw() }

    func redraw() {
        needsDisplay = true
        overlay.needsDisplay = true
        updateAntsTimer()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        state.viewportSize = newSize
        if !userAdjustedView && newSize.width > 50 && newSize.height > 50 { hasFitted = true; zoomToFit() }
        redraw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Re-fit once the window has settled into its final size.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            if let self, !self.userAdjustedView { self.zoomToFit() }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let layer = layer as? CAMetalLayer, let cs = window?.screen?.colorSpace?.cgColorSpace {
            // Match the display's gamut; linear extended variant keeps 16-bit precision.
            layer.colorspace = cs.name == CGColorSpace.displayP3 || cs.name == CGColorSpace.extendedDisplayP3 ? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) : CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        }
        invalidateComposite()
    }

    // MARK: View transform

    var backing: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Canvas (document) space → view points (y-down).
    var docToView: CGAffineTransform {
        let c = CGPoint(x: CGFloat(state.model.canvas.width) / 2, y: CGFloat(state.model.canvas.height) / 2)
        var t = CGAffineTransform(translationX: -c.x, y: -c.y)
        if state.mirrored { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        t = t.concatenating(CGAffineTransform(rotationAngle: CGFloat(state.viewRotation * .pi / 180)))
        t = t.concatenating(CGAffineTransform(scaleX: CGFloat(state.zoom), y: CGFloat(state.zoom)))
        t = t.concatenating(CGAffineTransform(translationX: bounds.midX + state.pan.x, y: bounds.midY + state.pan.y))
        return t
    }

    func toDoc(_ viewPoint: CGPoint) -> CGPoint { viewPoint.applying(docToView.inverted()) }
    func toView(_ docPoint: CGPoint) -> CGPoint { docPoint.applying(docToView) }

    /// Visible document rectangle.
    var visibleDocRect: CGRect { bounds.applying(docToView.inverted()) }

    func zoomToFit() {
        let c = state.model.canvas
        guard bounds.width > 20, bounds.height > 20, c.width > 0, c.height > 0 else { return }
        // Leave room for the floating HUD (top) and contextual strip (bottom).
        let z = min((bounds.width - 56) / CGFloat(c.width), (bounds.height - 130) / CGFloat(c.height))
        state.zoom = Double(max(0.01, min(z, 16)))
        state.pan = CGPoint(x: 0, y: -8)
        state.viewRotation = 0
        redraw()
    }

    func zoom(to docRect: CGRect) {
        guard docRect.width > 1, docRect.height > 1 else { return }
        let z = min((bounds.width - 40) / docRect.width, (bounds.height - 40) / docRect.height)
        state.zoom = Double(min(max(z, 0.01), 64))
        let c = CGPoint(x: CGFloat(state.model.canvas.width) / 2, y: CGFloat(state.model.canvas.height) / 2)
        let offset = CGPoint(x: (c.x - docRect.midX) * CGFloat(state.zoom), y: (c.y - docRect.midY) * CGFloat(state.zoom))
        state.pan = offset
        redraw()
    }

    /// Zooms keeping `anchor` (view point) fixed.
    func setZoom(_ z: Double, anchor: CGPoint) {
        userAdjustedView = true
        let clamped = min(max(z, 0.01), 64)
        let docAnchor = toDoc(anchor)
        state.zoom = clamped
        let moved = toView(docAnchor)
        state.pan.x += anchor.x - moved.x
        state.pan.y += anchor.y - moved.y
        redraw()
    }

    static let zoomSteps: [Double] = [0.01, 0.02, 0.03, 0.05, 0.0833, 0.125, 0.1667, 0.25, 0.333, 0.5, 0.667, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64]
    func zoomStep(_ dir: Int, anchor: CGPoint? = nil) {
        let a = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let next = dir > 0 ? Self.zoomSteps.first { $0 > state.zoom * 1.001 } : Self.zoomSteps.last { $0 < state.zoom * 0.999 }
        setZoom(next ?? state.zoom, anchor: a)
    }

    // MARK: Rendering

    /// One canvas frame (pasteboard, checkerboard, composite and selection) in view pixels, y-down.
    func frameImage(pixelSize pxSize: CGSize) -> CIImage {
        let scale = backing
        let viewRect = CGRect(origin: .zero, size: pxSize)
        let docToPx = docToView.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let pxPerDoc = CGFloat(state.zoom) * scale
        let interactive = isInteracting
        let tierScale = interactive ? QualityGovernor.shared.interactivePreviewScale : 1
        let renderScale = Double(min(1, pxPerDoc)) * tierScale
        let canvasRect = CGRect(x: 0, y: 0, width: state.model.canvas.width, height: state.model.canvas.height)
        let visible = viewRect.applying(docToPx.inverted()).intersection(canvasRect.insetBy(dx: -64, dy: -64))
        let residual = CGAffineTransform(scaleX: CGFloat(1 / renderScale), y: CGFloat(1 / renderScale)).concatenating(docToPx)

        // Pasteboard.
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let contrast: ColorSchemeContrastValue = AccessibilityPrefs.increaseContrast ? .increased : .standard
        let paste = LM.pasteboardNS(dark: dark, increased: contrast == .increased)
        var out = CIImage(color: CIColor(color: paste) ?? .gray).cropped(to: viewRect)

        // Canvas backdrop (transparency checkerboard) masked to the canvas quad.
        let canvasQuad = CIImage(color: .white).cropped(to: canvasRect).transformed(by: docToPx)
        let checker = Kernels.checkerboardImage(size: 8 * scale, light: dark ? 0.32 : 1.0, darkTone: dark ? 0.24 : 0.86).cropped(to: viewRect)
        out = checker.applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": canvasQuad]).composited(over: out)

        // Composite.
        let snap = state.model.snapshot()
        let region = visible.isNull || visible.isEmpty ? nil : visible.applying(CGAffineTransform(scaleX: CGFloat(renderScale), y: CGFloat(renderScale)))
        let regionKey = region.map { "\(Int($0.minX / 256)),\(Int($0.minY / 256)),\(Int($0.width / 256)),\(Int($0.height / 256))" } ?? "all"
        let solo = state.isolatedLayer
        let key = "\(snap.revision):\(renderScale):\(regionKey):\(solo?.uuidString ?? "-"):\(state.timelineTime)"
        var comp: CIImage
        if let c = cached, c.key == key { comp = c.image } else {
            let req = RenderRequest(scale: renderScale, region: region, soloLayer: solo, time: hasVideo ? state.timelineTime : nil, interactive: interactive)
            comp = Compositor.shared.render(snap, req)
            if state.compareMode == .off {
                // Cache the finished graph so pans and overlay-only redraws reuse it.
                comp = comp.insertingIntermediate(cache: true)
            }
            cached = (key, comp)
        }
        var before: CIImage?
        if state.compareMode != .off {
            if let b = cachedBefore, b.key == key { before = b.image } else {
                let req = RenderRequest(scale: renderScale, region: region, soloLayer: solo, bypassAdjustments: true, time: hasVideo ? state.timelineTime : nil, interactive: interactive)
                before = Compositor.shared.render(snap, req)
                cachedBefore = (key, before ?? CIImage.empty())
            }
        }
        comp = proofed(comp)
        var shown = comp
        if state.compareMode == .before, let before { shown = before }
        var placed = shown.transformed(by: residual)
        if pxPerDoc >= 2 { placed = shown.samplingNearest().transformed(by: residual) }
        if state.compareMode == .split, let before {
            let splitX = viewRect.width * CGFloat(state.splitPosition)
            let left = (pxPerDoc >= 2 ? before.samplingNearest() : before).transformed(by: residual).cropped(to: CGRect(x: 0, y: 0, width: splitX, height: viewRect.height))
            placed = left.composited(over: placed.cropped(to: CGRect(x: splitX, y: 0, width: viewRect.width - splitX, height: viewRect.height)))
        }
        // Bound the composite by the canvas quad with a compositing mask (as for the checkerboard):
        // at some zoom levels Core Image dropped the crop of infinite fill/gradient sources and
        // the document's fills spilled across the pasteboard.
        out = placed.cropped(to: viewRect).applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": canvasQuad]).composited(over: out)

        // Selection visualization.
        if let sel = state.selectMask?.working ?? state.model.selection {
            let selImg = sel.ciImage(colorSpace: nil).yDown(height: CGFloat(sel.height))
                .composited(over: CIImage(color: .black).cropped(to: canvasRect)).transformed(by: docToPx)
            if state.selectMask != nil {
                out = SelectMaskRenderer.apply(state.selectMask?.viewMode ?? .overlay, selection: selImg, image: out, viewRect: viewRect, canvasQuad: canvasQuad)
            } else if state.quickMask {
                let red = CIImage(color: CIColor(red: 1, green: 0.15, blue: 0.2, alpha: 0.5)).cropped(to: viewRect)
                let unselected = CIImage(color: .white).cropped(to: viewRect).masked(by: selImg, density: 1, inverted: true)
                out = red.masked(by: unselected).composited(over: out)
            } else {
                out = marchingAnts(selImg, viewRect: viewRect).composited(over: out)
            }
        }

        return out
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let drawable = currentDrawable, let queue = RenderDevice.shared.displayQueue, let cb = queue.makeCommandBuffer() else { return }
        let sw = Stopwatch()
        let signpost = LumeraTrace.signposter.beginInterval("CanvasFrame")
        defer { LumeraTrace.signposter.endInterval("CanvasFrame", signpost) }
        let out = frameImage(pixelSize: drawableSize)
        let dest = CIRenderDestination(mtlTexture: drawable.texture, commandBuffer: cb)
        // Lumera's render space is y-down; the Metal texture origin is top-left, so no extra flip.
        dest.isFlipped = false
        dest.colorSpace = (layer as? CAMetalLayer)?.colorspace
        do {
            try RenderDevice.shared.displayContext.startTask(toRender: out, to: dest)
        } catch {
            LumeraTrace.render.error("Canvas render failed: \(error.localizedDescription, privacy: .public)")
        }
        cb.present(drawable)
        cb.commit()
        lastFrameMs = sw.milliseconds
        PerformanceMonitor.shared.recordFrame(ms: lastFrameMs)
    }

    var hasVideo: Bool { state.model.layers.values.contains { if case .video = $0.content { return true }; return false } }

    /// Soft proofing: convert to the proof profile (clipping out-of-gamut colors) and back,
    /// optionally painting out-of-gamut pixels with a warning color.
    func proofed(_ img: CIImage) -> CIImage {
        guard let proof = state.softProof else { return img }
        let space = proof.cgColorSpace
        let converted = img.matchedFromWorkingSpace(to: space) ?? img
        if state.gamutWarning { return Kernels.gamutWarning(original: img, converted: converted) }
        let clipped = converted.applyingFilter("CIColorClamp").matchedToWorkingSpace(from: space) ?? img
        return clipped
    }

    func marchingAnts(_ sel: CIImage, viewRect: CGRect) -> CIImage {
        let edge = sel.applyingFilter("CIMorphologyGradient", parameters: ["inputRadius": 1.0])
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.25])
        let stripes = (CIFilter(name: "CIStripesGenerator", parameters: ["inputWidth": 4 * backing, "inputColor0": CIColor.black, "inputColor1": CIColor.white, "inputSharpness": 1, "inputCenter": CIVector(x: antsPhase, y: 0)])?.outputImage ?? CIImage(color: .white))
            .transformed(by: CGAffineTransform(rotationAngle: .pi / 4)).cropped(to: viewRect)
        return stripes.masked(by: edge)
    }

    func updateAntsTimer() {
        let need = state.model.selection != nil && state.selectMask == nil && !state.quickMask && !AccessibilityPrefs.reduceMotion
        if need && antsTimer == nil {
            antsTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return } // the document was closed
                MainActor.assumeIsolated {
                    // Nothing to animate while the window is hidden or covered.
                    guard self.window?.occlusionState.contains(.visible) == true else { return }
                    self.antsPhase += 2 * self.backing
                    self.needsDisplay = true
                }
            }
        } else if !need, let t = antsTimer { t.invalidate(); antsTimer = nil }
    }

    // MARK: Input

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(t); trackingArea = t
    }

    func sample(_ e: NSEvent) -> StrokeSample {
        let vp = convert(e.locationInWindow, from: nil)
        let isTablet = e.subtype == .tabletPoint || e.pointingDeviceType == .pen
        let pressure = isTablet ? Double(e.pressure) : 1
        let tilt = isTablet ? e.tilt : .zero
        return StrokeSample(point: toDoc(vp), pressure: max(0.02, pressure), tiltX: Double(tilt.x), tiltY: Double(tilt.y), time: e.timestamp)
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let vp = convert(e.locationInWindow, from: nil)
        if state.compareMode == .split, abs(vp.x - bounds.width * CGFloat(state.splitPosition)) < 8 {
            interaction.beginSplitDrag(); return
        }
        isInteracting = true
        if spaceHeld { interaction.beginPan(vp); return }
        interaction.mouseDown(sample(e), viewPoint: vp, event: e)
    }

    override func mouseDragged(with e: NSEvent) {
        let vp = convert(e.locationInWindow, from: nil)
        cursorViewPoint = vp
        interaction.mouseDragged(sample(e), viewPoint: vp, event: e)
        overlay.needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        let vp = convert(e.locationInWindow, from: nil)
        interaction.mouseUp(sample(e), viewPoint: vp, event: e)
        isInteracting = false
        invalidateComposite()
    }

    override func tabletPoint(with e: NSEvent) { mouseDragged(with: e) }

    override func rightMouseDown(with e: NSEvent) {
        let menu = CanvasContextMenu.make(state: state, docPoint: toDoc(convert(e.locationInWindow, from: nil)))
        NSMenu.popUpContextMenu(menu, with: e, for: self)
    }

    override func mouseMoved(with e: NSEvent) {
        cursorViewPoint = convert(e.locationInWindow, from: nil)
        interaction.hover(toDoc(cursorViewPoint ?? .zero), event: e)
        overlay.needsDisplay = true
    }

    override func mouseExited(with e: NSEvent) { cursorViewPoint = nil; overlay.needsDisplay = true; NSCursor.arrow.set() }

    override func cursorUpdate(with event: NSEvent) { interaction.cursor().set() }

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.option) {
            let factor = exp(-Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1))
            setZoom(state.zoom * factor, anchor: convert(e.locationInWindow, from: nil))
        } else {
            userAdjustedView = true
            state.pan.x += e.scrollingDeltaX * (e.hasPreciseScrollingDeltas ? 1 : 10)
            state.pan.y += e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 10)
            isInteracting = e.phase != .ended && e.momentumPhase != .ended
            redraw()
        }
    }

    override func magnify(with e: NSEvent) {
        isInteracting = e.phase != .ended
        setZoom(state.zoom * (1 + Double(e.magnification)), anchor: convert(e.locationInWindow, from: nil))
        if e.phase == .ended { invalidateComposite() }
    }

    override func rotate(with e: NSEvent) {
        guard UserDefaults.standard.object(forKey: "LumeraRotateGesture") as? Bool ?? true else { return }
        state.viewRotation -= Double(e.rotation)
        redraw()
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 49 { // space
            if !spaceHeld { spaceHeld = true; NSCursor.openHand.set() }
            return
        }
        if interaction.keyDown(e) { return }
        super.keyDown(with: e)
    }

    override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 { spaceHeld = false; interaction.cursor().set(); return }
        super.keyUp(with: e)
    }

    override func flagsChanged(with e: NSEvent) { interaction.cursor().set(); overlay.needsDisplay = true }

    // MARK: Drag & drop

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let doc = toDoc(convert(sender.draggingLocation, from: nil))
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            ImportActions.importFiles(urls, into: state, at: doc)
            return true
        }
        if let img = NSImage(pasteboard: pb), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            state.model.addImageLayer(cg, name: String(localized: "Dropped Image"), at: CGPoint(x: doc.x - CGFloat(cg.width) / 2, y: doc.y - CGFloat(cg.height) / 2))
            return true
        }
        return false
    }
}

extension LM {
    static func pasteboardNS(dark: Bool, increased: Bool) -> NSColor {
        LM.pasteboard(dark ? .dark : .light, contrast: increased ? .increased : .standard)
    }
}

enum ColorSchemeContrastValue { case standard, increased }

extension Kernels {
    /// Checkerboard generator in pixel space.
    static func checkerboardImage(size: CGFloat, light: CGFloat, darkTone: CGFloat) -> CIImage {
        CIFilter(name: "CICheckerboardGenerator", parameters: ["inputWidth": size, "inputColor0": CIColor(red: light, green: light, blue: light),
                                                               "inputColor1": CIColor(red: darkTone, green: darkTone, blue: darkTone), "inputSharpness": 1,
                                                               "inputCenter": CIVector(x: 0, y: 0)])?.outputImage ?? CIImage(color: .white)
    }
}

/// Frame-time statistics for diagnostics and the performance test plan.
@MainActor
final class PerformanceMonitor {
    static let shared = PerformanceMonitor()
    private(set) var frames: [Double] = []
    func recordFrame(ms: Double) { frames.append(ms); if frames.count > 600 { frames.removeFirst(frames.count - 600) } }
    var summary: (count: Int, mean: Double, p95: Double, max: Double) {
        guard !frames.isEmpty else { return (0, 0, 0, 0) }
        let s = frames.sorted()
        return (s.count, s.reduce(0, +) / Double(s.count), s[min(s.count - 1, Int(Double(s.count) * 0.95))], s.last ?? 0)
    }
    func reset() { frames.removeAll() }
}
