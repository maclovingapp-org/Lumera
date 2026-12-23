import Foundation
import CoreGraphics
import simd

/// A live brush stroke on a raster layer (or its bitmap mask). Dabs are rendered on the
/// CPU directly into tiles; the whole stroke becomes one undo entry covering only the
/// tiles it touched.
///
/// Color painting uses a per-stroke coverage mask so `flow` accumulates within a stroke
/// but never exceeds `opacity` (the stroke is composited over the pre-stroke pixels).
@MainActor
public final class BrushStroke {
    public let mode: BrushMode
    public let settings: BrushSettings
    let model: DocumentModel
    let layerID: LayerID
    let rasterID: RasterID
    let session: RasterEditSession
    let layout: PixelLayout
    let width: Int, height: Int
    let canvasToLocal: CGAffineTransform
    let localScale: Double
    let symmetry: SymmetrySettings
    let canvasSize: CGSize
    let selection: RasterImage?
    let selectionOffset: (Int, Int)?
    /// Pre-stroke pixels (frozen) used by clone, heal, smudge and filters.
    let source: RasterImage
    let sampledComposite: PixelBuffer?
    let cloneOffset: CGVector
    let isMask: Bool

    var color: SIMD4<Float>           // premultiplied, storage space
    var targetColor: SIMD4<Float>?    // color replace
    var strokeMask: [TileKey: [UInt16]] = [:]
    var lastDab: CGPoint?
    var smoothed: CGPoint?
    var smoothedPressure: Double = 1
    var carry: Double = 0
    var dirty: CGRect = .null
    var smudgePatch: [SIMD4<Float>] = []
    var smudgePatchSize = 0
    var pixelTrail: [(Int, Int)] = []
    var rng = SystemRandomNumberGenerator()
    public private(set) var dabCount = 0

    /// - Parameters:
    ///   - paintMask: paint into the layer's bitmap mask instead of its pixels.
    ///   - sampledComposite: canvas-space composite for "sample all layers" (clone/heal/smudge).
    public init?(model: DocumentModel, layerID: LayerID, mode: BrushMode, settings: BrushSettings, color: LColor,
                 symmetry: SymmetrySettings = SymmetrySettings(), cloneOffset: CGVector = .zero, paintMask: Bool = false,
                 sampledComposite: PixelBuffer? = nil) {
        guard let layer = model.layer(layerID), !layer.isLocked, !layer.lockPixels else { return nil }
        let rid: RasterID?
        if paintMask { rid = layer.mask?.bitmap } else { rid = layer.content.rasterID }
        guard let rid, let raster = model.rasters[rid], let session = model.beginRasterEdit(rid) else { return nil }
        self.model = model; self.layerID = layerID; self.rasterID = rid; self.session = session
        self.mode = mode; self.settings = settings; self.symmetry = symmetry; self.cloneOffset = cloneOffset
        self.layout = raster.layout; self.width = raster.width; self.height = raster.height; self.isMask = paintMask
        let t = model.canvasTransform(of: layerID)
        canvasToLocal = t.inverted()
        localScale = Double(hypot(canvasToLocal.a, canvasToLocal.b))
        canvasSize = CGSize(width: model.canvas.width, height: model.canvas.height)
        selection = model.selection
        // Fast path for selection lookups when the layer is only translated by whole pixels.
        if abs(t.a - 1) < 1e-9, abs(t.d - 1) < 1e-9, abs(t.b) < 1e-9, abs(t.c) < 1e-9, t.tx == t.tx.rounded(), t.ty == t.ty.rounded() {
            selectionOffset = (Int(t.tx), Int(t.ty))
        } else { selectionOffset = nil }
        raster.freezeAll()
        source = raster
        self.sampledComposite = sampledComposite
        let space = model.canvas.colorProfile.storageColorSpace
        let c = Self.storageColor(color, space: space)
        if paintMask {
            let lum = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
            self.color = mode == .eraser ? SIMD4(repeating: 1) : SIMD4(repeating: lum)
        } else {
            self.color = c
        }
    }

    /// Converts an extended-sRGB color into premultiplied storage-space components.
    static func storageColor(_ c: LColor, space: CGColorSpace) -> SIMD4<Float> {
        let cg = c.cgColor.converted(to: space, intent: .relativeColorimetric, options: nil) ?? c.cgColor
        let comps = cg.components ?? [0, 0, 0, 1]
        let r = Float(comps.count > 0 ? comps[0] : 0)
        let g = comps.count > 1 ? Float(comps[1]) : r, b = comps.count > 2 ? Float(comps[2]) : r
        let a = Float(c.alpha)
        return SIMD4(r * a, g * a, b * a, a)
    }

    // MARK: Input

    /// Adds an input sample; renders all dabs up to it.
    public func add(_ s: StrokeSample) {
        let k = min(max(settings.smoothing, 0), 0.95)
        let target = s.point
        let sm: CGPoint
        if let prev = smoothed {
            let f = CGFloat(1 - k * 0.85)
            sm = CGPoint(x: prev.x + (target.x - prev.x) * f, y: prev.y + (target.y - prev.y) * f)
        } else { sm = target }
        smoothed = sm
        smoothedPressure += (s.pressure - smoothedPressure) * (1 - k * 0.5)
        if targetColor == nil && mode == .colorReplace { targetColor = sampleSource(at: toLocal(sm)) }
        var tilt: Double?
        if settings.tiltAngle, abs(s.tiltX) + abs(s.tiltY) > 0.05 { tilt = atan2(s.tiltY, s.tiltX) * 180 / .pi }
        strokeTo(sm, pressure: smoothedPressure, tiltAngle: tilt)
        flushLive()
    }

    /// Draws a straight segment to `point` (Shift-click line continuation).
    public func line(to point: CGPoint, pressure: Double = 1) {
        smoothed = point
        strokeTo(point, pressure: pressure, tiltAngle: nil)
        flushLive()
    }

    func toLocal(_ p: CGPoint) -> CGPoint { p.applying(canvasToLocal) }

    func strokeTo(_ p: CGPoint, pressure: Double, tiltAngle: Double?) {
        let size = effectiveSize(pressure)
        let spacing = max(0.5, size * max(settings.spacing, 0.01))
        guard let last = lastDab else {
            emitDab(p, pressure: pressure, tiltAngle: tiltAngle)
            lastDab = p
            return
        }
        let dx = p.x - last.x, dy = p.y - last.y
        let dist = Double(hypot(dx, dy))
        if dist <= 0 { if settings.buildup { emitDab(p, pressure: pressure, tiltAngle: tiltAngle) }; return }
        var t = spacing - carry
        while t <= dist {
            let f = CGFloat(t / dist)
            emitDab(CGPoint(x: last.x + dx * f, y: last.y + dy * f), pressure: pressure, tiltAngle: tiltAngle)
            t += spacing
        }
        carry = dist - (t - spacing)
        lastDab = p
    }

    func effectiveSize(_ pressure: Double) -> Double {
        var s = settings.size
        if settings.pressureSize { s *= 0.15 + 0.85 * pressure }
        return max(0.5, s)
    }

    /// Canvas-space dab positions including symmetry copies.
    func symmetric(_ p: CGPoint) -> [CGPoint] {
        let c = symmetry.center.map { CGPoint(x: $0.x, y: $0.y) } ?? CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        switch symmetry.kind {
        case .none: return [p]
        case .vertical: return [p, CGPoint(x: 2 * c.x - p.x, y: p.y)]
        case .horizontal: return [p, CGPoint(x: p.x, y: 2 * c.y - p.y)]
        case .both: return [p, CGPoint(x: 2 * c.x - p.x, y: p.y), CGPoint(x: p.x, y: 2 * c.y - p.y), CGPoint(x: 2 * c.x - p.x, y: 2 * c.y - p.y)]
        case .radial:
            let n = max(2, min(symmetry.radialCount, 32))
            return (0..<n).map { i in
                let a = CGFloat(i) * 2 * .pi / CGFloat(n)
                let v = CGPoint(x: p.x - c.x, y: p.y - c.y)
                return CGPoint(x: c.x + v.x * cos(a) - v.y * sin(a), y: c.y + v.x * sin(a) + v.y * cos(a))
            }
        }
    }

    func emitDab(_ canvasPoint: CGPoint, pressure: Double, tiltAngle: Double?) {
        var size = effectiveSize(pressure)
        if settings.sizeJitter > 0 { size *= 1 - settings.sizeJitter * Double.random(in: 0...1, using: &rng) }
        var alpha = settings.pressureFlow ? settings.flow * (0.2 + 0.8 * pressure) : settings.flow
        if settings.opacityJitter > 0 { alpha *= 1 - settings.opacityJitter * Double.random(in: 0...1, using: &rng) }
        var pos = canvasPoint
        if settings.scatter > 0 {
            let r = settings.scatter * size
            pos.x += CGFloat(Double.random(in: -r...r, using: &rng)); pos.y += CGFloat(Double.random(in: -r...r, using: &rng))
        }
        let angle = tiltAngle ?? settings.angle
        let strokeOpacity = settings.pressureOpacity ? settings.opacity * pressure : settings.opacity
        for sp in symmetric(pos) {
            let local = toLocal(sp)
            dab(at: local, radius: size * localScale / 2, flow: Float(alpha), opacity: Float(strokeOpacity), angle: angle)
        }
        dabCount += 1
    }

    // MARK: Dab rendering

    @inline(__always)
    func coverage(dx: Float, dy: Float, radius r: Float, cosA: Float, sinA: Float, roundness: Float, hardness: Float, antiAlias: Bool) -> Float {
        let rx = dx * cosA + dy * sinA
        let ry = (-dx * sinA + dy * cosA) / max(roundness, 0.05)
        let d = (rx * rx + ry * ry).squareRoot()
        if !antiAlias { return d <= max(r, 0.5) ? 1 : 0 }
        if hardness >= 0.98 { return min(max(r - d + 0.5, 0), 1) }
        let inner = r * hardness
        if d <= inner { return 1 }
        if d >= r { return 0 }
        let t = (d - inner) / max(r - inner, 1e-3)
        return 1 - t * t * (3 - 2 * t)
    }

    func selectionValue(localX x: Int, _ y: Int) -> Float {
        guard let sel = selection else { return 1 }
        if let (ox, oy) = selectionOffset { return sel.pixel(x: x + ox, y: y + oy).x }
        let c = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(canvasToLocal.inverted())
        return sel.pixel(x: Int(c.x), y: Int(c.y)).x
    }

    func textureValue(_ x: Int, _ y: Int) -> Float {
        guard settings.texture != .none else { return 1 }
        let v = BrushTextures.value(settings.texture, x, y)
        let d = Float(settings.textureDepth)
        return 1 - d + d * v
    }

    func sampleSource(at p: CGPoint) -> SIMD4<Float> {
        if let comp = sampledComposite {
            let c = p.applying(canvasToLocal.inverted())
            return comp.pixel(x: Int(c.x), y: Int(c.y))
        }
        return source.pixel(x: Int(p.x), y: Int(p.y))
    }

    func dab(at p: CGPoint, radius rD: Double, flow: Float, opacity: Float, angle: Double) {
        let r = Float(max(rD, 0.5))
        let pixelMode = !settings.antiAlias
        let cx = Float(p.x), cy = Float(p.y)
        let rect = IntRect(x: Int(floor(cx - r - 1)), y: Int(floor(cy - r - 1)), width: Int(ceil(2 * r + 3)), height: Int(ceil(2 * r + 3)))
            .intersection(IntRect(x: 0, y: 0, width: width, height: height))
        guard !rect.isEmpty else { return }
        let a = Float(angle * .pi / 180)
        let cosA = cos(a), sinA = sin(a)
        let hard = Float(min(max(settings.hardness, 0), 1)), round = Float(settings.roundness)
        dirty = dirty.union(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height).applying(canvasToLocal.inverted()))

        if pixelMode && settings.pixelPerfect && r <= 1 {
            pixelPerfectDab(Int(floor(cx)), Int(floor(cy)), opacity: opacity)
            return
        }

        // Per-dab color sources.
        var dabColor = color
        if settings.wetness > 0 && mode == .paint {
            let under = sampleSource(at: p)
            dabColor = simd_mix(color, under.w > 0 ? under : color, SIMD4(repeating: Float(settings.wetness) * 0.6))
        }
        var patch: [SIMD4<Float>]? = nil
        if mode == .clone || mode == .heal { patch = sourcePatch(rect: rect, heal: mode == .heal) }
        if mode == .sharpen || mode == .soften { patch = filteredPatch(rect: rect, sharpen: mode == .sharpen) }
        if mode == .smudge { smudge(rect: rect, center: p, radius: r, strength: Float(settings.strength) * flow); return }

        for key in rect.tileKeys {
            let tr = key.rect.intersection(rect)
            guard !tr.isEmpty, let tile = model.writableTile(session, key) else { continue }
            let orig = session.originals[key] ?? nil
            let usesMask = mode.isColorPaint || mode == .clone || mode == .heal
            var maskArr = usesMask ? (strokeMask[key] ?? [UInt16](repeating: 0, count: kTileSize * kTileSize)) : []
            defer { if usesMask { strokeMask[key] = maskArr } }
            tile.withMutableBytes { dst in
                let writeBody: (UnsafeRawPointer?) -> Void = { origPtr in
                    for y in tr.y..<tr.maxY {
                        let ly = y - key.rect.y
                        let fy = Float(y) + 0.5 - cy
                        for x in tr.x..<tr.maxX {
                            var cov = self.coverage(dx: Float(x) + 0.5 - cx, dy: fy, radius: r, cosA: cosA, sinA: sinA, roundness: round, hardness: hard, antiAlias: !pixelMode)
                            if cov <= 0 { continue }
                            cov *= self.textureValue(x, y) * self.selectionValue(localX: x, y)
                            if cov <= 0 { continue }
                            let lx = x - key.rect.x
                            let idx = ly * kTileSize + lx
                            let base = origPtr.map { PixelIO.read($0, index: idx, layout: self.layout) } ?? (self.layout == .gray8 ? SIMD4(repeating: Float(self.source.defaultValue) / 255) : .zero)
                            switch self.mode {
                            case .paint, .pencil, .pixel, .eraser, .clone, .heal:
                                var m = Float(maskArr[idx]) / 65535
                                let add = cov * flow
                                m = self.settings.buildup ? min(1, m + add * 0.25) : m + add * (1 - m)
                                maskArr[idx] = UInt16(min(m, 1) * 65535)
                                let aEff = m * opacity
                                var src = dabColor
                                if let patch {
                                    src = patch[(y - rect.y) * rect.width + (x - rect.x)]
                                }
                                let out: SIMD4<Float>
                                if self.mode == .eraser && !self.isMask {
                                    out = base * (1 - aEff)
                                } else if self.layout == .gray8 || self.mode == .clone || self.mode == .heal {
                                    out = simd_mix(base, src, SIMD4(repeating: aEff))
                                } else {
                                    out = src * aEff + base * (1 - src.w * aEff)
                                }
                                PixelIO.write(dst, index: idx, layout: self.layout, out)
                            default:
                                let cur = PixelIO.read(dst, index: idx, layout: self.layout)
                                let k = cov * flow * opacity
                                let out = self.modify(cur, k: k, patchValue: patch.map { $0[(y - rect.y) * rect.width + (x - rect.x)] })
                                PixelIO.write(dst, index: idx, layout: self.layout, out)
                            }
                        }
                    }
                }
                if let orig { orig.withBytes { writeBody($0) } } else { writeBody(nil) }
            }
        }
    }

    /// Direct pixel modifications (dodge, burn, sponge, sharpen, soften, color replace).
    func modify(_ c: SIMD4<Float>, k: Float, patchValue: SIMD4<Float>?) -> SIMD4<Float> {
        guard c.w > 0 else { return c }
        var u = SIMD3(c.x, c.y, c.z) / c.w
        let l = simd_dot(u, SIMD3(0.2126, 0.7152, 0.0722))
        let s = Float(settings.strength)
        switch mode {
        case .dodge, .burn:
            let w: Float
            switch settings.toneRange {
            case .shadows: w = (1 - l) * (1 - l)
            case .midtones: w = 1 - abs(2 * l - 1)
            case .highlights: w = l * l
            }
            let amt = k * s * w * 0.35
            u = mode == .dodge ? u + (SIMD3(repeating: 1) - u) * amt : u * (1 - amt)
        case .saturate, .desaturate:
            let amt = k * s * 0.3 * (mode == .saturate ? 1 : -1)
            u = SIMD3(repeating: l) + (u - SIMD3(repeating: l)) * (1 + amt)
        case .sharpen, .soften:
            if let p = patchValue, p.w > 0 {
                let t = SIMD3(p.x, p.y, p.z) / p.w
                u = u + (t - u) * min(1, k * s)
            }
        case .colorReplace:
            guard let target = targetColor, target.w > 0 else { return c }
            let tc = SIMD3(target.x, target.y, target.z) / target.w
            let dist = simd_distance(tc, u)
            let tol = Float(settings.tolerance)
            if dist > tol { return c }
            let fall = 1 - dist / max(tol, 1e-3)
            let pc = color.w > 0 ? SIMD3(color.x, color.y, color.z) / color.w : u
            let pl = simd_dot(pc, SIMD3(0.2126, 0.7152, 0.0722))
            let replaced = simd_clamp(pc + SIMD3(repeating: l - pl), SIMD3(repeating: 0), SIMD3(repeating: 1))
            u = u + (replaced - u) * min(1, k * fall)
        default: break
        }
        u = simd_clamp(u, SIMD3(repeating: 0), SIMD3(repeating: 1))
        return SIMD4(u * c.w, c.w)
    }

    // MARK: Patches

    /// Source pixels for clone (offset copy) or heal (offset copy with low-frequency color transfer).
    func sourcePatch(rect: IntRect, heal: Bool) -> [SIMD4<Float>] {
        let off = cloneOffset
        let ox = Int(off.dx.rounded()), oy = Int(off.dy.rounded())
        var out = [SIMD4<Float>](repeating: .zero, count: rect.area)
        for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX {
            out[(y - rect.y) * rect.width + (x - rect.x)] = sampleSource(at: CGPoint(x: x + ox, y: y + oy))
        } }
        guard heal else { return out }
        // Healing: result = source − blur(source) + blur(destination).
        var dest = [SIMD4<Float>](repeating: .zero, count: rect.area)
        for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX {
            dest[(y - rect.y) * rect.width + (x - rect.x)] = source.pixel(x: x, y: y)
        } }
        let k = max(2, min(rect.width, rect.height) / 5)
        let bs = BoxBlur.blur(out, width: rect.width, height: rect.height, radius: k)
        let bd = BoxBlur.blur(dest, width: rect.width, height: rect.height, radius: k)
        for i in 0..<out.count {
            var v = out[i] - bs[i] + bd[i]
            v.w = max(out[i].w, dest[i].w)
            out[i] = simd_clamp(v, SIMD4(repeating: 0), SIMD4(repeating: max(v.w, 0)))
        }
        return out
    }

    /// 3×3 sharpen or blur of the current pixels under the dab.
    func filteredPatch(rect: IntRect, sharpen: Bool) -> [SIMD4<Float>] {
        let grown = IntRect(x: rect.x - 1, y: rect.y - 1, width: rect.width + 2, height: rect.height + 2)
        guard let raster = model.rasters[rasterID] else { return [] }
        let buf = raster.read(region: grown)
        var out = [SIMD4<Float>](repeating: .zero, count: rect.area)
        for y in 0..<rect.height { for x in 0..<rect.width {
            let c = buf.pixel(x: x + 1, y: y + 1)
            var sum = SIMD4<Float>.zero
            for dy in -1...1 { for dx in -1...1 { sum += buf.pixel(x: x + 1 + dx, y: y + 1 + dy) } }
            let avg = sum / 9
            out[y * rect.width + x] = sharpen ? simd_clamp(c + (c - avg) * 1.5, SIMD4(repeating: 0), SIMD4(repeating: 1)) : avg
        } }
        return out
    }

    func smudge(rect: IntRect, center: CGPoint, radius r: Float, strength: Float) {
        guard let raster = model.rasters[rasterID] else { return }
        let n = rect.width
        let current = raster.read(region: rect)
        if smudgePatch.isEmpty || smudgePatchSize != n || current.height != n {
            smudgePatchSize = n
            smudgePatch = (0..<(rect.width * rect.height)).map { i in current.pixel(x: i % rect.width, y: i / rect.width) }
            return
        }
        let cx = Float(center.x), cy = Float(center.y)
        for key in rect.tileKeys {
            let tr = key.rect.intersection(rect)
            guard !tr.isEmpty, let tile = model.writableTile(session, key) else { continue }
            tile.withMutableBytes { dst in
                for y in tr.y..<tr.maxY { for x in tr.x..<tr.maxX {
                    let cov = self.coverage(dx: Float(x) + 0.5 - cx, dy: Float(y) + 0.5 - cy, radius: r, cosA: 1, sinA: 0, roundness: 1, hardness: Float(self.settings.hardness), antiAlias: true) * self.selectionValue(localX: x, y)
                    if cov <= 0 { continue }
                    let pi = (y - rect.y) * rect.width + (x - rect.x)
                    let idx = (y - key.rect.y) * kTileSize + (x - key.rect.x)
                    let cur = PixelIO.read(dst, index: idx, layout: self.layout)
                    let k = min(1, cov * strength)
                    let out = simd_mix(cur, self.smudgePatch[pi], SIMD4(repeating: k))
                    PixelIO.write(dst, index: idx, layout: self.layout, out)
                    self.smudgePatch[pi] = simd_mix(self.smudgePatch[pi], cur, SIMD4(repeating: 1 - strength))
                } }
            }
        }
    }

    // MARK: Pixel-perfect pencil

    func pixelPerfectDab(_ x: Int, _ y: Int, opacity: Float) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        if let last = pixelTrail.last, last == (x, y) { return }
        setPixel(x, y, restore: false, opacity: opacity)
        pixelTrail.append((x, y))
        if pixelTrail.count >= 3 {
            let a = pixelTrail[pixelTrail.count - 3], b = pixelTrail[pixelTrail.count - 2], c = pixelTrail[pixelTrail.count - 1]
            let diagonal = abs(a.0 - c.0) == 1 && abs(a.1 - c.1) == 1
            let lShape = (b.0 == a.0 || b.0 == c.0) && (b.1 == a.1 || b.1 == c.1)
            if diagonal && lShape {
                setPixel(b.0, b.1, restore: true, opacity: opacity)
                pixelTrail.remove(at: pixelTrail.count - 2)
            }
        }
        if pixelTrail.count > 8 { pixelTrail.removeFirst(pixelTrail.count - 8) }
    }

    func setPixel(_ x: Int, _ y: Int, restore: Bool, opacity: Float) {
        let key = TileKey(x / kTileSize, y / kTileSize)
        guard let tile = model.writableTile(session, key) else { return }
        let idx = (y % kTileSize) * kTileSize + (x % kTileSize)
        let orig = session.originals[key] ?? nil
        let base = orig.map { t in t.withBytes { PixelIO.read($0, index: idx, layout: layout) } } ?? .zero
        let sel = selectionValue(localX: x, y)
        let out: SIMD4<Float>
        if restore { out = base }
        else if mode == .eraser { out = base * (1 - opacity * sel) }
        else { let a = opacity * sel; out = color * a + base * (1 - color.w * a) }
        tile.withMutableBytes { PixelIO.write($0, index: idx, layout: layout, out) }
        dirty = dirty.union(CGRect(x: x, y: y, width: 1, height: 1).applying(canvasToLocal.inverted()))
    }

    // MARK: Lifecycle

    func flushLive() {
        guard !dirty.isNull else { return }
        model.notifyLiveRasterChange(session, dirty: dirty)
    }

    /// Commits the stroke as one undo entry. Returns false when nothing was painted.
    @discardableResult
    public func finish() -> Bool {
        guard session.touchedTileCount > 0 else { return false }
        let name: String
        switch mode {
        case .paint, .pencil, .pixel: name = isMask ? String(localized: "Paint Mask") : String(localized: "Brush Stroke")
        case .eraser: name = String(localized: "Erase")
        case .clone: name = String(localized: "Clone")
        case .heal: name = String(localized: "Repair")
        default: name = mode.displayName
        }
        model.commitRasterEdit(session, name: name, dirty: dirty.isNull ? nil : dirty)
        return true
    }

    public func cancel() { model.cancelRasterEdit(session) }
}

/// Separable box blur for small float4 patches.
enum BoxBlur {
    static func blur(_ src: [SIMD4<Float>], width w: Int, height h: Int, radius r: Int) -> [SIMD4<Float>] {
        guard w > 0, h > 0, r > 0 else { return src }
        var tmp = src, out = src
        for y in 0..<h {
            var acc = SIMD4<Float>.zero; var count: Float = 0
            for x in -r...r where x >= 0 && x < w { acc += src[y * w + x]; count += 1 }
            for x in 0..<w {
                tmp[y * w + x] = acc / max(count, 1)
                let add = x + r + 1, rem = x - r
                if add < w { acc += src[y * w + add]; count += 1 }
                if rem >= 0 { acc -= src[y * w + rem]; count -= 1 }
            }
        }
        for x in 0..<w {
            var acc = SIMD4<Float>.zero; var count: Float = 0
            for y in -r...r where y >= 0 && y < h { acc += tmp[y * w + x]; count += 1 }
            for y in 0..<h {
                out[y * w + x] = acc / max(count, 1)
                let add = y + r + 1, rem = y - r
                if add < h { acc += tmp[add * w + x]; count += 1 }
                if rem >= 0 { acc -= tmp[rem * w + x]; count -= 1 }
            }
        }
        return out
    }
}

/// Procedural brush textures (deterministic, tileable).
enum BrushTextures {
    static let grain: [Float] = {
        var s: UInt64 = 0x1234_5678_9ABC_DEF1
        return (0..<(128 * 128)).map { _ in s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Float(s >> 40 & 0xFFFF) / 65535 }
    }()

    static func value(_ t: BrushTexture, _ x: Int, _ y: Int) -> Float {
        switch t {
        case .none: return 1
        case .grain: return grain[(y & 127) * 128 + (x & 127)]
        case .canvas:
            let wx = 0.5 + 0.5 * sin(Float(x) * 0.9), wy = 0.5 + 0.5 * sin(Float(y) * 0.9)
            return (x / 3 + y / 3) % 2 == 0 ? wx : wy
        case .chalk:
            let g = grain[(y & 127) * 128 + (x & 127)]
            return g > 0.45 ? 1 : g
        case .sponge:
            let g = grain[((y / 3) & 127) * 128 + ((x / 3) & 127)]
            return g * g
        }
    }
}
