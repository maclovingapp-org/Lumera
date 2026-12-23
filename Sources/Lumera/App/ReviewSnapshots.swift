#if DEBUG
import AppKit
import LumeraKit
import MaclovingOnboarding
import ObjectiveC

/// Debug-only: `-LumeraReviewSnapshots <folder>` renders the onboarding pages (light and dark) and
/// a few listing screenshots of the editor with sample templates, then quits.
///
/// It never takes over the screen. The activation policy is `.prohibited` (no Dock icon, and
/// activation requests are ignored), every window is fully transparent, and images come from
/// `cacheDisplay`, not from a screen capture. Windows report themselves as key so controls draw in
/// their active colours, as they look in normal use.
@MainActor
enum ReviewSnapshots {
    static func runIfRequested() -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-LumeraReviewSnapshots"), i + 1 < args.count else { return false }
        let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        NSApp.setActivationPolicy(.prohibited)
        installSwizzles()
        Task { @MainActor in
            await write(to: folder)
            exit(0)
        }
        return true
    }

    private static func write(to folder: URL) async {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        // Onboarding pages, in both appearances.
        NSApp.appearance = nil
        _ = try? MaclovingOnboarding.writeSnapshots(to: folder.appendingPathComponent("onboarding"), pages: LumeraOnboarding.pages)

        // Listing screenshots: the editor with sample documents.
        let listing = folder.appendingPathComponent("listing")
        try? fm.createDirectory(at: listing, withIntermediateDirectories: true)
        let shots: [(scenario: String, file: String, dark: Bool)] = [
            ("effects", "1-poster-dark", true),
            ("adjust", "2-adjustment-layers", false),
        ]
        for shot in shots {
            NSApp.appearance = NSAppearance(named: shot.dark ? .darkAqua : .aqua)
            await QAHarness.stage(shot.scenario)
            guard let window = NSApp.windows.first(where: { $0.windowController is EditorWindowController }) else { continue }
            window.setFrame(NSRect(x: 0, y: 0, width: 1600, height: 1000), display: true)
            // A clean view of the artwork: no selection handles.
            (window.windowController as? EditorWindowController)?.state.model.select([])
            try? await Task.sleep(for: .milliseconds(4000))
            capture(window, to: listing.appendingPathComponent("\(shot.file).png"))
            for doc in NSDocumentController.shared.documents {
                doc.updateChangeCount(.changeCleared)
                doc.close()
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// The window chrome comes from `cacheDisplay`. The canvas draws through Metal, which
    /// `cacheDisplay` can't see, so its frame is rendered with the same code and painted in,
    /// with the canvas overlay (guides, handles) drawn again on top.
    private static func capture(_ window: NSWindow, to url: URL) {
        guard let frameView = window.contentView?.superview else { return }
        frameView.layoutSubtreeIfNeeded()
        frameView.display()
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) as Any])
        for canvas in descendants(of: frameView).compactMap({ $0 as? CanvasView }) {
            let px = CGSize(width: canvas.bounds.width * canvas.backing, height: canvas.bounds.height * canvas.backing)
            // Lumera renders y-down; flip so the CGImage's first row is the top of the view.
            let frame = canvas.frameImage(pixelSize: px)
                .transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -px.height))
            guard let cg = context.createCGImage(frame, from: CGRect(origin: .zero, size: px), format: .RGBA8, colorSpace: srgb) else { continue }
            let rect = canvas.convert(canvas.bounds, to: frameView)
            gc.cgContext.draw(cg, in: rect)
            for overlay in canvas.subviews where !overlay.isHidden {
                guard let orep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
                overlay.cacheDisplay(in: overlay.bounds, to: orep)
                orep.draw(in: overlay.convert(overlay.bounds, to: frameView), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        gc.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Every window draws as key and main, and every window that is ordered in is transparent.
    private static func installSwizzles() {
        swap(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), #selector(getter: NSWindow.lumeraReviewIsKey))
        swap(NSWindow.self, #selector(getter: NSWindow.isMainWindow), #selector(getter: NSWindow.lumeraReviewIsKey))
        swap(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.lumeraReviewMakeKeyAndOrderFront(_:)))
        swap(NSWindow.self, #selector(NSWindow.orderFront(_:)), #selector(NSWindow.lumeraReviewOrderFront(_:)))
        swap(NSApplication.self, #selector(getter: NSApplication.isActive), #selector(getter: NSApplication.lumeraReviewIsActive))
    }

    private static func swap(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
        guard let a = class_getInstanceMethod(cls, original), let b = class_getInstanceMethod(cls, replacement) else { return }
        method_exchangeImplementations(a, b)
    }
}

extension NSWindow {
    @objc var lumeraReviewIsKey: Bool { true }

    @objc func lumeraReviewMakeKeyAndOrderFront(_ sender: Any?) {
        alphaValue = 0
        lumeraReviewMakeKeyAndOrderFront(sender) // The original, after the swap.
        alphaValue = 0
    }

    @objc func lumeraReviewOrderFront(_ sender: Any?) {
        alphaValue = 0
        lumeraReviewOrderFront(sender)
        alphaValue = 0
    }
}

extension NSApplication {
    @objc var lumeraReviewIsActive: Bool { true }
}
#endif
