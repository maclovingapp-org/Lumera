import AppKit
import SwiftUI
import CoreImage
import LumeraKit
import UniformTypeIdentifiers

/// SwiftUI wrapper for the Metal canvas and its text-editing overlay.
struct CanvasContainer: NSViewRepresentable {
    let state: EditorState

    func makeNSView(context: Context) -> CanvasHostView { CanvasHostView(state: state) }

    func updateNSView(_ v: CanvasHostView, context: Context) {
        v.canvas.redraw()
        v.updateTextEditing()
    }
}

/// Hosts the canvas plus an NSTextView used for in-place text editing.
final class CanvasHostView: NSView {
    let canvas: CanvasView
    let state: EditorState
    private var textEditor: TextEditingController?

    init(state: EditorState) {
        self.state = state
        canvas = CanvasView(state: state)
        super.init(frame: .zero)
        canvas.autoresizingMask = [.width, .height]
        addSubview(canvas)
        startObserving()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() { super.layout(); canvas.frame = bounds; textEditor?.reposition() }

    /// Re-renders when the document changes (tracked through Observation).
    func startObserving() {
        withObservationTracking {
            _ = state.model.renderRevision
            _ = state.model.selectionRevision
            _ = state.zoom; _ = state.pan; _ = state.viewRotation; _ = state.mirrored
            _ = state.compareMode; _ = state.softProof; _ = state.gamutWarning; _ = state.quickMask
            _ = state.isolatedLayer; _ = state.timelineTime; _ = state.showGrid; _ = state.showGuides; _ = state.showRulers
            _ = state.cropState; _ = state.tool; _ = state.editingTextLayer
            _ = state.selectMask?.working?.revision; _ = state.selectMask?.viewMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.canvas.redraw()
                self.updateTextEditing()
                self.startObserving()
            }
        }
    }

    func updateTextEditing() {
        if let id = state.editingTextLayer {
            if textEditor?.layerID != id {
                textEditor?.end(commit: true)
                textEditor = TextEditingController(layerID: id, host: self)
            }
            textEditor?.reposition()
        } else if textEditor != nil {
            textEditor?.end(commit: true)
            textEditor = nil
        }
    }
}

/// In-place text editing: an NSTextView over the text layer, scaled to the zoom. Changes are
/// written back to the model as one coalesced history entry per editing session.
@MainActor
final class TextEditingController: NSObject, NSTextViewDelegate {
    let layerID: LayerID
    weak var host: CanvasHostView?
    let scroll: NSScrollView
    let textView: NSTextView
    private var baseRuns: [TextRun]

    init?(layerID: LayerID, host: CanvasHostView) {
        guard case .text(let t)? = host.state.model.layer(layerID)?.content else { return nil }
        self.layerID = layerID; self.host = host
        baseRuns = t.runs
        textView = NSTextView(frame: .zero)
        scroll = NSScrollView(frame: .zero)
        super.init()
        textView.isRichText = true
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.delegate = self
        textView.setAccessibilityIdentifier("textEditor")
        textView.insertionPointColor = .controlAccentColor
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.borderColor = NSColor.controlAccentColor.cgColor
        scroll.layer?.borderWidth = 1
        host.addSubview(scroll)
        loadText(t)
        reposition()
        host.window?.makeFirstResponder(textView)
        textView.selectAll(nil)
    }

    var zoom: CGFloat { CGFloat(host?.state.zoom ?? 1) }

    func loadText(_ t: TextContent) {
        let s = NSMutableAttributedString()
        for r in t.runs {
            let a = r.attributes
            let font = NSFont(name: a.fontName, size: CGFloat(a.size) * zoom) ?? NSFont.systemFont(ofSize: CGFloat(a.size) * zoom)
            let para = NSMutableParagraphStyle()
            para.alignment = { switch t.paragraph.alignment { case .left: return .left; case .center: return .center; case .right: return .right; case .justified: return .justified } }()
            para.lineHeightMultiple = CGFloat(t.paragraph.lineHeightMultiple)
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: a.color.nsColor, .paragraphStyle: para, .kern: CGFloat(a.size * a.tracking / 1000) * zoom]
            if a.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if a.strikethrough { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            s.append(NSAttributedString(string: r.text, attributes: attrs))
        }
        textView.textStorage?.setAttributedString(s)
    }

    func reposition() {
        guard let host, let layer = host.state.model.layer(layerID), case .text(let t) = layer.content else { return }
        let b = TextEngine.bounds(t).applying(host.state.model.canvasTransform(of: layerID))
        let v = b.applying(host.canvas.docToView)
        var frame = v.insetBy(dx: -4, dy: -2)
        if case .point = t.mode { frame.size.width = max(frame.width, 120) + 40 }
        scroll.frame = frame
        textView.minSize = frame.size
        textView.frame = CGRect(origin: .zero, size: frame.size)
        if case .box = t.mode { textView.isHorizontallyResizable = false; textView.textContainer?.widthTracksTextView = true }
        else { textView.isHorizontallyResizable = true; textView.textContainer?.widthTracksTextView = false; textView.textContainer?.containerSize = CGSize(width: 100_000, height: 100_000) }
    }

    func textDidChange(_ notification: Notification) { commitToModel(live: true) }

    func textDidEndEditing(_ notification: Notification) {
        host?.state.editingTextLayer = nil
    }

    /// Converts the text view's attributed string back to Lumera text runs.
    func commitToModel(live: Bool) {
        guard let host, let storage = textView.textStorage, case .text(var t)? = host.state.model.layer(layerID)?.content else { return }
        var runs: [TextRun] = []
        let template = baseRuns.first?.attributes ?? TextAttributes()
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
            var a = template
            if let f = attrs[.font] as? NSFont { a.fontName = f.fontName; a.fontFamily = f.familyName ?? a.fontFamily; a.size = Double(f.pointSize / zoom) }
            if let c = attrs[.foregroundColor] as? NSColor { a.color = LColor(c) }
            a.underline = (attrs[.underlineStyle] as? Int ?? 0) != 0
            a.strikethrough = (attrs[.strikethroughStyle] as? Int ?? 0) != 0
            runs.append(TextRun(storage.attributedSubstring(from: range).string, a))
        }
        if runs.isEmpty { runs = [TextRun("", template)] }
        t.runs = runs
        let name = String(t.plainText.prefix(28)).trimmingCharacters(in: .whitespacesAndNewlines)
        host.state.model.perform(String(localized: "Edit Text"), coalesce: "text:\(layerID)") {
            host.state.model.updateLayer(layerID) { l in
                l.content = .text(t)
                if !name.isEmpty && (l.name == String(localized: "Text") || l.name.hasPrefix(String(baseRuns.map(\.text).joined().prefix(10)))) { l.name = name }
            }
        }
        reposition()
    }

    func end(commit: Bool) {
        if commit { commitToModel(live: false) }
        host?.state.model.endCoalescing()
        scroll.removeFromSuperview()
        host?.window?.makeFirstResponder(host?.canvas)
    }
}

/// Renders Select and Mask view modes.
enum SelectMaskRenderer {
    static func apply(_ mode: SelectMaskState.ViewMode, selection: CIImage, image: CIImage, viewRect: CGRect, canvasQuad: CIImage) -> CIImage {
        switch mode {
        case .original: return image
        case .overlay:
            let red = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.25, alpha: 0.55)).cropped(to: viewRect)
            let inverse = CIImage(color: .white).cropped(to: viewRect).masked(by: selection, density: 1, inverted: true)
            return red.masked(by: inverse).masked(by: canvasQuad).composited(over: image)
        case .onBlack, .onWhite:
            let bg = CIImage(color: mode == .onBlack ? .black : .white).cropped(to: viewRect).masked(by: canvasQuad)
            return image.masked(by: selection).composited(over: bg).composited(over: image.masked(by: CIImage(color: .white).cropped(to: viewRect).masked(by: canvasQuad, density: 1, inverted: true)))
        case .transparent:
            let checker = Kernels.checkerboardImage(size: 16, light: 1, darkTone: 0.85).cropped(to: viewRect).masked(by: canvasQuad)
            return image.masked(by: selection).composited(over: checker)
        case .blackAndWhite:
            return selection.masked(by: canvasQuad).composited(over: CIImage(color: .black).cropped(to: viewRect).masked(by: canvasQuad))
        }
    }
}

/// Right-click menu on the canvas.
@MainActor
enum CanvasContextMenu {
    static func make(state: EditorState, docPoint: CGPoint) -> NSMenu {
        let m = NSMenu()
        let model = state.model
        func item(_ title: String, _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
            let i = ClosureMenuItem(title: title, handler: action); return i
        }
        if model.selection != nil {
            m.addItem(item(String(localized: "Deselect")) { model.perform(String(localized: "Deselect")) { model.setSelection(nil) } })
            m.addItem(item(String(localized: "Invert Selection")) { model.perform(String(localized: "Invert Selection")) { model.setSelection(SelectionEngine.invert(model.selection, canvas: model.canvas.size)) } })
            m.addItem(item(String(localized: "Select and Mask…")) { EditorCommands.beginSelectAndMask(state) })
            if let id = model.activeLayerID {
                m.addItem(item(String(localized: "Layer via Copy")) { model.layerViaSelection(id, cut: false) })
                m.addItem(item(String(localized: "Add Mask from Selection")) { model.addMask(id) })
            }
            m.addItem(item(String(localized: "Remove Selected Object")) { EditorCommands.contentAwareFill(state) })
            m.addItem(.separator())
        }
        m.addItem(item(String(localized: "Select Subject")) { EditorCommands.selectSubject(state, background: false) })
        m.addItem(item(String(localized: "Paste as Layer")) { EditorCommands.paste(state) })
        m.addItem(.separator())
        if !model.orderedSelection.isEmpty {
            let ids = model.orderedSelection
            m.addItem(item(String(localized: "Duplicate Layer")) { model.duplicateLayers(ids) })
            m.addItem(item(String(localized: "Delete Layer")) { model.removeLayers(ids) })
            m.addItem(item(String(localized: "Bring to Front")) { model.arrange(ids, .bringToFront) })
            m.addItem(item(String(localized: "Send to Back")) { model.arrange(ids, .sendToBack) })
        }
        m.addItem(.separator())
        m.addItem(item(String(localized: "Add Horizontal Guide Here")) { EditorCommands.addGuide(state, axis: .horizontal, at: Double(docPoint.y)) })
        m.addItem(item(String(localized: "Add Vertical Guide Here")) { EditorCommands.addGuide(state, axis: .vertical, at: Double(docPoint.x)) })
        return m
    }
}

/// NSMenuItem that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void
    init(title: String, keyEquivalent: String = "", handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc func run() { handler() }
}

/// File import into an open document (drag & drop, Place, Import).
@MainActor
enum ImportActions {
    static func importFiles(_ urls: [URL], into state: EditorState, at point: CGPoint?) {
        state.run(String(localized: "Import"), detail: String(localized: "Reading files on this Mac.")) { task in
            for (i, url) in urls.enumerated() {
                try Task.checkCancellation()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let content = try await DocumentImporter.load(url: url)
                let name = url.deletingPathExtension().lastPathComponent
                let origin = point.map { p -> CGPoint in
                    switch content {
                    case .raster(let frames): return CGPoint(x: p.x - CGFloat(frames[0].image.width) / 2, y: p.y - CGFloat(frames[0].image.height) / 2)
                    default: return p
                    }
                }
                let link = UserDefaults.standard.bool(forKey: "LumeraLinkPlacedFiles")
                state.model.perform(String(localized: "Import \(name)")) {
                    _ = DocumentImporter.addLayers(content, to: state.model, name: name, sourceURL: url, link: link || { if case .video = content { return true }; return false }(), at: origin)
                }
                for w in content.warnings { state.showToast(w, symbol: "exclamationmark.triangle", style: .warning) }
                task.progress = Double(i + 1) / Double(urls.count)
            }
        }
    }

    /// Imports every image in a folder as layers (user-selected folder only).
    static func importFolder(_ folder: URL, into state: EditorState) {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentTypeKey], options: [.skipsHiddenFiles])) ?? []
        let images = files.filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .image) ?? false }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        importFiles(images, into: state, at: nil)
    }
}
