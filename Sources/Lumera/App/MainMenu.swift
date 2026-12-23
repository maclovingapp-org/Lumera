import AppKit
import LumeraKit
import MaclovingOnboarding

/// Builds the menu bar. Document commands dispatch through the responder chain to the key
/// `EditorWindowController`, which validates them against the current state.
@MainActor
enum MainMenuBuilder {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(imageMenu()))
        main.addItem(submenu(layerMenu()))
        main.addItem(submenu(selectMenu()))
        main.addItem(submenu(viewMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = helpMenu()
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    static func submenu(_ m: NSMenu) -> NSMenuItem { let i = NSMenuItem(title: m.title, action: nil, keyEquivalent: ""); i.submenu = m; return i }

    static func cmd(_ c: MenuCommand) -> NSMenuItem {
        let i = NSMenuItem(title: c.title, action: #selector(EditorWindowController.performCommand(_:)), keyEquivalent: c.shortcut?.0 ?? "")
        if let s = c.shortcut { i.keyEquivalentModifierMask = s.1 }
        i.representedObject = c.rawValue
        i.setAccessibilityIdentifier("menu-\(c.rawValue)")
        return i
    }

    static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = target
        return i
    }

    static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let m = NSMenu(title: title)
        items.forEach(m.addItem)
        return m
    }

    static func appMenu() -> NSMenu {
        let d = AppDelegate.shared
        let services = NSMenu(title: String(localized: "Services"))
        NSApp.servicesMenu = services
        let s = NSMenuItem(title: String(localized: "Services"), action: nil, keyEquivalent: ""); s.submenu = services
        return menu("Lumera", [
            item(String(localized: "About Lumera"), #selector(AppDelegate.showAbout), target: d),
            item(String(localized: "Check for Updates…"), #selector(AppDelegate.checkForUpdates), target: d),
            .separator(),
            item(String(localized: "Settings…"), #selector(AppDelegate.showSettings), ",", target: d),
            .separator(), s, .separator(),
            item(String(localized: "Hide Lumera"), #selector(NSApplication.hide(_:)), "h"),
            item(String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item(String(localized: "Show All"), #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item(String(localized: "Quit Lumera"), #selector(NSApplication.terminate(_:)), "q"),
        ])
    }

    static func fileMenu() -> NSMenu {
        let d = AppDelegate.shared
        let recent = NSMenu(title: String(localized: "Open Recent"))
        recent.addItem(item(String(localized: "Clear Menu"), #selector(NSDocumentController.clearRecentDocuments(_:))))
        let recentItem = NSMenuItem(title: String(localized: "Open Recent"), action: nil, keyEquivalent: ""); recentItem.submenu = recent
        recent.delegate = RecentMenuDelegate.shared
        let revert = menu(String(localized: "Revert To"), [item(String(localized: "Last Saved Version"), #selector(NSDocument.revertToSaved(_:))), item(String(localized: "Browse All Versions…"), #selector(NSDocument.browseVersions(_:)))])
        let revertItem = NSMenuItem(title: String(localized: "Revert To"), action: nil, keyEquivalent: ""); revertItem.submenu = revert
        return menu(String(localized: "File"), [
            item(String(localized: "New…"), #selector(AppDelegate.showNewDocument), "n", target: d),
            item(String(localized: "New from Clipboard"), #selector(AppDelegate.newFromClipboard), "n", [.command, .option], target: d),
            item(String(localized: "Welcome & Templates"), #selector(AppDelegate.showWelcome), "n", [.command, .shift, .option], target: d),
            item(String(localized: "Open…"), #selector(NSDocumentController.openDocument(_:)), "o"),
            recentItem,
            .separator(),
            cmd(.place), cmd(.placeLinked), cmd(.importLayers), cmd(.importFolder),
            .separator(),
            item(String(localized: "Close"), #selector(NSWindow.performClose(_:)), "w"),
            item(String(localized: "Save…"), #selector(NSDocument.save(_:)), "s"),
            item(String(localized: "Duplicate"), #selector(NSDocument.duplicate(_:)), "s", [.command, .shift]),
            item(String(localized: "Rename…"), #selector(NSDocument.rename(_:))),
            item(String(localized: "Move To…"), #selector(NSDocument.move(_:))),
            revertItem,
            .separator(),
            cmd(.export), cmd(.quickExportPNG), cmd(.exportForWeb), cmd(.exportArtboards), cmd(.exportSlices), cmd(.saveToPhotos),
            item(String(localized: "Share…"), #selector(EditorWindowController.shareDocument(_:))),
            .separator(),
            item(String(localized: "Page Setup…"), #selector(NSDocument.runPageLayout(_:)), "p", [.command, .shift, .option]),
            item(String(localized: "Print…"), #selector(NSDocument.printDocument(_:)), "p"),
        ])
    }

    static func editMenu() -> NSMenu {
        let transform = menu(String(localized: "Transform"), [cmd(.freeTransform), cmd(.flipH), cmd(.flipV), cmd(.rotate90)])
        let tItem = NSMenuItem(title: transform.title, action: nil, keyEquivalent: ""); tItem.submenu = transform
        return menu(String(localized: "Edit"), [
            item(String(localized: "Undo"), Selector(("undo:")), "z"),
            item(String(localized: "Redo"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(String(localized: "Cut"), #selector(NSText.cut(_:)), "x"),
            item(String(localized: "Copy"), #selector(NSText.copy(_:)), "c"),
            item(String(localized: "Paste"), #selector(NSText.paste(_:)), "v"),
            cmd(.pasteInPlace),
            item(String(localized: "Delete"), #selector(NSText.delete(_:)), "\u{8}", []),
            item(String(localized: "Select All"), #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            cmd(.fill), cmd(.stroke), tItem,
            .separator(),
            item(String(localized: "Start Dictation…"), Selector(("startDictation:"))),
            item(String(localized: "Emoji & Symbols"), #selector(NSApplication.orderFrontCharacterPalette(_:)), " ", [.command, .control]),
        ])
    }

    static func imageMenu() -> NSMenu {
        let auto = menu(String(localized: "Auto"), [cmd(.autoEnhance), cmd(.autoWB), cmd(.autoExposure), cmd(.autoLevels), cmd(.denoise), cmd(.autoStraighten), cmd(.autoCrop), cmd(.matchColors)])
        let aItem = NSMenuItem(title: auto.title, action: nil, keyEquivalent: ""); aItem.submenu = auto
        let rotate = menu(String(localized: "Rotate & Flip Canvas"), [cmd(.rotateCW), cmd(.rotateCCW), cmd(.rotate180), cmd(.flipCanvasH), cmd(.flipCanvasV)])
        let rItem = NSMenuItem(title: rotate.title, action: nil, keyEquivalent: ""); rItem.submenu = rotate
        return menu(String(localized: "Image"), [
            aItem, .separator(),
            cmd(.imageSize), cmd(.canvasSize), cmd(.crop), cmd(.trim), cmd(.revealAll), rItem,
            .separator(),
            cmd(.superRes2x), cmd(.superRes4x), cmd(.removeBackground), cmd(.generateImage),
            .separator(),
            cmd(.profile), cmd(.softProof), cmd(.gamutWarning),
        ])
    }

    static func layerMenu() -> NSMenu {
        let newM = menu(String(localized: "New"), [cmd(.newLayer), cmd(.newAdjustment), cmd(.newColorFill), cmd(.newGradientFill), cmd(.newText), cmd(.newShape), cmd(.newArtboard), cmd(.generateShape)])
        let nItem = NSMenuItem(title: newM.title, action: nil, keyEquivalent: ""); nItem.submenu = newM
        let arrange = menu(String(localized: "Arrange"), [cmd(.bringFront), cmd(.bringForward), cmd(.sendBackward), cmd(.sendBack)])
        let arItem = NSMenuItem(title: arrange.title, action: nil, keyEquivalent: ""); arItem.submenu = arrange
        let align = menu(String(localized: "Align & Distribute"), [cmd(.alignLeft), cmd(.alignCenter), cmd(.alignRight), cmd(.alignTop), cmd(.alignMiddle), cmd(.alignBottom), .separator(), cmd(.distributeH), cmd(.distributeV)])
        let alItem = NSMenuItem(title: align.title, action: nil, keyEquivalent: ""); alItem.submenu = align
        let mask = menu(String(localized: "Mask"), [cmd(.addMask), cmd(.maskFromSelection), cmd(.invertMask), cmd(.applyMask), cmd(.deleteMask)])
        let mItem = NSMenuItem(title: mask.title, action: nil, keyEquivalent: ""); mItem.submenu = mask
        return menu(String(localized: "Layer"), [
            nItem, cmd(.duplicate), cmd(.deleteLayer), .separator(),
            cmd(.group), cmd(.ungroup), arItem, alItem, .separator(),
            cmd(.mergeDown), cmd(.mergeVisible), cmd(.flatten), cmd(.rasterize), cmd(.rasterizeFX), cmd(.convertToShape), .separator(),
            mItem, cmd(.clipping), cmd(.lock), cmd(.hide), cmd(.isolate), cmd(.link),
        ])
    }

    static func selectMenu() -> NSMenu {
        let modify = menu(String(localized: "Modify"), [cmd(.feather), cmd(.expand), cmd(.contract), cmd(.smooth), cmd(.border)])
        let mItem = NSMenuItem(title: modify.title, action: nil, keyEquivalent: ""); mItem.submenu = modify
        return menu(String(localized: "Select"), [
            cmd(.selectAll), cmd(.deselect), cmd(.reselect), cmd(.invert), .separator(),
            cmd(.selectSubject), cmd(.selectBackground), cmd(.selectColorRange), cmd(.selectLayerPixels), .separator(),
            mItem, cmd(.selectAndMask), cmd(.quickMask), cmd(.saveSelection), .separator(), cmd(.removeObject),
        ])
    }

    static func viewMenu() -> NSMenu {
        let ws = menu(String(localized: "Workspace"), [cmd(.wsPhotography), cmd(.wsDesign), cmd(.wsPainting), cmd(.wsVector)])
        let wsItem = NSMenuItem(title: ws.title, action: nil, keyEquivalent: ""); wsItem.submenu = ws
        let panels = menu(String(localized: "Panels"), [cmd(.panelLayers), cmd(.panelProperties), cmd(.panelColor), cmd(.panelAdjust), cmd(.panelEffects), cmd(.panelBrushes), cmd(.panelHistory), cmd(.panelExport), cmd(.panelNavigator)])
        let pItem = NSMenuItem(title: panels.title, action: nil, keyEquivalent: ""); pItem.submenu = panels
        return menu(String(localized: "View"), [
            cmd(.zoomIn), cmd(.zoomOut), cmd(.zoomFit), cmd(.actualPixels), cmd(.zoomSelection), cmd(.zoomLayer), .separator(),
            cmd(.rotateViewLeft), cmd(.rotateViewRight), cmd(.resetView), cmd(.mirrorView), .separator(),
            cmd(.rulers), cmd(.grid), cmd(.guides), cmd(.pixelGrid), cmd(.snapping), cmd(.smartGuides), cmd(.margins), .separator(),
            cmd(.compareOriginal), cmd(.compareSplit), .separator(),
            wsItem, pItem, cmd(.toolRail), cmd(.leftPanels), cmd(.rightPanels), cmd(.distractionFree),
            item(String(localized: "Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
    }

    static func windowMenu() -> NSMenu {
        menu(String(localized: "Window"), [
            item(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(String(localized: "Zoom"), #selector(NSWindow.performZoom(_:))),
            .separator(),
            item(String(localized: "Show Previous Tab"), #selector(NSWindow.selectPreviousTab(_:)), "\t", [.control, .shift]),
            item(String(localized: "Show Next Tab"), #selector(NSWindow.selectNextTab(_:)), "\t", [.control]),
            item(String(localized: "Merge All Windows"), #selector(NSWindow.mergeAllWindows(_:))),
            .separator(),
            item(String(localized: "Bring All to Front"), #selector(NSApplication.arrangeInFront(_:))),
        ])
    }

    static func helpMenu() -> NSMenu {
        menu(String(localized: "Help"), [
            item(String(localized: "Lumera Help"), #selector(AppDelegate.showHelp), "?", target: AppDelegate.shared),
            item(MaclovingOnboarding.welcomeTitle, #selector(AppDelegate.showOnboarding), "", target: AppDelegate.shared),
        ])
    }
}

extension EditorWindowController {
    @objc func cut(_ sender: Any?) { EditorCommands.copy(state, cut: true) }
    @objc func copy(_ sender: Any?) { EditorCommands.copy(state) }
    @objc func paste(_ sender: Any?) { EditorCommands.paste(state) }
    @objc override func selectAll(_ sender: Any?) { EditorCommands.selectAll(state) }
    @objc func delete(_ sender: Any?) { MenuCommand.delete.perform(state) }
    @objc func shareDocument(_ sender: Any?) {
        let snap = state.model.snapshot(freeze: true)
        Task { @MainActor in
            var o = ExportOptions(); o.format = .png
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LumeraShare-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let r = try? await Exporter.export(snap, options: o, baseName: state.document?.displayName ?? "Lumera", directory: dir), let view = window?.contentView else { return }
            NSSharingServicePicker(items: r.files).show(relativeTo: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 10, width: 1, height: 1), of: view, preferredEdge: .minY)
        }
    }
}

/// Populates File ▸ Open Recent from the document controller's recent list (public API).
@MainActor
final class RecentMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = RecentMenuDelegate()
    func menuNeedsUpdate(_ menu: NSMenu) {
        do {
            menu.removeAllItems()
            let urls = NSDocumentController.shared.recentDocumentURLs
            for url in urls {
                let i = ClosureMenuItem(title: url.lastPathComponent) {
                    NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                        if error != nil { Task { @MainActor in RecentFiles.handleMissing(url) } }
                    }
                }
                i.image = NSWorkspace.shared.icon(forFile: url.path)
                i.image?.size = NSSize(width: 16, height: 16)
                if !FileManager.default.fileExists(atPath: url.path) { i.title += " — " + String(localized: "missing") }
                menu.addItem(i)
            }
            if !urls.isEmpty { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem(title: String(localized: "Clear Menu")) { NSDocumentController.shared.clearRecentDocuments(nil) })
        }
    }
}
