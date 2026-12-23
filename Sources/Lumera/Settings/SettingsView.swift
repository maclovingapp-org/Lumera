import SwiftUI
import AppKit
import Metal
import UniformTypeIdentifiers
import LumeraKit
import MaclovingKit
import Sparkle

struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, performance, privacy, shortcuts, updates, diagnostics
        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: return String(localized: "General")
            case .performance: return String(localized: "Performance")
            case .privacy: return String(localized: "Permissions & Privacy")
            case .shortcuts: return String(localized: "Shortcuts")
            case .updates: return String(localized: "Updates")
            case .diagnostics: return String(localized: "Diagnostics")
            }
        }
        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .performance: return "gauge.with.dots.needle.67percent"
            case .privacy: return "hand.raised"
            case .shortcuts: return "keyboard"
            case .updates: return "arrow.triangle.2.circlepath"
            case .diagnostics: return "stethoscope"
            }
        }
    }
    @State private var pane: Pane = Pane(rawValue: UserDefaults.standard.string(forKey: "LumeraQASettingsPane") ?? "") ?? .general

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: Binding(get: { pane }, set: { if let p = $0 { pane = p } })) { p in
                Label(p.title, systemImage: p.symbol).tag(p).accessibilityIdentifier("settingsPane-\(p.rawValue)")
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 300)
        } detail: {
            Group {
                switch pane {
                case .general: GeneralSettings()
                case .performance: PerformanceSettings()
                case .privacy: PrivacySettings()
                case .shortcuts: ShortcutSettings()
                case .updates: UpdateSettings()
                case .diagnostics: DiagnosticsSettings()
                }
            }
            .navigationTitle(pane.title)
        }
        .frame(minWidth: 780, minHeight: 540)
        .accessibilityIdentifier("settingsView")
    }
}

struct GeneralSettings: View {
    @AppStorage("LumeraAppearance") private var appearance = "system"
    @AppStorage("LumeraDefaultWorkspace") private var workspace = WorkspaceLayout.photography.name
    @AppStorage("LumeraRotateGesture") private var rotateGesture = true
    @AppStorage("LumeraRevealAfterExport") private var reveal = true
    @AppStorage("LumeraLinkPlacedFiles") private var link = false
    @AppStorage("LumeraFreeTransformDefault") private var freeTransform = false
    var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) { Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }
                .onChange(of: appearance) { _, _ in AppearanceController.apply() }
            Picker("Default Workspace", selection: $workspace) { ForEach(WorkspaceLayout.presets, id: \.name) { Text($0.name).tag($0.name) } }
            Toggle("Rotate the canvas with the trackpad rotate gesture", isOn: $rotateGesture)
            Toggle("Scale freely by default (hold Shift to keep proportions)", isOn: $freeTransform)
            Toggle("Place files as links instead of embedding", isOn: $link)
            Toggle("Show exported files in Finder", isOn: $reveal)
            Section("Documents") {
                LabeledContent("Autosave", value: String(localized: "On — changes are saved in place and versions are kept by macOS"))
                LabeledContent("Crash Recovery", value: String(localized: "Untitled work is autosaved and offered on the Welcome window"))
            }
        }
        .formStyle(.grouped)
    }
}

struct PerformanceSettings: View {
    @AppStorage("LumeraHistoryLimit") private var historyLimit = 200.0
    @State private var stats = RenderCache.shared.statistics
    var body: some View {
        Form {
            Section("Graphics") {
                LabeledContent("GPU", value: RenderDevice.shared.device?.name ?? String(localized: "Unavailable"))
                LabeledContent("Unified Memory", value: ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))
                LabeledContent("Max Canvas Side", value: "\(RenderDevice.shared.maxCanvasDimension) px")
                LabeledContent("MetalFX Upscaling", value: Upscaler.isMetalFXAvailable ? String(localized: "Available") : String(localized: "Unavailable (high-quality resampling is used)"))
                LabeledContent("Quality Tier", value: "\(QualityGovernor.shared.currentTier)")
            }
            Section("Memory") {
                LabeledContent("Render Cache", value: "\(stats.entries) items · \(ByteCountFormatter.string(fromByteCount: Int64(stats.bytes), countStyle: .memory))")
                LabeledContent("Cache Budget", value: ByteCountFormatter.string(fromByteCount: Int64(QualityGovernor.shared.cacheBudgetBytes), countStyle: .memory))
                Slider(value: $historyLimit, in: 20...500, step: 10) { Text("Undo Steps: \(Int(historyLimit))") }
                HStack {
                    Button("Purge Caches") { RenderCache.shared.removeAll(); ProxyPyramid.shared.removeAll(); RenderDevice.shared.purgeCaches(); stats = RenderCache.shared.statistics }
                    Button("Simulate Memory Pressure") { QualityGovernor.shared.simulate(memory: .minimal); stats = RenderCache.shared.statistics }
                    Button("Restore Normal") { QualityGovernor.shared.simulate(memory: .full) }
                }
                Text("Under memory or thermal pressure Lumera lowers preview resolution, shrinks caches and runs fewer background jobs automatically.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Frame Timing (this session)") {
                let s = PerformanceMonitor.shared.summary
                LabeledContent("Frames", value: "\(s.count)")
                LabeledContent("Mean / 95th percentile", value: String(format: "%.1f ms / %.1f ms", s.mean, s.p95))
                LabeledContent("Last Launch to Welcome", value: String(format: "%.0f ms", UserDefaults.standard.double(forKey: "LumeraLastLaunchMs")))
            }
        }
        .formStyle(.grouped)
    }
}

struct PrivacySettings: View {
    @State private var refresh = false
    var body: some View {
        Form {
            Section("Permissions") {
                ForEach(LumeraPermission.allCases) { p in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text(p.systemName).font(.headline); Spacer(); Text(p.statusText).foregroundStyle(.secondary).id(refresh) }
                        Text(p.why).font(.callout).foregroundStyle(.secondary)
                        Text("Used by: \(p.affectedFeatures.joined(separator: ", "))").font(.caption)
                        Text("To revoke: System Settings ▸ Privacy & Security ▸ Photos ▸ Lumera.").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Open System Settings") { if let u = p.settingsURL { NSWorkspace.shared.open(u) } }
                            Button("Check Again") { refresh.toggle() }
                        }.controlSize(.small)
                    }
                }
                Text("Lumera requests no other permissions. Opening and saving files uses the standard file dialogs; importing from Photos uses the system picker, which shares only the photos you choose.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Data") {
                Label("No analytics, telemetry or crash uploads.", systemImage: "checkmark.shield")
                Label("Images, prompts, file names and thumbnails never leave this Mac.", systemImage: "checkmark.shield")
                Label("Apple Intelligence features (Image Playground, shape generation) run on-device.", systemImage: "checkmark.shield")
                Label("The only network use is checking macloving.app for updates.", systemImage: "checkmark.shield")
            }
        }
        .formStyle(.grouped)
    }
}

/// Customizable single-key tool shortcuts with conflict detection.
struct ShortcutSettings: View {
    @State private var overrides: [String: String] = ShortcutStore.overrides
    @State private var conflict: String?
    var body: some View {
        Form {
            Section("Tool Shortcuts") {
                ForEach(ToolKind.allCases) { t in
                    HStack {
                        Label(t.name, systemImage: t.symbol)
                        Spacer()
                        TextField("", text: Binding(get: { overrides[t.rawValue] ?? t.shortcut.map(String.init) ?? "" }, set: { v in set(t, v) }))
                            .frame(width: 40).textFieldStyle(.roundedBorder).multilineTextAlignment(.center)
                            .accessibilityLabel(Text("Shortcut for \(t.name)"))
                    }
                }
            }
            if let conflict { Text(conflict).foregroundStyle(.orange) }
            Section("Standard Shortcuts") {
                ForEach(MenuCommand.allCases.filter { $0.shortcut != nil }, id: \.self) { c in
                    LabeledContent(c.title, value: ShortcutStore.display(c.shortcut))
                }
            }
            Button("Restore Defaults") { overrides = [:]; ShortcutStore.overrides = [:]; conflict = nil }
        }
        .formStyle(.grouped)
    }

    func set(_ t: ToolKind, _ v: String) {
        let key = String(v.lowercased().prefix(1))
        if !key.isEmpty, let other = ToolKind.allCases.first(where: { $0 != t && (overrides[$0.rawValue] ?? $0.shortcut.map(String.init)) == key }),
           ToolGroup.all.first(where: { $0.tools.contains(t) }) != ToolGroup.all.first(where: { $0.tools.contains(other) }) {
            conflict = String(localized: "“\(key.uppercased())” is already used by \(other.name). Pressing it will switch between both tools’ groups.")
        } else { conflict = nil }
        overrides[t.rawValue] = key
        ShortcutStore.overrides = overrides
    }
}

enum ShortcutStore {
    static var overrides: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "LumeraToolShortcuts") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "LumeraToolShortcuts") }
    }
    static func display(_ s: (String, NSEvent.ModifierFlags)?) -> String {
        guard let s else { return "" }
        var out = ""
        if s.1.contains(.control) { out += "⌃" }
        if s.1.contains(.option) { out += "⌥" }
        if s.1.contains(.shift) { out += "⇧" }
        if s.1.contains(.command) { out += "⌘" }
        let key: String
        switch s.0 { case "\u{8}": key = "⌫"; case "\t": key = "⇥"; case " ": key = "Space"; default: key = s.0.uppercased() }
        return out + key
    }
}

/// Updates come from macloving.app through Sparkle (MaclovingKit). Nothing is installed without
/// the person's confirmation in Sparkle's update window.
struct UpdateSettings: View {
    @State private var autoCheck = AppDelegate.shared?.macloving?.updates.controller.updater.automaticallyChecksForUpdates ?? false
    @State private var betaUpdates = AppDelegate.shared?.macloving?.updates.betaUpdates ?? false
    var body: some View {
        let v = LumeraVersion.current
        let updates = AppDelegate.shared?.macloving?.updates
        Form {
            Section {
                LabeledContent("Version", value: v.marketing).accessibilityIdentifier("updateStatus")
                LabeledContent("Document Format", value: "v\(v.schema)")
            }
            Section("Automatic Updates") {
                Toggle("Automatically check for updates", isOn: $autoCheck)
                    .onChange(of: autoCheck) { _, on in updates?.controller.updater.automaticallyChecksForUpdates = on }
                Toggle("Include beta versions", isOn: $betaUpdates)
                    .onChange(of: betaUpdates) { _, on in updates?.betaUpdates = on }
                Button("Check for Updates…") { updates?.checkForUpdates() }
                    .disabled(updates == nil)
                Text("Updates come from macloving.app and are never installed without your confirmation.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Release Notes") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(ReleaseNotes.lines.enumerated()), id: \.offset) { _, line in
                            switch line {
                            case .heading(let t): Text(t).font(.callout.weight(.semibold)).padding(.top, 4)
                            case .bullet(let t): Text("•  " + t).font(.callout).fixedSize(horizontal: false, vertical: true)
                            case .text(let t): Text(t).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
            }
        }
        .formStyle(.grouped)
    }
}

enum ReleaseNotes {
    enum Line { case heading(String), bullet(String), text(String) }

    /// The bundled Markdown notes as simple display lines (the document title is omitted).
    static var lines: [Line] {
        text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("# ") { return nil }
            if l.hasPrefix("## ") { return .heading(String(l.dropFirst(3))) }
            if l.hasPrefix("- ") { return .bullet(String(l.dropFirst(2))) }
            return .text(l)
        }
    }

    static var text: String {
        if let url = Bundle.main.url(forResource: "ReleaseNotes", withExtension: "md"), let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        return String(localized: "Lumera \(LumeraVersion.current.marketing): first release.")
    }
}

/// User-initiated, human-readable diagnostics. Paths and personal content are redacted by default.
struct DiagnosticsSettings: View {
    @State private var includePaths = false
    var body: some View {
        Form {
            Text("Create a diagnostics report to share only if you choose. It contains system and performance information; file names, paths and document content are redacted unless you include them.").font(.callout)
            Toggle("Include file paths", isOn: $includePaths)
            Button("Save Diagnostics Report…") { save() }
            ScrollView { Text(Diagnostics.report(includePaths: includePaths)).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 260)
        }
        .formStyle(.grouped)
    }
    func save() {
        let p = NSSavePanel(); p.nameFieldStringValue = "Lumera Diagnostics.txt"; p.allowedContentTypes = [.plainText]
        if p.runModal() == .OK, let u = p.url { try? Diagnostics.report(includePaths: includePaths).write(to: u, atomically: true, encoding: .utf8) }
    }
}

@MainActor
enum Diagnostics {
    static func report(includePaths: Bool) -> String {
        let v = LumeraVersion.current
        let pi = ProcessInfo.processInfo
        let frames = PerformanceMonitor.shared.summary
        let docs = NSDocumentController.shared.documents.compactMap { $0 as? LumeraDocument }
        var lines = [
            "Lumera \(v.marketing), document format v\(v.schema)",
            "macOS \(pi.operatingSystemVersionString)",
            "Memory: \(ByteCountFormatter.string(fromByteCount: Int64(pi.physicalMemory), countStyle: .memory)), cores: \(pi.activeProcessorCount), thermal: \(pi.thermalState.rawValue)",
            "GPU: \(RenderDevice.shared.device?.name ?? "none"), kernels loaded: \(Kernels.allLoaded)",
            "Quality tier: \(QualityGovernor.shared.currentTier), cache: \(RenderCache.shared.statistics.entries) items",
            "Frames: \(frames.count), mean \(String(format: "%.1f", frames.mean)) ms, p95 \(String(format: "%.1f", frames.p95)) ms",
            "Last launch: \(Int(UserDefaults.standard.double(forKey: "LumeraLastLaunchMs"))) ms",
            "Open documents: \(docs.count)",
        ]
        for (i, d) in docs.enumerated() {
            guard let m = d.model else { continue }
            let name = includePaths ? (d.fileURL?.path ?? d.displayName ?? "") : "Document \(i + 1)"
            lines.append("  \(name): \(m.canvas.width)×\(m.canvas.height), \(m.layerCount) layers, \(m.canvas.bitDepth.rawValue)-bit, history \(m.history.entries.count)")
        }
        lines.append("ImageIO writable types: \(ImageCodec.writableTypes.count), RAW cameras: \(RawCodec.supportedCameraCount)")
        return lines.joined(separator: "\n")
    }
}
