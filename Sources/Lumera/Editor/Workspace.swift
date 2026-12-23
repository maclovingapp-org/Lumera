import Foundation
import SwiftUI

/// Inspector panels that can be arranged on either side of the canvas.
enum PanelID: String, CaseIterable, Identifiable, Codable, Sendable {
    case layers, properties, color, adjustments, effects, brushes, history, export, navigator
    var id: String { rawValue }
    var title: String {
        switch self {
        case .layers: return String(localized: "Layers")
        case .properties: return String(localized: "Properties")
        case .color: return String(localized: "Color")
        case .adjustments: return String(localized: "Adjust")
        case .effects: return String(localized: "Effects")
        case .brushes: return String(localized: "Brushes")
        case .history: return String(localized: "History")
        case .export: return String(localized: "Export")
        case .navigator: return String(localized: "Navigator")
        }
    }
    var symbol: String {
        switch self {
        case .layers: return "square.3.layers.3d"
        case .properties: return "slider.horizontal.below.square.filled.and.square"
        case .color: return "paintpalette"
        case .adjustments: return "camera.filters"
        case .effects: return "sparkles"
        case .brushes: return "paintbrush.pointed"
        case .history: return "clock.arrow.circlepath"
        case .export: return "square.and.arrow.up"
        case .navigator: return "map"
        }
    }
    var shortcut: KeyEquivalent? {
        switch self {
        case .layers: return "1"
        case .properties: return "2"
        case .color: return "3"
        case .adjustments: return "4"
        case .effects: return "5"
        case .brushes: return "6"
        case .history: return "7"
        case .export: return "8"
        case .navigator: return "9"
        }
    }
}

/// Arrangement of panels: two docks, each a list of tab groups shown as a vertical stack.
struct WorkspaceLayout: Codable, Hashable, Sendable {
    var name: String
    var leading: [PanelID]
    var trailing: [PanelID]
    var leadingWidth: CGFloat = LM.Size.panelDefault
    var trailingWidth: CGFloat = LM.Size.panelDefault
    var showToolRail = true
    var showLeading = true
    var showTrailing = true
    /// Which panel is frontmost in each dock's upper and lower slots.
    var trailingSplit = true
    var tools: [ToolKind]? = nil

    static let photography = WorkspaceLayout(name: String(localized: "Photography"), leading: [], trailing: [.adjustments, .layers, .properties, .history, .effects, .color, .export])
    static let design = WorkspaceLayout(name: String(localized: "Design"), leading: [.layers, .navigator], trailing: [.properties, .effects, .color, .export, .history, .adjustments])
    static let painting = WorkspaceLayout(name: String(localized: "Painting"), leading: [.brushes], trailing: [.color, .layers, .history, .properties, .adjustments, .effects])
    static let vector = WorkspaceLayout(name: String(localized: "Vector"), leading: [.layers], trailing: [.properties, .color, .effects, .history, .export])
    static let presets: [WorkspaceLayout] = [photography, design, painting, vector]

    var allPanels: [PanelID] { leading + trailing }

    mutating func move(_ p: PanelID, toLeading: Bool) {
        leading.removeAll { $0 == p }; trailing.removeAll { $0 == p }
        if toLeading { leading.insert(p, at: 0) } else { trailing.insert(p, at: 0) }
    }

    mutating func toggle(_ p: PanelID) {
        if allPanels.contains(p) { leading.removeAll { $0 == p }; trailing.removeAll { $0 == p } }
        else { trailing.append(p) }
    }

    mutating func moveWithin(_ p: PanelID, offset: Int) {
        if let i = leading.firstIndex(of: p) { let j = min(max(0, i + offset), leading.count - 1); leading.remove(at: i); leading.insert(p, at: j) }
        if let i = trailing.firstIndex(of: p) { let j = min(max(0, i + offset), trailing.count - 1); trailing.remove(at: i); trailing.insert(p, at: j) }
    }
}

/// Persists the custom workspace.
enum WorkspaceStore {
    static let key = "LumeraCustomWorkspace"
    static func loadCustom() -> WorkspaceLayout? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WorkspaceLayout.self, from: d)
    }
    static func saveCustom(_ w: WorkspaceLayout) {
        var c = w; c.name = String(localized: "Custom")
        if let d = try? JSONEncoder().encode(c) { UserDefaults.standard.set(d, forKey: key) }
    }
}
