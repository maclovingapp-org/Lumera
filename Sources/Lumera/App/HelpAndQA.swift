import SwiftUI
import AppKit
import CoreImage
import LumeraKit

/// Built-in help: concepts, tools with shortcuts, and capability notes.
struct HelpView: View {
    @State private var query = ""
    var body: some View {
        NavigationSplitView {
            List {
                Section("Getting Started") {
                    NavigationLink("Documents & Saving") { HelpPage(title: "Documents & Saving", text: HelpText.documents) }
                    NavigationLink("Layers, Masks & Clipping") { HelpPage(title: "Layers", text: HelpText.layers) }
                    NavigationLink("Nondestructive Color") { HelpPage(title: "Color", text: HelpText.color) }
                    NavigationLink("Intelligent Features & Privacy") { HelpPage(title: "Intelligence", text: HelpText.intelligence) }
                    NavigationLink("Import & Export Formats") { HelpPage(title: "Formats", text: HelpText.formats) }
                }
                Section("Tools") {
                    ForEach(ToolKind.allCases.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { t in
                        NavigationLink { HelpPage(title: t.name, text: t.helpText + (t.effectiveShortcut.map { "\n\nShortcut: \(String($0).uppercased())" } ?? "")) } label: { Label(t.name, systemImage: t.symbol) }
                    }
                }
            }
            .searchable(text: $query)
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            HelpPage(title: "Welcome to Lumera", text: HelpText.intro)
        }
        .frame(minWidth: 700, minHeight: 500)
    }
}

struct HelpPage: View {
    let title: String
    let text: String
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.largeTitle.weight(.semibold))
                Text(text).font(.body).textSelection(.enabled)
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum HelpText {
    static let intro = "Lumera is a native image editor and design studio. Start from the Welcome window with a new document, a file, the clipboard, a photo from Photos, or a template.\n\nThe tool rail is on the left, the canvas in the middle and panels on the right. Choose a workspace (Photography, Design, Painting, Vector) from the toolbar, drag panel tabs to move them, and right-click a tab to move it to the other side."
    static let documents = "Lumera documents (.lumera) keep every layer, mask, effect, vector and text editable. Documents autosave in place; use File ▸ Revert To ▸ Browse All Versions to go back in time. Opening a JPEG, PSD or RAW file creates a new Lumera document — the original file is never overwritten. Use Export to write other formats."
    static let layers = "Every layer can have a bitmap mask, a vector mask, opacity, blend mode and nondestructive effects. Clipping a layer (⌥⌘G) limits it to the layer below. Groups can pass through (blend with layers below) or be isolated. Adjustment layers change everything beneath them without touching pixels."
    static let color = "Add adjustments from the Adjust panel: Curves, Levels, Color Wheels, White Balance, HSL, Selective Color and more. Each adjustment can be limited by a mask, a luminosity range or a color range. Soft-proof and gamut warnings are in the Image menu."
    static let intelligence = "Select Subject, Remove Background, Auto Enhance, Auto Straighten, Suggest Crop, Super Resolution and Remove Object all run on this Mac using Apple’s Vision, Core Image and MetalFX frameworks, and Lumera’s own content-aware fill. Image Playground and shape generation use Apple Intelligence on-device when it is available and turned on. Nothing is uploaded."
    static let formats = "Open: JPEG, PNG, HEIC, TIFF, GIF, BMP, TGA, WebP, AVIF, JPEG 2000, OpenEXR, camera RAW supported by macOS, PSD (layered raster), SVG, PDF, PDF-compatible AI, EPS preview images, MP4 and QuickTime.\nExport: the raster formats this Mac can encode, layered PSD (pixel layers, groups, masks), vector PDF and SVG, animated GIF, MP4 and QuickTime video."
}

extension ToolKind {
    /// The shortcut, honoring user customization in Settings ▸ Shortcuts.
    var effectiveShortcut: Character? {
        if let o = ShortcutStore.overrides[rawValue] { return o.first }
        return shortcut
    }
}

/// Visual-QA harness. When launched with `-LumeraQAScenario <name>`, Lumera stages a UI
/// state and writes its window numbers to a file so a script can capture exactly Lumera's
/// windows (never the rest of the screen). Inactive in normal launches.
@MainActor
enum QAHarness {
    static var scenario: String? { UserDefaults.standard.string(forKey: "LumeraQAScenario") }

    static func recordLaunch(ms: Double) {
        guard scenario != nil || UserDefaults.standard.bool(forKey: "LumeraQARecordLaunch") else { return }
        try? String(format: "%.1f", ms).write(to: outputDir.appendingPathComponent("launch_ms.txt"), atomically: true, encoding: .utf8)
    }

    static var outputDir: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("LumeraQA", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func runIfRequested() -> Bool {
        guard let s = scenario else { return false }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            await stage(s)
            try? await Task.sleep(for: .milliseconds(1800))
            writeWindows(s)
        }
        return true
    }

    static func writeWindows(_ s: String) {
        let wins = NSApp.windows.filter { $0.isVisible }.sorted { $0.orderedIndex < $1.orderedIndex }
        let text = wins.map { "\($0.windowNumber)\t\($0.title)\t\(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: "\n")
        try? text.write(to: outputDir.appendingPathComponent("windows-\(s).txt"), atomically: true, encoding: .utf8)
    }

    /// Builds a representative multilayer composition for inspection.
    static func sampleDocument(layers extra: Int = 0) -> DocumentModel {
        let m = (TemplateLibrary.template("poster.aurora") ?? TemplateLibrary.all[0]).makeDocument()
        m.perform("QA") {
            if let photo = TemplateLibrary.template("photo.triptych") { _ = photo }
            let a = AdjustmentRegistry.makeInstance("vibrance").map { Layer(name: "Vibrance", content: .adjustment([$0])) }
            if let a { m.addLayer(a) }
            for i in 0..<extra {
                m.addLayer(Layer(name: "A very long layer name that should truncate gracefully in the panel \(i + 1)", content: .vector(VectorContent(shape: .ellipse, frame: CGRect(x: 100 + i * 30, y: 100 + i * 20, width: 200, height: 200), fills: [FillStyle(paint: .color(LColor(hsb: .init(hue: Double(i) / Double(max(extra, 1)), saturation: 0.7, brightness: 0.9, alpha: 1))))]))))
            }
        }
        m.clearHistory()
        return m
    }

    /// One frame of the QA clip: a sweeping gradient with a moving disc.
    nonisolated static func clipFrame(_ t: Double) throws -> CGImage {
        let w = 1280, h = 720
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            throw LumeraError.invalidDimensions(width: w, height: h)
        }
        let hue = CGFloat(t / 4).truncatingRemainder(dividingBy: 1)
        let c1 = NSColor(hue: hue, saturation: 0.7, brightness: 0.85, alpha: 1).cgColor
        let c2 = NSColor(hue: (hue + 0.35).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.45, alpha: 1).cgColor
        if let g = CGGradient(colorsSpace: space, colors: [c1, c2] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
        }
        let x = 160 + CGFloat(t / 4) * CGFloat(w - 320)
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.85))
        ctx.fillEllipse(in: CGRect(x: x - 90, y: CGFloat(h) / 2 - 90 + 120 * sin(CGFloat(t) * 2), width: 180, height: 180))
        guard let img = ctx.makeImage() else { throw LumeraError.invalidDimensions(width: w, height: h) }
        return img
    }

    static func openDoc(_ m: DocumentModel, name: String) -> EditorState? {
        let d = LumeraDocumentController.open(model: m, name: name)
        AppDelegate.shared?.closeWelcome()
        return d.editorState
    }

    static func photoDocument() -> DocumentModel {
        let m = (TemplateLibrary.template("learn.adjust") ?? TemplateLibrary.all[0]).makeDocument()
        return m
    }

    static func stage(_ s: String) async {
        let appDelegate = AppDelegate.shared
        switch s {
        case "welcome": appDelegate?.showWelcome()
        case "newDocument": appDelegate?.showNewDocument()
        case "templates": appDelegate?.showWelcome()
        case "settings": appDelegate?.showSettings()
        case "settingsPrivacy", "settingsUpdates": appDelegate?.showSettings()
        case "help": appDelegate?.showHelp()
        case "openPanel": NSDocumentController.shared.openDocument(nil)
        case "empty":
            _ = openDoc(DocumentModel(canvas: CanvasSpec(width: 1920, height: 1080)), name: "Empty")
        case "narrow":
            if let st = openDoc(sampleDocument(), name: "Narrow Window") { st.document?.windowControllers.first?.window?.setContentSize(NSSize(width: 920, height: 600)) }
        case "fullscreen":
            if let st = openDoc(sampleDocument(), name: "Fullscreen") { st.document?.windowControllers.first?.window?.toggleFullScreen(nil) }
        case "large":
            // 24 MP, four full-canvas pixel layers: used to measure real memory and first-frame time.
            let lm = DocumentModel(canvas: CanvasSpec(width: 6000, height: 4000))
            let size = CGSize(width: 6000, height: 4000)
            let start = ContinuousClock.now
            lm.perform("QA") {
                for i in 0..<4 {
                    let id = lm.addEmptyRasterLayer(name: "Pixels \(i + 1)")
                    guard let rid = lm.layer(id)?.content.rasterID, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { continue }
                    let img = noise.transformed(by: CGAffineTransform(translationX: CGFloat(i * 97), y: 0))
                        .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 2 + i])
                        .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).cropped(to: CGRect(origin: .zero, size: size))
                    lm.setRaster(rid, RasterRender.raster(from: img, size: size, layout: lm.canvas.pixelLayout, colorSpace: lm.canvas.colorProfile.storageColorSpace))
                    if i > 0 { lm.updateLayer(id) { $0.opacity = 0.5; $0.blendMode = .overlay } }
                }
            }
            lm.clearHistory()
            _ = openDoc(lm, name: "Large 24 MP")
            let built = ContinuousClock.now - start
            try? "build+open \(built)".write(to: outputDir.appendingPathComponent("large-timing.txt"), atomically: true, encoding: .utf8)
        case "manyLayers":
            if let st = openDoc(sampleDocument(layers: 60), name: "A Remarkably Long Document Name For Testing Title Truncation in the Toolbar"), st.workspace.showTrailing { st.reveal(.layers) }
        default:
            // Editor scenarios.
            let m: DocumentModel = ["photo", "adjust", "curves", "crop", "selectMask", "warp", "compare"].contains(s) ? photoDocument() : sampleDocument()
            guard let st = openDoc(m, name: s.capitalized) else { return }
            // `-LumeraQAZoom 2` inspects the composition at a fixed zoom (centered).
            if let z = Double(UserDefaults.standard.string(forKey: "LumeraQAZoom") ?? ""), z > 0 {
                try? await Task.sleep(for: .milliseconds(400))
                st.zoom = z; st.pan = .zero
            }
            switch s {
            case "photo": st.applyWorkspace(.photography)
            case "design": st.applyWorkspace(.design); st.tool = .move; st.showRulers = true; st.showGuides = true
                EditorCommands.addGuide(st, axis: .vertical, at: Double(m.canvas.width) / 2)
            case "painting":
                st.applyWorkspace(.painting); st.tool = .brush
                let id = m.addEmptyRasterLayer(name: "Paint")
                if let stroke = BrushStroke(model: m, layerID: id, mode: .paint, settings: { var b = BrushSettings(); b.size = 60; return b }(), color: LColor(red: 0.18, green: 0.84, blue: 0.96)) {
                    for i in 0...80 { let t = Double(i) / 80; stroke.add(StrokeSample(point: CGPoint(x: 300 + t * 1800, y: 1500 + sin(t * 6) * 300), pressure: 0.5 + 0.5 * sin(t * .pi))) }
                    stroke.finish()
                }
            case "vector":
                st.applyWorkspace(.vector); st.tool = .nodeEdit
                let id = m.addLayer(Layer(name: "Star Path", content: .vector(VectorContent(shape: .path, frame: .zero, customPath: ShapeKind.star(points: 6, innerRatio: 0.5).makePath(in: CGRect(x: 700, y: 900, width: 1000, height: 1000)), fills: [FillStyle(paint: .color(.lumeraCyan))], strokes: [LumeraKit.StrokeStyle(paint: .color(.white), width: 8)]))))
                m.select([id])
            case "layers": st.reveal(.layers)
            case "adjust": st.reveal(.adjustments)
            case "curves":
                st.reveal(.adjustments)
                if let id = m.rootLayers.first(where: { m.layer($0)?.isAdjustmentLayer ?? false }) { m.select([id]) }
            case "effects": st.reveal(.effects); if let id = m.rootLayers.last(where: { !(m.layer($0)?.isAdjustmentLayer ?? true) }) { m.select([id]) }
            case "brushes": st.applyWorkspace(.painting); st.reveal(.brushes); st.tool = .brush
            case "text":
                if let id = m.rootLayers.first(where: { if case .text = m.layer($0)?.content { return true }; return false }) { m.select([id]) }
                st.reveal(.properties); st.tool = .text
            case "selectMask":
                try? await m.selectSubject()
                if m.selection == nil { m.perform("QA") { m.setSelection(SelectionEngine.ellipse(CGRect(x: 400, y: 200, width: 800, height: 600), canvas: m.canvas.size)) } }
                EditorCommands.beginSelectAndMask(st)
            case "crop": st.tool = .crop; st.cropState = CropState(rect: CGRect(x: 120, y: 80, width: 1300, height: 800), angle: 3)
            case "warp":
                st.tool = .warp
                if let id = m.rootLayers.first(where: { if case .placed = m.layer($0)?.content { return true }; return false }) {
                    m.select([id])
                    var mesh = WarpMesh(rect: CGRect(x: 0, y: 0, width: 1600, height: 1000), columns: 4, rows: 4)
                    mesh.points[5].x += 120; mesh.points[6].y -= 90
                    m.perform("QA") { m.updateLayer(id) { $0.warp = mesh } }
                }
            case "liquify": st.tool = .liquify
            case "compare":
                st.compareMode = .split
            case "video":
                // A real clip: rendered locally with AVAssetWriter, then imported like any movie file.
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("LumeraQA-clip.mp4")
                var settings = VideoCodec.ExportSettings(duration: 4); settings.includeAudio = false
                do {
                    try await VideoCodec.export(to: url, size: CGSize(width: 1280, height: 720), settings: settings, audioSource: nil,
                                                progress: { _ in }, renderFrame: { t in try clipFrame(t) })
                    let content = try await DocumentImporter.load(url: url)
                    let vm = DocumentImporter.makeDocument(content, name: "Clip", sourceURL: url)
                    if let vs = openDoc(vm, name: "Video Timeline") { vs.timelineTime = 1.6; st.document?.close() }
                } catch {
                    st.showToast(error.localizedDescription, symbol: "exclamationmark.triangle", style: .error)
                }
            case "export": st.sheet = .export
            case "permission": st.sheet = .photosPermission
            case "permissionDenied": st.sheet = .photosPermission
            case "generateShape": st.sheet = .generateShape
            case "imageSize": st.sheet = .imageSize
            default: break
            }
        }
    }
}
