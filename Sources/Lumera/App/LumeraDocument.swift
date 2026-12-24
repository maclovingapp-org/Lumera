import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Synchronization
import LumeraKit

/// NSDocument for `.lumera` packages. Tiles decode in parallel while reading;
/// saving captures a frozen snapshot on the main thread, unblocks the user immediately,
/// and writes on a background thread (safe-saving guarantees atomic replacement).
final class LumeraDocument: NSDocument {
    nonisolated static let typeID = DocumentPackage.typeIdentifier

    private(set) var model: DocumentModel?
    private(set) var editorState: EditorState?
    /// Name shown for documents created from imported files (untitled until saved).
    var importedName: String?
    var importWarnings: [String] = []

    private let loaded = Mutex<DocumentPackage.ReadResult?>(nil)
    private let pendingSave = Mutex<(DocumentSnapshot, LayerID?)?>(nil)

    // AppKit queries these from background threads during autosave and concurrent reads.
    // UI test runs are killed rather than closed; they must not leave autosaved drafts behind.
    nonisolated override class var autosavesInPlace: Bool { !UserDefaults.standard.bool(forKey: "LumeraUITesting") }
    nonisolated override class var preservesVersions: Bool { true }
    // Concurrent reading would run init, setFileURL and displayName (main-actor state) on a
    // background queue. Packages load fast (tiles decode in parallel inside `read`), so AppKit
    // reads them on the main thread.
    nonisolated override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }
    nonisolated override class var readableTypes: [String] { [DocumentPackage.typeIdentifier] }
    nonisolated override class var writableTypes: [String] { [DocumentPackage.typeIdentifier] }
    nonisolated override class func isNativeType(_ type: String) -> Bool { type == DocumentPackage.typeIdentifier }

    override var displayName: String! {
        get { fileURL == nil ? (importedName ?? super.displayName) : super.displayName }
        set { super.displayName = newValue }
    }

    /// Creates a document around an existing model (new documents, imports, templates).
    func adopt(_ m: DocumentModel, name: String? = nil) {
        model = m
        importedName = name
        fileType = Self.typeID
        wire(m)
    }

    private func wire(_ m: DocumentModel) {
        m.onHistoryEvent = { [weak self] e in
            switch e {
            case .done: self?.updateChangeCount(.changeDone)
            case .undone: self?.updateChangeCount(.changeUndone)
            case .redone: self?.updateChangeCount(.changeRedone)
            }
        }
    }

    nonisolated override func read(from url: URL, ofType typeName: String) throws {
        let r: DocumentPackage.ReadResult
        do { r = try DocumentPackage.read(from: url) }
        catch let e as LumeraError { throw NSError(domain: "Lumera", code: 1, userInfo: [NSLocalizedDescriptionKey: e.errorDescription ?? "", NSLocalizedRecoverySuggestionErrorKey: e.recoverySuggestion ?? ""]) }
        loaded.withLock { $0 = r }
    }

    override func makeWindowControllers() {
        if model == nil {
            if let r = loaded.withLock({ $0 }) {
                let m = DocumentModel(snapshot: r.snapshot)
                if let a = r.activeLayer, m.layers[a] != nil { m.select([a]) }
                model = m
                importWarnings = r.warnings
                if let v = r.migratedFrom { importWarnings.append(String(localized: "This document was upgraded from format version \(v). Saving stores it in the current format.")) }
                loaded.withLock { $0 = nil }
            } else {
                model = DocumentModel(canvas: CanvasSpec(width: 1920, height: 1080))
            }
            if let m = model { wire(m) }
        }
        guard let m = model else { return }
        let state = EditorState(model: m)
        state.document = self
        editorState = state
        let wc = EditorWindowController(state: state)
        addWindowController(wc)
        if !importWarnings.isEmpty {
            for w in importWarnings { state.showToast(w, symbol: "exclamationmark.triangle", style: .warning) }
            importWarnings = []
        }
    }

    override func close() {
        super.close()
        guard let m = model else { return }
        EditorCommands.reselectBuffer[ObjectIdentifier(m)] = nil
        RenderCache.release(m.snapshot())
    }

    // MARK: Saving

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, completionHandler: @escaping ((any Error)?) -> Void) {
        editorState?.editingTextLayer = nil // commit in-progress text editing
        if let m = model { pendingSave.withLock { $0 = (m.snapshot(freeze: true), m.activeLayerID) } }
        super.save(to: url, ofType: Self.typeID, for: saveOperation, completionHandler: completionHandler)
    }

    nonisolated override func canAsynchronouslyWrite(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) -> Bool { true }

    nonisolated override func write(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, originalContentsURL absoluteOriginalContentsURL: URL?) throws {
        guard let (snap, active) = pendingSave.withLock({ $0 }) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSLocalizedDescriptionKey: String(localized: "Nothing to save.")])
        }
        unblockUserInteraction()
        let thumb = ThumbnailCache.documentThumbnail(snap, maxSide: 512)
        let preview = ThumbnailCache.documentThumbnail(snap, maxSide: 2048)
        do {
            try DocumentPackage.write(snap, activeLayer: active, to: url, options: .init(originalURL: absoluteOriginalContentsURL, thumbnail: thumb, preview: preview))
        } catch {
            let mapped = DocumentPackage.mapWriteError(error)
            if let le = mapped as? LumeraError {
                throw NSError(domain: "Lumera", code: 2, userInfo: [NSLocalizedDescriptionKey: le.errorDescription ?? "", NSLocalizedRecoverySuggestionErrorKey: le.recoverySuggestion ?? ""])
            }
            throw mapped
        }
    }

    nonisolated override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] { [DocumentPackage.typeIdentifier] }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = [UTType(Self.typeID) ?? .package]
        savePanel.isExtensionHidden = false
        if fileURL == nil, let n = importedName { savePanel.nameFieldStringValue = n }
        return true
    }

    // MARK: Printing

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let m = model, let cg = ThumbnailCache.documentThumbnail(m.snapshot(), maxSide: CGFloat(max(m.canvas.width, m.canvas.height))) else {
            throw NSError(domain: "Lumera", code: 3, userInfo: [NSLocalizedDescriptionKey: String(localized: "The document could not be rendered for printing.")])
        }
        let dpi = m.canvas.resolution
        let size = NSSize(width: CGFloat(cg.width) * 72 / CGFloat(dpi), height: CGFloat(cg.height) * 72 / CGFloat(dpi))
        let iv = NSImageView(frame: NSRect(origin: .zero, size: size))
        iv.image = NSImage(cgImage: cg, size: size)
        iv.imageScaling = .scaleProportionallyUpOrDown
        let info = printInfo
        info.horizontalPagination = .fit; info.verticalPagination = .fit
        info.isHorizontallyCentered = true; info.isVerticallyCentered = true
        let op = NSPrintOperation(view: iv, printInfo: info)
        op.showsPrintPanel = true; op.showsProgressPanel = true
        op.printPanel.options.insert([.showsPreview, .showsPaperSize, .showsOrientation, .showsScaling])
        return op
    }
}

/// Routes non-native files through Lumera's asynchronous importer, producing untitled
/// Lumera documents so originals (JPEG, PSD, RAW…) are never overwritten.
final class LumeraDocumentController: NSDocumentController {
    override func openDocument(withContentsOf url: URL, display displayDocument: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        if url.pathExtension.lowercased() == DocumentPackage.fileExtension {
            super.openDocument(withContentsOf: url, display: displayDocument) { doc, shown, error in
                // Launching Lumera by opening a file shouldn't leave the Welcome window behind it.
                if doc != nil { AppDelegate.shared?.closeWelcome() }
                completionHandler(doc, shown, error)
            }
            return
        }
        Task { @MainActor in
            do {
                let doc = try await Self.importDocument(from: url)
                self.noteNewRecentDocumentURL(url)
                completionHandler(doc, false, nil)
            } catch {
                self.presentError(Self.nsError(error))
                completionHandler(nil, false, error)
            }
        }
    }

    static func nsError(_ error: any Error) -> NSError {
        if let le = error as? LumeraError {
            return NSError(domain: "Lumera", code: 4, userInfo: [NSLocalizedDescriptionKey: le.errorDescription ?? "", NSLocalizedRecoverySuggestionErrorKey: le.recoverySuggestion ?? ""])
        }
        return error as NSError
    }

    /// Imports any supported file as a new untitled document.
    @MainActor
    static func importDocument(from url: URL) async throws -> LumeraDocument {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let content = try await DocumentImporter.load(url: url)
        let name = url.deletingPathExtension().lastPathComponent
        let model = DocumentImporter.makeDocument(content, name: name, sourceURL: url)
        let doc = LumeraDocument()
        doc.adopt(model, name: name)
        doc.importWarnings = content.warnings
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        doc.showWindows()
        AppDelegate.shared?.closeWelcome()
        return doc
    }

    /// Opens a new document around a model (new, template, clipboard, Photos).
    @MainActor
    @discardableResult
    static func open(model: DocumentModel, name: String) -> LumeraDocument {
        let doc = LumeraDocument()
        doc.adopt(model, name: name)
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        doc.showWindows()
        return doc
    }

    override func newDocument(_ sender: Any?) { AppDelegate.shared?.showNewDocument() }
}
