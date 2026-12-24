import Testing
import Foundation
import CoreGraphics
import CoreImage
import UniformTypeIdentifiers
@testable import LumeraKit

@Suite("Codecs")
@MainActor
struct CodecTests {
    /// A 64×48 test image: red left half, semi-transparent blue right half.
    static func testImage(alpha: Bool = true) -> CGImage {
        var buf = PixelBuffer(width: 64, height: 48, layout: .rgba8)
        for y in 0..<48 { for x in 0..<64 {
            buf.setPixel(x: x, y: y, x < 32 ? SIMD4(1, 0, 0, 1) : (alpha ? SIMD4(0, 0, 0.5, 0.5) : SIMD4(0, 0, 1, 1)))
        } }
        return buf.makeCGImage(colorSpace: TestSupport.sRGB)!
    }

    static func sample(_ img: CGImage, _ x: Int, _ y: Int) -> SIMD4<Int> {
        let r = RasterImage(cgImage: img, layout: .rgba8, colorSpace: TestSupport.sRGB)
        let p = r.pixel(x: x, y: y)
        return SIMD4(Int((p.x * 255).rounded()), Int((p.y * 255).rounded()), Int((p.z * 255).rounded()), Int((p.w * 255).rounded()))
    }

    @Test(arguments: [ExportFormat.png, .tiff, .jpeg, .heic, .bmp, .gif, .webp, .avif, .jpeg2000, .exr, .tga])
    func rasterRoundTrip(format: ExportFormat) throws {
        guard format.isAvailable else {
            // Recorded in the capability matrix as "not writable on this Mac".
            return
        }
        let src = Self.testImage(alpha: format.supportsTransparency)
        let data = try ImageCodec.encode([src], options: .init(type: format.utType, quality: 1, includeMetadata: true, metadata: ["author": "Lumera Test"]))
        #expect(data.count > 0)
        let decoded = try ImageCodec.decode(data: data)
        #expect(decoded.image.width == 64 && decoded.image.height == 48)
        let left = Self.sample(decoded.image, 8, 20)
        let tol = format.supportsQuality || format == .gif ? 24 : 3
        #expect(abs(left.x - 255) <= tol && left.y <= tol && left.z <= tol, "\(format.rawValue) left \(left)")
        if format.supportsTransparency && format != .gif && format != .bmp && format != .exr {
            let right = Self.sample(decoded.image, 50, 20)
            #expect(abs(right.w - 128) <= 12, "\(format.rawValue) preserves alpha: \(right)")
        }
    }

    @Test func metadataCanBeStripped() throws {
        let src = Self.testImage()
        let withMeta = try ImageCodec.encode([src], options: .init(type: .jpeg, includeMetadata: true, metadata: ["author": "Someone Private"]))
        let without = try ImageCodec.encode([src], options: .init(type: .jpeg, includeMetadata: false, metadata: ["author": "Someone Private"]))
        let d1 = try ImageCodec.decode(data: withMeta), d2 = try ImageCodec.decode(data: without)
        let tiff1 = d1.metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let tiff2 = d2.metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        #expect(tiff1?[kCGImagePropertyTIFFArtist as String] as? String == "Someone Private")
        #expect(tiff2?[kCGImagePropertyTIFFArtist as String] == nil)
    }

    @Test func embeddedICCProfileIsRecognized() throws {
        let src = Self.testImage()
        let p3 = ImageCodec.convert(src, to: .displayP3, intent: .relativeColorimetric, depth: .eight, alpha: true)!
        let data = try ImageCodec.encode([p3], options: .init(type: .png))
        let d = try ImageCodec.decode(data: data)
        #expect(d.profile == .displayP3)
        let adobe = ImageCodec.convert(src, to: .adobeRGB, intent: .perceptual, depth: .sixteen, alpha: false)!
        let tiff = try ImageCodec.decode(data: try ImageCodec.encode([adobe], options: .init(type: .tiff)))
        #expect(tiff.profile == .adobeRGB)
        #expect(tiff.bitsPerComponent == 16)
    }

    @Test func truncatedRasterIsRejected() throws {
        let data = try ImageCodec.encode([Self.testImage()], options: .init(type: .png))
        #expect(throws: (any Error).self) { try ImageCodec.decode(data: data.prefix(40)) }
        #expect(throws: (any Error).self) { try ImageCodec.decode(data: Data("not an image".utf8)) }
    }

    @Test func oversizedDimensionsAreRejected() throws {
        // A PNG header claiming 100000 × 100000 pixels.
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        png.appendBE(UInt32(100_000)); png.appendBE(UInt32(100_000)); png.append(contentsOf: [8, 6, 0, 0, 0]); png.append(contentsOf: [0, 0, 0, 0])
        #expect(throws: (any Error).self) { try ImageCodec.decode(data: png) }
    }

    // MARK: SVG

    @Test func svgPathGrammar() throws {
        let p = try SVGCodec.parsePathData("M10 10 h 20 v20 H10 z m40 0 l10-5 5,5 c 1 1 2 2 3 3 s4 4 5 5 q2 2 4 0 t4 0 a5 5 0 0 1 10 0 Z")
        #expect(!p.isEmpty)
        let b = p.boundingBoxOfPath
        #expect(b.minX == 10 && b.minY <= 5)
        #expect(throws: (any Error).self) { try SVGCodec.parsePathData("M 10 10 X 5") }
        #expect(throws: (any Error).self) { try SVGCodec.parsePathData("M 10") }
    }

    @Test func svgImportShapesColorsAndTransforms() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 400 200">
          <script>alert('never runs')</script>
          <defs><linearGradient id="g"><stop offset="0" stop-color="#ff0000"/><stop offset="1" stop-color="blue"/></linearGradient></defs>
          <rect x="0" y="0" width="100" height="50" fill="#00ff00"/>
          <g transform="translate(200,0)" opacity="0.5"><circle cx="50" cy="50" r="40" fill="url(#g)" stroke="black" stroke-width="4"/></g>
          <text x="10" y="150" font-size="20" fill="rgb(255,0,0)">Hello</text>
          <image href="http://example.com/x.png" width="10" height="10"/>
        </svg>
        """
        let doc = try SVGCodec.parse(Data(svg.utf8))
        #expect(doc.size == CGSize(width: 200, height: 100))
        #expect(doc.warnings.contains { $0.contains("External") })
        var shapes: [SVGDocument.Shape] = [], texts: [SVGDocument.Text] = []
        func walk(_ n: [SVGDocument.Node]) { for x in n { switch x { case .shape(let s): shapes.append(s); case .text(let t): texts.append(t); case .group(_, _, let c): walk(c); default: break } } }
        walk(doc.nodes)
        #expect(shapes.count == 2)
        #expect(shapes[0].path.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 50, height: 25), "viewBox scale 0.5 applied")
        if case .gradient(let g)? = shapes[1].fill { #expect(g.stops.count == 2) } else { Issue.record("Gradient fill expected") }
        #expect(shapes[1].stroke?.width == 2, "Stroke width scales with the viewBox")
        #expect(texts.first?.text == "Hello")
    }

    @Test func svgRoundTripPreservesVectors() throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 300, height: 200))
        let star = Layer(name: "Star", content: .vector(VectorContent(shape: .star(points: 5, innerRatio: 0.5), frame: CGRect(x: 10, y: 10, width: 100, height: 100),
                                                                      fills: [FillStyle(paint: .color(LColor(hex: "#3366CC")!))], strokes: [StrokeStyle(paint: .color(.black), width: 3)])))
        m.addLayer(star)
        m.addLayer(Layer(name: "Ellipse", content: .vector(VectorContent(shape: .ellipse, frame: CGRect(x: 150, y: 50, width: 80, height: 40), fills: [FillStyle(paint: .gradient(.twoColor(.white, .black)))]))))
        let (text, _) = SVGCodec.write(m.snapshot(), rasterize: { _ in nil })
        #expect(text.contains("<path") && text.contains("#3366cc"))
        let back = try SVGCodec.parse(Data(text.utf8))
        let m2 = DocumentImporter.makeDocument(.svg(back, data: Data()), name: "rt", sourceURL: nil)
        let vectors = m2.layers.values.compactMap { l -> VectorContent? in if case .vector(let v) = l.content { return v }; return nil }
        #expect(vectors.count == 2)
        let starBack = try #require(vectors.first { v in if case .color(let c)? = v.fills.first?.paint { return c.hexString == "#3366CC" }; return false })
        let origBounds = star.content.vectorPathBounds
        #expect(abs(starBack.path.bounds.minX - origBounds.minX) < 0.01 && abs(starBack.path.bounds.width - origBounds.width) < 0.01)
        #expect(starBack.strokes.first?.width == 3)
    }

    @Test func svgRejectsHostileInput() {
        let bomb = "<!DOCTYPE lolz [<!ENTITY lol \"lol\"><!ENTITY lol2 \"&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;\">]><svg><text>&lol2;</text></svg>"
        _ = try? SVGCodec.parse(Data(bomb.utf8)) // must not hang or crash
        #expect(throws: (any Error).self) { try SVGCodec.parse(Data("<html></html>".utf8)) }
        #expect(throws: (any Error).self) { try SVGCodec.parse(Data("<svg><path d=".utf8)) }
    }

    // MARK: PSD

    @Test func psdRoundTripLayersGroupsMasks() throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 80, height: 60))
        let a = m.addEmptyRasterLayer(name: "Red Square")
        m.perform("paint") {
            var r = m.rasters[m.layer(a)!.content.rasterID!]!
            for y in 10..<30 { for x in 10..<30 { r.setPixel(x: x, y: y, SIMD4(1, 0, 0, 1)) } }
            m.setRaster(m.layer(a)!.content.rasterID!, r)
        }
        let b = m.addEmptyRasterLayer(name: "Grüne Ebene")
        m.perform("paint") {
            var r = m.rasters[m.layer(b)!.content.rasterID!]!
            for y in 20..<50 { for x in 40..<70 { r.setPixel(x: x, y: y, SIMD4(0, 1, 0, 1)) } }
            m.setRaster(m.layer(b)!.content.rasterID!, r)
        }
        m.setOpacity(0.5, for: [b]); m.setBlendMode(.multiply, for: [b])
        let g = m.groupLayers([b], name: "Folder")!
        m.setVisibility(false, for: [a])
        m.select([b]); m.addMask(b, fromSelection: false)
        let (data, _) = PSDExport.make(m.snapshot(), depth16: false)
        let psd = try PSDCodec.read(data)
        #expect(psd.width == 80 && psd.height == 60)
        let m2 = DocumentImporter.makeDocument(.psd(psd), name: "rt", sourceURL: nil)
        let byName = Dictionary(uniqueKeysWithValues: m2.layers.values.map { ($0.name, $0) })
        let red = try #require(byName["Red Square"]); let green = try #require(byName["Grüne Ebene"]); let folder = try #require(byName["Folder"])
        #expect(red.isVisible == false)
        #expect(abs(green.opacity - 0.5) < 0.01 && green.blendMode == .multiply)
        #expect(folder.children == [green.id])
        #expect(green.mask?.bitmap != nil)
        #expect(m2.rootLayers.count == 2)
        let gr = m2.rasters[green.content.rasterID!]!
        let origin = green.transform
        #expect(origin.tx == 40 && origin.ty == 20)
        #expect(gr.pixel(x: 5, y: 5).y > 0.99)
        _ = g
    }

    @Test func psdRejectsMalformed() {
        #expect(throws: (any Error).self) { try PSDCodec.read(Data("8BPS".utf8)) }
        var hostile = Data("8BPS".utf8); hostile.appendBE(UInt16(1)); hostile.append(Data(count: 6)); hostile.appendBE(UInt16(3))
        hostile.appendBE(UInt32(0x7FFF_FFFF)); hostile.appendBE(UInt32(0x7FFF_FFFF)); hostile.appendBE(UInt16(8)); hostile.appendBE(UInt16(3))
        #expect(throws: (any Error).self) { try PSDCodec.read(hostile) }
        #expect(throws: (any Error).self) { try PSDCodec.unpackBits(Data([0x05, 0x01]), expected: 10) }
    }

    @Test func packBitsRoundTrip() throws {
        let row: [UInt8] = [1, 1, 1, 1, 2, 3, 4, 4, 4, 5] + Array(repeating: 9, count: 200) + (0..<50).map { UInt8($0) }
        let packed = row.withUnsafeBufferPointer { PSDCodec.packBits($0) }
        let unpacked = try PSDCodec.unpackBits(Data(packed), expected: row.count)
        #expect(Array(unpacked) == row)
    }

    // MARK: PDF

    @Test func pdfExportKeepsVectorsAndReimports() throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 200, height: 100))
        m.addLayer(Layer(name: "Box", content: .vector(VectorContent(shape: .rectangle(cornerRadius: 10), frame: CGRect(x: 10, y: 10, width: 80, height: 50), fills: [FillStyle(paint: .color(.lumeraViolet))]))))
        m.addLayer(Layer(name: "Label", content: .text(TextContent(runs: [TextRun("Vector PDF", TextAttributes(size: 18))], mode: .point(origin: CGPoint(x: 100, y: 20))))))
        let (data, _) = PDFCodec.write(m.snapshot(), rasterize: { _ in nil }, rasterizeAll: { _ in nil })
        let pages = try PDFCodec.pages(data)
        #expect(pages.count == 1 && pages[0].size == CGSize(width: 200, height: 100))
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("/Subtype /Image"), "No raster images for pure vector content")
        let doc = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
        #expect(doc.numberOfPages == 1)
    }

    @Test func aiWithoutPDFStreamIsRefused() async throws {
        let dir = TestSupport.tempDir()
        let url = dir.appendingPathComponent("legacy.ai")
        try Data("%!PS-Adobe-3.0\n%%Creator: Adobe Illustrator\n".utf8).write(to: url)
        await #expect(throws: (any Error).self) { _ = try await DocumentImporter.load(url: url) }
    }

    // MARK: LUT

    @Test func cubeLUTParseAndHostileInput() throws {
        let id = CubeLUT.identity(size: 5)
        let parsed = try CubeLUT.parse(id.serialized())
        #expect(parsed.size == 5 && parsed.data.count == 5 * 5 * 5 * 4)
        #expect(throws: (any Error).self) { try CubeLUT.parse("LUT_3D_SIZE 999\n") }
        #expect(throws: (any Error).self) { try CubeLUT.parse("LUT_3D_SIZE 2\n0 0 0\n1 1 nan\n") }
        #expect(throws: (any Error).self) { try CubeLUT.parse("LUT_3D_SIZE 2\n0 0 0\n") }
    }

    // MARK: Video

    @Test func videoExportAndReimport() async throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 64, height: 48))
        let (_, _) = (m.addImageLayer(Self.testImage(alpha: false), name: "Frame"), 0)
        var c = m.canvas; c.timelineDuration = 0.5; c.frameRate = 10
        m.perform("t") { m.setCanvas(c) }
        let dir = TestSupport.tempDir()
        var o = ExportOptions(); o.format = .mp4; o.frameRate = 10
        let result = try await Exporter.export(m.snapshot(freeze: true), options: o, baseName: "clip", directory: dir)
        let url = try #require(result.files.first)
        let info = try await VideoCodec.probe(url: url)
        #expect(info.naturalSize == CGSize(width: 64, height: 48))
        #expect(abs(info.duration - 0.5) < 0.15)
        let frame = try await VideoCodec.frame(url: url, time: 0.1)
        let px = Self.sample(frame, 10, 20)
        #expect(px.x > 200 && px.z < 60, "Red half survives H.264 encoding")
    }

    @Test func invalidVideoFailsClearly() async throws {
        let url = TestSupport.tempDir().appendingPathComponent("bad.mp4")
        try Data(repeating: 0x42, count: 4096).write(to: url)
        await #expect(throws: (any Error).self) { _ = try await VideoCodec.probe(url: url) }
    }

    // MARK: Export pipeline

    @Test func exportScalesArtboardsAndOverwrite() async throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 100, height: 100))
        _ = m.addImageLayer(Self.testImage(), name: "img")
        var ab = Layer(name: "Icon", content: .artboard(ArtboardContent(frame: CGRect(x: 0, y: 0, width: 50, height: 50))))
        ab.children = []
        m.addLayer(ab)
        let dir = TestSupport.tempDir()
        var o = ExportOptions(); o.format = .png; o.scales = [1, 2]; o.scope = .artboards
        let r = try await Exporter.export(m.snapshot(freeze: true), options: o, baseName: "doc", directory: dir)
        #expect(r.files.map(\.lastPathComponent).sorted() == ["Icon@1x.png", "Icon@2x.png"])
        let two = try ImageCodec.decode(url: dir.appendingPathComponent("Icon@2x.png"))
        #expect(two.image.width == 100)
        let est = await Exporter.estimateSize(m.snapshot(), options: o)
        #expect((est ?? 0) > 0)
    }
}

extension LayerContent {
    var vectorPathBounds: CGRect { if case .vector(let v) = self { return v.path.bounds }; return .null }
}
