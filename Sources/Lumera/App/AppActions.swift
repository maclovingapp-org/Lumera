import AppKit
import SwiftUI
import UniformTypeIdentifiers
import LumeraKit

/// App-level actions that involve open/save panels or other windows.
@MainActor
enum AppActions {
    static func openPanel(types: [UTType], multiple: Bool = false, message: String) -> [URL] {
        let p = NSOpenPanel()
        p.allowedContentTypes = types
        p.allowsMultipleSelection = multiple
        p.message = message
        return p.runModal() == .OK ? p.urls : []
    }

    static func placeFile(_ state: EditorState, link: Bool) {
        guard let url = openPanel(types: [.image, .pdf, .svg], message: link ? String(localized: "Choose a file to place as a linked layer. Lumera keeps a reference and shows changes when the file is updated.") : String(localized: "Choose a file to embed as a placed layer.")).first else { return }
        do { _ = try DocumentImporter.place(url: url, into: state.model, link: link) } catch { state.show(error: error, context: String(localized: "Place")) }
    }

    static func importLayers(_ state: EditorState) {
        let urls = openPanel(types: DocumentImporter.importableTypes, multiple: true, message: String(localized: "Choose files to add as layers."))
        if !urls.isEmpty { ImportActions.importFiles(urls, into: state, at: nil) }
    }

    static func importFolder(_ state: EditorState) {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
        p.message = String(localized: "Choose a folder. Every image in it becomes a layer.")
        guard p.runModal() == .OK, let url = p.url else { return }
        ImportActions.importFolder(url, into: state)
    }

    /// New document with each image of a folder as a layer (Welcome window).
    static func newFromFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
        p.message = String(localized: "Choose a folder. Every image in it becomes a layer of a new document.")
        guard p.runModal() == .OK, let folder = p.url else { return }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentTypeKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .image) ?? false }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let first = files.first, let d = try? ImageCodec.decode(url: first) else {
            NSAlert.informational(String(localized: "No images found"), String(localized: "The folder doesn’t contain images Lumera can read."))
            return
        }
        let m = DocumentModel(canvas: CanvasSpec(width: d.image.width, height: d.image.height, resolution: d.dpi, colorProfile: d.profile.isGrayscale ? .sRGB : d.profile))
        let doc = LumeraDocumentController.open(model: m, name: folder.lastPathComponent)
        if let st = doc.editorState { ImportActions.importFiles(files, into: st, at: nil) }
        AppDelegate.shared?.closeWelcome()
    }

    static func replaceContents(_ state: EditorState, layerID: LayerID) {
        guard let url = openPanel(types: [.image, .pdf, .svg], message: String(localized: "Choose the new contents. Transforms, effects and masks are kept.")).first else { return }
        do { try DocumentImporter.replaceContents(of: layerID, in: state.model, with: url, link: false) } catch { state.show(error: error, context: String(localized: "Replace Contents")) }
    }

    static func relink(_ state: EditorState, assetID: AssetID) {
        let name = state.model.assets[assetID]?.displayName ?? ""
        guard let url = openPanel(types: [.item], message: String(localized: "Locate “\(name)”.")).first else { return }
        do { try DocumentImporter.relink(assetID, in: state.model, to: url); state.requestRedraw() } catch { state.show(error: error, context: String(localized: "Relink")) }
    }

    static func importPresets() {
        guard let url = openPanel(types: [UTType("com.macloving.lumera.presets") ?? .json, .json], message: String(localized: "Choose a Lumera presets file.")).first else { return }
        let n = PresetStore.shared.importPresets(from: url)
        NSAlert.informational(n > 0 ? String(localized: "Imported \(n) presets.") : String(localized: "No presets were imported."), PresetStore.shared.lastError ?? "")
    }

    static func exportWithPanel(_ state: EditorState, options: ExportOptions) {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = String(localized: "Export Here")
        guard p.runModal() == .OK, let dir = p.url, EditorCommands.confirmReplacing(state, options: options, in: dir) else { return }
        EditorCommands.export(state, options: options, to: dir)
    }

    static func saveToPhotos(_ state: EditorState) { state.sheet = .photosPermission }

    static func print(_ state: EditorState) { state.document?.printDocument(nil) }

    static func newFromClipboard() {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            newDocument(from: cg, name: String(localized: "From Clipboard"))
        } else {
            NSAlert.informational(String(localized: "The clipboard doesn’t contain an image"), String(localized: "Copy an image, then choose New from Clipboard again."))
        }
    }

    static func newDocument(from cg: CGImage, name: String) {
        let m = DocumentModel(canvas: CanvasSpec(width: cg.width, height: cg.height, colorProfile: ColorProfile.from(colorSpace: cg.colorSpace).isGrayscale ? .sRGB : ColorProfile.from(colorSpace: cg.colorSpace)))
        m.addImageLayer(cg, name: name, at: .zero)
        m.clearHistory()
        LumeraDocumentController.open(model: m, name: name)
        AppDelegate.shared?.closeWelcome()
    }

    /// Size of the image on the clipboard, if any (for New Document presets).
    static var clipboardImageSize: CGSize? {
        guard let img = NSImage(pasteboard: NSPasteboard.general), let rep = img.representations.first else { return nil }
        return CGSize(width: rep.pixelsWide > 0 ? rep.pixelsWide : Int(img.size.width), height: rep.pixelsHigh > 0 ? rep.pixelsHigh : Int(img.size.height))
    }
}

/// Recent documents with missing-file recovery.
@MainActor
enum RecentFiles {
    static func handleMissing(_ url: URL) {
        let a = NSAlert()
        a.messageText = String(localized: "“\(url.lastPathComponent)” can’t be found.")
        a.informativeText = String(localized: "It may have been moved, renamed or deleted. You can locate it or remove it from the recent list.")
        a.addButton(withTitle: String(localized: "Locate…"))
        a.addButton(withTitle: String(localized: "Remove from Recents"))
        a.addButton(withTitle: String(localized: "Cancel"))
        switch a.runModal() {
        case .alertFirstButtonReturn:
            let p = NSOpenPanel(); p.allowedContentTypes = DocumentImporter.importableTypes; p.nameFieldStringValue = url.lastPathComponent
            if p.runModal() == .OK, let u = p.url { NSDocumentController.shared.openDocument(withContentsOf: u, display: true) { _, _, _ in } }
        case .alertSecondButtonReturn:
            let keep = NSDocumentController.shared.recentDocumentURLs.filter { $0 != url }
            NSDocumentController.shared.clearRecentDocuments(nil)
            for u in keep.reversed() { NSDocumentController.shared.noteNewRecentDocumentURL(u) }
        default: break
        }
    }

    /// Untitled documents autosaved by the system that can be recovered after a crash.
    static var recoverableAutosaves: [URL] {
        let fm = FileManager.default
        guard let lib = fm.urls(for: .libraryDirectory, in: .userDomainMask).first else { return [] }
        let dir = lib.appendingPathComponent("Autosave Information", isDirectory: true)
        let open = Set(NSDocumentController.shared.documents.compactMap { $0.autosavedContentsFileURL?.standardizedFileURL })
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension == DocumentPackage.fileExtension && !open.contains($0.standardizedFileURL) }
    }
}

extension NSAlert {
    @MainActor static func informational(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }
}
