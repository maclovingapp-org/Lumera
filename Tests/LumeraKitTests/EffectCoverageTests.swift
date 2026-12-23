import Testing
import CoreImage
@testable import LumeraKit

@Suite("Effect & adjustment coverage")
struct EffectCoverageTests {
    static let rect = CGRect(x: 0, y: 0, width: 64, height: 48)
    static var sample: CIImage {
        EffectRegistry.gradientImage(.twoColor(LColor(red: 0.9, green: 0.3, blue: 0.2), LColor(red: 0.1, green: 0.4, blue: 0.9)), in: rect)
    }
    static var ctx: FilterContext { FilterContext(scale: 1, canvasRect: rect, layerBounds: rect, colorSpace: TestSupport.sRGB) }

    @Test(arguments: EffectRegistry.all.map(\.id))
    func everyEffectRenders(id: String) throws {
        print("effect:", id)
        let d = try #require(EffectRegistry.definition(id))
        let out = d.render(Self.sample, d.defaultParams, Self.ctx)
        #expect(!out.extent.isInfinite)
        let px = TestSupport.pixels(out.cropped(to: Self.rect).composited(over: CIImage(color: .clear).cropped(to: Self.rect)), rect: Self.rect)
        let p = px.pixel(x: 32, y: 24)
        #expect(p.x.isFinite && p.w.isFinite)
    }

    @Test(arguments: AdjustmentRegistry.all.map(\.id))
    func everyAdjustmentRenders(id: String) throws {
        print("adjustment:", id)
        let d = try #require(AdjustmentRegistry.definition(id))
        let out = d.render(Self.sample, d.defaultParams, Self.ctx)
        let px = TestSupport.pixels(out, rect: Self.rect)
        let p = px.pixel(x: 32, y: 24)
        #expect(p.w > 0.99, "\(id) keeps opaque pixels opaque")
    }

    /// Golden check: blurring a flat, opaque color must leave the interior unchanged.
    @Test(arguments: ["gaussianBlur", "boxBlur", "motionBlur", "zoomBlur", "spinBlur", "discBlur", "medianBlur", "surfaceBlur", "noiseReduction"])
    func blursPreserveFlatColor(id: String) throws {
        let d = try #require(EffectRegistry.definition(id))
        let big = CGRect(x: 0, y: 0, width: 400, height: 300)
        let ctx = FilterContext(scale: 1, canvasRect: big, layerBounds: big, colorSpace: TestSupport.sRGB)
        let flat = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: big)
        let out = d.render(flat, d.defaultParams, ctx)
        let p = TestSupport.rgba(TestSupport.pixels(out, rect: big), 200, 150)
        let ref = TestSupport.rgba(TestSupport.pixels(flat, rect: big), 200, 150)
        #expect(abs(p.x - ref.x) <= 4 && abs(p.y - ref.y) <= 4 && abs(p.z - ref.z) <= 4 && abs(p.w - 255) <= 2, "\(id): center \(p) vs \(ref)")
    }

    @Test func effectOpacityCrossFadesLinearly() throws {
        // Edges of a flat image is black; at 50% the result is the midpoint of gray and black
        // (in linear light), not a darker product of the two opacities.
        let big = CGRect(x: 0, y: 0, width: 200, height: 200)
        let ctx = FilterContext(scale: 1, canvasRect: big, layerBounds: big, colorSpace: TestSupport.sRGB)
        let flat = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: big)
        var fx = try #require(EffectRegistry.makeInstance("edges")); fx.opacity = 0.5
        let full = TestSupport.rgba(TestSupport.pixels(EffectRegistry.apply([{ var f = fx; f.opacity = 1; return f }()], to: flat, ctx: ctx), rect: big), 100, 100)
        let half = TestSupport.rgba(TestSupport.pixels(EffectRegistry.apply([fx], to: flat, ctx: ctx), rect: big), 100, 100)
        func lin(_ v: Int) -> Double { let c = Double(v) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let expected = (lin(128) + lin(full.x)) / 2
        #expect(full.x < 40, "Edges of a flat image is dark: \(full)")
        #expect(abs(lin(half.x) - expected) < 0.01 && half.w == 255, "half \(half), full \(full)")
    }

    @Test func invertAdjustmentInvertsGammaSpace() {
        let d = AdjustmentRegistry.definition("invert")!
        let gray = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2, colorSpace: TestSupport.sRGB)!).cropped(to: Self.rect)
        let v = TestSupport.rgba(TestSupport.pixels(d.render(gray, d.defaultParams, Self.ctx), rect: Self.rect), 1, 1).x
        #expect(abs(v - 204) <= 2)
    }

    @Test func curvesIdentityIsNeutral() {
        let d = AdjustmentRegistry.definition("curves")!
        let before = TestSupport.pixels(Self.sample, rect: Self.rect)
        let after = TestSupport.pixels(d.render(Self.sample, d.defaultParams, Self.ctx), rect: Self.rect)
        for x in stride(from: 0, to: 64, by: 9) {
            let a = TestSupport.rgba(before, x, 10), b = TestSupport.rgba(after, x, 10)
            #expect(abs(a.x - b.x) <= 2 && abs(a.z - b.z) <= 2)
        }
    }

    @Test func exposurePlusOneDoublesLinearLight() {
        let d = AdjustmentRegistry.definition("exposure")!
        var p = d.defaultParams; p.set("ev", 1)
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: TestSupport.sRGB)!).cropped(to: Self.rect)
        let v = Double(TestSupport.pixels(d.render(gray, p, Self.ctx), rect: Self.rect).pixel(x: 2, y: 2).x)
        let expected = ColorMath.linearToSRGB(min(1, ColorMath.srgbToLinear(0.5) * 2))
        #expect(abs(v - expected) < 0.02)
    }

    @Test func monotoneCurveNeverOvershoots() {
        let c = MonotoneCurve(points: [CurvePoint(0, 0), CurvePoint(0.4, 0.8), CurvePoint(0.5, 0.82), CurvePoint(1, 1)])
        var last = -1.0
        for i in 0...200 { let v = c.value(at: Double(i) / 200); #expect(v >= last - 1e-9); last = v }
        #expect(abs(c.value(at: 0.4) - 0.8) < 1e-9)
    }
}
