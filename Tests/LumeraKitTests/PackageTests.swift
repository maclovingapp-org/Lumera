import Testing
import Foundation
@testable import LumeraKit

@Suite("Lumera package format")
@MainActor
struct PackageTests {
    func sampleModel() -> DocumentModel {
        let m = DocumentModel(canvas: CanvasSpec(width: 300, height: 200, resolution: 144, colorProfile: .displayP3))
        let a = m.addEmptyRasterLayer(name: "Pixels")
        let rid = m.layer(a)!.content.rasterID!
        m.perform("paint") {
            var r = m.rasters[rid]!
            for y in 0..<50 { for x in 0..<280 { r.setPixel(x: x, y: y, SIMD4(0.9, 0.1, 0.3, 1)) } }
            m.setRaster(rid, r)
        }
        var v = Layer(name: "Star", content: .vector(VectorContent(shape: .star(points: 5, innerRatio: 0.45), frame: CGRect(x: 20, y: 20, width: 120, height: 120),
                                                                    fills: [FillStyle(paint: .color(.lumeraCyan))], strokes: [StrokeStyle(width: 4)])))
        v.effects = [EffectRegistry.makeInstance("dropShadow")!]
        m.addLayer(v)
        m.addLayer(Layer(name: "Title", content: .text(TextContent(runs: [TextRun("Lumera", TextAttributes(size: 36))], mode: .point(origin: CGPoint(x: 10, y: 150))))))
        m.addLayer(Layer(name: "Curves", content: .adjustment([AdjustmentRegistry.makeInstance("curves")!])))
        m.setSwatches([Swatch(name: "Cyan", color: .lumeraCyan)])
        var sel = RasterImage(width: 300, height: 200, layout: .gray8)
        sel.setPixel(x: 5, y: 5, SIMD4(repeating: 1))
        m.setSelection(sel)
        return m
    }

    @Test func quickLookImageFallsBackToRenderingWithoutStoredThumbnail() throws {
        let url = TestSupport.tempDir().appendingPathComponent("NoThumb.lumera")
        try DocumentPackage.writeAtomically(sampleModel().snapshot(freeze: true), activeLayer: nil, to: url)
        #expect(DocumentPackage.thumbnail(at: url) == nil, "written without a stored thumbnail")
        let img = try #require(DocumentPackage.displayImage(at: url, maxSide: 150))
        #expect(img.width == 150 && img.height == 100)
        #expect(DocumentPackage.displayImage(at: url.deletingLastPathComponent().appendingPathComponent("Missing.lumera"), maxSide: 150) == nil)
    }

    @Test func roundTripPreservesEverything() throws {
        let m = sampleModel()
        let url = TestSupport.tempDir().appendingPathComponent("Doc.lumera")
        try DocumentPackage.writeAtomically(m.snapshot(freeze: true), activeLayer: m.activeLayerID, to: url)
        let r = try DocumentPackage.read(from: url)
        #expect(r.warnings.isEmpty)
        #expect(r.migratedFrom == nil)
        let s = r.snapshot
        #expect(s.canvas == m.canvas)
        #expect(s.rootLayers == m.rootLayers)
        #expect(s.layers == m.layers)
        #expect(s.swatches == m.swatches)
        #expect(s.selection?.pixel(x: 5, y: 5).x == 1)
        for (id, raster) in m.rasters {
            let loaded = try #require(s.rasters[id])
            #expect(loaded.width == raster.width && loaded.tiles.count == raster.tiles.count)
            #expect(loaded.pixel(x: 10, y: 10) == raster.pixel(x: 10, y: 10))
        }
        #expect(DocumentPackage.validate(url).isValid)
    }

    @Test func overwriteIsAtomicAndKeepsOriginalOnFailure() async throws {
        let m = sampleModel()
        let dir = TestSupport.tempDir()
        let url = dir.appendingPathComponent("Doc.lumera")
        try DocumentPackage.writeAtomically(m.snapshot(freeze: true), activeLayer: nil, to: url)
        let before = try Data(contentsOf: url.appendingPathComponent("manifest.json"))
        // Simulate an interrupted save: cancellation during the write.
        let task = Task { @MainActor in
            withUnsafeCurrentTask { t in t?.cancel() }
            try DocumentPackage.writeAtomically(m.snapshot(freeze: true), activeLayer: nil, to: url)
        }
        await #expect(throws: (any Error).self) { try await task.value }
        let after = try Data(contentsOf: url.appendingPathComponent("manifest.json"))
        #expect(before == after)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("saving") }
        #expect(leftovers.isEmpty, "Temporary save directories are cleaned up")
    }

    @Test func unknownFieldsArePreserved() throws {
        let m = sampleModel()
        let url = TestSupport.tempDir().appendingPathComponent("Future.lumera")
        try DocumentPackage.writeAtomically(m.snapshot(freeze: true), activeLayer: nil, to: url)
        // Inject fields a future version might write.
        let mURL = url.appendingPathComponent("manifest.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: mURL)) as! [String: Any]
        json["futureFeature"] = ["enabled": true, "level": 3]
        var layers = json["layers"] as! [[String: Any]]
        layers[0]["hologramDepth"] = 12.5
        json["layers"] = layers
        try JSONSerialization.data(withJSONObject: json).write(to: mURL)
        let r = try DocumentPackage.read(from: url)
        #expect(r.snapshot.unknownManifestFields["futureFeature"] != nil)
        #expect(r.snapshot.layers.values.contains { $0.unknownFields["hologramDepth"] == .number(12.5) })
        // Re-save and confirm the fields survive.
        let url2 = TestSupport.tempDir().appendingPathComponent("Resaved.lumera")
        try DocumentPackage.writeAtomically(r.snapshot, activeLayer: nil, to: url2)
        let text = try String(contentsOf: url2.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(text.contains("futureFeature") && text.contains("hologramDepth"))
    }

    @Test func newerSchemaIsRefusedWithoutModification() throws {
        let m = sampleModel()
        let url = TestSupport.tempDir().appendingPathComponent("New.lumera")
        try DocumentPackage.writeAtomically(m.snapshot(freeze: true), activeLayer: nil, to: url)
        let mURL = url.appendingPathComponent("manifest.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: mURL)) as! [String: Any]
        json["schemaVersion"] = 99; json["minimumReaderVersion"] = 99
        try JSONSerialization.data(withJSONObject: json).write(to: mURL)
        #expect(throws: LumeraError.unsupportedDocumentVersion(found: 99, supported: DocumentPackage.schemaVersion)) { try DocumentPackage.read(from: url) }
    }

    @Test func corruptManifestThrowsTypedError() throws {
        let url = TestSupport.tempDir().appendingPathComponent("Bad.lumera")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url.appendingPathComponent("manifest.json"))
        #expect { try DocumentPackage.read(from: url) } throws: { e in
            if case LumeraError.corruptDocument = e { return true }; return false
        }
        #expect(!DocumentPackage.validate(url).isValid)
    }

    @Test func truncatedRasterIsRecoveredWithWarning() throws {
        let m = sampleModel()
        let url = TestSupport.tempDir().appendingPathComponent("Trunc.lumera")
        try DocumentPackage.writeAtomically(m.snapshot(freeze: true), activeLayer: nil, to: url)
        let rasterDir = url.appendingPathComponent("Rasters")
        for f in try FileManager.default.contentsOfDirectory(atPath: rasterDir.path) {
            let u = rasterDir.appendingPathComponent(f)
            let d = try Data(contentsOf: u)
            try d.prefix(d.count / 2).write(to: u)
        }
        let r = try DocumentPackage.read(from: url)
        #expect(!r.warnings.isEmpty, "Damage is reported")
        #expect(r.snapshot.layers.count == m.layers.count, "Every layer is still present")
    }

    @Test func danglingReferencesAreRepaired() throws {
        let m = sampleModel()
        let url = TestSupport.tempDir().appendingPathComponent("Dangling.lumera")
        try DocumentPackage.writeAtomically(m.snapshot(freeze: true), activeLayer: nil, to: url)
        let mURL = url.appendingPathComponent("manifest.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: mURL)) as! [String: Any]
        var roots = json["rootLayers"] as! [String]
        roots.append(UUID().uuidString)          // missing layer
        let orphan = roots.removeFirst()          // unreachable layer → orphan
        json["rootLayers"] = roots
        try JSONSerialization.data(withJSONObject: json).write(to: mURL)
        let r = try DocumentPackage.read(from: url)
        #expect(r.snapshot.rootLayers.contains(UUID(uuidString: orphan)!), "Orphans are recovered")
        #expect(r.snapshot.rootLayers.allSatisfy { r.snapshot.layers[$0] != nil })
        #expect(!r.warnings.isEmpty)
    }

    @Test(arguments: ["v1-document.lumera", "v2-document.lumera"])
    func migratesOlderFixtures(name: String) throws {
        let url = try #require(TestSupport.fixture(name), "Fixture \(name) must be bundled")
        let r = try DocumentPackage.read(from: url)
        #expect(r.migratedFrom != nil)
        let s = r.snapshot
        #expect(s.canvas.width == 120 && s.canvas.height == 80)
        let layer = try #require(s.layers.values.first { $0.name == "Background" })
        #expect(layer.isVisible == true)
        #expect(abs(layer.opacity - 0.75) < 1e-9)
        let hidden = try #require(s.layers.values.first { $0.name == "Hidden" })
        #expect(hidden.isVisible == false)
        #expect(s.canvas.blendingSpace == .perceptual)
    }

    @Test func rasterFileRejectsHostileHeader() throws {
        let u = TestSupport.tempDir().appendingPathComponent("x.lrt")
        var d = Data("LRT1".utf8)
        d.appendLE(UInt32(0xFFFF_FFFF)); d.appendLE(UInt32(0xFFFF_FFFF)); d.append(1); d.append(0); d.appendLE(UInt16(256)); d.appendLE(UInt32(0xFFFF_FFFF))
        try d.write(to: u)
        #expect(throws: (any Error).self) { try RasterFile.read(from: u, expectedWidth: 10, expectedHeight: 10, layout: .rgba8, defaultValue: 0) }
    }
}
