import AppKit
import SwiftUI
import UniformTypeIdentifiers
import LumeraKit

/// Commands shared by menus, the toolbar, context menus and panels.
@MainActor
enum EditorCommands {
    // MARK: Clipboard

    static let layerPasteboardType = NSPasteboard.PasteboardType("com.macloving.lumera.layers")

    /// Copies selected layers (Lumera format) plus a flattened image and, for vectors, SVG/PDF.
    static func copy(_ state: EditorState, cut: Bool = false) {
        let m = state.model
        let pb = NSPasteboard.general
        pb.clearContents()
        if m.selection != nil, let id = m.activeLayerID, m.layer(id)?.canHoldPixels == true {
            // Copy selected pixels.
            let snap = m.snapshot()
            let img = Compositor.shared.renderLayer(id, snap: snap)
            let selRect = SelectionEngine.bounds(m.selection ?? SelectionEngine.all(m.canvas.size)).cgRect
            let masked = img.masked(by: m.selection.map { $0.ciImage(colorSpace: nil).yDown(height: CGFloat($0.height)) } ?? CIImage(color: .white))
            if let cg = RasterRender.cgImage(from: masked, rect: selRect, colorSpace: m.canvas.colorProfile.storageColorSpace) {
                pb.writeObjects([NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))])
            }
            if cut { m.clearSelection(id) }
            return
        }
        let ids = m.orderedSelection
        guard !ids.isEmpty else { return }
        let snap = m.snapshot(freeze: true)
        if let data = LayerClipboard.encode(ids, snap: snap) { pb.setData(data, forType: layerPasteboardType) }
        let img = ids.map { Compositor.shared.renderLayer($0, snap: snap) }.reduce(CIImage.empty()) { $1.composited(over: $0) }
        let r = img.extent.intersection(m.canvas.rect)
        if !r.isEmpty, let cg = RasterRender.cgImage(from: img, rect: r, colorSpace: m.canvas.colorProfile.storageColorSpace) {
            pb.writeObjects([NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))])
        }
        if ids.count == 1, let l = m.layer(ids[0]) {
            if case .text(let t) = l.content { pb.setString(t.plainText, forType: .string) }
            if case .vector = l.content {
                var s2 = snap; s2.rootLayers = ids
                let (svg, _) = SVGCodec.write(s2, rasterize: { _ in nil })
                pb.setString(svg, forType: NSPasteboard.PasteboardType("public.svg-image"))
            }
        }
        if cut { m.removeLayers(ids, name: String(localized: "Cut")) }
    }

    static func paste(_ state: EditorState, inPlace: Bool = false) {
        let m = state.model
        let pb = NSPasteboard.general
        if let data = pb.data(forType: layerPasteboardType), LayerClipboard.decode(data, into: m) { return }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            ImportActions.importFiles(urls, into: state, at: nil); return
        }
        if let svg = pb.string(forType: NSPasteboard.PasteboardType("public.svg-image")), let doc = try? SVGCodec.parse(Data(svg.utf8)) {
            m.perform(String(localized: "Paste")) { _ = DocumentImporter.addLayers(.svg(doc, data: Data(svg.utf8)), to: m, name: String(localized: "Pasted Shape"), sourceURL: nil, link: false, at: nil) }
            return
        }
        if let img = NSImage(pasteboard: pb), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            m.addImageLayer(cg, name: String(localized: "Pasted Image"))
            return
        }
        if let s = pb.string(forType: .string), !s.isEmpty {
            var a = state.textDefaults; a.color = state.foreground
            m.addLayer(Layer(name: String(s.prefix(28)), content: .text(TextContent(runs: [TextRun(s, a)], mode: .point(origin: CGPoint(x: 40, y: 40))))), name: String(localized: "Paste Text"))
        }
    }

    // MARK: Selection

    static func selectAll(_ state: EditorState) {
        state.model.perform(String(localized: "Select All")) { state.model.setSelection(SelectionEngine.all(state.model.canvas.size)) }
    }

    static func deselect(_ state: EditorState) {
        guard state.model.selection != nil else { return }
        UserDefaults.standard.set(true, forKey: "LumeraHasReselect")
        reselectBuffer[ObjectIdentifier(state.model)] = state.model.selection
        state.model.perform(String(localized: "Deselect")) { state.model.setSelection(nil) }
    }

    static var reselectBuffer: [ObjectIdentifier: RasterImage] = [:]

    static func reselect(_ state: EditorState) {
        guard let s = reselectBuffer[ObjectIdentifier(state.model)] else { return }
        state.model.perform(String(localized: "Reselect")) { state.model.setSelection(s) }
    }

    static func invertSelection(_ state: EditorState) {
        let m = state.model
        m.perform(String(localized: "Invert Selection")) { m.setSelection(SelectionEngine.invert(m.selection, canvas: m.canvas.size)) }
    }

    static func modifySelection(_ state: EditorState, _ kind: SelectionModify, amount: Double) {
        guard let s = state.model.selection else { return }
        let out: RasterImage
        switch kind {
        case .feather: out = SelectionEngine.feather(s, radius: amount)
        case .expand: out = SelectionEngine.expand(s, by: Int(amount))
        case .contract: out = SelectionEngine.expand(s, by: -Int(amount))
        case .smooth: out = SelectionEngine.smooth(s, radius: Int(amount))
        case .border: out = SelectionEngine.border(s, width: Int(amount))
        }
        state.model.perform(String(localized: "Modify Selection")) { state.model.setSelection(out) }
    }

    static func selectSubject(_ state: EditorState, background: Bool) {
        state.run(background ? String(localized: "Select Background") : String(localized: "Select Subject"),
                  detail: String(localized: "Analyzing with Vision on this Mac. Nothing is uploaded.")) { _ in
            try await state.model.selectSubject(background: background)
        }
    }

    static func removeBackground(_ state: EditorState) {
        guard let id = state.model.activeLayerID else { return }
        state.run(String(localized: "Remove Background"), detail: String(localized: "Masking the background on this Mac. The original pixels are kept in the layer.")) { _ in
            try await state.model.removeBackground(id)
        }
    }

    static func contentAwareFill(_ state: EditorState) {
        state.run(String(localized: "Remove Object"), detail: String(localized: "Filling from surrounding content on this Mac.")) { task in
            _ = try await state.model.contentAwareFill { p in Task { @MainActor in task.progress = p } }
        }
    }

    static func beginSelectAndMask(_ state: EditorState) {
        let s = SelectMaskState(original: state.model.selection ?? RasterImage(width: state.model.canvas.width, height: state.model.canvas.height, layout: .gray8))
        state.selectMask = s
    }

    static func applySelectAndMask(_ state: EditorState) {
        guard let sm = state.selectMask, var m = sm.working else { state.selectMask = nil; return }
        if sm.smooth > 0 { m = SelectionEngine.smooth(m, radius: Int(sm.smooth)) }
        if sm.feather > 0 { m = SelectionEngine.feather(m, radius: sm.feather) }
        if sm.shiftEdge != 0 { m = SelectionEngine.expand(m, by: Int(sm.shiftEdge)) }
        let model = state.model
        switch sm.output {
        case .selection:
            model.perform(String(localized: "Select and Mask")) { model.setSelection(m) }
        case .layerMask, .newLayerWithMask:
            guard let id = model.activeLayerID else { break }
            model.perform(String(localized: "Select and Mask")) {
                model.setSelection(m)
                var target = id
                if sm.output == .newLayerWithMask, let dup = model.duplicateLayers([id]).first { target = dup; model.setVisibility(false, for: [id]) }
                if sm.decontaminate, let rid = model.layer(target)?.content.rasterID, let r = model.rasters[rid] {
                    let fixed = SelectionEngine.decontaminate(r.read(region: r.bounds), mask: m, amount: Float(sm.decontaminateAmount))
                    model.setRaster(rid, RasterImage(buffer: fixed))
                }
                if model.layer(target)?.mask?.bitmap != nil { model.deleteMask(target) }
                model.addMask(target, fromSelection: true)
                model.setSelection(nil)
            }
        }
        state.selectMask = nil
    }

    // MARK: Layers

    static func newLayer(_ state: EditorState) { state.model.addEmptyRasterLayer() }

    static func newAdjustmentLayer(_ state: EditorState, kind: String) {
        guard let a = AdjustmentRegistry.makeInstance(kind), let def = AdjustmentRegistry.definition(kind) else { return }
        var l = Layer(name: def.name, content: .adjustment([a]))
        if let sel = state.model.selection, !SelectionEngine.isEmpty(sel) {
            // Constrain to the current selection with a mask.
            let id = state.model.addLayer(l, name: String(localized: "Add \(def.name)"))
            state.model.addMask(id)
            state.model.perform(String(localized: "Deselect")) { state.model.setSelection(nil) }
        } else {
            l.name = def.name
            state.model.addLayer(l, name: String(localized: "Add \(def.name)"))
        }
        state.reveal(.properties)
    }

    static func newFillLayer(_ state: EditorState, gradient: Bool) {
        let kind: FillLayerKind = gradient ? .gradient(GradientSpec.twoColor(state.foreground, state.background)) : .solid(state.foreground)
        state.model.addLayer(Layer(name: gradient ? String(localized: "Gradient Fill") : String(localized: "Color Fill"), content: .fill(kind)), name: String(localized: "Add Fill Layer"))
    }

    static func addEffect(_ state: EditorState, id effectID: String) {
        guard let layerID = state.model.activeLayerID, let e = EffectRegistry.makeInstance(effectID), let def = EffectRegistry.definition(effectID) else {
            state.showToast(String(localized: "Select a layer to add an effect."), symbol: "exclamationmark.triangle", style: .warning); return
        }
        state.model.perform(String(localized: "Add \(def.name)")) { state.model.updateLayer(layerID) { $0.effects.append(e) } }
    }

    static func addGuide(_ state: EditorState, axis: Guide.Axis, at pos: Double) {
        var c = state.model.canvas
        c.guides.append(Guide(axis: axis, position: pos.rounded()))
        state.model.perform(String(localized: "Add Guide")) { state.model.setCanvas(c) }
        state.showGuides = true
    }

    static func clearGuides(_ state: EditorState) {
        var c = state.model.canvas; c.guides = []
        state.model.perform(String(localized: "Clear Guides")) { state.model.setCanvas(c) }
    }

    // MARK: Intelligence

    static func autoEnhance(_ state: EditorState) {
        state.run(String(localized: "Auto Enhance"), detail: String(localized: "Analyzing the image on this Mac.")) { _ in await state.model.autoEnhance() }
    }

    static func autoCorrect(_ state: EditorState, _ k: DocumentModel.AutoCorrection) {
        state.run(String(localized: "Auto Correction")) { _ in await state.model.autoCorrect(k) }
    }

    static func autoStraighten(_ state: EditorState) {
        state.run(String(localized: "Auto Straighten"), detail: String(localized: "Detecting the horizon with Vision on this Mac.")) { _ in
            guard let a = await state.model.detectHorizon() else { throw LumeraError.nothingToOperateOn(detail: String(localized: "No horizon was detected.")) }
            try state.model.straighten(angle: -a)
            state.zoomToFitHandler()
        }
    }

    static func autoCrop(_ state: EditorState) {
        state.run(String(localized: "Suggest Crop")) { _ in
            let r = await state.model.suggestCrop(aspect: state.cropState?.aspect)
            state.tool = .crop
            state.cropState = CropState(rect: r, angle: state.cropState?.angle ?? 0, aspect: state.cropState?.aspect)
        }
    }

    static func superResolution(_ state: EditorState, factor: Double) {
        state.run(String(localized: "Super Resolution"), detail: Upscaler.isMetalFXAvailable ? String(localized: "Upscaling with MetalFX on this Mac’s GPU.") : String(localized: "Upscaling with high-quality resampling on this Mac.")) { task in
            try await state.model.superResolution(factor: factor) { p in Task { @MainActor in task.progress = p } }
            state.zoomToFitHandler()
        }
    }

    static func matchColors(_ state: EditorState) {
        let sel = state.model.orderedSelection
        guard sel.count == 2 else { state.showToast(String(localized: "Select two layers: the one to change, then the reference."), symbol: "info.circle"); return }
        state.run(String(localized: "Match Colors")) { _ in await state.model.matchColors(target: sel[0], reference: sel[1]) }
    }

    // MARK: Export

    static func quickExport(_ state: EditorState, preset: ExportPreset) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export Here")
        panel.message = String(localized: "Choose a folder for “\(preset.name)”.")
        guard panel.runModal() == .OK, let dir = panel.url, confirmReplacing(state, options: preset.options, in: dir) else { return }
        export(state, options: preset.options, to: dir)
    }

    /// Name exported files are based on.
    static func exportName(_ state: EditorState) -> String { state.document?.displayName.replacingOccurrences(of: ".lumera", with: "") ?? "Untitled" }

    /// Asks before an export replaces files that are already in `dir`. True when it may go ahead.
    static func confirmReplacing(_ state: EditorState, options: ExportOptions, in dir: URL, baseName: String? = nil) -> Bool {
        let names = Exporter.plannedFileNames(state.model.snapshot(), options: options, baseName: baseName ?? exportName(state), selectedLayers: state.model.orderedSelection)
            .filter { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
        guard let first = names.first else { return true }
        let a = NSAlert()
        a.messageText = names.count == 1 ? String(localized: "“\(first)” already exists.") : String(localized: "\(names.count) of the exported files already exist.")
        a.informativeText = names.count == 1 ? String(localized: "Do you want to replace it?") : String(localized: "Do you want to replace them?") + "\n" + names.prefix(8).joined(separator: "\n")
        a.addButton(withTitle: String(localized: "Replace")); a.addButton(withTitle: String(localized: "Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }

    static func export(_ state: EditorState, options: ExportOptions, to dir: URL, baseName: String? = nil) {
        let snap = state.model.snapshot(freeze: true)
        let name = baseName ?? exportName(state)
        let selected = state.model.orderedSelection
        state.run(String(localized: "Export"), detail: String(localized: "Rendering and encoding on this Mac.")) { task in
            let accessing = dir.startAccessingSecurityScopedResource()
            defer { if accessing { dir.stopAccessingSecurityScopedResource() } }
            let result = try await Exporter.export(snap, options: options, baseName: name, directory: dir, selectedLayers: selected) { p in Task { @MainActor in task.progress = p } }
            for w in result.warnings { state.showToast(w, symbol: "exclamationmark.triangle", style: .warning) }
            if UserDefaults.standard.object(forKey: "LumeraRevealAfterExport") as? Bool ?? true { NSWorkspace.shared.activateFileViewerSelecting(result.files) }
        }
    }
}

/// Layer copy/paste between Lumera documents (self-contained package of layers + rasters).
enum LayerClipboard {
    struct Payload: Codable {
        var layers: [Layer]
        var roots: [LayerID]
        var rasters: [RasterID: Encoded]
        struct Encoded: Codable { var width: Int; var height: Int; var layout: PixelLayout; var defaultValue: UInt8; var png: Data }
    }

    static func encode(_ ids: [LayerID], snap: DocumentSnapshot) -> Data? {
        var layers: [Layer] = []
        var rasters: [RasterID: Payload.Encoded] = [:]
        func add(_ id: LayerID) {
            guard let l = snap.layers[id] else { return }
            layers.append(l)
            for rid in [l.content.rasterID, l.mask?.bitmap].compactMap({ $0 }) {
                guard let r = snap.rasters[rid] else { continue }
                let buf = r.read(region: r.bounds)
                let data = Data(buf.storage.prefix(r.width * r.height * r.layout.bytesPerPixel))
                rasters[rid] = Payload.Encoded(width: r.width, height: r.height, layout: r.layout, defaultValue: r.defaultValue,
                                               png: (try? (data as NSData).compressed(using: .lzfse) as Data) ?? data)
            }
            l.children.forEach(add)
        }
        ids.forEach(add)
        return try? JSONEncoder().encode(Payload(layers: layers, roots: ids, rasters: rasters))
    }

    @MainActor
    static func decode(_ data: Data, into m: DocumentModel) -> Bool {
        guard let p = try? JSONDecoder().decode(Payload.self, from: data) else { return false }
        var idMap: [UUID: UUID] = [:]
        for l in p.layers { idMap[l.id] = UUID() }
        for k in p.rasters.keys { idMap[k] = UUID() }
        m.perform(String(localized: "Paste Layers")) {
            for (rid, e) in p.rasters {
                let raw = (try? (e.png as NSData).decompressed(using: .lzfse) as Data) ?? e.png
                guard e.width > 0, e.height > 0, e.width <= 100_000, e.height <= 100_000, raw.count == e.width * e.height * e.layout.bytesPerPixel, let newID = idMap[rid] else { continue }
                var r = RasterImage(buffer: PixelBuffer(width: e.width, height: e.height, layout: e.layout, bytes: [UInt8](raw)), defaultValue: e.defaultValue)
                r.defaultValue = e.defaultValue; r.compact()
                m.addRaster(r, id: newID)
            }
            for var l in p.layers {
                l.id = idMap[l.id] ?? UUID()
                l.children = l.children.compactMap { idMap[$0] }
                if case .raster(var rc) = l.content { rc.raster = idMap[rc.raster] ?? rc.raster; l.content = .raster(rc) }
                if var mk = l.mask, let b = mk.bitmap { mk.bitmap = idMap[b]; l.mask = mk }
                m.setLayer(l)
            }
            let roots = p.roots.compactMap { idMap[$0] }
            let parent = m.activeLayerID.flatMap { m.parent(of: $0) }
            var kids = m.childIDs(of: parent)
            let idx = m.activeLayerID.flatMap { kids.firstIndex(of: $0) }.map { $0 + 1 } ?? kids.count
            kids.insert(contentsOf: roots, at: idx)
            if let parent { m.updateLayer(parent) { $0.children = kids } } else { m.setRootLayers(kids) }
            m.select(Set(roots))
        }
        return true
    }
}
