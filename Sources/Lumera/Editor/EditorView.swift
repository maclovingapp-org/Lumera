import SwiftUI
import AppKit
import LumeraKit

/// The document window's root view: tool rail, docks, canvas, contextual strip.
struct EditorView: View {
    @Bindable var state: EditorState
    @State private var a11y = LumeraAccessibility.current
    @Namespace private var glassNS

    var body: some View {
        HStack(spacing: 0) {
            if state.workspace.showToolRail && !state.distractionFree {
                ToolRail(state: state)
                Divider()
            }
            if state.workspace.showLeading && !state.workspace.leading.isEmpty && !state.distractionFree {
                DockView(state: state, panels: state.workspace.leading, leading: true)
                    .frame(width: state.workspace.leadingWidth)
                DockResizeHandle(width: $state.workspace.leadingWidth, leading: true)
            }
            canvasArea
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            if state.workspace.showTrailing && !state.workspace.trailing.isEmpty && !state.distractionFree {
                DockResizeHandle(width: $state.workspace.trailingWidth, leading: false)
                DockView(state: state, panels: state.workspace.trailing, leading: false)
                    .frame(width: state.workspace.trailingWidth)
            }
        }
        .environment(\.lumeraA11y, a11y)
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar { EditorToolbar(state: state) }
        .sheet(item: $state.sheet) { sheet in SheetRouter(state: state, sheet: sheet) }
        .alert(item: $state.alert) { a in
            Alert(title: Text(a.title), message: Text([a.message, a.recovery].compactMap { $0 }.joined(separator: "\n\n")), dismissButton: .default(Text("OK")))
        }
        .overlay(alignment: .top) { ToastView(state: state).padding(.top, 12) }
        .overlay { if let t = state.longTask { ProgressHUD(task: t) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in a11y = .current; state.requestRedraw() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in let n = LumeraAccessibility.current; if n != a11y { a11y = n } }
    }

    var canvasArea: some View {
        ZStack(alignment: .bottom) {
            CanvasContainer(state: state)
                .accessibilityLabel(Text(state.canvasAccessibilityDescription))
                .accessibilityIdentifier("canvasArea")
            VStack(spacing: 8) {
                Spacer()
                if state.selectMask == nil && !state.distractionFree {
                    ContextStrip(state: state)
                }
                if hasVideo { TimelineBar(state: state) }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            if !state.distractionFree {
                VStack {
                    HStack {
                        Spacer()
                        CanvasHUD(state: state)
                    }
                    Spacer()
                }
                .padding(12)
            }
            if state.selectMask != nil {
                HStack { Spacer(); VStack { SelectMaskStrip(state: state); Spacer() } }
                    .padding(.top, 56).padding(.trailing, 12)
            }
        }
        .clipped()
    }

    var hasVideo: Bool { state.model.layers.values.contains { if case .video = $0.content { return true }; return false } }
}

/// Floating zoom/compare HUD in the canvas corner (compact glass chrome).
struct CanvasHUD: View {
    @Bindable var state: EditorState
    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    Button("Zoom to Fit") { state.zoomToFitHandler() }
                    Button("Actual Pixels") { state.zoom = 1; state.pan = .zero }
                    Divider()
                    ForEach([0.25, 0.5, 1, 2, 4, 8], id: \.self) { z in Button("\(Int(z * 100))%") { state.zoom = z } }
                } label: {
                    Text("\(Int((state.zoom * 100).rounded()))%").monospacedDigit().font(.callout).frame(minWidth: 44)
                }
                .menuStyle(.button).buttonStyle(.plain)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .lumeraGlass(in: Capsule())
                .accessibilityLabel(Text("Zoom \(Int(state.zoom * 100)) percent"))
                .accessibilityIdentifier("zoomMenu")
                if state.compareMode != .off || state.model.layers.values.contains(where: { $0.isAdjustmentLayer || !$0.effects.isEmpty || !$0.adjustments.isEmpty }) {
                    Picker("Compare", selection: $state.compareMode) {
                        ForEach(CompareMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                    .padding(4)
                    .lumeraGlass(in: Capsule())
                    .accessibilityIdentifier("compareControl")
                }
            }
        }
    }
}

/// Toast notifications for completed operations and warnings.
struct ToastView: View {
    @Bindable var state: EditorState
    var body: some View {
        if let t = state.toast {
            Label(t.text, systemImage: t.symbol)
                .font(.callout)
                .foregroundStyle(t.style == .error ? Color.red : (t.style == .warning ? Color.orange : Color.primary))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .lumeraGlass(in: Capsule(), interactive: false)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { state.toast = nil }
                .accessibilityIdentifier("toast")
                .lumeraAnimation(value: t.id)
        }
    }
}

/// Cancelable progress for long operations.
struct ProgressHUD: View {
    @Bindable var task: LongTask
    var body: some View {
        VStack(spacing: 10) {
            Text(task.title).font(.headline)
            if let p = task.progress { ProgressView(value: p).frame(width: 220) } else { ProgressView().controlSize(.regular) }
            Text(task.detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 260)
            Button("Cancel", role: .cancel) { task.cancel() }.keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12)))
        .shadow(radius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(task.title) in progress"))
        .accessibilityIdentifier("progressHUD")
    }
}

/// Draggable dock edge.
struct DockResizeHandle: View {
    @Binding var width: CGFloat
    let leading: Bool
    @State private var start: CGFloat?
    var body: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            .overlay(Rectangle().fill(Color.clear).frame(width: 7).contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                    if start == nil { start = width }
                    let d = leading ? g.translation.width : -g.translation.width
                    width = min(max((start ?? width) + d, LM.Size.panelMin), LM.Size.panelMax)
                }.onEnded { _ in start = nil }))
            .accessibilityLabel(Text("Resize panel"))
            .accessibilityAdjustableAction { dir in width = min(max(width + (dir == .increment ? 20 : -20), LM.Size.panelMin), LM.Size.panelMax) }
    }
}

/// A dock of panels. The trailing dock shows two stacked sections, each with its own tabs.
struct DockView: View {
    @Bindable var state: EditorState
    let panels: [PanelID]
    let leading: Bool
    @State private var splitFraction: CGFloat = 0.5

    var body: some View {
        if leading {
            PanelSection(state: state, panels: panels, selection: $state.leadingTab, leading: true)
        } else if panels.count == 1 || !state.workspace.trailingSplit {
            PanelSection(state: state, panels: panels, selection: $state.trailingTopTab, leading: false)
        } else {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    PanelSection(state: state, panels: panels, selection: $state.trailingTopTab, leading: false)
                        .frame(height: max(120, geo.size.height * splitFraction))
                    Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
                        .overlay(Rectangle().fill(Color.clear).frame(height: 7).contentShape(Rectangle())
                            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                            .gesture(DragGesture().onChanged { g in splitFraction = min(max((g.location.y + geo.size.height * splitFraction) / geo.size.height, 0.2), 0.8) }))
                    PanelSection(state: state, panels: panels, selection: $state.trailingBottomTab, leading: false)
                }
            }
        }
    }
}

/// One tabbed panel area.
struct PanelSection: View {
    @Bindable var state: EditorState
    let panels: [PanelID]
    @Binding var selection: PanelID
    let leading: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(panels) { p in
                    Button { selection = p } label: {
                        Image(systemName: p.symbol)
                            .frame(width: 28, height: 24)
                            .foregroundStyle(selection == p ? Color.accentColor : Color.secondary)
                            .background(RoundedRectangle(cornerRadius: 6).fill(selection == p ? Color.accentColor.opacity(0.14) : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(p.title)
                    .accessibilityLabel(Text(p.title))
                    .accessibilityAddTraits(selection == p ? .isSelected : [])
                    .accessibilityIdentifier("panelTab-\(p.rawValue)")
                    .contextMenu {
                        Button(leading ? "Move to Right Side" : "Move to Left Side") { state.workspace.move(p, toLeading: !leading); state.normalizeTabs() }
                        Button("Move Up") { state.workspace.moveWithin(p, offset: -1) }
                        Button("Move Down") { state.workspace.moveWithin(p, offset: 1) }
                        Button("Hide Panel") { state.workspace.toggle(p); state.normalizeTabs() }
                    }
                }
                Spacer(minLength: 0)
                Text(selection.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            Divider()
            PanelContent(state: state, panel: panels.contains(selection) ? selection : (panels.first ?? .layers))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

struct PanelContent: View {
    @Bindable var state: EditorState
    let panel: PanelID
    var body: some View {
        switch panel {
        case .layers: LayersPanel(state: state)
        case .properties: PropertiesPanel(state: state)
        case .color: ColorPanel(state: state)
        case .adjustments: AdjustmentsPanel(state: state)
        case .effects: EffectsPanel(state: state)
        case .brushes: BrushesPanel(state: state)
        case .history: HistoryPanel(state: state)
        case .export: ExportPanel(state: state)
        case .navigator: NavigatorPanel(state: state)
        }
    }
}
