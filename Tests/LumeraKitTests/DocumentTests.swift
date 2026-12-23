import Testing
import Foundation
@testable import LumeraKit

@Suite("Document model & history")
@MainActor
struct DocumentTests {
    @Test func addRenameUndoRedo() {
        let m = DocumentModel(canvas: CanvasSpec(width: 100, height: 100))
        let id = m.addEmptyRasterLayer(name: "A")
        #expect(m.layerCount == 1)
        m.rename(id, to: "Renamed")
        #expect(m.layer(id)?.name == "Renamed")
        #expect(m.history.undoName == "Rename Layer")
        m.undo()
        #expect(m.layer(id)?.name == "A")
        m.undo()
        #expect(m.layerCount == 0 && m.rootLayers.isEmpty)
        m.redo(); m.redo()
        #expect(m.layer(id)?.name == "Renamed")
    }

    @Test func coalescedSliderProducesOneEntry() {
        let (m, id) = TestSupport.model()
        for v in [0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2] { m.setOpacity(v, for: [id], live: true) }
        m.endCoalescing()
        #expect(m.history.entries.count == 1)
        #expect(abs((m.layer(id)?.opacity ?? 0) - 0.2) < 1e-9)
        m.undo()
        #expect(m.layer(id)?.opacity == 1)
        m.setOpacity(0.5, for: [id], live: true)
        #expect(m.history.entries.count == 1, "Undo breaks coalescing; new gesture starts fresh")
    }

    @Test func groupUngroupAndReorder() {
        let m = DocumentModel(canvas: CanvasSpec(width: 10, height: 10))
        let a = m.addEmptyRasterLayer(name: "A"), b = m.addEmptyRasterLayer(name: "B"), c = m.addEmptyRasterLayer(name: "C")
        #expect(m.rootLayers == [a, b, c])
        let g = m.groupLayers([a, b])!
        #expect(m.rootLayers == [g, c])
        #expect(m.layer(g)?.children == [a, b])
        m.arrange([g], .bringToFront)
        #expect(m.rootLayers == [c, g])
        m.ungroup(g)
        #expect(m.rootLayers == [c, a, b])
        #expect(m.layer(g) == nil)
        m.undo()
        #expect(m.rootLayers == [c, g])
        m.moveLayers([c], to: g, index: 0)
        #expect(m.layer(g)?.children == [c, a, b])
        m.moveLayers([g], to: g, index: 0)
        #expect(m.rootLayers == [g], "Moving a group into itself is refused")
    }

    @Test func duplicateDeepCopiesRasterData() {
        let (m, id) = TestSupport.model(width: 8, height: 8, fill: SIMD4(1, 0, 0, 1))
        let dup = m.duplicateLayers([id]).first!
        let r1 = m.layer(id)!.content.rasterID!, r2 = m.layer(dup)!.content.rasterID!
        #expect(r1 != r2)
        let s = m.beginRasterEdit(r2)!
        m.writableTile(s, TileKey(0, 0))?.withMutableBytes { $0.storeBytes(of: UInt32(0xFF00FF00), as: UInt32.self) }
        m.commitRasterEdit(s, name: "Paint")
        #expect(m.rasters[r1]!.pixel(x: 0, y: 0).x == 1, "Original raster untouched by edits to the duplicate")
    }

    @Test func deleteRemovesUnreferencedRasters() {
        let (m, id) = TestSupport.model()
        let rid = m.layer(id)!.content.rasterID!
        m.removeLayers([id])
        #expect(m.rasters[rid] == nil)
        m.undo()
        #expect(m.rasters[rid] != nil && m.layer(id) != nil)
    }

    @Test func tileEditSessionUndoRestoresOnlyTouchedTiles() {
        let (m, id) = TestSupport.model(width: 600, height: 600, fill: SIMD4(0, 0, 1, 1))
        let rid = m.layer(id)!.content.rasterID!
        let s = m.beginRasterEdit(rid)!
        for key in [TileKey(0, 0), TileKey(1, 1)] {
            m.writableTile(s, key)?.withMutableBytes { p in
                for i in 0..<(kTileSize * kTileSize) { p.storeBytes(of: UInt32(0xFF0000FF), toByteOffset: i * 4, as: UInt32.self) }
            }
        }
        m.commitRasterEdit(s, name: "Brush Stroke")
        #expect(s.touchedTileCount == 2)
        #expect(m.rasters[rid]!.pixel(x: 10, y: 10).x == 1)
        #expect(m.rasters[rid]!.pixel(x: 300, y: 300).x == 1)
        #expect(m.rasters[rid]!.pixel(x: 550, y: 10).z == 1)
        if case .tiles(_, let deltas) = m.history.entries.last!.changes.first! { #expect(deltas.count == 2) } else { Issue.record("Expected a tile-level change") }
        m.undo()
        #expect(m.rasters[rid]!.pixel(x: 10, y: 10).z == 1)
        m.redo()
        #expect(m.rasters[rid]!.pixel(x: 10, y: 10).x == 1)
    }

    @Test func frozenTilesAreNeverMutated() {
        let t = TileBuffer(layout: .rgba8)
        t.freeze()
        var r = RasterImage(width: 256, height: 256, layout: .rgba8)
        r.setTile(TileKey(0, 0), t)
        let w = r.writableTile(TileKey(0, 0))
        #expect(w !== t, "Writing to a frozen tile must copy it")
    }

    @Test func failedTransactionRollsBack() {
        let (m, id) = TestSupport.model()
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try m.perform("Broken") {
                m.rename(id, to: "Temp")
                throw Boom()
            }
        }
        #expect(m.layer(id)?.name == "Base")
        #expect(m.history.entries.isEmpty)
    }

    @Test func historyNavigation() {
        let (m, id) = TestSupport.model()
        m.rename(id, to: "1"); m.rename(id, to: "2"); m.rename(id, to: "3")
        m.revertHistory(to: 1)
        #expect(m.layer(id)?.name == "1")
        m.revertHistory(to: 3)
        #expect(m.layer(id)?.name == "3")
        m.revertHistory(to: 0)
        #expect(m.layer(id)?.name == "Base")
    }

    @Test func linkedLayersMoveTogether() {
        let m = DocumentModel(canvas: CanvasSpec(width: 10, height: 10))
        let a = m.addEmptyRasterLayer(name: "A"), b = m.addEmptyRasterLayer(name: "B")
        m.link([a, b])
        m.translate([a], by: CGVector(dx: 5, dy: 3))
        #expect(m.layer(b)?.transform.tx == 5 && m.layer(b)?.transform.ty == 3)
        m.setLocked(true, for: [b])
        m.translate([a], by: CGVector(dx: 1, dy: 0))
        #expect(m.layer(b)?.transform.tx == 5, "Locked layers do not move")
    }

    @Test func historyMemoryIsBounded() {
        let (m, id) = TestSupport.model()
        m.setHistoryLimits(maxEntries: 5, maxBytes: 1 << 30)
        for i in 0..<20 { m.rename(id, to: "n\(i)") }
        #expect(m.history.entries.count == 5)
        #expect(m.canUndo)
    }
}
