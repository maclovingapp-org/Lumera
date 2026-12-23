import Foundation
import SwiftUI
import AppKit
import Observation
import LumeraKit

enum CompareMode: String, CaseIterable, Identifiable, Sendable {
    case off, before, split
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return String(localized: "Edited")
        case .before: return String(localized: "Original")
        case .split: return String(localized: "Split")
        }
    }
}

enum ActiveSheet: Identifiable, Equatable {
    case export, imageSize, canvasSize, generateShape, imagePlayground, selectAndMask, photosPermission, fillSelection, strokeSelection, modifySelection(SelectionModify), assignProfile, saveSelection
    var id: String {
        switch self {
        case .modifySelection(let m): return "modify-\(m.rawValue)"
        default: return String(describing: self)
        }
    }
}

enum SelectionModify: String, Sendable { case feather, expand, contract, smooth, border }

/// A long-running operation shown with progress and cancel.
@MainActor
@Observable
final class LongTask: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    var progress: Double?
    var task: Task<Void, Never>?
    init(title: String, detail: String) { self.title = title; self.detail = detail }
    func cancel() { task?.cancel() }
}

/// Per-window editor state. The document model is a reference type; this object holds
/// tool, view and panel state that is not part of the document.
@MainActor
@Observable
final class EditorState {
    let model: DocumentModel
    weak var document: LumeraDocument?

    // Tools
    var tool: ToolKind = .move { didSet { if oldValue != tool { toolDidChange(from: oldValue) } } }
    var lastInGroup: [String: ToolKind] = [:]
    var shapeKind: ShapeKind = .rectangle(cornerRadius: 0)
    var selectionOp: SelectionOp = .replace
    var selectionFeather: Double = 0
    var antialias = true
    var wandTolerance: Double = 0.15
    var wandContiguous = true
    var sampleAllLayers = true
    var fillTolerance: Double = 0.15
    var gradientSpec = GradientSpec.twoColor(.black, .white)
    var gradientType: GradientType = .linear
    var brushByTool: [ToolKind: BrushSettings] = [.brush: .defaultPaint, .pencil: .pencil, .pixel: .pixel]
    var symmetry = SymmetrySettings()
    var cloneSource: CGPoint?
    var cloneOffset: CGVector?
    var liquifyBrush: Liquify.Brush = .push
    var paintOnMask = false
    var autoSelectLayer = true
    var transformHandles = true
    var textDefaults = TextAttributes(fontName: "HelveticaNeue-Medium", fontFamily: "Helvetica Neue", size: 64, color: .black)
    var penShapeFill = true
    var spongeDesaturate = false

    // Colors
    var foreground: LColor = .black
    var background: LColor = .white
    var colorHistory: [LColor] = []

    // View
    var zoom: Double = 1
    var pan: CGPoint = .zero
    var viewRotation: Double = 0
    var mirrored = false
    var showRulers = false
    var showGrid = false
    var showGuides = true
    var showPixelGrid = true
    var snapping = true
    var smartGuides = true
    var showMargins = false
    var compareMode: CompareMode = .off
    var splitPosition: Double = 0.5
    var softProof: ColorProfile?
    var softProofIntent: RenderingIntent = .relativeColorimetric
    var gamutWarning = false
    var distractionFree = false
    var quickMask = false
    var isolatedLayer: LayerID?
    var timelineTime: Double = 0
    var isPlaying = false
    var viewportSize: CGSize = .zero

    // Layout
    var workspace: WorkspaceLayout
    var leadingTab: PanelID = .layers
    var trailingTopTab: PanelID = .layers
    var trailingBottomTab: PanelID = .properties

    // Modal state
    var sheet: ActiveSheet?
    var cropState: CropState?
    var selectMask: SelectMaskState?
    var editingTextLayer: LayerID?
    var longTask: LongTask?
    var toast: Toast?
    var alert: EditorAlert?
    var layerFilter = ""
    var showBrushBrowser = false

    /// Called by the canvas to request a redraw (e.g. after view-state changes).
    @ObservationIgnored var requestRedraw: () -> Void = {}
    @ObservationIgnored var zoomToFitHandler: () -> Void = {}
    @ObservationIgnored var zoomToRectHandler: (CGRect) -> Void = { _ in }

    init(model: DocumentModel) {
        self.model = model
        let saved = UserDefaults.standard.string(forKey: "LumeraDefaultWorkspace")
        workspace = WorkspaceLayout.presets.first { $0.name == saved } ?? WorkspaceStore.loadCustom().flatMap { saved == $0.name ? $0 : nil } ?? .photography
        normalizeTabs()
        if let fg = UserDefaults.standard.string(forKey: "LumeraForeground").flatMap(LColor.init(hex:)) { foreground = fg }
    }

    var brush: BrushSettings {
        get { brushByTool[tool] ?? brushByTool[.brush] ?? .defaultPaint }
        set { brushByTool[tool] = newValue }
    }

    func normalizeTabs() {
        if !workspace.trailing.contains(trailingTopTab) { trailingTopTab = workspace.trailing.first ?? .layers }
        let rest = workspace.trailing.filter { $0 != trailingTopTab }
        if !rest.contains(trailingBottomTab) { trailingBottomTab = rest.first ?? trailingTopTab }
        if !workspace.leading.contains(leadingTab) { leadingTab = workspace.leading.first ?? .layers }
    }

    func applyWorkspace(_ w: WorkspaceLayout) {
        workspace = w
        normalizeTabs()
        // QA scenarios stage workspaces; they must never change the user's saved default.
        if QAHarness.scenario == nil { UserDefaults.standard.set(w.name, forKey: "LumeraDefaultWorkspace") }
        switch w.name {
        case WorkspaceLayout.painting.name: tool = .brush
        case WorkspaceLayout.vector.name: tool = .pen
        case WorkspaceLayout.photography.name: tool = .move
        default: break
        }
    }

    /// Brings a panel to the front, showing its dock.
    func reveal(_ p: PanelID) {
        if !workspace.allPanels.contains(p) { workspace.trailing.append(p) }
        if workspace.leading.contains(p) { workspace.showLeading = true; leadingTab = p }
        else {
            workspace.showTrailing = true
            if trailingTopTab != p && trailingBottomTab != p { trailingTopTab = p }
        }
    }

    func toolDidChange(from old: ToolKind) {
        if let g = ToolGroup.all.first(where: { $0.tools.contains(tool) }) { lastInGroup[g.id] = tool }
        if old == .crop, tool != .crop { cropState = nil }
        if tool == .crop, cropState == nil { cropState = CropState(rect: model.canvas.rect) }
        if tool.brushMode != nil && brushByTool[tool] == nil {
            var b = BrushSettings()
            if tool == .clone || tool == .heal { b.hardness = 0.5; b.size = 40 }
            if tool == .smudge || tool == .dodge || tool == .burn || tool == .sponge || tool == .sharpenBrush || tool == .softenBrush { b.size = 60; b.hardness = 0.2 }
            brushByTool[tool] = b
        }
        if tool == .remove, brushByTool[.remove] == nil { var b = BrushSettings(); b.size = 40; b.hardness = 0.7; brushByTool[.remove] = b }
        if tool == .quickSelect, brushByTool[.quickSelect] == nil { var b = BrushSettings(); b.size = 30; brushByTool[.quickSelect] = b }
        if tool == .liquify, brushByTool[.liquify] == nil { var b = BrushSettings(); b.size = 120; b.strength = 0.6; brushByTool[.liquify] = b }
        requestRedraw()
        NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested, userInfo: [.announcement: String(localized: "\(tool.name) tool"), .priority: NSAccessibilityPriorityLevel.low.rawValue])
    }

    func setForeground(_ c: LColor) {
        foreground = c
        colorHistory.removeAll { $0 == c }
        colorHistory.insert(c, at: 0)
        if colorHistory.count > 24 { colorHistory.removeLast() }
        UserDefaults.standard.set(c.hexString, forKey: "LumeraForeground")
    }

    func swapColors() { let f = foreground; foreground = background; background = f }
    func resetColors() { foreground = .black; background = .white }

    // MARK: Feedback

    func showToast(_ text: String, symbol: String = "checkmark.circle", style: Toast.Style = .info) {
        toast = Toast(text: text, symbol: symbol, style: style)
        NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        let id = toast?.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(style == .error ? 6 : 3))
            if self?.toast?.id == id { self?.toast = nil }
        }
    }

    func show(error: any Error, context: String) {
        guard !error.isCancellation else { showToast(String(localized: "\(context) was cancelled."), symbol: "xmark.circle"); return }
        let le = error as? any LocalizedError
        alert = EditorAlert(title: context, message: le?.errorDescription ?? error.localizedDescription, recovery: le?.recoverySuggestion)
        NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested, userInfo: [.announcement: "\(context): \(le?.errorDescription ?? error.localizedDescription)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Runs async work with a cancelable progress HUD.
    func run(_ title: String, detail: String = String(localized: "Processing on this Mac. Nothing is uploaded."), _ work: @escaping @MainActor (LongTask) async throws -> Void) {
        let t = LongTask(title: title, detail: detail)
        longTask = t
        t.task = Task { @MainActor [weak self] in
            do {
                try await work(t)
                if self?.longTask?.id == t.id { self?.longTask = nil }
                self?.showToast(String(localized: "\(title) finished."))
            } catch {
                if self?.longTask?.id == t.id { self?.longTask = nil }
                self?.show(error: error, context: title)
            }
        }
    }

    // MARK: Accessibility summary

    var canvasAccessibilityDescription: String {
        let layer = model.activeLayer?.name ?? String(localized: "no layer")
        let sel = model.selection == nil ? String(localized: "no selection") : String(localized: "active selection")
        return String(localized: "Canvas, \(model.canvas.width) by \(model.canvas.height) pixels, zoom \(Int(zoom * 100)) percent, \(tool.name) tool, current layer \(layer), \(sel).")
    }
}

struct Toast: Identifiable, Equatable {
    enum Style: Equatable { case info, warning, error }
    let id = UUID()
    let text: String
    let symbol: String
    let style: Style
}

struct EditorAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let recovery: String?
}

/// Crop mode state.
struct CropState: Equatable {
    var rect: CGRect
    var angle: Double = 0
    var aspect: Double?
    var deletePixels = false
    var showGrid = true
}

/// Select and Mask workspace state.
@MainActor
@Observable
final class SelectMaskState {
    enum ViewMode: String, CaseIterable, Identifiable { case overlay, onBlack, onWhite, transparent, blackAndWhite, original; var id: String { rawValue }
        var title: String {
            switch self {
            case .overlay: return String(localized: "Overlay")
            case .onBlack: return String(localized: "On Black")
            case .onWhite: return String(localized: "On White")
            case .transparent: return String(localized: "Transparent")
            case .blackAndWhite: return String(localized: "Mask")
            case .original: return String(localized: "Original")
            }
        }
    }
    enum Brush: String, CaseIterable, Identifiable { case refine, add, subtract; var id: String { rawValue }
        var title: String { switch self { case .refine: return String(localized: "Refine Edge"); case .add: return String(localized: "Add"); case .subtract: return String(localized: "Subtract") } }
    }
    var original: RasterImage?
    var working: RasterImage?
    var viewMode: ViewMode = .overlay
    var brush: Brush = .refine
    var brushSize: Double = 40
    var radius: Double = 6
    var smooth: Double = 0
    var feather: Double = 0
    var contrast: Double = 0
    var shiftEdge: Double = 0
    var decontaminate = false
    var decontaminateAmount: Double = 0.7
    var output: Output = .selection
    enum Output: String, CaseIterable, Identifiable { case selection, layerMask, newLayerWithMask; var id: String { rawValue }
        var title: String { switch self { case .selection: return String(localized: "Selection"); case .layerMask: return String(localized: "Layer Mask"); case .newLayerWithMask: return String(localized: "New Layer with Mask") } }
    }
    init(original: RasterImage?) { self.original = original; self.working = original }
}
