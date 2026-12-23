import Testing
import Foundation
import CoreGraphics
@testable import LumeraKit

@Suite("Tools: brushes, selections, operations")
@MainActor
struct ToolTests {
    @Test func brushStrokeIsOneUndoEntryAndRespectsOpacity() {
        let (m, id) = TestSupport.model(width: 400, height: 300)
        var s = BrushSettings(); s.size = 20; s.hardness = 1; s.opacity = 0.5; s.flow = 1; s.pressureFlow = false; s.smoothing = 0
        let stroke = BrushStroke(model: m, layerID: id, mode: .paint, settings: s, color: LColor(red: 1, green: 0, blue: 0))!
        for x in stride(from: 20.0, through: 380, by: 4) { stroke.add(StrokeSample(point: CGPoint(x: x, y: 150))) }
        // Paint over the same spot repeatedly: opacity must cap coverage at 50%.
        for _ in 0..<10 { stroke.add(StrokeSample(point: CGPoint(x: 200, y: 150))) }
        #expect(stroke.finish())
        #expect(m.history.entries.count == 1)
        #expect(m.history.undoName == "Brush Stroke")
        let rid = m.layer(id)!.content.rasterID!
        let p = m.rasters[rid]!.pixel(x: 200, y: 150)
        #expect(abs(p.w - 0.5) < 0.02, "Stroke opacity caps accumulated alpha")
        #expect(m.rasters[rid]!.pixel(x: 200, y: 100).w == 0)
        m.undo()
        #expect(m.rasters[rid]!.pixel(x: 200, y: 150).w == 0)
    }

    @Test func eraserAndSelectionClipping() {
        let (m, id) = TestSupport.model(width: 200, height: 200, fill: SIMD4(0, 0, 1, 1))
        m.perform("sel") { m.setSelection(SelectionEngine.rect(CGRect(x: 0, y: 0, width: 100, height: 200), canvas: m.canvas.size)) }
        var s = BrushSettings(); s.size = 40; s.hardness = 1; s.pressureFlow = false; s.smoothing = 0
        let e = BrushStroke(model: m, layerID: id, mode: .eraser, settings: s, color: .black)!
        e.add(StrokeSample(point: CGPoint(x: 90, y: 100))); e.add(StrokeSample(point: CGPoint(x: 110, y: 100)))
        e.finish()
        let rid = m.layer(id)!.content.rasterID!
        #expect(m.rasters[rid]!.pixel(x: 90, y: 100).w < 0.01, "Erased inside selection")
        #expect(m.rasters[rid]!.pixel(x: 110, y: 100).w > 0.99, "Protected outside selection")
    }

    @Test func symmetryMirrorsDabs() {
        let (m, id) = TestSupport.model(width: 200, height: 100)
        var s = BrushSettings(); s.size = 10; s.hardness = 1; s.pressureFlow = false; s.smoothing = 0
        var sym = SymmetrySettings(); sym.kind = .vertical
        let st = BrushStroke(model: m, layerID: id, mode: .paint, settings: s, color: .black, symmetry: sym)!
        st.add(StrokeSample(point: CGPoint(x: 30, y: 50)))
        st.finish()
        let r = m.rasters[m.layer(id)!.content.rasterID!]!
        #expect(r.pixel(x: 30, y: 50).w > 0.9 && r.pixel(x: 170, y: 50).w > 0.9)
    }

    @Test func pixelPerfectRemovesCorners() {
        let (m, id) = TestSupport.model(width: 20, height: 20)
        let st = BrushStroke(model: m, layerID: id, mode: .pixel, settings: .pixel, color: .black)!
        // An L-shaped staircase: (5,5) → (6,5) → (6,6) should drop the corner (6,5).
        st.add(StrokeSample(point: CGPoint(x: 5.5, y: 5.5)))
        st.add(StrokeSample(point: CGPoint(x: 6.5, y: 5.5)))
        st.add(StrokeSample(point: CGPoint(x: 6.5, y: 6.5)))
        st.finish()
        let r = m.rasters[m.layer(id)!.content.rasterID!]!
        #expect(r.pixel(x: 5, y: 5).w == 1 && r.pixel(x: 6, y: 6).w == 1)
        #expect(r.pixel(x: 6, y: 5).w == 0, "Pixel-perfect removed the L corner")
    }

    @Test func dodgeAndBurnChangeLightness() {
        let (m, id) = TestSupport.model(width: 64, height: 64, fill: SIMD4(0.5, 0.5, 0.5, 1))
        var s = BrushSettings(); s.size = 30; s.strength = 1; s.pressureFlow = false; s.smoothing = 0
        let d = BrushStroke(model: m, layerID: id, mode: .dodge, settings: s, color: .black)!
        for _ in 0..<5 { d.add(StrokeSample(point: CGPoint(x: 20, y: 32))) }
        d.add(StrokeSample(point: CGPoint(x: 22, y: 32))); d.finish()
        let b = BrushStroke(model: m, layerID: id, mode: .burn, settings: s, color: .black)!
        b.add(StrokeSample(point: CGPoint(x: 50, y: 32))); b.add(StrokeSample(point: CGPoint(x: 52, y: 32))); b.finish()
        let r = m.rasters[m.layer(id)!.content.rasterID!]!
        #expect(r.pixel(x: 20, y: 32).x > 0.52)
        #expect(r.pixel(x: 51, y: 32).x < 0.48)
    }

    @Test func cloneCopiesFromOffset() {
        let (m, id) = TestSupport.model(width: 100, height: 100)
        let rid = m.layer(id)!.content.rasterID!
        m.perform("seed") { var r = m.rasters[rid]!; for y in 10..<20 { for x in 10..<20 { r.setPixel(x: x, y: y, SIMD4(0, 1, 0, 1)) } }; m.setRaster(rid, r) }
        var s = BrushSettings(); s.size = 8; s.hardness = 1; s.pressureFlow = false; s.smoothing = 0
        let c = BrushStroke(model: m, layerID: id, mode: .clone, settings: s, color: .black, cloneOffset: CGVector(dx: -50, dy: -50))!
        c.add(StrokeSample(point: CGPoint(x: 65, y: 65))); c.finish()
        #expect(m.rasters[rid]!.pixel(x: 65, y: 65).y > 0.95)
    }

    @Test func selectionBooleansAndMorphology() {
        let canvas = CGSize(width: 100, height: 100)
        let a = SelectionEngine.rect(CGRect(x: 0, y: 0, width: 60, height: 100), canvas: canvas)
        let b = SelectionEngine.rect(CGRect(x: 40, y: 0, width: 60, height: 100), canvas: canvas)
        let inter = SelectionEngine.combine(a, b, op: .intersect)!
        #expect(inter.pixel(x: 50, y: 50).x == 1 && inter.pixel(x: 10, y: 50).x == 0)
        let sub = SelectionEngine.combine(a, b, op: .subtract)!
        #expect(sub.pixel(x: 10, y: 50).x == 1 && sub.pixel(x: 50, y: 50).x == 0)
        let add = SelectionEngine.combine(a, b, op: .add)!
        #expect(add.pixel(x: 90, y: 50).x == 1)
        let inv = SelectionEngine.invert(a, canvas: canvas)
        #expect(inv.pixel(x: 80, y: 50).x == 1 && inv.pixel(x: 10, y: 50).x == 0)
        let grown = SelectionEngine.expand(SelectionEngine.rect(CGRect(x: 40, y: 40, width: 20, height: 20), canvas: canvas), by: 5)
        #expect(grown.pixel(x: 36, y: 50).x == 1 && grown.pixel(x: 33, y: 50).x == 0)
        let shrunk = SelectionEngine.expand(SelectionEngine.rect(CGRect(x: 40, y: 40, width: 20, height: 20), canvas: canvas), by: -5)
        #expect(shrunk.pixel(x: 43, y: 50).x == 0 && shrunk.pixel(x: 50, y: 50).x == 1)
        let feathered = SelectionEngine.feather(SelectionEngine.rect(CGRect(x: 40, y: 40, width: 20, height: 20), canvas: canvas), radius: 4)
        let edge = feathered.pixel(x: 40, y: 50).x
        #expect(edge > 0.2 && edge < 0.8, "Feathered edge is partial (\(edge))")
        let border = SelectionEngine.border(SelectionEngine.rect(CGRect(x: 20, y: 20, width: 60, height: 60), canvas: canvas), width: 6)
        #expect(border.pixel(x: 20, y: 50).x > 0.9 && border.pixel(x: 50, y: 50).x == 0)
        #expect(SelectionEngine.isEmpty(SelectionEngine.combine(a, a, op: .subtract)))
    }

    @Test func magicWandContiguousVsGlobal() {
        var buf = PixelBuffer(width: 50, height: 20, layout: .rgba8)
        for y in 0..<20 { for x in 0..<50 { buf.setPixel(x: x, y: y, (x < 10 || x >= 40) ? SIMD4(1, 0, 0, 1) : SIMD4(0, 0, 1, 1)) } }
        let contiguous = SelectionEngine.magicWand(buf, seed: (2, 5), tolerance: 0.1, contiguous: true, antialias: false)
        #expect(contiguous.pixel(x: 5, y: 5).x == 1 && contiguous.pixel(x: 45, y: 5).x == 0)
        let global = SelectionEngine.magicWand(buf, seed: (2, 5), tolerance: 0.1, contiguous: false, antialias: false)
        #expect(global.pixel(x: 45, y: 5).x == 1 && global.pixel(x: 20, y: 5).x == 0)
        let range = SelectionEngine.colorRange(buf, color: SIMD4(0, 0, 1, 1), tolerance: 0.2, fuzziness: 0.5)
        #expect(range.pixel(x: 20, y: 5).x > 0.9 && range.pixel(x: 5, y: 5).x == 0)
    }

    @Test func guidedRefinementFollowsEdges() {
        var guide = PixelBuffer(width: 64, height: 64, layout: .rgba8)
        for y in 0..<64 { for x in 0..<64 { guide.setPixel(x: x, y: y, x < 32 ? SIMD4(1, 1, 1, 1) : SIMD4(0, 0, 0, 1)) } }
        // A sloppy mask whose edge is at x=28 should snap toward the image edge at x=32.
        let rough = SelectionEngine.rect(CGRect(x: 0, y: 0, width: 28, height: 64), canvas: CGSize(width: 64, height: 64))
        let refined = SelectionEngine.refine(rough, guide: guide, radius: 8, epsilon: 1e-4)
        #expect(refined.pixel(x: 30, y: 32).x > rough.pixel(x: 30, y: 32).x)
        #expect(refined.pixel(x: 40, y: 32).x < 0.2)
    }

    @Test func mergeDownCombinesPixels() {
        let (m, a) = TestSupport.model(width: 32, height: 32, fill: SIMD4(1, 0, 0, 1))
        let b = m.addEmptyRasterLayer(name: "Top")
        let rb = m.layer(b)!.content.rasterID!
        m.perform("p") { var r = m.rasters[rb]!; for y in 0..<16 { for x in 0..<32 { r.setPixel(x: x, y: y, SIMD4(0, 0, 1, 1)) } }; m.setRaster(rb, r) }
        m.mergeDown(b)
        #expect(m.layerCount == 1 && m.layer(b) == nil)
        let r = m.rasters[m.layer(a)!.content.rasterID!]!
        #expect(r.pixel(x: 5, y: 5).z > 0.99 && r.pixel(x: 5, y: 25).x > 0.99)
        m.undo()
        #expect(m.layerCount == 2)
    }

    @Test func rasterizeTextAndConvertToOutlines() {
        let m = DocumentModel(canvas: CanvasSpec(width: 300, height: 120))
        let t = m.addLayer(Layer(name: "T", content: .text(TextContent(runs: [TextRun("Lumera", TextAttributes(size: 60))], mode: .point(origin: CGPoint(x: 10, y: 10))))))
        let dup = m.duplicateLayers([t]).first!
        m.convertToVector(dup)
        guard case .vector(let v)? = m.layer(dup)?.content else { Issue.record("Expected vector"); return }
        #expect(v.path.nodeCount > 20)
        m.rasterize(t)
        guard case .raster(let rc)? = m.layer(t)?.content else { Issue.record("Expected raster"); return }
        #expect(m.rasters[rc.raster]!.contentBounds().width > 100)
    }

    @Test func canvasGeometryOperations() throws {
        let (m, id) = TestSupport.model(width: 100, height: 50, fill: SIMD4(0, 1, 0, 1))
        try m.resizeCanvas(width: 200, height: 50, anchor: .left)
        #expect(m.canvas.width == 200)
        #expect(m.layerBounds(id) == CGRect(x: 0, y: 0, width: 100, height: 50))
        try m.crop(to: CGRect(x: 50, y: 0, width: 100, height: 50))
        #expect(m.layerBounds(id).minX == -50)
        m.rotateCanvas(.clockwise)
        #expect(m.canvas.width == 50 && m.canvas.height == 100)
        try m.resizeImage(width: 25, height: 50)
        #expect(m.canvas.width == 25)
        m.undo(); m.undo(); m.undo(); m.undo()
        #expect(m.canvas.width == 100 && m.canvas.height == 50)
    }

    @Test func alignAndDistribute() {
        let m = DocumentModel(canvas: CanvasSpec(width: 300, height: 100))
        var ids: [LayerID] = []
        for x in [10.0, 50.0, 200.0] {
            ids.append(m.addLayer(Layer(name: "r", content: .vector(VectorContent(shape: .rectangle(cornerRadius: 0), frame: CGRect(x: x, y: 10, width: 20, height: 20), fills: [FillStyle(paint: .black)])))))
        }
        m.distribute(ids, .horizontalCenters)
        let mids = ids.map { m.layerBounds($0).midX }
        #expect(abs((mids[1] - mids[0]) - (mids[2] - mids[1])) <= 1)
        m.align(ids, .bottom, toCanvas: true)
        #expect(ids.allSatisfy { abs(m.layerBounds($0).maxY - 100) < 0.5 })
    }

    @Test(arguments: [1.0, 0.66, 0.25])
    func meshWarpPreservesUnmovedEdges(scale: Double) throws {
        // Moving interior points must not eat into the layer's unmoved edges (placed photo layer,
        // as in the Warp workflow), at full and reduced display scales.
        let m = try #require(TemplateLibrary.template("learn.adjust")).makeDocument()
        let id = try #require(m.rootLayers.first { if case .placed = m.layer($0)?.content { return true }; return false })
        let b = m.layerBounds(id)
        var mesh = WarpMesh(rect: CGRect(origin: .zero, size: b.size), columns: 4, rows: 4)
        mesh.points[5].x += 120; mesh.points[6].y -= 90
        let w = (b.width * scale).rounded(.down), h = (b.height * scale).rounded(.down)
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let before = TestSupport.pixels(Compositor.shared.renderLayer(id, snap: m.snapshot(), RenderRequest(scale: scale)), rect: rect)
        m.perform("Warp") { m.updateLayer(id) { $0.warp = mesh } }
        let after = TestSupport.pixels(Compositor.shared.renderLayer(id, snap: m.snapshot(), RenderRequest(scale: scale)), rect: rect)
        // Pixels along the unmoved outer edge keep their original color.
        for (x, y) in [(2, Int(h) / 2), (Int(w) - 3, Int(h) / 2), (Int(w) / 2, 2), (Int(w) / 2, Int(h) - 3), (4, 4), (Int(w) - 5, 4)] {
            let a = TestSupport.rgba(before, x, y), c = TestSupport.rgba(after, x, y)
            let diff = abs(a.x - c.x) + abs(a.y - c.y) + abs(a.z - c.z) + abs(a.w - c.w)
            #expect(diff <= 16, "scale \(scale): edge pixel \(x),\(y) changed from \(a) to \(c)")
        }
    }

    @Test func liquifyAndMeshWarpDisplace() {
        var f = LiquifyField(extent: CGRect(x: 0, y: 0, width: 100, height: 100), spacing: 10)
        Liquify.dab(&f, brush: .push, center: CGPoint(x: 50, y: 50), delta: CGVector(dx: 10, dy: 0), radius: 30, pressure: 1)
        #expect(!f.isIdentity)
        Liquify.dab(&f, brush: .freeze, center: CGPoint(x: 10, y: 10), delta: .zero, radius: 20, pressure: 1)
        let before = f.offsets
        Liquify.dab(&f, brush: .push, center: CGPoint(x: 10, y: 10), delta: CGVector(dx: 10, dy: 0), radius: 5, pressure: 1)
        #expect(f.offsets[0] == before[0], "Frozen areas don't move")
        var mesh = WarpMesh(rect: CGRect(x: 0, y: 0, width: 100, height: 100), columns: 3, rows: 3)
        mesh.points[4] = CGPoint(x: 60, y: 50)
        #expect(MeshWarp.inverse(mesh, CGPoint(x: 60, y: 50)).map { abs($0.x - 50) < 1 } == true)
    }
}
