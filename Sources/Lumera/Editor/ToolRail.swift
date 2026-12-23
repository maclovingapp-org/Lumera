import SwiftUI
import AppKit
import LumeraKit

/// Leading tool rail. Each group shows its last-used tool; right-click or long-press for
/// the other tools in the group.
struct ToolRail: View {
    @Bindable var state: EditorState

    var groups: [ToolGroup] {
        guard let allowed = state.workspace.tools else { return ToolGroup.all }
        return ToolGroup.all.filter { g in g.tools.contains(where: allowed.contains) }
    }

    var body: some View {
        VStack(spacing: 2) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(groups) { g in ToolGroupButton(state: state, group: g) }
                }
                .padding(.vertical, 6)
            }
            Divider().padding(.horizontal, 6)
            ColorWells(state: state).padding(.vertical, 8)
        }
        .frame(width: LM.Size.railWidth)
        .background(Color(nsColor: .controlBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tools"))
        .accessibilityIdentifier("toolRail")
    }
}

struct ToolGroupButton: View {
    @Bindable var state: EditorState
    let group: ToolGroup
    @State private var showMenu = false

    var shown: ToolKind { group.tools.contains(state.tool) ? state.tool : (state.lastInGroup[group.id] ?? group.tools[0]) }
    var isActive: Bool { group.tools.contains(state.tool) }

    var body: some View {
        Button { state.tool = shown } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: shown.symbol)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: LM.Size.toolButton, height: LM.Size.toolButton)
                    .foregroundStyle(isActive ? Color.white : Color.primary)
                    .background(RoundedRectangle(cornerRadius: 7).fill(isActive ? Color.accentColor : Color.clear))
                if group.tools.count > 1 {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 4)).foregroundStyle(isActive ? .white : .secondary).offset(x: -2, y: -2).rotationEffect(.degrees(45))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shown.shortcut.map { "\(shown.name) (\(String($0).uppercased()))" } ?? shown.name)
        .accessibilityLabel(Text(shown.name))
        .accessibilityHint(Text(shown.helpText))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("tool-\(shown.rawValue)")
        .contextMenu {
            ForEach(group.tools) { t in
                Button { state.tool = t } label: { Label(t.shortcut.map { "\(t.name)  \(String($0).uppercased())" } ?? t.name, systemImage: t.symbol) }
            }
        }
        .onLongPressGesture(minimumDuration: 0.35) { if group.tools.count > 1 { showMenu = true } }
        .popover(isPresented: $showMenu, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(group.tools) { t in
                    Button { state.tool = t; showMenu = false } label: { Label(t.name, systemImage: t.symbol).frame(maxWidth: .infinity, alignment: .leading) }
                        .buttonStyle(.plain).padding(.vertical, 4).padding(.horizontal, 8)
                }
            }
            .padding(6)
        }
    }
}

/// Foreground/background color wells with swap and reset.
struct ColorWells: View {
    @Bindable var state: EditorState
    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                ColorSwatchButton(color: state.background, size: 20) { c in state.background = c }
                    .offset(x: 10, y: 10)
                    .accessibilityLabel(Text("Background color \(state.background.hexString)"))
                ColorSwatchButton(color: state.foreground, size: 20) { c in state.setForeground(c) }
                    .accessibilityLabel(Text("Foreground color \(state.foreground.hexString)"))
                    .accessibilityIdentifier("foregroundColor")
            }
            .frame(width: 32, height: 32)
            HStack(spacing: 2) {
                Button { state.swapColors() } label: { Image(systemName: "arrow.left.arrow.right").font(.system(size: 9)) }
                    .buttonStyle(.plain).help("Swap Colors (X)").accessibilityLabel(Text("Swap colors"))
                Button { state.resetColors() } label: { Image(systemName: "circle.lefthalf.filled").font(.system(size: 9)) }
                    .buttonStyle(.plain).help("Default Colors (D)").accessibilityLabel(Text("Reset to black and white"))
            }
        }
    }
}

/// A swatch that opens the system color panel on click.
struct ColorSwatchButton: View {
    let color: LColor
    var size: CGFloat = 18
    let onChange: (LColor) -> Void
    var body: some View {
        Button { ColorPanelBridge.shared.open(color: color, onChange: onChange) } label: {
            RoundedRectangle(cornerRadius: 4).fill(color.swiftUI)
                .frame(width: size, height: size)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.35), lineWidth: 1))
                .background(CheckerboardView().clipShape(RoundedRectangle(cornerRadius: 4)))
        }
        .buttonStyle(.plain)
    }
}

/// Bridges NSColorPanel changes to a closure.
@MainActor
final class ColorPanelBridge: NSObject {
    static let shared = ColorPanelBridge()
    private var handler: ((LColor) -> Void)?
    func open(color: LColor, onChange: @escaping (LColor) -> Void) {
        handler = onChange
        let p = NSColorPanel.shared
        p.showsAlpha = true
        p.setTarget(self); p.setAction(#selector(changed(_:)))
        p.color = color.nsColor
        p.orderFront(nil)
    }
    @objc func changed(_ sender: NSColorPanel) { handler?(LColor(sender.color)) }
}

struct CheckerboardView: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 5
            for y in stride(from: 0, to: size.height, by: s) { for x in stride(from: 0, to: size.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color(white: 0.8)))
            } }
        }
        .background(Color.white)
    }
}

/// Unified toolbar content (Liquid Glass from the system toolbar).
struct EditorToolbar: ToolbarContent {
    @Bindable var state: EditorState
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { state.workspace.showLeading.toggle() } label: { Label("Left Panels", systemImage: "sidebar.left") }
                .help("Show or Hide Left Panels").accessibilityIdentifier("toggleLeading")
            Menu {
                ForEach(WorkspaceLayout.presets, id: \.name) { w in Button(w.name) { state.applyWorkspace(w) } }
                if let c = WorkspaceStore.loadCustom() { Divider(); Button(c.name) { state.applyWorkspace(c) } }
                Divider()
                Button("Save Current as Custom Workspace") { WorkspaceStore.saveCustom(state.workspace); state.showToast(String(localized: "Custom workspace saved.")) }
                Menu("Panels") {
                    ForEach(PanelID.allCases) { p in
                        Toggle(p.title, isOn: Binding(get: { state.workspace.allPanels.contains(p) }, set: { _ in state.workspace.toggle(p); state.normalizeTabs() }))
                    }
                }
                Toggle("Tool Rail", isOn: $state.workspace.showToolRail)
                Toggle("Split Right Panels", isOn: $state.workspace.trailingSplit)
            } label: { Label(state.workspace.name, systemImage: "rectangle.3.group") }
                .help("Workspace").accessibilityIdentifier("workspaceMenu")
        }
        ToolbarItemGroup(placement: .principal) {
            Button { state.model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!state.model.canUndo).help(state.model.history.undoName.map { "Undo \($0)" } ?? "Undo")
            Button { state.model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }.disabled(!state.model.canRedo).help(state.model.history.redoName.map { "Redo \($0)" } ?? "Redo")
        }
        ToolbarSpacer(.flexible)
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Zoom In") { state.zoom = min(64, state.zoom * 1.5) }
                Button("Zoom Out") { state.zoom = max(0.01, state.zoom / 1.5) }
                Button("Zoom to Fit") { state.zoomToFitHandler() }
                Button("Actual Pixels") { state.zoom = 1; state.pan = .zero }
                Divider()
                Toggle("Mirror View", isOn: $state.mirrored)
                Button("Reset Rotation") { state.viewRotation = 0 }
            } label: { Label("Zoom", systemImage: "plus.magnifyingglass") }.help("Zoom")
            Button { EditorCommands.autoEnhance(state) } label: { Label("Auto Enhance", systemImage: "wand.and.stars") }
                .help("Auto Enhance (on-device)").accessibilityIdentifier("autoEnhance")
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup(placement: .primaryAction) {
            ShareButton(state: state)
            Button { state.sheet = .export } label: { Label("Export", systemImage: "arrow.up.doc") }
                .help("Export… (⌥⌘E)").accessibilityIdentifier("exportButton")
            Button { state.workspace.showTrailing.toggle() } label: { Label("Right Panels", systemImage: "sidebar.right") }
                .help("Show or Hide Right Panels").accessibilityIdentifier("toggleTrailing")
        }
    }
}

/// macOS share sheet with a rendered PNG of the document.
struct ShareButton: View {
    @Bindable var state: EditorState
    var body: some View {
        Button { share() } label: { Label("Share", systemImage: "square.and.arrow.up") }
            .help("Share a Copy").accessibilityIdentifier("shareButton")
    }
    func share() {
        let snap = state.model.snapshot(freeze: true)
        let name = state.document?.displayName.replacingOccurrences(of: ".lumera", with: "") ?? "Lumera"
        Task { @MainActor in
            var o = ExportOptions(); o.format = .png; o.includeMetadata = false
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LumeraShare-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let r = try? await Exporter.export(snap, options: o, baseName: name, directory: dir), let window = NSApp.keyWindow, let view = window.contentView else { return }
            let picker = NSSharingServicePicker(items: r.files)
            let anchor = CGRect(x: view.bounds.maxX - 140, y: view.bounds.maxY - 4, width: 1, height: 1)
            picker.show(relativeTo: anchor, of: view, preferredEdge: .minY)
        }
    }
}
