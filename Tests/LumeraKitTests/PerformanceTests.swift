import Testing
import Foundation
import CoreImage
import CoreGraphics
import Darwin
@testable import LumeraKit

/// Measured benchmarks on a 24 MP (6000 × 4000) multilayer document. Each test asserts a
/// generous budget (to catch regressions without flaking) and records the measured value.
/// Set TEST_RUNNER_LUMERA_PERF_OUT=<file> when running xcodebuild to collect the numbers.
@Suite("Performance", .serialized)
@MainActor
struct PerformanceTests {
    static let width = 6000, height = 4000

    // MARK: Fixtures

    /// Four full-canvas pixel layers with photographic-noise content, an adjustment layer,
    /// a shape and a text layer.
    static func largeDocument() -> DocumentModel {
        let m = DocumentModel(canvas: CanvasSpec(width: width, height: height))
        let size = CGSize(width: width, height: height)
        m.perform("Build") {
            for i in 0..<4 {
                let id = m.addEmptyRasterLayer(name: "Pixels \(i + 1)")
                guard let rid = m.layer(id)?.content.rasterID else { continue }
                let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
                    .transformed(by: CGAffineTransform(translationX: CGFloat(i * 97), y: 0))
                    .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 2 + i])
                    .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]) // opaque, like a photo
                    .cropped(to: CGRect(origin: .zero, size: size))
                m.setRaster(rid, RasterRender.raster(from: noise, size: size, layout: m.canvas.pixelLayout, colorSpace: m.canvas.colorProfile.storageColorSpace))
                if i > 0 { m.updateLayer(id) { $0.opacity = 0.5; $0.blendMode = .overlay } }
            }
            if let adj = AdjustmentRegistry.makeInstance("exposure") { m.addLayer(Layer(name: "Exposure", content: .adjustment([adj]))) }
            m.addLayer(Layer(name: "Shape", content: .vector(VectorContent(shape: .ellipse, frame: CGRect(x: 1500, y: 1000, width: 3000, height: 2000),
                                                                             fills: [FillStyle(paint: .color(LColor(red: 0.2, green: 0.5, blue: 0.9)))]))))
        }
        m.clearHistory()
        return m
    }

    static func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

    /// Unoptimized (Debug) builds run image loops 10–50× slower, so their budgets are relaxed.
    #if DEBUG
    static let configuration = "Debug", budgetFactor = 15.0
    #else
    static let configuration = "Release", budgetFactor = 1.0
    #endif

    static func record(_ name: String, _ value: Double, unit: String = "ms", budget: Double) {
        let limit = unit == "ms" ? budget * budgetFactor : budget
        #expect(value <= limit, "\(name): \(value) \(unit) exceeds the \(configuration) budget of \(limit) \(unit)")
        let line = String(format: "%@\t%@\t%.1f %@\t(budget %.0f %@)", configuration, name, value, unit, limit, unit)
        print("LUMERA_PERF\t" + line)
        if let path = ProcessInfo.processInfo.environment["LUMERA_PERF_OUT"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data((line + "\n").utf8)); try? h.close() }
            else { try? Data((line + "\n").utf8).write(to: url) }
        }
    }

    /// Physical memory footprint of this process (what Activity Monitor reports as Memory).
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    static func renderToBitmap(_ snap: DocumentSnapshot, scale: Double, region: CGRect) -> CGImage? {
        let img = Compositor.shared.render(snap, RenderRequest(scale: scale, region: region, interactive: true)).cropped(to: region)
        return RasterRender.cgImage(from: img, rect: region, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    // MARK: Benchmarks

    @Test func saveAndOpenLargeDocument() throws {
        let m = Self.largeDocument()
        let dir = TestSupport.tempDir()
        let url = dir.appendingPathComponent("Large.lumera")
        let clock = ContinuousClock()
        let snap = m.snapshot(freeze: true)
        let save = clock.measure { try? DocumentPackage.writeAtomically(snap, activeLayer: nil, to: url) }
        #expect(FileManager.default.fileExists(atPath: url.path))
        Self.record("Save 24 MP, 4 pixel layers (.lumera)", Self.ms(save), budget: 5_000)
        var result: DocumentPackage.ReadResult?
        let open = clock.measure { result = try? DocumentPackage.read(from: url) }
        #expect(result?.snapshot.layers.count == m.layers.count)
        Self.record("Open 24 MP, 4 pixel layers (.lumera)", Self.ms(open), budget: 3_000)
        // First screen render after open (fit-to-window at ~0.2×).
        let first = clock.measure { _ = Self.renderToBitmap(result!.snapshot, scale: 0.2, region: CGRect(x: 0, y: 0, width: 1200, height: 800)) }
        Self.record("First fit-to-window render after open", Self.ms(first), budget: 1_500)
        let bytes = (try? FileManager.default.subpathsOfDirectory(atPath: url.path).reduce(0) { sum, p in
            sum + ((try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(p).path)[.size] as? Int) ?? 0) }) ?? 0
        Self.record("Package size", Double(bytes) / 1_048_576, unit: "MB", budget: 400)
    }

    @Test func zoomAndPanFrames() {
        let m = Self.largeDocument()
        let snap = m.snapshot()
        let clock = ContinuousClock()
        _ = Self.renderToBitmap(snap, scale: 1, region: CGRect(x: 0, y: 0, width: 1600, height: 1000)) // warm-up
        var total = Duration.zero
        let frames = 20
        for i in 0..<frames {
            let region = CGRect(x: 200 + i * 80, y: 300 + i * 40, width: 1600, height: 1000)
            total += clock.measure { _ = Self.renderToBitmap(snap, scale: 1, region: region) }
        }
        let pan = Self.ms(total) / Double(frames)
        Self.record("Pan frame at 100% (1600×1000 viewport)", pan, budget: 100)
        var ztotal = Duration.zero
        let zooms: [Double] = [0.125, 0.25, 0.5, 1, 2]
        for z in zooms {
            let region = CGRect(x: 0, y: 0, width: 1600, height: 1000)
            ztotal += clock.measure { _ = Self.renderToBitmap(snap, scale: z, region: region) }
        }
        Self.record("Zoom frame (avg of 12.5%–200%)", Self.ms(ztotal) / Double(zooms.count), budget: 250)
    }

    @Test func longBrushStroke() {
        let m = Self.largeDocument()
        let id = m.rootLayers.first { if case .raster = m.layer($0)?.content { return true }; return false }!
        var s = BrushSettings(); s.size = 60; s.hardness = 0.6; s.spacing = 0.1; s.pressureFlow = false
        let stroke = BrushStroke(model: m, layerID: id, mode: .paint, settings: s, color: LColor(red: 0.9, green: 0.2, blue: 0.3))!
        let clock = ContinuousClock()
        let samples = 2000
        let t = clock.measure {
            for i in 0..<samples {
                let a = Double(i) / Double(samples) * .pi * 6
                stroke.add(StrokeSample(point: CGPoint(x: 3000 + cos(a) * (500 + Double(i)), y: 2000 + sin(a) * (300 + Double(i) / 2))))
            }
            #expect(stroke.finish())
        }
        Self.record("Long stroke: 2000 samples, 60 px (total)", Self.ms(t), budget: 4_000)
        Self.record("Long stroke: per input sample", Self.ms(t) / Double(samples), budget: 2)
        #expect(m.history.entries.count == 1)
    }

    @Test func adjustmentSliderRerender() {
        let m = Self.largeDocument()
        let adj = m.rootLayers.first { m.layer($0)?.isAdjustmentLayer == true }!
        let clock = ContinuousClock()
        let region = CGRect(x: 0, y: 0, width: 1200, height: 800)
        _ = Self.renderToBitmap(m.snapshot(), scale: 0.2, region: region)
        var total = Duration.zero
        let steps = 20
        for i in 0..<steps {
            total += clock.measure {
                m.perform("Exposure", coalesce: "slider") {
                    m.updateLayer(adj) { l in
                        if case .adjustment(var list) = l.content { list[0].params["ev"] = .number(Double(i) / 10); l.content = .adjustment(list) }
                    }
                }
                _ = Self.renderToBitmap(m.snapshot(), scale: 0.2, region: region)
            }
        }
        m.endCoalescing()
        Self.record("Adjustment slider step + fit render", Self.ms(total) / Double(steps), budget: 100)
        #expect(m.history.entries.count == 1, "A slider drag is one undo step")
    }

    @Test func layerThumbnail() {
        let m = Self.largeDocument()
        let snap = m.snapshot()
        let id = m.rootLayers.first!
        let clock = ContinuousClock()
        _ = Compositor.shared.renderLayer(id, snap: snap, RenderRequest(scale: 0.02, interactive: true))
        let t = clock.measure {
            let img = Compositor.shared.renderLayer(id, snap: snap, RenderRequest(scale: 128.0 / 6000, interactive: true)).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 86))
            _ = RasterRender.cgImage(from: img, rect: CGRect(x: 0, y: 0, width: 128, height: 86), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        Self.record("Layer thumbnail (128 px from 24 MP)", Self.ms(t), budget: 100)
    }

    @Test func exportFullResolution() async throws {
        let m = Self.largeDocument()
        let snap = m.snapshot(freeze: true)
        let dir = TestSupport.tempDir()
        let clock = ContinuousClock()
        for format in [ExportFormat.jpeg, .png] {
            var o = ExportOptions(); o.format = format
            var result: ExportResult?
            let t = try await clock.measure { result = try await Exporter.export(snap, options: o, baseName: "Bench", directory: dir) }
            #expect(result?.files.count == 1)
            Self.record("Export 24 MP \(format.displayName)", Self.ms(t), budget: 5_000)
        }
    }

    @Test func openCloseMemoryIsReclaimed() {
        let base = Self.footprintMB()
        var peak = base
        for _ in 0..<3 {
            autoreleasepool {
                let m = Self.largeDocument()
                _ = Self.renderToBitmap(m.snapshot(), scale: 0.25, region: CGRect(x: 0, y: 0, width: 1500, height: 1000))
                peak = max(peak, Self.footprintMB())
            }
            RenderDevice.shared.purgeCaches()
            RenderCache.shared.removeAll()
        }
        let after = Self.footprintMB()
        Self.record("Memory: baseline", base, unit: "MB", budget: 4_000)
        Self.record("Memory: peak with one 24 MP document", peak, unit: "MB", budget: 6_000)
        Self.record("Memory: after 3 open/close cycles", after, unit: "MB", budget: 4_000)
        #expect(after - base < 600, "Closing documents must release most of their memory (grew \(Int(after - base)) MB)")
    }
}
