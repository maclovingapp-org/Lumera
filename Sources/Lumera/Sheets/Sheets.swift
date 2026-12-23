import SwiftUI
import AppKit
import ImagePlayground
import LumeraKit

struct SheetRouter: View {
    @Bindable var state: EditorState
    let sheet: ActiveSheet
    var body: some View {
        switch sheet {
        case .export: ExportSheet(state: state)
        case .imageSize: ImageSizeSheet(state: state)
        case .canvasSize: CanvasSizeSheet(state: state)
        case .generateShape: GenerateShapeSheet(state: state)
        case .imagePlayground: ImagePlaygroundLauncher(state: state)
        case .photosPermission: PhotosPermissionFlow(state: state)
        case .modifySelection(let k): ModifySelectionSheet(state: state, kind: k)
        case .fillSelection, .strokeSelection: FillSelectionSheet(state: state, stroke: sheet == .strokeSelection)
        case .assignProfile: ProfileSheet(state: state)
        case .saveSelection: SaveSelectionSheet(state: state)
        case .selectAndMask: EmptyView()
        }
    }
}

struct SheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold))
            content
        }
        .padding(20)
        .frame(minWidth: 420)
    }
}

// MARK: Export

struct ExportSheet: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var options = ExportOptions()
    @State private var estimate: Int?
    @State private var scalesText = "1"
    @State private var fixedWidth = ""

    var body: some View {
        SheetFrame(title: String(localized: "Export")) {
            HStack(alignment: .top, spacing: 20) {
                Form {
                    Picker("Format", selection: $options.format) {
                        ForEach(ExportFormat.allCases) { f in
                            Text(f.isAvailable ? f.displayName : "\(f.displayName) (not available on this Mac)").tag(f)
                        }
                    }
                    .accessibilityIdentifier("exportFormat")
                    Picker("Export", selection: $options.scope) { ForEach(ExportScope.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                    if options.format.isRasterImageIO || options.format == .animatedGIF || options.format.isVideo {
                        TextField("Scales (e.g. 1, 2, 3)", text: $scalesText)
                        TextField("Width (optional, px)", text: $fixedWidth)
                        Picker("Resampling", selection: $options.resampling) { ForEach(RasterRender.Resampling.allCases) { Text($0.displayName).tag($0.rawValue) } }
                    }
                    if options.format.supportsQuality {
                        LabeledContent("Quality") { Slider(value: $options.quality, in: 0.1...1); Text("\(Int(options.quality * 100))%").monospacedDigit() }
                    }
                    if options.format == .jpeg { Toggle("Progressive", isOn: $options.progressive) }
                    if options.format.isRasterImageIO || options.format == .psd {
                        Picker("Color Profile", selection: Binding(get: { options.colorProfile?.id ?? "document" }, set: { v in options.colorProfile = ColorProfile.builtIn.first { $0.id == v } })) {
                            Text("Document (\(state.model.canvas.colorProfile.displayName))").tag("document")
                            ForEach(ColorProfile.builtIn) { Text($0.displayName).tag($0.id) }
                        }
                        Picker("Rendering Intent", selection: $options.intent) { ForEach(RenderingIntent.allCases) { Text($0.displayName).tag($0) } }
                    }
                    if options.format.supports16Bit { Picker("Bit Depth", selection: $options.bitDepth) { ForEach(BitDepth.allCases) { Text($0.displayName).tag($0) } } }
                    if options.format.supportsTransparency { Toggle("Transparency", isOn: $options.transparency) }
                    if !options.transparency || !options.format.supportsTransparency {
                        LabeledContent("Background") { ColorSwatchButton(color: options.background, size: 20) { options.background = $0 } }
                    }
                    Toggle("Include Metadata", isOn: $options.includeMetadata)
                    if options.format == .pdf || options.format == .svg { Toggle("Text as Outlines", isOn: $options.textAsOutlines) }
                    if options.format.isVideo {
                        Picker("Codec", selection: $options.videoCodec) { ForEach(VideoCodec.Codec.allCases) { Text($0.displayName).tag($0.rawValue) } }
                        Picker("Frame Rate", selection: $options.frameRate) { Text("24").tag(24.0); Text("25").tag(25.0); Text("30").tag(30.0); Text("60").tag(60.0) }
                        Toggle("Include Audio", isOn: $options.includeAudio)
                    }
                    if options.format == .animatedGIF { LabeledContent("Frame Delay") { Slider(value: $options.gifFrameDelay, in: 0.02...1); Text(String(format: "%.2fs", options.gifFrameDelay)) } }
                }
                .formStyle(.grouped)
                .frame(width: 420)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Summary").font(.headline)
                    Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let e = estimate { LabeledContent("Estimated Size", value: ByteCountFormatter.string(fromByteCount: Int64(e), countStyle: .file)) }
                    else if options.format.isRasterImageIO { Text("Estimating…").font(.caption).foregroundStyle(.secondary) }
                    if options.format.preservesVectors { Label("Shapes and text stay vector.", systemImage: "checkmark.circle").font(.caption) }
                    if options.format == .psd { Label("Pixel layers, groups, masks, opacity and blend modes are kept; text, shapes and effects are rasterized.", systemImage: "info.circle").font(.caption) }
                    if !options.format.isAvailable { Label("This Mac can’t encode \(options.format.displayName).", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    Spacer()
                    Menu("Presets") {
                        ForEach(PresetStore.shared.exportPresets) { p in Button(p.name) { options = p.options; scalesText = p.options.scales.map { String(format: "%g", $0) }.joined(separator: ", ") } }
                        Divider()
                        Button("Save Current as Preset…") { if let n = PresetStore.promptName(String(localized: "Save Export Preset")) { PresetStore.shared.addExportPreset(ExportPreset(name: n, options: parsed)) } }
                    }.fixedSize()
                }
                .frame(width: 240)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export…") { export() }.keyboardShortcut(.defaultAction).disabled(!options.format.isAvailable).accessibilityIdentifier("exportConfirm")
            }
        }
        // Form (420) + summary (240) + spacing + padding; sheets size to their root view.
        .frame(width: 720)
        .task(id: parsed) {
            estimate = nil
            try? await Task.sleep(for: .milliseconds(250))
            let snap = state.model.snapshot()
            estimate = await Exporter.estimateSize(snap, options: parsed)
        }
    }

    var parsed: ExportOptions {
        var o = options
        let s = scalesText.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0.replacingOccurrences(of: "x", with: "")) }.filter { $0 > 0 && $0 <= 8 }
        o.scales = s.isEmpty ? [1] : s
        o.width = Int(fixedWidth).flatMap { $0 > 0 && $0 <= 30000 ? $0 : nil }
        return o
    }

    var summary: String {
        let o = parsed
        let w = o.width ?? Int(Double(state.model.canvas.width) * (o.scales.first ?? 1))
        let h = o.width.map { Int(Double(state.model.canvas.height) * Double($0) / Double(state.model.canvas.width)) } ?? Int(Double(state.model.canvas.height) * (o.scales.first ?? 1))
        return "\(o.format.displayName), \(w) × \(h) px" + (o.scales.count > 1 ? ", \(o.scales.count) sizes" : "") + ", " + o.scope.displayName
    }

    func export() {
        let o = parsed
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export")
        panel.message = String(localized: "Choose where to save the exported files.")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        // Overwrite confirmation.
        let base = state.document?.displayName.replacingOccurrences(of: ".lumera", with: "") ?? "Untitled"
        let candidate = dir.appendingPathComponent("\(base).\(o.format.fileExtension)")
        if o.scope == .document && o.scales == [1] && FileManager.default.fileExists(atPath: candidate.path) {
            let a = NSAlert()
            a.messageText = String(localized: "“\(candidate.lastPathComponent)” already exists.")
            a.informativeText = String(localized: "Do you want to replace it?")
            a.addButton(withTitle: String(localized: "Replace")); a.addButton(withTitle: String(localized: "Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        dismiss()
        EditorCommands.export(state, options: o, to: dir, baseName: base)
    }
}

// MARK: Geometry sheets

struct ImageSizeSheet: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var width = 0.0
    @State private var height = 0.0
    @State private var resolution = 72.0
    @State private var keepAspect = true
    @State private var method = RasterRender.Resampling.lanczos
    @State private var unit = "px"
    var aspect: Double { Double(state.model.canvas.width) / Double(max(state.model.canvas.height, 1)) }
    var factor: Double { unit == "px" ? 1 : (unit == "%" ? Double(state.model.canvas.width) / 100 : resolution / (unit == "in" ? 1 : 2.54)) }

    var body: some View {
        SheetFrame(title: String(localized: "Image Size")) {
            Form {
                Picker("Units", selection: $unit) { Text("Pixels").tag("px"); Text("Percent").tag("%"); Text("Inches").tag("in"); Text("Centimeters").tag("cm") }
                TextField("Width", value: Binding(get: { width / factor }, set: { width = $0 * factor; if keepAspect { height = width / aspect } }), format: .number.precision(.fractionLength(0...2)))
                TextField("Height", value: Binding(get: { height / (unit == "%" ? Double(state.model.canvas.height) / 100 : factor) }, set: { height = $0 * (unit == "%" ? Double(state.model.canvas.height) / 100 : factor); if keepAspect { width = height * aspect } }), format: .number.precision(.fractionLength(0...2)))
                Toggle("Keep Proportions", isOn: $keepAspect)
                TextField("Resolution (ppi)", value: $resolution, format: .number)
                Picker("Resampling", selection: $method) { ForEach(RasterRender.Resampling.allCases) { Text($0.displayName).tag($0) } }
                LabeledContent("Result", value: "\(Int(width)) × \(Int(height)) px")
                LabeledContent("Memory per Layer", value: ByteCountFormatter.string(fromByteCount: Int64(width * height * Double(state.model.canvas.bitDepth.bytesPerPixel)), countStyle: .memory))
            }.formStyle(.grouped)
            Text("For larger enlargements, Image ▸ Super Resolution upscales with MetalFX on this Mac.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Resize") {
                    do { try state.model.resizeImage(width: Int(width.rounded()), height: Int(height.rounded()), resolution: resolution, method: method); dismiss(); state.zoomToFitHandler() }
                    catch { state.show(error: error, context: String(localized: "Image Size")) }
                }.keyboardShortcut(.defaultAction).disabled(width < 1 || height < 1)
            }
        }
        .onAppear { width = Double(state.model.canvas.width); height = Double(state.model.canvas.height); resolution = state.model.canvas.resolution }
    }
}

struct CanvasSizeSheet: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var width = 0
    @State private var height = 0
    @State private var anchor = DocumentModel.Anchor.center
    var body: some View {
        SheetFrame(title: String(localized: "Canvas Size")) {
            Form {
                TextField("Width (px)", value: $width, format: .number)
                TextField("Height (px)", value: $height, format: .number)
                LabeledContent("Anchor") {
                    Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                        ForEach(0..<3) { r in
                            GridRow {
                                ForEach(0..<3) { c in
                                    let a = DocumentModel.Anchor.allCases[r * 3 + c]
                                    Button { anchor = a } label: { Image(systemName: anchor == a ? "circle.fill" : "circle").frame(width: 20, height: 20) }
                                        .buttonStyle(.plain).accessibilityLabel(Text("Anchor \(a.rawValue)"))
                                }
                            }
                        }
                    }
                }
            }.formStyle(.grouped)
            HStack {
                Button("Trim Transparent Edges") { do { try state.model.trimTransparent(); dismiss() } catch { state.show(error: error, context: String(localized: "Trim")) } }
                Button("Reveal All") { do { try state.model.revealAll(); dismiss() } catch { state.show(error: error, context: String(localized: "Reveal All")) } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do { try state.model.resizeCanvas(width: width, height: height, anchor: anchor); dismiss(); state.zoomToFitHandler() }
                    catch { state.show(error: error, context: String(localized: "Canvas Size")) }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { width = state.model.canvas.width; height = state.model.canvas.height }
    }
}

struct ProfileSheet: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var profile: ColorProfile = .sRGB
    @State private var intent: RenderingIntent = .perceptual
    @State private var depth: BitDepth = .eight
    var body: some View {
        SheetFrame(title: String(localized: "Color Profile & Bit Depth")) {
            Form {
                Picker("Profile", selection: $profile) { ForEach(ColorProfile.builtIn) { Text($0.displayName).tag($0) } }
                Picker("Rendering Intent", selection: $intent) { ForEach(RenderingIntent.allCases) { Text($0.displayName).tag($0) } }
                Picker("Bit Depth", selection: $depth) { ForEach(BitDepth.allCases) { Text($0.displayName).tag($0) } }
                Button("Load ICC Profile…") {
                    let p = NSOpenPanel(); p.allowedContentTypes = [.init(filenameExtension: "icc") ?? .data, .init(filenameExtension: "icm") ?? .data]
                    if p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u), CGColorSpace(iccData: d as CFData) != nil { profile = .icc(name: u.deletingPathExtension().lastPathComponent, data: d) }
                }
                Divider()
                Text("Assign changes how the stored numbers are interpreted (colors may shift). Convert keeps the look and changes the numbers.").font(.caption).foregroundStyle(.secondary)
                Toggle("Soft Proof with This Profile", isOn: Binding(get: { state.softProof == profile }, set: { state.softProof = $0 ? profile : nil; state.softProofIntent = intent }))
                Toggle("Gamut Warning", isOn: $state.gamutWarning)
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Assign") { ColorOps.assign(state.model, profile: profile, depth: depth); dismiss() }
                Button("Convert") { ColorOps.convert(state.model, to: profile, intent: intent, depth: depth); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { profile = state.model.canvas.colorProfile; depth = state.model.canvas.bitDepth }
    }
}

/// Assign vs. convert color profiles and change bit depth.
@MainActor
enum ColorOps {
    static func assign(_ m: DocumentModel, profile: ColorProfile, depth: BitDepth) {
        var c = m.canvas; c.colorProfile = profile
        m.perform(String(localized: "Assign Profile")) {
            m.setCanvas(c)
            if depth != m.canvas.bitDepth { changeDepth(m, depth) }
        }
    }

    static func convert(_ m: DocumentModel, to profile: ColorProfile, intent: RenderingIntent, depth: BitDepth) {
        let from = m.canvas.colorProfile.storageColorSpace, to = profile.storageColorSpace
        m.perform(String(localized: "Convert to Profile")) {
            for (rid, r) in m.rasters where r.layout != .gray8 {
                let img = r.ciImage(colorSpace: from).yDown(height: CGFloat(r.height))
                let out = RasterRender.raster(from: img, size: r.size, layout: PixelLayout(depth: depth), colorSpace: to)
                m.setRaster(rid, out)
            }
            var c = m.canvas; c.colorProfile = profile; c.bitDepth = depth
            m.setCanvas(c)
        }
    }

    static func changeDepth(_ m: DocumentModel, _ depth: BitDepth) {
        let space = m.canvas.colorProfile.storageColorSpace
        for (rid, r) in m.rasters where r.layout != .gray8 {
            let img = r.ciImage(colorSpace: space).yDown(height: CGFloat(r.height))
            m.setRaster(rid, RasterRender.raster(from: img, size: r.size, layout: PixelLayout(depth: depth), colorSpace: space))
        }
        var c = m.canvas; c.bitDepth = depth; m.setCanvas(c)
    }
}

// MARK: Selection sheets

struct ModifySelectionSheet: View {
    @Bindable var state: EditorState
    let kind: SelectionModify
    @Environment(\.dismiss) private var dismiss
    @State private var amount = 4.0
    var title: String {
        switch kind { case .feather: return String(localized: "Feather Selection"); case .expand: return String(localized: "Expand Selection"); case .contract: return String(localized: "Contract Selection"); case .smooth: return String(localized: "Smooth Selection"); case .border: return String(localized: "Border Selection") }
    }
    var body: some View {
        SheetFrame(title: title) {
            ParamSlider(title: kind == .feather ? String(localized: "Radius") : String(localized: "Amount"), value: $amount, range: 1...200, unit: "px")
            HStack { Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction); Button("OK") { EditorCommands.modifySelection(state, kind, amount: amount); dismiss() }.keyboardShortcut(.defaultAction) }
        }
    }
}

struct FillSelectionSheet: View {
    @Bindable var state: EditorState
    let stroke: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var opacity = 1.0
    @State private var width = 4.0
    var body: some View {
        SheetFrame(title: stroke ? String(localized: "Stroke Selection") : String(localized: "Fill Selection")) {
            HStack { Text("Color"); Spacer(); ColorSwatchButton(color: state.foreground, size: 22) { state.setForeground($0) } }
            ParamSlider(title: String(localized: "Opacity"), value: $opacity, range: 0...1)
            if stroke { ParamSlider(title: String(localized: "Width"), value: $width, range: 1...100, unit: "px") }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") {
                    guard let id = state.model.activeLayerID, state.model.layer(id)?.canHoldPixels == true else { state.showToast(String(localized: "Choose a pixel layer."), style: .warning); dismiss(); return }
                    if stroke, let sel = state.model.selection {
                        let saved = sel
                        state.model.perform(String(localized: "Stroke Selection")) {
                            state.model.setSelection(SelectionEngine.border(sel, width: Int(width)))
                            state.model.fillSelection(id, color: state.foreground, opacity: opacity)
                            state.model.setSelection(saved)
                        }
                    } else { state.model.fillSelection(id, color: state.foreground, opacity: opacity) }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct SaveSelectionSheet: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var name = String(localized: "Selection")
    var body: some View {
        SheetFrame(title: String(localized: "Saved Selections")) {
            HStack {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                Button("Save Current") {
                    guard let sel = state.model.selection else { return }
                    let rid = UUID()
                    state.model.perform(String(localized: "Save Selection")) {
                        state.model.addRaster(sel, id: rid)
                        state.model.setSavedSelections(state.model.savedSelections + [SavedSelection(name: name, raster: rid)])
                    }
                }.disabled(state.model.selection == nil)
            }
            List(state.model.savedSelections) { s in
                HStack {
                    Text(s.name); Spacer()
                    Button("Load") { if let r = state.model.rasters[s.raster] { state.model.perform(String(localized: "Load Selection")) { state.model.setSelection(r) } } }
                    Button("Delete", role: .destructive) { state.model.setSavedSelections(state.model.savedSelections.filter { $0.id != s.id }) }
                }
            }.frame(height: 160)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
    }
}

// MARK: Generative features

/// Custom shape generation with the on-device Foundation Models framework.
struct GenerateShapeSheet: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var working = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    var availability: IntelligenceAvailability { IntelligenceAvailability.languageModel }

    var body: some View {
        SheetFrame(title: String(localized: "Generate Shape")) {
            if let reason = availability.reason {
                Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shapeGenUnavailable")
                Text("Lumera’s shape tools, smart shapes and pen remain fully available.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Describe a simple icon or illustration. The on-device model returns a validated list of shapes; no code or SVG is executed and nothing leaves this Mac.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("e.g. a friendly rocket with round windows", text: $prompt).textFieldStyle(.roundedBorder).disabled(working)
                if working { ProgressView("Generating on this Mac…") }
                if let error { Text(error).foregroundStyle(.red).font(.callout) }
            }
            HStack {
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Generate") { generate() }.keyboardShortcut(.defaultAction).disabled(!availability.isAvailable || prompt.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
        }
        .frame(width: 460)
    }

    func generate() {
        working = true; error = nil
        task = Task {
            do {
                let g = try await ShapeGenerator.generate(prompt: prompt)
                if state.model.insertGeneratedShape(g) == nil { error = String(localized: "The model didn’t return any usable shapes. Try a simpler description.") }
                else { dismiss() }
            } catch {
                self.error = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            working = false
        }
    }
}

/// Presents Image Playground (system UI) when supported and inserts the result as a layer.
struct ImagePlaygroundLauncher: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.supportsImagePlayground) private var supports
    @State private var show = false
    @State private var concept = ""

    var body: some View {
        SheetFrame(title: String(localized: "Generate Image")) {
            if supports && ImagePlaygroundViewController.isAvailable {
                Text("Image Playground creates images on this Mac. The result is added as a new layer; your document is not sent anywhere.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("Describe the image (optional)", text: $concept).textFieldStyle(.roundedBorder)
                HStack { Spacer(); Button("Cancel") { dismiss() }; Button("Open Image Playground") { show = true }.keyboardShortcut(.defaultAction) }
            } else {
                Label("Image Playground isn’t available. It requires Apple Intelligence to be supported and turned on (System Settings ▸ Apple Intelligence & Siri) and a supported language.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("playgroundUnavailable")
                Text("All other Lumera features remain available.").font(.caption).foregroundStyle(.secondary)
                HStack { Spacer(); Button("OK") { dismiss() }.keyboardShortcut(.defaultAction) }
            }
        }
        .frame(width: 460)
        .imagePlaygroundSheet(isPresented: $show, concepts: concept.isEmpty ? [] : [.text(concept)]) { url in
            do {
                try state.model.insertGeneratedImage(at: url, name: String(localized: "Generated Image"))
                try? FileManager.default.removeItem(at: url) // temporary file handed to us by the system
                dismiss()
            } catch { state.show(error: error, context: String(localized: "Generate Image")) }
        } onCancellation: { }
    }
}
