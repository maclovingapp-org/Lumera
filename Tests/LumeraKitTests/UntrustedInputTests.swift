import Testing
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
@testable import LumeraKit

/// Regression tests for damaged or hostile files, and for results that must stay correct.
/// Each one crashed, hung or gave a wrong result before its fix.
@MainActor
struct UntrustedInputTests {
    // MARK: Packages

    static func savedDocument() throws -> (url: URL, manifest: [String: Any]) {
        let (m, _) = TestSupport.model(width: 300, height: 300, fill: SIMD4(1, 0, 0, 1))
        let url = TestSupport.tempDir().appendingPathComponent("Doc.lumera")
        try DocumentPackage.write(m.snapshot(freeze: true), activeLayer: nil, to: url)
        let data = try Data(contentsOf: url.appendingPathComponent("manifest.json"))
        return (url, try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]))
    }

    static func rewrite(_ manifest: [String: Any], at url: URL) throws {
        try JSONSerialization.data(withJSONObject: manifest).write(to: url.appendingPathComponent("manifest.json"))
    }

    @Test(arguments: [UInt64.max, UInt64(Int64.max), UInt64(Int64.max) - 3])
    func tileOffsetsOutsideTheFileAreDropped(offset: UInt64) throws {
        let (url, manifest) = try Self.savedDocument()
        let rasters = try #require(manifest["rasters"] as? [[String: Any]])
        let file = url.appendingPathComponent("Rasters").appendingPathComponent(try #require(rasters[0]["file"] as? String))
        var d = try Data(contentsOf: file)
        // First index entry: header (20) + tx, ty (8), then the 64-bit offset.
        withUnsafeBytes(of: offset.littleEndian) { d.replaceSubrange(28..<36, with: $0) }
        try d.write(to: file)
        let r = try DocumentPackage.read(from: url)
        #expect(!r.warnings.isEmpty)
    }

    @Test func rasterPathsCannotLeaveThePackage() throws {
        let (url, manifest) = try Self.savedDocument()
        var m = manifest
        var rasters = try #require(m["rasters"] as? [[String: Any]])
        let name = try #require(rasters[0]["file"] as? String)
        let outside = url.deletingLastPathComponent().appendingPathComponent("outside.lrt")
        try FileManager.default.moveItem(at: url.appendingPathComponent("Rasters/\(name)"), to: outside)
        rasters[0]["file"] = "../../outside.lrt"
        m["rasters"] = rasters
        try Self.rewrite(m, at: url)
        let r = try DocumentPackage.read(from: url)
        #expect(!r.warnings.isEmpty)
        #expect(r.snapshot.rasters.values.allSatisfy { $0.tiles.isEmpty })
    }

    @Test func absurdSizesAndWarpGridsAreRepaired() throws {
        let (url, manifest) = try Self.savedDocument()
        var m = manifest
        var rasters = try #require(m["rasters"] as? [[String: Any]])
        rasters[0]["width"] = Int.max; rasters[0]["height"] = Int.max
        m["rasters"] = rasters
        var canvas = try #require(m["canvas"] as? [String: Any])
        canvas["resolution"] = 0; canvas["frameRate"] = 1e300; canvas["timelineDuration"] = 1e300
        m["canvas"] = canvas
        var layers = try #require(m["layers"] as? [[String: Any]])
        layers[0]["liquify"] = ["columns": 900, "rows": 900, "extent": [[0, 0], [300, 300]], "offsets": [1, 1], "freeze": [0]] as [String: Any]
        layers[0]["warp"] = ["columns": 9, "rows": 9, "points": [[0, 0], [400, 400]], "sourceRect": [[0, 0], [300, 300]]] as [String: Any]
        m["layers"] = layers
        try Self.rewrite(m, at: url)
        let r = try DocumentPackage.read(from: url)
        _ = TestSupport.pixels(Compositor.shared.render(r.snapshot), rect: CGRect(x: 0, y: 0, width: 300, height: 300))
        let c = r.snapshot.canvas
        #expect(c.resolution > 0 && c.frameRate <= 1000 && c.timelineDuration < 1e9)
        #expect(!r.warnings.isEmpty)
    }

    @Test func veryDeepGroupsOpen() throws {
        let (url, manifest) = try Self.savedDocument()
        var m = manifest
        let base = try #require((m["layers"] as? [[String: Any]])?.first)
        let ids = (0..<30_000).map { _ in UUID().uuidString }
        var layers: [[String: Any]] = [base]
        for (i, id) in ids.enumerated() {
            let kids: [Any] = i + 1 < ids.count ? [ids[i + 1]] : [base["id"] as Any]
            layers.append(["id": id, "name": "g", "content": ["group": ["_0": ["isPassThrough": true]]], "children": kids])
        }
        m["layers"] = layers; m["rootLayers"] = [ids[0]]
        try Self.rewrite(m, at: url)
        let r = try DocumentPackage.read(from: url)
        #expect(r.snapshot.layers.count == ids.count + 1)
        #expect(r.snapshot.allLayersRenderOrder.count == ids.count + 1, "Every layer stays reachable")
    }

    @Test func negativeCornerRadiusDrawsASquareBubble() {
        let p = ShapeKind.speechBubble(cornerRadius: -20, tailPosition: 0.3).makePath(in: CGRect(x: 0, y: 0, width: 100, height: 80))
        #expect(!p.bounds.isEmpty)
    }

    // MARK: Two documents that share layer IDs

    @Test func copiesOfADocumentDoNotShareCachedPixels() throws {
        // "Save As" copies keep their raster IDs, so both can be open with the same IDs and tile counts.
        let (a, _) = TestSupport.model(width: 64, height: 64, fill: SIMD4(1, 0, 0, 1))
        let dir = TestSupport.tempDir()
        let one = dir.appendingPathComponent("One.lumera"), two = dir.appendingPathComponent("Two.lumera")
        var snap = a.snapshot(freeze: true)
        try DocumentPackage.write(snap, activeLayer: nil, to: one)
        for id in snap.rasters.keys { snap.rasters[id] = TestSupport.solidRaster(64, 64, SIMD4(0, 0, 1, 1)) }
        try DocumentPackage.write(snap, activeLayer: nil, to: two)
        for scale in [1.0, 0.25] {
            let r = CGRect(x: 0, y: 0, width: 64 * scale, height: 64 * scale)
            let red = TestSupport.pixels(Compositor.shared.render(try DocumentPackage.read(from: one).snapshot, RenderRequest(scale: scale)), rect: r)
            let blue = TestSupport.pixels(Compositor.shared.render(try DocumentPackage.read(from: two).snapshot, RenderRequest(scale: scale)), rect: r)
            #expect(TestSupport.rgba(red, 8, 8).x > 250)
            #expect(TestSupport.rgba(blue, 8, 8).z > 250, "The second document must show its own pixels")
        }
    }

    // MARK: Colour

    @Test func wideGamutPhotosKeepTheirColours() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        var buf = PixelBuffer(width: 16, height: 16, layout: .rgba8)
        for y in 0..<16 { for x in 0..<16 { buf.setPixel(x: x, y: y, SIMD4(230, 40, 60, 255) / 255) } }
        let img = try #require(buf.makeCGImage(colorSpace: p3))
        let decoded = DecodedImage(image: img, profile: .displayP3, metadata: [:], frameCount: 1, typeIdentifier: "public.png", dpi: 72, bitsPerComponent: 8)
        let m = DocumentImporter.makeDocument(.raster(frames: [decoded]), name: "p3", sourceURL: nil)
        #expect(m.canvas.colorProfile == .displayP3)
        let r = try #require(m.rasters.values.first)
        let px = r.pixel(x: 8, y: 8) * 255
        #expect(abs(px.x - 230) <= 1 && abs(px.y - 40) <= 1 && abs(px.z - 60) <= 1, "got \(px)")
    }

    // MARK: Saving after import

    @Test func photosWithUndefinedExifNumbersCanBeSaved() throws {
        let img = CodecTests.testImage()
        let d = DecodedImage(image: img, profile: .sRGB, metadata: ["{Exif}": ["FNumber": Double.nan, "SubjectDistance": Double.infinity, "ISOSpeed": 100.0]],
                             frameCount: 1, typeIdentifier: "public.jpeg", dpi: 72, bitsPerComponent: 8)
        let m = DocumentImporter.makeDocument(.raster(frames: [d]), name: "x", sourceURL: nil)
        let url = TestSupport.tempDir().appendingPathComponent("Exif.lumera")
        try DocumentPackage.write(m.snapshot(freeze: true), activeLayer: nil, to: url)
        #expect(m.metadata.sourceEXIF["ISOSpeed"] == .number(100))
    }

    @Test func longUnicodeFileNamesCanBeSaved() throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 100, height: 100))
        let dir = TestSupport.tempDir()
        let src = dir.appendingPathComponent(String(repeating: "写", count: 80) + ".png")
        try ImageCodec.encode([CodecTests.testImage()], options: .init(type: .png)).write(to: src)
        _ = try DocumentImporter.place(url: src, into: m, link: false)
        let url = dir.appendingPathComponent("Long.lumera")
        try DocumentPackage.write(m.snapshot(freeze: true), activeLayer: nil, to: url)
        let r = try DocumentPackage.read(from: url)
        #expect(r.warnings.isEmpty)
        let rec = try #require(r.snapshot.assets.values.first)
        let file = try r.snapshot.assetStore.fileURL(for: rec)
        #expect(file.pathExtension == "png")
        #expect(try r.snapshot.assetStore.data(for: rec) == Data(contentsOf: src))
    }

    // MARK: PSD

    static func be32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian) { Array($0) } }
    static func be64(_ v: UInt64) -> [UInt8] { withUnsafeBytes(of: v.bigEndian) { Array($0) } }

    static func psdHeader(psb: Bool) -> [UInt8] {
        var h: [UInt8] = Array("8BPS".utf8)
        h += [0, psb ? 2 : 1]
        h += [UInt8](repeating: 0, count: 6)
        h += [0, 3]
        h += be32(8); h += be32(8)
        h += [0, 8, 0, 3]
        h += be32(0); h += be32(0)
        return h
    }

    @Test func hugeSectionLengthsInLargePhotoshopFilesAreRejected() {
        var b = Self.psdHeader(psb: true)
        b += Self.be64(UInt64(Int64.max) - 1); b += Self.be64(UInt64(Int64.max) - 1); b += [0, 1]
        _ = try? PSDCodec.read(Data(b))
    }

    @Test(arguments: [0, 1, 2] as [UInt8])
    func absurdLayerRectanglesInPhotoshopFilesAreRejected(compression: UInt8) {
        var layer: [UInt8] = Self.be32(0x8000_0000)
        layer += Self.be32(0x8000_0000); layer += Self.be32(0x7FFF_FFFF); layer += Self.be32(0x7FFF_FFFF)
        layer += [0, 1, 0, 0]; layer += Self.be32(20)
        layer += Array("8BIMnorm".utf8); layer += [255, 0, 0, 0]
        layer += Self.be32(12); layer += Self.be32(0); layer += Self.be32(0); layer += [0, 0, 0, 0]
        var info: [UInt8] = [0, 1]
        info += layer; info += [0, compression]; info += [UInt8](repeating: 7, count: 18)
        var b = Self.psdHeader(psb: false)
        b += Self.be32(UInt32(info.count + 4)); b += Self.be32(UInt32(info.count)); b += info
        _ = try? PSDCodec.read(Data(b))
    }

    // MARK: SVG

    @Test(arguments: [
        "<rect width=\"50\" height=\"50\" rx=\"5\" ry=\"-5\"/>",
        "<rect width=\"nan%\" height=\"5\" x=\"nan\"/>",
        "<g transform=\"scale(1e200) scale(1e200)\"><rect width=\"5\" height=\"5\"/></g>",
        "<g transform=\"translate(nan inf)\"><path d=\"M0 0 L 5 5 L 0 5 Z\"/></g>",
        "<path d=\"M0 0 L 999999999 5 L 0 5 Z\" transform=\"scale(1e12)\"/>",
        "<text x=\"5\" y=\"9\" font-size=\"nan\" opacity=\"nan\">hello</text>",
        "<rect width=\"5\" height=\"5\" stroke=\"red\" stroke-width=\"inf\" stroke-dasharray=\"nan 0 -1\" fill-opacity=\"nan\"/>",
        "<linearGradient id=\"g\" x1=\"nan%\" x2=\"inf%\"><stop offset=\"nan\"/><stop offset=\"1\" stop-opacity=\"nan\"/></linearGradient><rect width=\"9\" height=\"9\" fill=\"url(#g)\"/>",
    ])
    func svgWithImpossibleNumbersImportsRendersSavesAndExports(body: String) throws {
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100\" height=\"100\" viewBox=\"0 0 100 100\">\(body)</svg>".utf8)
        guard let doc = try? SVGCodec.parse(svg) else { return }
        let m = DocumentImporter.makeDocument(.svg(doc, data: svg), name: "x", sourceURL: nil)
        let snap = m.snapshot(freeze: true)
        _ = TestSupport.pixels(Compositor.shared.render(snap), rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        try DocumentPackage.write(snap, activeLayer: nil, to: TestSupport.tempDir().appendingPathComponent("S.lumera"))
        _ = SVGCodec.write(snap, rasterize: { _ in nil })
    }

    @Test func numbersAfterClosePathAreRejectedAtOnce() {
        #expect(throws: (any Error).self) { try SVGCodec.parsePathData("M0 0 L5 5 Z 5") }
    }

    @Test func svgExportKeepsSmallScales() {
        let m = DocumentModel(canvas: CanvasSpec(width: 100, height: 100))
        var l = Layer(name: "Tiny", content: .vector(VectorContent(shape: .rectangle(cornerRadius: 0), frame: CGRect(x: 0, y: 0, width: 80_000, height: 80_000), customPath: VectorPath(), fills: [FillStyle(paint: .black)], strokes: [])))
        l.transform = CGAffineTransform(scaleX: 0.00123, y: 0.00123)
        m.addLayer(l)
        #expect(SVGCodec.write(m.snapshot(), rasterize: { _ in nil }).0.contains("0.00123"))
    }

    // MARK: PDF

    /// A 200×100 pt page with a red lower-left quarter and /Rotate 90, written by hand.
    static func rotatedPDF() -> Data {
        var s = "%PDF-1.4\n"; var offs: [Int] = []
        func obj(_ t: String) { offs.append(s.utf8.count); s += "\(offs.count) 0 obj\n\(t)\nendobj\n" }
        obj("<</Type/Catalog/Pages 2 0 R>>")
        obj("<</Type/Pages/Kids[3 0 R]/Count 1>>")
        obj("<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]/Rotate 90/Contents 4 0 R/Resources<<>>>>")
        let c = "1 0 0 rg 0 0 100 50 re f"
        obj("<</Length \(c.utf8.count)>>\nstream\n\(c)\nendstream")
        let x = s.utf8.count
        s += "xref\n0 5\n0000000000 65535 f \n"
        s += offs.map { String(format: "%010d 00000 n \n", $0) }.joined()
        s += "trailer<</Size 5/Root 1 0 R>>\nstartxref\n\(x)\n%%EOF"
        return Data(s.utf8)
    }

    @Test func rotatedPDFPagesAreDrawnUpright() throws {
        let data = Self.rotatedPDF()
        let pages = try PDFCodec.pages(data)
        #expect(pages[0].size == CGSize(width: 100, height: 200))
        let m = DocumentImporter.makeDocument(.pdf(data: data, pages: pages), name: "r", sourceURL: nil)
        let w = m.canvas.width, h = m.canvas.height
        let px = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: w, height: h))
        // Turned 90° clockwise, the lower-left quarter becomes the upper-left quarter.
        #expect(TestSupport.rgba(px, w / 4, h / 4).x > 250 && TestSupport.rgba(px, w / 4, h / 4).w > 250)
        #expect(TestSupport.rgba(px, w * 3 / 4, h / 4).w == 0)
        #expect(TestSupport.rgba(px, w / 4, h * 3 / 4).w == 0)
    }

    // MARK: Export

    @Test func itemsWithTheSameNameGetTheirOwnFiles() async throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 100, height: 100))
        var c = m.canvas
        c.slices = [ExportSlice(name: "Slice", rect: CGRect(x: 0, y: 0, width: 10, height: 10)), ExportSlice(name: "slice", rect: CGRect(x: 0, y: 0, width: 20, height: 20)),
                    ExportSlice(name: "Outside", rect: CGRect(x: 500, y: 0, width: 20, height: 20))]
        m.perform("s") { m.setCanvas(c) }
        let dir = TestSupport.tempDir()
        var o = ExportOptions(); o.format = .png; o.scope = .slices
        let r = try await Exporter.export(m.snapshot(freeze: true), options: o, baseName: "doc", directory: dir)
        #expect(r.files.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)
    }

    @Test func cancelledVideoExportKeepsTheExistingFile() async throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 64, height: 48))
        var c = m.canvas; c.timelineDuration = 60
        m.perform("t") { m.setCanvas(c) }
        let dir = TestSupport.tempDir()
        let old = Data("the previous export".utf8)
        try old.write(to: dir.appendingPathComponent("clip.mp4"))
        var o = ExportOptions(); o.format = .mp4
        let snap = m.snapshot(freeze: true), options = o
        let task = Task { try await Exporter.export(snap, options: options, baseName: "clip", directory: dir) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        _ = try? await task.value
        #expect(try Data(contentsOf: dir.appendingPathComponent("clip.mp4")) == old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["clip.mp4"])
    }

    /// Writes a WAV tone; reading it back needs no audio device.
    static func tone(seconds: Double, to url: URL) throws {
        let f = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: f.settings)
        let n = AVAudioFrameCount(seconds * 44100)
        let b = try #require(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n))
        b.frameLength = n
        for ch in 0..<2 { for i in 0..<Int(n) { b.floatChannelData![ch][i] = sin(Float(i) * 0.05) * 0.5 } }
        try file.write(from: b)
    }

    @Test(.timeLimit(.minutes(2))) func fractionalFrameRatesAndLongAudioStayInSync() async throws {
        let dir = TestSupport.tempDir()
        let wav = dir.appendingPathComponent("tone.wav"), out = dir.appendingPathComponent("out.mp4")
        try Self.tone(seconds: 40, to: wav)
        var s = VideoCodec.ExportSettings(duration: 40); s.frameRate = 23.976
        let img = CodecTests.testImage(alpha: false)
        try await VideoCodec.export(to: out, size: CGSize(width: 64, height: 48), settings: s, audioSource: .init(url: wav, start: 0), progress: { _ in }) { _ in img }
        let asset = AVURLAsset(url: out)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first), audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let vd = try await video.load(.timeRange).duration.seconds, ad = try await audio.load(.timeRange).duration.seconds
        #expect(abs(vd - 40) < 0.045, "video lasts \(vd)")
        #expect(abs(ad - 40) < 0.1, "audio lasts \(ad)")
    }
}
