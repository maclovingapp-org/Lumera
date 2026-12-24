import Foundation
import CoreImage
import CoreGraphics

/// Options for one render of a document snapshot.
public struct RenderRequest: Sendable {
    /// Output scale relative to full resolution.
    public var scale: Double
    /// Visible region in render space; vector/text rasterization is limited to it.
    public var region: CGRect?
    /// Render only this layer (and required containers).
    public var soloLayer: LayerID?
    /// Layers to skip (e.g. while a live preview draws them separately).
    public var hiddenLayers: Set<LayerID>
    /// "Before" view: bypass adjustments, effects and adjustment layers.
    public var bypassAdjustments: Bool
    /// Timeline time (seconds) for video layers; nil uses each layer's current time.
    public var time: Double?
    /// Interactive renders use cheaper resampling.
    public var interactive: Bool
    /// Exact video frames to use (export), keyed by asset.
    public var videoFrameOverrides: [AssetID: CGImage] = [:]

    public init(scale: Double = 1, region: CGRect? = nil, soloLayer: LayerID? = nil, hiddenLayers: Set<LayerID> = [],
                bypassAdjustments: Bool = false, time: Double? = nil, interactive: Bool = false) {
        self.scale = scale; self.region = region; self.soloLayer = soloLayer; self.hiddenLayers = hiddenLayers
        self.bypassAdjustments = bypassAdjustments; self.time = time; self.interactive = interactive
    }
}

/// Builds lazily-evaluated Core Image graphs for a document snapshot. The compositor itself
/// holds no per-document state; caches are keyed by content so unchanged layers reuse the
/// same CIImage objects (which lets Core Image reuse its cached intermediates).
public final class Compositor: Sendable {
    public static let shared = Compositor()

    /// Hooks for content types implemented in other modules (RAW, video, SVG, PDF).
    public struct Providers: Sendable {
        public var raw: @Sendable (RawContent, AssetRecord, AssetStore, Double) -> CIImage?
        public var videoFrame: @Sendable (VideoContent, AssetRecord, AssetStore, Double) -> CGImage?
        public var svgDraw: @Sendable (Data, CGContext, CGSize) -> Bool
        public init(raw: @escaping @Sendable (RawContent, AssetRecord, AssetStore, Double) -> CIImage?,
                    videoFrame: @escaping @Sendable (VideoContent, AssetRecord, AssetStore, Double) -> CGImage?,
                    svgDraw: @escaping @Sendable (Data, CGContext, CGSize) -> Bool) {
            self.raw = raw; self.videoFrame = videoFrame; self.svgDraw = svgDraw
        }
    }

    private let providerBox = ProvidersBox()
    public func setProviders(_ p: Providers) { providerBox.set(p) }
    var providers: Providers? { providerBox.get() ?? Providers.standard }

    private let cache = RenderCache.shared

    public init() {}

    // MARK: Entry point

    /// Renders the document into render space (y-down, origin at canvas top-left, scaled).
    /// The result is cropped to the canvas.
    public func render(_ snap: DocumentSnapshot, _ req: RenderRequest = RenderRequest()) -> CIImage {
        LumeraTrace.interval("BuildRenderGraph") {
            let s = req.scale
            let canvasRect = CGRect(x: 0, y: 0, width: CGFloat(snap.canvas.width) * s, height: CGFloat(snap.canvas.height) * s)
            let env = Env(snap: snap, req: req, canvasRect: canvasRect, scaleT: CGAffineTransform(scaleX: s, y: s))
            let base = CIImage(color: .clear).cropped(to: canvasRect)
            let out = composite(snap.rootLayers, onto: base, parentT: .identity, env: env)
            return out.cropped(to: canvasRect)
        }
    }

    /// Renders a single layer in isolation (thumbnails, merge, export slices), without its
    /// own opacity or blend mode.
    public func renderLayer(_ id: LayerID, snap: DocumentSnapshot, _ req: RenderRequest = RenderRequest(), includeParentTransform: Bool = true) -> CIImage {
        let s = req.scale
        let canvasRect = CGRect(x: 0, y: 0, width: CGFloat(snap.canvas.width) * s, height: CGFloat(snap.canvas.height) * s)
        let env = Env(snap: snap, req: req, canvasRect: canvasRect, scaleT: CGAffineTransform(scaleX: s, y: s))
        var parentT = CGAffineTransform.identity
        if includeParentTransform {
            var cur = snap.parent(of: id)
            while let p = cur { parentT = parentT.concatenating(snap.layers[p]?.transform ?? .identity); cur = snap.parent(of: p) }
        }
        guard let layer = snap.layers[id] else { return CIImage.empty() }
        let base = CIImage(color: .clear).cropped(to: canvasRect)
        if layer.isAdjustmentLayer { return base }
        // Opacity and blend mode are applied by callers (merge, export) as needed.
        let img = layerImage(layer, parentT: parentT, env: env)
        return img.cropped(to: canvasRect.insetBy(dx: -canvasRect.width, dy: -canvasRect.height))
    }

    struct Env {
        let snap: DocumentSnapshot
        let req: RenderRequest
        let canvasRect: CGRect
        let scaleT: CGAffineTransform
        var space: BlendingSpace { snap.canvas.blendingSpace }
        var colorSpace: CGColorSpace { snap.canvas.colorProfile.storageColorSpace }
        func ctx(bounds: CGRect) -> FilterContext {
            FilterContext(scale: req.scale, canvasRect: canvasRect, layerBounds: bounds, colorSpace: colorSpace, time: req.time ?? 0)
        }
        func isVisible(_ l: Layer) -> Bool {
            guard l.isVisible, !req.hiddenLayers.contains(l.id) else { return false }
            return true
        }
    }

    // MARK: Tree compositing

    func composite(_ ids: [LayerID], onto base: CIImage, parentT: CGAffineTransform, env: Env) -> CIImage {
        var acc = base
        var i = 0
        let layers = ids.compactMap { env.snap.layers[$0] }
        while i < layers.count {
            let layer = layers[i]
            // Collect the clipping group above this base layer.
            var j = i + 1
            var clipped: [Layer] = []
            while j < layers.count && layers[j].isClippingMask { clipped.append(layers[j]); j += 1 }
            defer { i = j }
            if let solo = env.req.soloLayer, !subtreeContains(layer, solo, env.snap) && layer.id != solo {
                continue
            }
            guard env.isVisible(layer) else { continue }
            let visibleClipped = clipped.filter { env.isVisible($0) }
            acc = compositeLayer(layer, clipped: visibleClipped, onto: acc, parentT: parentT, env: env)
        }
        return acc
    }

    func subtreeContains(_ l: Layer, _ id: LayerID, _ snap: DocumentSnapshot) -> Bool {
        for c in l.children { if c == id { return true }; if let cl = snap.layers[c], subtreeContains(cl, id, snap) { return true } }
        return false
    }

    func compositeLayer(_ layer: Layer, clipped: [Layer], onto acc: CIImage, parentT: CGAffineTransform, env: Env) -> CIImage {
        switch layer.content {
        case .adjustment(let stack):
            if env.req.bypassAdjustments { return acc }
            let adjusted = AdjustmentRegistry.apply(stack, to: acc, ctx: env.ctx(bounds: env.canvasRect))
            let mask = effectiveMask(layer, localToRender: layer.transform.concatenating(parentT).concatenating(env.scaleT), env: env)
            return acc.mixed(with: adjusted, mask: mask ?? white(env), amount: layer.opacity)
        case .group where layer.blendMode == .passThrough && layer.effects.isEmpty && clipped.isEmpty:
            // Pass-through: children blend directly with what is below.
            let t = layer.transform.concatenating(parentT)
            let after = composite(layer.children, onto: acc, parentT: t, env: env)
            let mask = effectiveMask(layer, localToRender: t.concatenating(env.scaleT), env: env)
            if mask == nil && layer.opacity >= 0.999 { return after }
            return acc.mixed(with: after, mask: mask ?? white(env), amount: layer.opacity)
        default:
            break
        }
        var img = layerImage(layer, parentT: parentT, env: env)
        if !clipped.isEmpty {
            let baseAlpha = EffectRegistry.alphaMask(img)
            var group = img
            for c in clipped {
                if case .adjustment(let stack) = c.content {
                    if env.req.bypassAdjustments { continue }
                    let adjusted = AdjustmentRegistry.apply(stack, to: group, ctx: env.ctx(bounds: img.extent))
                    var m = baseAlpha
                    if let cm = effectiveMask(c, localToRender: c.transform.concatenating(parentT).concatenating(env.scaleT), env: env) {
                        m = cm.applyingFilter("CIMultiplyCompositing", parameters: ["inputBackgroundImage": baseAlpha])
                    }
                    group = group.mixed(with: adjusted, mask: m, amount: c.opacity)
                    continue
                }
                let cImg = layerImage(c, parentT: parentT, env: env)
                let clippedImg = Kernels.clipTo?.apply(extent: cImg.extent.intersection(img.extent), arguments: [img, cImg]) ?? cImg
                group = clippedImg.blended(onto: group, mode: c.blendMode, opacity: c.opacity, space: env.space)
            }
            img = group
        }
        let mode = layer.blendMode == .passThrough ? .normal : layer.blendMode
        return img.blended(onto: acc, mode: mode, opacity: layer.opacity, space: env.space)
    }

    func white(_ env: Env) -> CIImage { CIImage(color: .white).cropped(to: env.canvasRect) }

    // MARK: Layer images

    /// The fully processed image of one layer (content → adjustments → effects → mask) in
    /// render space, without its own opacity/blend (applied by the caller).
    func layerImage(_ layer: Layer, parentT: CGAffineTransform, env: Env) -> CIImage {
        let localToParent = layer.transform.concatenating(parentT)
        let localToRender = localToParent.concatenating(env.scaleT)
        var img: CIImage
        switch layer.content {
        case .group:
            let inner = composite(layer.children, onto: CIImage(color: .clear).cropped(to: env.canvasRect), parentT: localToParent, env: env)
            img = inner
        case .artboard(let ab):
            let frame = ab.frame.applying(parentT).applying(env.scaleT)
            var base = CIImage(color: .clear).cropped(to: env.canvasRect.union(frame))
            if let bg = ab.background { base = CIImage(color: bg.ciColor).cropped(to: frame).composited(over: base) }
            var inner = composite(layer.children, onto: base, parentT: localToParent, env: env)
            if ab.clipsContent { inner = inner.cropped(to: frame) }
            img = inner
        default:
            img = contentImage(layer, localToRender: localToRender, env: env)
        }
        let bounds = img.extent.isInfinite ? env.canvasRect : img.extent
        if !env.req.bypassAdjustments {
            if !layer.adjustments.isEmpty { img = AdjustmentRegistry.apply(layer.adjustments, to: img, ctx: env.ctx(bounds: bounds)) }
        }
        let maskFirst = layer.effects.contains { !$0.respectsMask }
        let mask = effectiveMask(layer, localToRender: localToRender, env: env)
        if maskFirst, let m = mask { img = img.masked(by: m) }
        if !env.req.bypassAdjustments && !layer.effects.isEmpty {
            img = EffectRegistry.apply(layer.effects, to: img, ctx: env.ctx(bounds: bounds))
        }
        if !maskFirst, let m = mask { img = img.masked(by: m) }
        return img
    }

    /// Mask coverage image (gray, infinite extent) combining bitmap, vector, feather,
    /// density and inversion. Returns nil when the layer has no active mask.
    func effectiveMask(_ layer: Layer, localToRender: CGAffineTransform, env: Env) -> CIImage? {
        guard let mask = layer.mask, mask.isEnabled, !mask.isEmpty else { return nil }
        var m: CIImage?
        if let rid = mask.bitmap, let r = env.snap.rasters[rid] {
            let def = CGFloat(r.defaultValue) / 255
            let bitmap = r.ciImage(colorSpace: nil).yDown(height: CGFloat(r.height)).transformed(by: localToRender)
            m = bitmap.composited(over: CIImage(color: CIColor(red: def, green: def, blue: def)))
        }
        if let v = mask.vector {
            let vec = rasterizeMaskPath(v, localToRender: localToRender, env: env)
            m = m.map { vec.applyingFilter("CIMultiplyCompositing", parameters: ["inputBackgroundImage": $0]) } ?? vec
        }
        guard var out = m else { return nil }
        if mask.feather > 0.01 {
            out = out.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": mask.feather * env.req.scale / 2])
        }
        if mask.isInverted || mask.density < 0.999 {
            out = CIImage(color: .white).masked(by: out, density: mask.density, inverted: mask.isInverted)
        }
        return out
    }

    func rasterizeMaskPath(_ path: VectorPath, localToRender: CGAffineTransform, env: Env) -> CIImage {
        var h = Hasher(); h.combine(path); h.combine(localToRender.a); h.combine(localToRender.b); h.combine(localToRender.c); h.combine(localToRender.d); h.combine(localToRender.tx); h.combine(localToRender.ty)
        let key = "vmask:\(h.finalize()):\(Int(env.canvasRect.width))"
        if let c = cache.image(key) { return c }
        let r = IntRect(enclosing: env.canvasRect)
        var buf = PixelBuffer(width: r.width, height: r.height, layout: .gray8)
        buf.draw { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.concatenate(localToRender)
            ctx.addPath(path.cgPath)
            ctx.fillPath(using: path.fillRule == .evenOdd ? .evenOdd : .winding)
        }
        guard let cg = buf.makeCGImage(colorSpace: CGColorSpaceCreateDeviceGray()) else { return CIImage(color: .black) }
        let img = CIImage(cgImage: cg).yDown(height: CGFloat(r.height)).transformed(by: CGAffineTransform(translationX: CGFloat(r.x), y: CGFloat(r.y)))
            .composited(over: CIImage(color: .black))
        cache.store(key, img, cost: r.area)
        return img
    }

    // MARK: Content

    func contentImage(_ layer: Layer, localToRender: CGAffineTransform, env: Env) -> CIImage {
        switch layer.content {
        case .raster(let rc):
            guard let r = env.snap.rasters[rc.raster] else { return CIImage.empty() }
            var img = rasterImage(r, rasterID: rc.raster, env: env)
            img = applyLocalWarps(layer, img, size: r.size)
            return resample(img, localToRender, env: env)
        case .raw(let rc):
            guard let rec = env.snap.assets[rc.asset], let base = providers?.raw(rc, rec, env.snap.assetStore, env.req.interactive ? 0.5 : 1) else {
                return placeholder(size: rc.naturalSize, localToRender: localToRender)
            }
            let img = applyLocalWarps(layer, base, size: rc.naturalSize)
            return resample(img, localToRender, env: env)
        case .video(let vc):
            let t = env.req.time.flatMap { vc.sourceTime(forTimeline: $0) } ?? vc.currentTime
            guard let rec = env.snap.assets[vc.asset], let frame = env.req.videoFrameOverrides[vc.asset] ?? providers?.videoFrame(vc, rec, env.snap.assetStore, t) else {
                return placeholder(size: vc.naturalSize, localToRender: localToRender)
            }
            var img = CIImage(cgImage: frame).yDown(height: CGFloat(frame.height))
            if CGFloat(frame.width) != vc.naturalSize.width, frame.width > 0 {
                let s = vc.naturalSize.width / CGFloat(frame.width)
                img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
            }
            img = applyLocalWarps(layer, img, size: vc.naturalSize)
            return resample(img, localToRender, env: env)
        case .vector(let v):
            return rasterized(key: "vec", layer: layer, localBounds: v.bounds, localToRender: localToRender, env: env) { ctx in
                VectorRenderer.draw(v, in: ctx) { id in env.snap.assets[id].flatMap { AssetImageCache.shared.image(for: $0, store: env.snap.assetStore) } }
            }
        case .text(let t):
            let b = TextEngine.bounds(t).insetBy(dx: -CGFloat(t.outline?.width ?? 0) - 4, dy: -CGFloat(t.outline?.width ?? 0) - 4)
            return rasterized(key: "txt", layer: layer, localBounds: b, localToRender: localToRender, env: env) { ctx in
                TextEngine.draw(t, in: ctx)
            }
        case .fill(let f):
            let rect = env.canvasRect
            switch f {
            case .solid(let c): return CIImage(color: c.ciColor).cropped(to: rect)
            case .gradient(let g):
                // Gradient points are normalized to the canvas, then follow the layer transform.
                let canvasLocal = CGRect(x: 0, y: 0, width: env.snap.canvas.width, height: env.snap.canvas.height)
                var gg = g
                let s = CGPoint(x: g.start.x * canvasLocal.width, y: g.start.y * canvasLocal.height).applying(localToRender)
                let e = CGPoint(x: g.end.x * canvasLocal.width, y: g.end.y * canvasLocal.height).applying(localToRender)
                gg.start = CGPoint(x: (s.x - rect.minX) / max(rect.width, 1), y: (s.y - rect.minY) / max(rect.height, 1))
                gg.end = CGPoint(x: (e.x - rect.minX) / max(rect.width, 1), y: (e.y - rect.minY) / max(rect.height, 1))
                return EffectRegistry.gradientImage(gg, in: rect)
            case .pattern(let gen, let params):
                guard let d = EffectRegistry.definition(gen) else { return CIImage.empty() }
                return d.render(CIImage(color: .clear).cropped(to: rect), params, env.ctx(bounds: rect))
            }
        case .placed(let pc):
            guard let rec = env.snap.assets[pc.asset] else { return placeholder(size: pc.naturalSize, localToRender: localToRender) }
            switch pc.kind {
            case .image, .lumera:
                guard let cg = AssetImageCache.shared.image(for: rec, store: env.snap.assetStore) else { return placeholder(size: pc.naturalSize, localToRender: localToRender) }
                var img = CIImage(cgImage: cg).yDown(height: CGFloat(cg.height))
                let sx = pc.naturalSize.width / CGFloat(max(cg.width, 1)), sy = pc.naturalSize.height / CGFloat(max(cg.height, 1))
                img = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                img = applyLocalWarps(layer, img, size: pc.naturalSize)
                return resample(img, localToRender, env: env)
            case .pdf:
                guard let doc = AssetImageCache.shared.pdf(for: rec, store: env.snap.assetStore), let page = doc.page(at: pc.pageIndex + 1) else {
                    return placeholder(size: pc.naturalSize, localToRender: localToRender)
                }
                var box = page.getBoxRect(.cropBox)
                // Turned pages (/Rotate, common in scans) are drawn upright, as `pages(_:)` measures them.
                let turned = page.rotationAngle % 180 != 0
                if turned { box = CGRect(x: 0, y: 0, width: box.height, height: box.width) }
                let upright = page.rotationAngle % 360 == 0 ? nil : page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: box.size), rotate: 0, preserveAspectRatio: false)
                if upright != nil { box.origin = .zero }
                let img = rasterized(key: "pdf", layer: layer, localBounds: CGRect(origin: .zero, size: pc.naturalSize), localToRender: localToRender, env: env) { ctx in
                    ctx.saveGState()
                    ctx.scaleBy(x: pc.naturalSize.width / max(box.width, 1), y: pc.naturalSize.height / max(box.height, 1))
                    ctx.translateBy(x: -box.minX, y: box.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    if let upright { ctx.concatenate(upright) }
                    ctx.drawPDFPage(page)
                    ctx.restoreGState()
                }
                return layer.cornerPin == nil ? img : applyPinInRenderSpace(layer, img, localToRender: localToRender, size: pc.naturalSize)
            case .svg:
                guard let data = try? env.snap.assetStore.data(for: rec), let draw = providers?.svgDraw else { return placeholder(size: pc.naturalSize, localToRender: localToRender) }
                let img = rasterized(key: "svg", layer: layer, localBounds: CGRect(origin: .zero, size: pc.naturalSize), localToRender: localToRender, env: env) { ctx in
                    _ = draw(data, ctx, pc.naturalSize)
                }
                return layer.cornerPin == nil ? img : applyPinInRenderSpace(layer, img, localToRender: localToRender, size: pc.naturalSize)
            }
        case .group, .artboard, .adjustment:
            return CIImage.empty()
        }
    }

    /// Raster CIImage (y-down, local pixel space). Uses mipmapped proxies for zoomed-out views.
    func rasterImage(_ r: RasterImage, rasterID: RasterID, env: Env) -> CIImage {
        let level = ProxyPyramid.level(forScale: env.req.scale)
        if level > 0, let proxy = ProxyPyramid.shared.proxy(r, id: rasterID, level: level) {
            let f = CGFloat(1 << level)
            let key = "rp:\(rasterID):\(r.revision):\(level):\(proxy.revision)"
            if let c = cache.image(key) { return c }
            let img = proxy.ciImage(colorSpace: env.colorSpace).yDown(height: CGFloat(proxy.height))
                .transformed(by: CGAffineTransform(scaleX: f, y: f)).cropped(to: CGRect(x: 0, y: 0, width: r.width, height: r.height))
            cache.store(key, img, cost: 64, slot: "rp:\(rasterID):\(level)")
            return img
        }
        let key = "r:\(rasterID):\(r.revision):\(r.tiles.count)"
        if let c = cache.image(key) { return c }
        let img = r.ciImage(colorSpace: env.colorSpace).yDown(height: CGFloat(r.height))
        cache.store(key, img, cost: 64, slot: "r:\(rasterID)")
        return img
    }

    /// Transforms a local image into render space with appropriate resampling.
    func resample(_ img: CIImage, _ t: CGAffineTransform, env: Env) -> CIImage {
        if t.isIdentity { return img }
        let isScaleDown = abs(t.a * t.d - t.b * t.c) < 0.999
        let isAxisAligned = abs(t.b) < 1e-9 && abs(t.c) < 1e-9
        let isIntegerTranslate = isAxisAligned && abs(t.a - 1) < 1e-9 && abs(t.d - 1) < 1e-9 && t.tx == t.tx.rounded() && t.ty == t.ty.rounded()
        if isIntegerTranslate { return img.transformed(by: t) }
        if isScaleDown && !env.req.interactive {
            return img.transformed(by: t, highQualityDownsample: true)
        }
        return img.transformed(by: t)
    }

    /// Applies liquify, mesh warp and corner pin in layer-local space.
    func applyLocalWarps(_ layer: Layer, _ img: CIImage, size: CGSize) -> CIImage {
        var out = img
        if let lq = layer.liquify, !lq.isIdentity { out = Liquify.apply(lq, to: out) }
        if let w = layer.warp, !w.isIdentity { out = MeshWarp.apply(w, to: out) }
        if let pin = layer.cornerPin {
            let r = CGRect(origin: .zero, size: size)
            if pin != CornerPin(rect: r) {
                // CI's "top" corners are at maxY; in y-down space those are our bottom corners.
                out = out.applyingFilter("CIPerspectiveTransformWithExtent", parameters: [
                    "inputExtent": CIVector(cgRect: r),
                    "inputTopLeft": CIVector(cgPoint: pin.bottomLeft), "inputTopRight": CIVector(cgPoint: pin.bottomRight),
                    "inputBottomRight": CIVector(cgPoint: pin.topRight), "inputBottomLeft": CIVector(cgPoint: pin.topLeft)])
            }
        }
        return out
    }

    func applyPinInRenderSpace(_ layer: Layer, _ img: CIImage, localToRender: CGAffineTransform, size: CGSize) -> CIImage {
        guard let pin = layer.cornerPin else { return img }
        let r = CGRect(origin: .zero, size: size).applying(localToRender)
        let p = pin.points.map { $0.applying(localToRender) }
        return img.applyingFilter("CIPerspectiveTransformWithExtent", parameters: [
            "inputExtent": CIVector(cgRect: r),
            "inputTopLeft": CIVector(cgPoint: p[3]), "inputTopRight": CIVector(cgPoint: p[2]),
            "inputBottomRight": CIVector(cgPoint: p[1]), "inputBottomLeft": CIVector(cgPoint: p[0])])
    }

    /// Rasterizes drawing commands at render resolution (crisp vectors at every zoom).
    func rasterized(key kind: String, layer: Layer, localBounds: CGRect, localToRender: CGAffineTransform, env: Env, draw: (CGContext) -> Void) -> CIImage {
        var bounds = localBounds.applying(localToRender)
        if let pin = layer.cornerPin { bounds = bounds.union(CGRect.bounding(pin.points.map { $0.applying(localToRender) })) }
        // Limit to the visible region (plus margin for effects) and a hard pixel cap.
        let limit = env.canvasRect.insetBy(dx: -env.canvasRect.width * 0.5, dy: -env.canvasRect.height * 0.5)
        var clip = bounds.intersection(limit)
        if let region = env.req.region {
            let margin: CGFloat = 256
            let snapped = CGRect(x: floor((region.minX - margin) / 256) * 256, y: floor((region.minY - margin) / 256) * 256,
                                 width: ceil((region.width + 2 * margin) / 256) * 256 + 256, height: ceil((region.height + 2 * margin) / 256) * 256 + 256)
            clip = clip.intersection(snapped)
        }
        let r = IntRect(enclosing: clip)
        guard !r.isEmpty, r.area < 400_000_000 else { return CIImage.empty() }
        var h = Hasher()
        h.combine(layer.content); h.combine(layer.cornerPin)
        for v in [localToRender.a, localToRender.b, localToRender.c, localToRender.d, localToRender.tx, localToRender.ty] { h.combine(v) }
        h.combine(r)
        let cacheKey = "\(kind):\(layer.id):\(h.finalize())"
        if let c = cache.image(cacheKey) { return c }
        let layout: PixelLayout = env.snap.canvas.bitDepth == .sixteen ? .rgba16f : .rgba8
        var buf = PixelBuffer(width: r.width, height: r.height, layout: layout)
        buf.draw(colorSpace: env.colorSpace) { ctx in
            ctx.setShouldAntialias(true)
            ctx.interpolationQuality = .high
            ctx.translateBy(x: CGFloat(-r.x), y: CGFloat(-r.y))
            ctx.concatenate(localToRender)
            draw(ctx)
        }
        guard let cg = buf.makeCGImage(colorSpace: env.colorSpace) else { return CIImage.empty() }
        let img = CIImage(cgImage: cg).yDown(height: CGFloat(r.height)).transformed(by: CGAffineTransform(translationX: CGFloat(r.x), y: CGFloat(r.y)))
        cache.store(cacheKey, img, cost: r.area * layout.bytesPerPixel)
        return img
    }

    func placeholder(size: CGSize, localToRender: CGAffineTransform) -> CIImage {
        let r = CGRect(origin: .zero, size: size).applying(localToRender)
        let checker = CIFilter(name: "CICheckerboardGenerator", parameters: ["inputWidth": 16, "inputColor0": CIColor(red: 0.55, green: 0.55, blue: 0.6), "inputColor1": CIColor(red: 0.45, green: 0.45, blue: 0.5), "inputCenter": CIVector(x: 0, y: 0), "inputSharpness": 1])?.outputImage
        return (checker ?? CIImage(color: .gray)).cropped(to: r)
    }
}

final class ProvidersBox: Sendable {
    private let value = Mutex<Compositor.Providers?>(nil)
    func set(_ p: Compositor.Providers) { value.withLock { $0 = p } }
    func get() -> Compositor.Providers? { value.withLock { $0 } }
}

import Synchronization

extension CGRect {
    public static func bounding(_ pts: [CGPoint]) -> CGRect {
        guard let f = pts.first else { return .null }
        var r = CGRect(origin: f, size: .zero)
        for p in pts.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
        return r
    }
}
