import Foundation
import LumeraKit

/// Every canvas tool. Grouped for the tool rail; each has a keyboard shortcut.
enum ToolKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case move, artboard, slice
    case marqueeRect, marqueeEllipse, marqueeRow, marqueeColumn
    case lasso, polygonLasso, magneticLasso
    case magicWand, quickSelect, colorSelect
    case crop
    case eyedropper
    case brush, pencil, pixel, eraser
    case fill, gradient, colorReplace
    case smudge, clone, heal, remove, redEye
    case dodge, burn, sponge, sharpenBrush, softenBrush
    case liquify, warp
    case shape, pen, freeformPen, nodeEdit
    case text
    case hand, zoom

    var id: String { rawValue }

    var name: String {
        switch self {
        case .move: return String(localized: "Arrange")
        case .artboard: return String(localized: "Artboard")
        case .slice: return String(localized: "Slice")
        case .marqueeRect: return String(localized: "Rectangular Selection")
        case .marqueeEllipse: return String(localized: "Elliptical Selection")
        case .marqueeRow: return String(localized: "Single Row Selection")
        case .marqueeColumn: return String(localized: "Single Column Selection")
        case .lasso: return String(localized: "Freehand Selection")
        case .polygonLasso: return String(localized: "Polygonal Selection")
        case .magneticLasso: return String(localized: "Edge-Aware Selection")
        case .magicWand: return String(localized: "Similar Color Selection")
        case .quickSelect: return String(localized: "Quick Selection")
        case .colorSelect: return String(localized: "Color Range Selection")
        case .crop: return String(localized: "Crop & Straighten")
        case .eyedropper: return String(localized: "Color Picker")
        case .brush: return String(localized: "Paint")
        case .pencil: return String(localized: "Pencil")
        case .pixel: return String(localized: "Pixel")
        case .eraser: return String(localized: "Erase")
        case .fill: return String(localized: "Fill")
        case .gradient: return String(localized: "Gradient")
        case .colorReplace: return String(localized: "Color Replace")
        case .smudge: return String(localized: "Smudge")
        case .clone: return String(localized: "Clone")
        case .heal: return String(localized: "Repair")
        case .remove: return String(localized: "Remove Object")
        case .redEye: return String(localized: "Red Eye")
        case .dodge: return String(localized: "Lighten")
        case .burn: return String(localized: "Darken")
        case .sponge: return String(localized: "Saturation")
        case .sharpenBrush: return String(localized: "Sharpen Brush")
        case .softenBrush: return String(localized: "Soften Brush")
        case .liquify: return String(localized: "Liquify")
        case .warp: return String(localized: "Mesh Warp")
        case .shape: return String(localized: "Shape")
        case .pen: return String(localized: "Pen")
        case .freeformPen: return String(localized: "Freeform Pen")
        case .nodeEdit: return String(localized: "Edit Points")
        case .text: return String(localized: "Type")
        case .hand: return String(localized: "Pan")
        case .zoom: return String(localized: "Zoom")
        }
    }

    var symbol: String {
        switch self {
        case .move: return "cursorarrow.and.square.on.square.dashed"
        case .artboard: return "rectangle.on.rectangle"
        case .slice: return "square.split.diagonal"
        case .marqueeRect: return "rectangle.dashed"
        case .marqueeEllipse: return "circle.dashed"
        case .marqueeRow: return "arrow.left.and.right"
        case .marqueeColumn: return "arrow.up.and.down"
        case .lasso: return "lasso"
        case .polygonLasso: return "skew"
        case .magneticLasso: return "lasso.badge.sparkles"
        case .magicWand: return "wand.and.rays"
        case .quickSelect: return "paintbrush.pointed"
        case .colorSelect: return "eyedropper.halffull"
        case .crop: return "crop"
        case .eyedropper: return "eyedropper"
        case .brush: return "paintbrush"
        case .pencil: return "pencil"
        case .pixel: return "square.grid.3x3.square"
        case .eraser: return "eraser"
        case .fill: return "drop.fill"
        case .gradient: return "square.fill.and.line.vertical.and.square"
        case .colorReplace: return "paintpalette"
        case .smudge: return "hand.point.up"
        case .clone: return "square.on.square"
        case .heal: return "bandage"
        case .remove: return "wand.and.stars.inverse"
        case .redEye: return "eye"
        case .dodge: return "sun.max"
        case .burn: return "flame"
        case .sponge: return "drop.halffull"
        case .sharpenBrush: return "triangle"
        case .softenBrush: return "drop"
        case .liquify: return "tornado"
        case .warp: return "grid"
        case .shape: return "square.on.circle"
        case .pen: return "pencil.tip.crop.circle"
        case .freeformPen: return "scribble"
        case .nodeEdit: return "point.topleft.down.to.point.bottomright.curvepath"
        case .text: return "textformat"
        case .hand: return "hand.raised"
        case .zoom: return "plus.magnifyingglass"
        }
    }

    /// Single-key shortcut (standard creative-app conventions, not specific to any one app).
    var shortcut: Character? {
        switch self {
        case .move: return "v"
        case .marqueeRect: return "m"
        case .lasso: return "l"
        case .magicWand: return "w"
        case .crop: return "c"
        case .eyedropper: return "i"
        case .brush: return "b"
        case .eraser: return "e"
        case .fill: return "g"
        case .clone: return "s"
        case .heal: return "j"
        case .dodge: return "o"
        case .pen: return "p"
        case .text: return "t"
        case .shape: return "u"
        case .zoom: return "z"
        case .hand: return "h"
        case .nodeEdit: return "a"
        case .liquify: return "r"
        default: return nil
        }
    }

    var isBrushLike: Bool {
        [.brush, .pencil, .pixel, .eraser, .smudge, .clone, .heal, .remove, .dodge, .burn, .sponge, .sharpenBrush, .softenBrush, .colorReplace, .quickSelect, .liquify].contains(self)
    }

    var isSelection: Bool {
        [.marqueeRect, .marqueeEllipse, .marqueeRow, .marqueeColumn, .lasso, .polygonLasso, .magneticLasso, .magicWand, .quickSelect, .colorSelect].contains(self)
    }

    var brushMode: BrushMode? {
        switch self {
        case .brush: return .paint
        case .pencil: return .pencil
        case .pixel: return .pixel
        case .eraser: return .eraser
        case .smudge: return .smudge
        case .clone: return .clone
        case .heal: return .heal
        case .dodge: return .dodge
        case .burn: return .burn
        case .sponge: return .saturate
        case .sharpenBrush: return .sharpen
        case .softenBrush: return .soften
        case .colorReplace: return .colorReplace
        default: return nil
        }
    }

    var helpText: String {
        switch self {
        case .move: return String(localized: "Select, move and transform layers. Drag handles to scale; drag outside to rotate; ⌘-drag a corner for perspective.")
        case .crop: return String(localized: "Drag to crop. Use the angle control or ⌘-drag along the horizon to straighten.")
        case .clone, .heal: return String(localized: "⌥-click to set the source, then paint.")
        case .remove: return String(localized: "Paint over an object to remove it with content-aware fill.")
        case .pen: return String(localized: "Click for corners, drag for curves. Click the first point to close; press Return to finish.")
        case .nodeEdit: return String(localized: "Drag points and handles. ⌥-click a segment to add a point; press Delete to remove one.")
        case .text: return String(localized: "Click for point text, drag for a text box. Click text on a path or circle to edit.")
        default: return name
        }
    }
}

/// Tool groups shown in the rail (each group shows its most recently used member).
struct ToolGroup: Identifiable, Hashable {
    let id: String
    let tools: [ToolKind]

    static let all: [ToolGroup] = [
        ToolGroup(id: "arrange", tools: [.move, .artboard, .slice]),
        ToolGroup(id: "marquee", tools: [.marqueeRect, .marqueeEllipse, .marqueeRow, .marqueeColumn]),
        ToolGroup(id: "lasso", tools: [.lasso, .polygonLasso, .magneticLasso]),
        ToolGroup(id: "smartSelect", tools: [.quickSelect, .magicWand, .colorSelect]),
        ToolGroup(id: "crop", tools: [.crop]),
        ToolGroup(id: "eyedropper", tools: [.eyedropper]),
        ToolGroup(id: "paint", tools: [.brush, .pencil, .pixel]),
        ToolGroup(id: "erase", tools: [.eraser]),
        ToolGroup(id: "fill", tools: [.fill, .gradient, .colorReplace]),
        ToolGroup(id: "retouch", tools: [.heal, .remove, .clone, .redEye]),
        ToolGroup(id: "tone", tools: [.dodge, .burn, .sponge, .sharpenBrush, .softenBrush, .smudge]),
        ToolGroup(id: "reshape", tools: [.liquify, .warp]),
        ToolGroup(id: "shape", tools: [.shape]),
        ToolGroup(id: "pen", tools: [.pen, .freeformPen, .nodeEdit]),
        ToolGroup(id: "text", tools: [.text]),
        ToolGroup(id: "navigate", tools: [.hand, .zoom]),
    ]
}
