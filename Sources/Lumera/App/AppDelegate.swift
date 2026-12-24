import AppKit
import SwiftUI
import UniformTypeIdentifiers
import LumeraKit
import MaclovingAbout
import MaclovingKit
import MaclovingOnboarding

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    static weak var shared: AppDelegate?
    private let documentController = LumeraDocumentController()
    private var welcome: NSWindow?
    private var settings: NSWindow?
    private var help: NSWindow?
    private var newDocWindow: NSWindow?
    let launchClock = Stopwatch()
    /// Macloving: Sparkle updates from macloving.app. Lumera is free, so it never signs in.
    private(set) var macloving: Macloving?

    static func main() {
        let app = NSApplication.shared
        let d = AppDelegate()
        app.delegate = d
        _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
    }

    func applicationWillFinishLaunching(_ n: Notification) {
        AppDelegate.shared = self
        _ = documentController // becomes NSDocumentController.shared
        NSApp.mainMenu = MainMenuBuilder.build()
        AppearanceController.apply()
        NSWindow.allowsAutomaticWindowTabbing = true
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        if UserDefaults.standard.bool(forKey: "LumeraSmokeTest") { runSmokeTest() }
        #if DEBUG
        if ReviewSnapshots.runIfRequested() { return }
        #endif
        macloving = Macloving(appSlug: "lumera")
        NSApp.servicesProvider = ServicesProvider()
        // Warm up GPU kernels off the main thread so the first render is instant.
        Task.detached(priority: .utility) { Kernels.warmUp(); _ = RenderDevice.shared.device; AssetStaging.removeLeftovers() }
        let qa = QAHarness.runIfRequested()
        if !qa && NSDocumentController.shared.documents.isEmpty {
            showWelcome()
        }
        if !qa && !UserDefaults.standard.bool(forKey: "LumeraUITesting") {
            MaclovingOnboarding.showIfNeeded(pages: LumeraOnboarding.pages)
        }
        let ms = launchClock.milliseconds
        UserDefaults.standard.set(ms, forKey: "LumeraLastLaunchMs")
        LumeraTrace.ui.info("Launch to welcome: \(ms, privacy: .public) ms")
        QAHarness.recordLaunch(ms: ms)
    }

    /// `-LumeraSmokeTest YES`: verifies the bundle can load its frameworks, compile its Core Image
    /// kernels and render a template, prints the result and exits. Used by script/build_and_run.sh.
    private func runSmokeTest() {
        let kernels = Kernels.compiledCount
        let m = (TemplateLibrary.template("poster.aurora") ?? TemplateLibrary.all[0]).makeDocument()
        let rect = CGRect(x: 0, y: 0, width: 240, height: 360)
        let img = Compositor.shared.render(m.snapshot(), RenderRequest(scale: 0.1)).cropped(to: rect)
        let rendered = RasterRender.cgImage(from: img, rect: rect, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()) != nil
        let ok = kernels > 0 && rendered
        print("LUMERA_SMOKE_\(ok ? "OK" : "FAILED") version=\(LumeraVersion.current.marketing) build=\(LumeraVersion.current.build) kernels=\(kernels) render=\(rendered)")
        exit(ok ? 0 : 1)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcome() }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        }
        welcome?.close()
    }

    // MARK: Windows

    @objc func showWelcome() {
        if welcome == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            let wh = NSHostingController(rootView: WelcomeView()); wh.sizingOptions = []
            w.contentViewController = wh
            w.setContentSize(NSSize(width: 1080, height: 700))
            w.center()
            w.setFrameAutosaveName("LumeraWelcome")
            w.setAccessibilityIdentifier("welcomeWindow")
            w.minSize = NSSize(width: 760, height: 520)
            welcome = w
        }
        welcome?.makeKeyAndOrderFront(nil)
    }

    func closeWelcome() { welcome?.orderOut(nil) }

    @objc func showNewDocument() {
        showWelcome()
        NotificationCenter.default.post(name: .lumeraShowNewDocument, object: nil)
    }

    @objc func showSettings() {
        if settings == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 580), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = String(localized: "Lumera Settings")
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            let sh = NSHostingController(rootView: SettingsView()); sh.sizingOptions = []
            w.contentViewController = sh
            w.setContentSize(NSSize(width: 820, height: 580))
            w.center()
            w.setAccessibilityIdentifier("settingsWindow")
            settings = w
        }
        settings?.makeKeyAndOrderFront(nil)
    }

    @objc func showHelp() {
        if help == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = String(localized: "Lumera Help")
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            let hh = NSHostingController(rootView: HelpView()); hh.sizingOptions = []
            w.contentViewController = hh
            w.setContentSize(NSSize(width: 760, height: 600))
            w.center()
            help = w
        }
        help?.makeKeyAndOrderFront(nil)
    }

    @objc func newFromClipboard() { AppActions.newFromClipboard() }
    @objc func openDocumentPanel() { NSDocumentController.shared.openDocument(nil) }
    /// The shared Macloving About window (icon, name, version, copyright, links). Never a build number.
    @objc func showAbout() { MaclovingAbout.show() }

    @objc func checkForUpdates() { macloving?.updates.checkForUpdates() }

    @objc func showOnboarding() { MaclovingOnboarding.show(pages: LumeraOnboarding.pages) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(checkForUpdates) { return macloving?.updates.canCheckForUpdates ?? false }
        return true
    }
}

extension Notification.Name {
    static let lumeraShowNewDocument = Notification.Name("LumeraShowNewDocument")
}

/// Applies the appearance preference (System / Light / Dark / High Contrast).
@MainActor
enum AppearanceController {
    static func apply() {
        switch UserDefaults.standard.string(forKey: "LumeraAppearance") ?? "system" {
        case "light": NSApp.appearance = NSAppearance(named: AccessibilityPrefs.increaseContrast ? .accessibilityHighContrastAqua : .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: AccessibilityPrefs.increaseContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
        default:
            if UserDefaults.standard.bool(forKey: "LumeraQAIncreaseContrast") {
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                NSApp.appearance = NSAppearance(named: dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            } else { NSApp.appearance = nil }
        }
    }
}

/// macOS Services: "New Lumera Document from Image".
@MainActor
final class ServicesProvider: NSObject {
    @objc func newDocumentFromImageService(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        do {
            if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], let url = urls.first {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            } else if let img = NSImage(pasteboard: pboard), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                AppActions.newDocument(from: cg, name: String(localized: "From Service"))
            } else {
                error.pointee = String(localized: "No image found.") as NSString
            }
        }
    }
}
