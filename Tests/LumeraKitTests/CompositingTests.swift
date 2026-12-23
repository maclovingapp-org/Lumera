import Testing
import CoreImage
@testable import LumeraKit

@Suite("Compositing")
@MainActor
struct CompositingTests {
    @Test func kernelsCompile() {
        #expect(Kernels.allLoaded, "Every Metal CI kernel must load from the framework metallib")
    }

    @Test func rasterProviderOrientationIsTopLeft() {
        // A red pixel at (0,0) must render at the top-left of the canvas.
        var r = RasterImage(width: 300, height: 300, layout: .rgba8)
        r.setPixel(x: 0, y: 0, SIMD4(1, 0, 0, 1))
        r.setPixel(x: 299, y: 299, SIMD4(0, 0, 1, 1))
        r.setPixel(x: 260, y: 10, SIMD4(0, 1, 0, 1))
        let img = r.ciImage(colorSpace: TestSupport.sRGB).yDown(height: 300)
        let px = TestSupport.pixels(img, rect: CGRect(x: 0, y: 0, width: 300, height: 300))
        #expect(TestSupport.rgba(px, 0, 0) == SIMD4(255, 0, 0, 255))
        #expect(TestSupport.rgba(px, 299, 299) == SIMD4(0, 0, 255, 255))
        #expect(TestSupport.rgba(px, 260, 10) == SIMD4(0, 255, 0, 255))
        #expect(TestSupport.rgba(px, 150, 150).w == 0)
    }

    @Test func documentRenderMatchesLayerPixels() {
        let (m, id) = TestSupport.model(width: 40, height: 30, fill: SIMD4(0.2, 0.4, 0.6, 1))
        m.translate([id], by: CGVector(dx: 10, dy: 5))
        let out = Compositor.shared.render(m.snapshot())
        let px = TestSupport.pixels(out, rect: CGRect(x: 0, y: 0, width: 40, height: 30))
        #expect(TestSupport.rgba(px, 5, 2).w == 0, "Area uncovered by the moved layer is transparent")
        let c = TestSupport.rgba(px, 20, 20)
        #expect(abs(c.x - 51) <= 1 && abs(c.y - 102) <= 1 && abs(c.z - 153) <= 1 && c.w == 255)
    }

    /// Reference implementation of the W3C blend functions for golden comparisons.
    static func reference(_ mode: BlendMode, b: Double, s: Double) -> Double {
        func burn(_ b: Double, _ s: Double) -> Double { b >= 1 ? 1 : (s <= 0 ? 0 : 1 - min(1, (1 - b) / s)) }
        func dodge(_ b: Double, _ s: Double) -> Double { b <= 0 ? 0 : (s >= 1 ? 1 : min(1, b / (1 - s))) }
        func hard(_ b: Double, _ s: Double) -> Double { s <= 0.5 ? b * 2 * s : b + (2 * s - 1) - b * (2 * s - 1) }
        switch mode {
        case .normal, .passThrough, .dissolve: return s
        case .darken: return min(b, s)
        case .multiply: return b * s
        case .colorBurn: return burn(b, s)
        case .linearBurn: return max(0, b + s - 1)
        case .lighten: return max(b, s)
        case .screen: return b + s - b * s
        case .colorDodge: return dodge(b, s)
        case .linearDodge: return min(1, b + s)
        case .overlay: return hard(s, b)
        case .softLight:
            if s <= 0.5 { return b - (1 - 2 * s) * b * (1 - b) }
            let d = b <= 0.25 ? ((16 * b - 12) * b + 4) * b : b.squareRoot()
            return b + (2 * s - 1) * (d - b)
        case .hardLight: return hard(b, s)
        case .vividLight: return s <= 0.5 ? burn(b, 2 * s) : dodge(b, 2 * (s - 0.5))
        case .linearLight: return min(1, max(0, b + 2 * s - 1))
        case .pinLight: return s <= 0.5 ? min(b, 2 * s) : max(b, 2 * s - 1)
        case .hardMix: return b + s >= 1 ? 1 : 0
        case .difference: return abs(b - s)
        case .exclusion: return b + s - 2 * b * s
        case .subtract: return max(0, b - s)
        case .divide: return s <= 0 ? 1 : min(1, b / s)
        case .darkerColor, .lighterColor, .hue, .saturation, .color, .luminosity: return .nan
        }
    }

    @Test(arguments: BlendMode.allCases.filter { ![.passThrough, .dissolve, .darkerColor, .lighterColor, .hue, .saturation, .color, .luminosity].contains($0) })
    func separableBlendModesMatchReference(mode: BlendMode) {
        // Opaque gray levels, perceptual blending: result equals B(b, s) in gamma space.
        let samples: [(Double, Double)] = [(0.2, 0.7), (0.8, 0.3), (0.5, 0.5), (0.1, 0.9), (0.65, 0.4)]
        for (b, s) in samples {
            // Hard mix is a step function; skip samples sitting on its threshold.
            if mode == .hardMix && abs(b + s - 1) < 0.02 { continue }
            let back = CIImage(color: CIColor(red: b, green: b, blue: b, colorSpace: TestSupport.sRGB)!).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
            let src = CIImage(color: CIColor(red: s, green: s, blue: s, colorSpace: TestSupport.sRGB)!).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
            let out = src.blended(onto: back, mode: mode, opacity: 1, space: .perceptual)
            let px = TestSupport.pixels(out, rect: CGRect(x: 0, y: 0, width: 4, height: 4))
            let got = Double(px.pixel(x: 1, y: 1).x)
            let want = Self.reference(mode, b: b, s: s)
            #expect(abs(got - want) < 0.012, "\(mode.rawValue): b=\(b) s=\(s) got \(got) want \(want)")
        }
    }

    @Test func blendOverTransparentBackdropYieldsSource() {
        for mode in BlendMode.layerModes where mode != .dissolve {
            let src = CIImage(color: CIColor(red: 0.3, green: 0.6, blue: 0.9, colorSpace: TestSupport.sRGB)!).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 2))
            let out = src.blended(onto: CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 2)), mode: mode, opacity: 1, space: .perceptual)
            let c = TestSupport.rgba(TestSupport.pixels(out, rect: CGRect(x: 0, y: 0, width: 2, height: 2)), 0, 0)
            #expect(abs(c.x - 77) <= 2 && abs(c.y - 153) <= 2 && abs(c.z - 230) <= 2 && c.w == 255, "\(mode.rawValue) over transparent must equal the source")
        }
    }

    @Test func linearAndPerceptualMultiplyDiffer() {
        let rect = CGRect(x: 0, y: 0, width: 2, height: 2)
        let g = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: TestSupport.sRGB)!).cropped(to: rect)
        let perceptual = TestSupport.rgba(TestSupport.pixels(g.blended(onto: g, mode: .multiply, opacity: 1, space: .perceptual), rect: rect), 0, 0).x
        let linear = TestSupport.rgba(TestSupport.pixels(g.blended(onto: g, mode: .multiply, opacity: 1, space: .linear), rect: rect), 0, 0).x
        #expect(abs(perceptual - 64) <= 2, "Gamma-space 0.5×0.5 = 0.25 → 64")
        #expect(abs(linear - 60) <= 2, "Linear-light 0.214² = 0.046 → sRGB 0.235 → ~60")
        #expect(perceptual != linear)
    }

    @Test func luminosityModeKeepsBackdropHue() {
        let rect = CGRect(x: 0, y: 0, width: 2, height: 2)
        let back = CIImage(color: CIColor(red: 0.8, green: 0.2, blue: 0.2, colorSpace: TestSupport.sRGB)!).cropped(to: rect)
        let src = CIImage(color: CIColor(red: 0.9, green: 0.9, blue: 0.9, colorSpace: TestSupport.sRGB)!).cropped(to: rect)
        let c = TestSupport.rgba(TestSupport.pixels(src.blended(onto: back, mode: .luminosity, opacity: 1, space: .perceptual), rect: rect), 0, 0)
        #expect(c.x > c.y && c.x > c.z, "Red hue preserved")
        #expect(c.y > 100, "Lightness raised toward the source")
    }

    @Test func opacityScalesContribution() {
        let (m, id) = TestSupport.model(width: 8, height: 8, fill: SIMD4(1, 1, 1, 1))
        m.setOpacity(0.5, for: [id])
        let px = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 8, height: 8))
        let p = TestSupport.rgba(px, 3, 3)
        #expect(abs(p.w - 128) <= 1)
        #expect(abs(p.x - 128) <= 2, "premultiplied white at 50% is half as bright, not a quarter: \(p)")
    }

    @Test(arguments: [(BlendingSpace.perceptual, 128), (BlendingSpace.linear, 188)])
    func normalOpacityMixesInDocumentBlendingSpace(space: BlendingSpace, expected: Int) {
        // White at 50% over black: gamma-space mixing gives 50% gray; linear-light mixing is brighter.
        let (m, _) = TestSupport.model(width: 8, height: 8, fill: SIMD4(0, 0, 0, 1))
        let top = m.addEmptyRasterLayer(name: "White")
        m.perform("fill") { m.setRaster(m.layer(top)!.content.rasterID!, TestSupport.solidRaster(8, 8, SIMD4(1, 1, 1, 1))) }
        m.setOpacity(0.5, for: [top])
        var c = m.canvas; c.blendingSpace = space; m.perform("space") { m.setCanvas(c) }
        let p = TestSupport.rgba(TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 8, height: 8)), 3, 3)
        #expect(abs(p.x - expected) <= 3 && p.w == 255, "\(space): \(p)")
    }

    @Test func clippingMaskLimitsToBaseAlpha() {
        let m = DocumentModel(canvas: CanvasSpec(width: 20, height: 20))
        // Base: left half opaque.
        var base = RasterImage(width: 20, height: 20, layout: .rgba8)
        for y in 0..<20 { for x in 0..<10 { base.setPixel(x: x, y: y, SIMD4(0, 0, 1, 1)) } }
        let bid = UUID(), cid = UUID()
        m.perform("setup") {
            m.addRaster(base, id: bid)
            m.insertLayer(Layer(name: "Base", content: .raster(RasterContent(raster: bid))), parent: nil, index: 0)
            m.addRaster(TestSupport.solidRaster(20, 20, SIMD4(1, 0, 0, 1)), id: cid)
            var clip = Layer(name: "Clip", content: .raster(RasterContent(raster: cid)))
            clip.isClippingMask = true
            m.insertLayer(clip, parent: nil, index: 1)
        }
        let px = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 20, height: 20))
        #expect(TestSupport.rgba(px, 5, 5) == SIMD4(255, 0, 0, 255), "Clipped layer visible over base")
        #expect(TestSupport.rgba(px, 15, 5).w == 0, "Clipped layer hidden where base is transparent")
    }

    @Test func bitmapMaskHidesContent() {
        let (m, id) = TestSupport.model(width: 16, height: 16, fill: SIMD4(0, 1, 0, 1))
        var mask = RasterImage(width: 16, height: 16, layout: .gray8, defaultValue: 255)
        for y in 0..<16 { for x in 0..<8 { mask.setPixel(x: x, y: y, SIMD4(repeating: 0)) } }
        let mid = UUID()
        m.perform("mask") {
            m.addRaster(mask, id: mid)
            m.updateLayer(id) { $0.mask = LayerMask(bitmap: mid) }
        }
        let px = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 16, height: 16))
        #expect(TestSupport.rgba(px, 3, 8).w == 0)
        #expect(TestSupport.rgba(px, 12, 8) == SIMD4(0, 255, 0, 255))
        m.updateLayer(id) { $0.mask?.isInverted = true }
        let px2 = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 16, height: 16))
        #expect(TestSupport.rgba(px2, 3, 8).w == 255)
        #expect(TestSupport.rgba(px2, 12, 8).w == 0)
    }

    @Test func adjustmentLayerAffectsLayersBelowOnly() {
        let (m, _) = TestSupport.model(width: 8, height: 8, fill: SIMD4(0.5, 0.5, 0.5, 1))
        m.addLayer(Layer(name: "Invert", content: .adjustment([AdjustmentRegistry.makeInstance("invert")!])))
        let px = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 8, height: 8))
        let v = TestSupport.rgba(px, 2, 2).x
        #expect(abs(v - 127) <= 2, "Inverting 50% gray yields ~50% gray")
        let (m2, _) = TestSupport.model(width: 8, height: 8, fill: SIMD4(0.2, 0.2, 0.2, 1))
        m2.addLayer(Layer(name: "Invert", content: .adjustment([AdjustmentRegistry.makeInstance("invert")!])))
        let v2 = TestSupport.rgba(TestSupport.pixels(Compositor.shared.render(m2.snapshot()), rect: CGRect(x: 0, y: 0, width: 8, height: 8)), 2, 2).x
        #expect(abs(v2 - 204) <= 2)
    }

    @Test func proxyPyramidAveragesPixels() {
        var r = RasterImage(width: 4, height: 4, layout: .rgba8)
        r.setPixel(x: 0, y: 0, SIMD4(1, 1, 1, 1))
        let p = ProxyPyramid.shared.proxy(r, id: UUID(), level: 1)
        #expect(p?.width == 2 && p?.height == 2)
        let v = p?.pixel(x: 0, y: 0).w ?? 0
        #expect(abs(v - 0.25) < 0.01)
    }

    @Test(arguments: [0.5, 0.25, 0.1, 0.05])
    func zoomedOutRenderMatchesFullResolution(scale: Double) {
        // A multi-tile layer rendered through the proxy pyramid must look like the full-size layer.
        let (m, _) = TestSupport.model(width: 1300, height: 900, fill: SIMD4(0.2, 0.6, 0.4, 1))
        m.perform("Opacity") { m.updateLayer(m.rootLayers[0]) { $0.opacity = 0.5 } }
        let snap = m.snapshot()
        let ref = TestSupport.rgba(TestSupport.pixels(Compositor.shared.render(snap, RenderRequest(scale: 1)), rect: CGRect(x: 0, y: 0, width: 1300, height: 900)), 650, 450)
        let w = (1300 * scale).rounded(.down), h = (900 * scale).rounded(.down)
        let px = TestSupport.pixels(Compositor.shared.render(snap, RenderRequest(scale: scale)), rect: CGRect(x: 0, y: 0, width: w, height: h))
        for (x, y) in [(Int(w) / 2, Int(h) / 2), (1, 1), (Int(w) - 2, Int(h) - 2)] {
            let p = TestSupport.rgba(px, x, y)
            #expect(abs(p.w - ref.w) <= 3 && abs(p.y - ref.y) <= 3 && abs(p.x - ref.x) <= 3, "scale \(scale) at \(x),\(y): \(p) vs full-size \(ref)")
        }
    }

    @Test func groupPassThroughVersusIsolated() {
        let (m, _) = TestSupport.model(width: 8, height: 8, fill: SIMD4(0.8, 0.8, 0.8, 1))
        let inv = m.addLayer(Layer(name: "Invert", content: .adjustment([AdjustmentRegistry.makeInstance("invert")!])))
        let g = m.groupLayers([inv])!
        let pass = TestSupport.rgba(TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 8, height: 8)), 1, 1).x
        #expect(abs(pass - 51) <= 2, "Pass-through group lets the adjustment affect layers below")
        m.setBlendMode(.normal, for: [g])
        let iso = TestSupport.rgba(TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 8, height: 8)), 1, 1).x
        #expect(abs(iso - 204) <= 2, "Isolated group contains the adjustment")
    }
}
