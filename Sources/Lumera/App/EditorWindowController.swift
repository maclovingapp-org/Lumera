import AppKit
import SwiftUI
import LumeraKit

/// Hosts the SwiftUI editor in a unified-toolbar window, bridges Edit ▸ Undo/Redo to the
/// document history, and performs menu commands for the key document.
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let state: EditorState
    private lazy var undoBridge = ModelUndoManager(model: state.model)

    init(state: EditorState) {
        self.state = state
        let host = NSHostingController(rootView: EditorView(state: state))
        host.sceneBridgingOptions = [.toolbars, .title]
        // The window size is the user's; SwiftUI content must never resize it.
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentViewController = host
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.minSize = NSSize(width: 900, height: 560)
        window.tabbingIdentifier = "LumeraDocument"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.setAccessibilityIdentifier("editorWindow")
        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = true
        window.setFrameAutosaveName("LumeraEditor")
        if window.frame.width < 1000 { window.setContentSize(NSSize(width: 1440, height: 900)); window.center() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undoBridge }

    func windowWillClose(_ notification: Notification) { state.isPlaying = false }

    /// In full screen the toolbar slides in with the menu bar instead of permanently covering
    /// the top of the canvas and the panel tabs.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideToolbar]
    }

    // MARK: Commands

    @objc func performCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let cmd = MenuCommand(rawValue: id) else { return }
        cmd.perform(state)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(performCommand(_:)), let id = item.representedObject as? String, let cmd = MenuCommand(rawValue: id) {
            if let checked = cmd.isChecked(state) { item.state = checked ? .on : .off }
            return cmd.isEnabled(state)
        }
        return true
    }
}

/// Bridges NSUndoManager (Edit menu, ⌘Z) to Lumera's command history.
final class ModelUndoManager: UndoManager {
    let model: DocumentModel
    init(model: DocumentModel) { self.model = model; super.init() }
    override var canUndo: Bool { MainActor.assumeIsolated { model.canUndo } }
    override var canRedo: Bool { MainActor.assumeIsolated { model.canRedo } }
    override func undo() { MainActor.assumeIsolated { model.undo() } }
    override func redo() { MainActor.assumeIsolated { model.redo() } }
    override var undoActionName: String { MainActor.assumeIsolated { model.history.undoName ?? "" } }
    override var redoActionName: String { MainActor.assumeIsolated { model.history.redoName ?? "" } }
    override var undoMenuItemTitle: String { MainActor.assumeIsolated { model.history.undoName.map { String(localized: "Undo \($0)") } ?? String(localized: "Undo") } }
    override var redoMenuItemTitle: String { MainActor.assumeIsolated { model.history.redoName.map { String(localized: "Redo \($0)") } ?? String(localized: "Redo") } }
}
