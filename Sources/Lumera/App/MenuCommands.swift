import AppKit
import LumeraKit

/// Every document-level menu command, performed on the key editor window's state.
enum MenuCommand: String, CaseIterable {
    // File
    case place, placeLinked, importLayers, importFolder, export, exportForWeb, quickExportPNG, exportArtboards, exportSlices, saveToPhotos
    // Edit
    case cut, copy, paste, pasteInPlace, delete, fill, stroke, freeTransform, flipH, flipV, rotate90
    // Image
    case imageSize, canvasSize, crop, trim, revealAll, rotateCW, rotateCCW, rotate180, flipCanvasH, flipCanvasV
    case autoEnhance, autoWB, autoExposure, autoLevels, autoStraighten, autoCrop, superRes2x, superRes4x, removeBackground, matchColors, profile, softProof, gamutWarning
    // Layer
    case newLayer, newAdjustment, newColorFill, newGradientFill, newText, newShape, newArtboard, duplicate, deleteLayer, group, ungroup
    case bringFront, bringForward, sendBackward, sendBack, mergeDown, mergeVisible, flatten, rasterize, rasterizeFX, convertToShape
    case addMask, maskFromSelection, applyMask, deleteMask, invertMask, clipping, lock, hide, isolate, link, alignLeft, alignCenter, alignRight, alignTop, alignMiddle, alignBottom, distributeH, distributeV, generateImage, generateShape, denoise
    // Select
    case selectAll, deselect, reselect, invert, selectSubject, selectBackground, selectColorRange, selectLayerPixels, feather, expand, contract, smooth, border, selectAndMask, quickMask, saveSelection, removeObject
    // View
    case zoomIn, zoomOut, zoomFit, actualPixels, zoomSelection, zoomLayer, rotateViewLeft, rotateViewRight, resetView, mirrorView
    case rulers, grid, guides, pixelGrid, snapping, smartGuides, margins, compareOriginal, compareSplit, distractionFree, toolRail, leftPanels, rightPanels
    case wsPhotography, wsDesign, wsPainting, wsVector, panelLayers, panelProperties, panelColor, panelAdjust, panelEffects, panelBrushes, panelHistory, panelExport, panelNavigator

    var title: String {
        switch self {
        case .place: return String(localized: "Place…")
        case .placeLinked: return String(localized: "Place Linked…")
        case .importLayers: return String(localized: "Import as Layers…")
        case .importFolder: return String(localized: "Import Folder as Layers…")
        case .export: return String(localized: "Export…")
        case .exportForWeb: return String(localized: "Export for Web…")
        case .quickExportPNG: return String(localized: "Quick Export as PNG…")
        case .exportArtboards: return String(localized: "Export Artboards…")
        case .exportSlices: return String(localized: "Export Slices…")
        case .saveToPhotos: return String(localized: "Save to Photos…")
        case .cut: return String(localized: "Cut")
        case .copy: return String(localized: "Copy")
        case .paste: return String(localized: "Paste")
        case .pasteInPlace: return String(localized: "Paste in Place")
        case .delete: return String(localized: "Delete")
        case .fill: return String(localized: "Fill Selection…")
        case .stroke: return String(localized: "Stroke Selection…")
        case .freeTransform: return String(localized: "Transform")
        case .flipH: return String(localized: "Flip Layer Horizontally")
        case .flipV: return String(localized: "Flip Layer Vertically")
        case .rotate90: return String(localized: "Rotate Layer 90°")
        case .imageSize: return String(localized: "Image Size…")
        case .canvasSize: return String(localized: "Canvas Size…")
        case .crop: return String(localized: "Crop & Straighten")
        case .trim: return String(localized: "Trim Transparent Edges")
        case .revealAll: return String(localized: "Reveal All")
        case .rotateCW: return String(localized: "Rotate Canvas 90° Clockwise")
        case .rotateCCW: return String(localized: "Rotate Canvas 90° Counterclockwise")
        case .rotate180: return String(localized: "Rotate Canvas 180°")
        case .flipCanvasH: return String(localized: "Flip Canvas Horizontally")
        case .flipCanvasV: return String(localized: "Flip Canvas Vertically")
        case .autoEnhance: return String(localized: "Auto Enhance")
        case .autoWB: return String(localized: "Auto White Balance")
        case .autoExposure: return String(localized: "Auto Exposure")
        case .autoLevels: return String(localized: "Auto Levels")
        case .autoStraighten: return String(localized: "Auto Straighten")
        case .autoCrop: return String(localized: "Suggest Crop")
        case .superRes2x: return String(localized: "Super Resolution 2×")
        case .superRes4x: return String(localized: "Super Resolution 4×")
        case .removeBackground: return String(localized: "Remove Background")
        case .matchColors: return String(localized: "Match Colors")
        case .profile: return String(localized: "Color Profile & Bit Depth…")
        case .softProof: return String(localized: "Soft Proof (sRGB)")
        case .gamutWarning: return String(localized: "Gamut Warning")
        case .newLayer: return String(localized: "New Layer")
        case .newAdjustment: return String(localized: "New Adjustment Layer")
        case .newColorFill: return String(localized: "New Color Fill Layer")
        case .newGradientFill: return String(localized: "New Gradient Fill Layer")
        case .newText: return String(localized: "New Text Layer")
        case .newShape: return String(localized: "New Shape")
        case .newArtboard: return String(localized: "New Artboard")
        case .duplicate: return String(localized: "Duplicate")
        case .deleteLayer: return String(localized: "Delete Layer")
        case .group: return String(localized: "Group")
        case .ungroup: return String(localized: "Ungroup")
        case .bringFront: return String(localized: "Bring to Front")
        case .bringForward: return String(localized: "Bring Forward")
        case .sendBackward: return String(localized: "Send Backward")
        case .sendBack: return String(localized: "Send to Back")
        case .mergeDown: return String(localized: "Merge Down")
        case .mergeVisible: return String(localized: "Merge Visible")
        case .flatten: return String(localized: "Flatten Image")
        case .rasterize: return String(localized: "Rasterize")
        case .rasterizeFX: return String(localized: "Rasterize with Effects")
        case .convertToShape: return String(localized: "Convert to Shape")
        case .addMask: return String(localized: "Add Mask")
        case .maskFromSelection: return String(localized: "Add Mask from Selection")
        case .applyMask: return String(localized: "Apply Mask")
        case .deleteMask: return String(localized: "Delete Mask")
        case .invertMask: return String(localized: "Invert Mask")
        case .clipping: return String(localized: "Clipping Mask")
        case .lock: return String(localized: "Lock Layer")
        case .hide: return String(localized: "Hide Layer")
        case .isolate: return String(localized: "Isolate Layer")
        case .link: return String(localized: "Link Layers")
        case .alignLeft: return String(localized: "Align Left Edges")
        case .alignCenter: return String(localized: "Align Horizontal Centers")
        case .alignRight: return String(localized: "Align Right Edges")
        case .alignTop: return String(localized: "Align Top Edges")
        case .alignMiddle: return String(localized: "Align Vertical Centers")
        case .alignBottom: return String(localized: "Align Bottom Edges")
        case .distributeH: return String(localized: "Distribute Horizontally")
        case .distributeV: return String(localized: "Distribute Vertically")
        case .generateImage: return String(localized: "Generate Image…")
        case .generateShape: return String(localized: "Generate Shape…")
        case .denoise: return String(localized: "Denoise")
        case .selectAll: return String(localized: "Select All")
        case .deselect: return String(localized: "Deselect")
        case .reselect: return String(localized: "Reselect")
        case .invert: return String(localized: "Invert Selection")
        case .selectSubject: return String(localized: "Select Subject")
        case .selectBackground: return String(localized: "Select Background")
        case .selectColorRange: return String(localized: "Select Color Range")
        case .selectLayerPixels: return String(localized: "Select Layer Pixels")
        case .feather: return String(localized: "Feather…")
        case .expand: return String(localized: "Expand…")
        case .contract: return String(localized: "Contract…")
        case .smooth: return String(localized: "Smooth…")
        case .border: return String(localized: "Border…")
        case .selectAndMask: return String(localized: "Select and Mask…")
        case .quickMask: return String(localized: "Quick Mask")
        case .saveSelection: return String(localized: "Saved Selections…")
        case .removeObject: return String(localized: "Remove Selected Object")
        case .zoomIn: return String(localized: "Zoom In")
        case .zoomOut: return String(localized: "Zoom Out")
        case .zoomFit: return String(localized: "Zoom to Fit")
        case .actualPixels: return String(localized: "Actual Pixels")
        case .zoomSelection: return String(localized: "Zoom to Selection")
        case .zoomLayer: return String(localized: "Zoom to Layer")
        case .rotateViewLeft: return String(localized: "Rotate View Left")
        case .rotateViewRight: return String(localized: "Rotate View Right")
        case .resetView: return String(localized: "Reset View Rotation")
        case .mirrorView: return String(localized: "Mirror View")
        case .rulers: return String(localized: "Rulers")
        case .grid: return String(localized: "Grid")
        case .guides: return String(localized: "Guides")
        case .pixelGrid: return String(localized: "Pixel Grid")
        case .snapping: return String(localized: "Snapping")
        case .smartGuides: return String(localized: "Smart Guides")
        case .margins: return String(localized: "Margins & Bleed")
        case .compareOriginal: return String(localized: "Show Original")
        case .compareSplit: return String(localized: "Split Comparison")
        case .distractionFree: return String(localized: "Hide Interface")
        case .toolRail: return String(localized: "Tool Rail")
        case .leftPanels: return String(localized: "Left Panels")
        case .rightPanels: return String(localized: "Right Panels")
        case .wsPhotography: return WorkspaceLayout.photography.name
        case .wsDesign: return WorkspaceLayout.design.name
        case .wsPainting: return WorkspaceLayout.painting.name
        case .wsVector: return WorkspaceLayout.vector.name
        case .panelLayers: return PanelID.layers.title
        case .panelProperties: return PanelID.properties.title
        case .panelColor: return PanelID.color.title
        case .panelAdjust: return PanelID.adjustments.title
        case .panelEffects: return PanelID.effects.title
        case .panelBrushes: return PanelID.brushes.title
        case .panelHistory: return PanelID.history.title
        case .panelExport: return PanelID.export.title
        case .panelNavigator: return PanelID.navigator.title
        }
    }

    /// (key, modifiers) — standard macOS conventions.
    var shortcut: (String, NSEvent.ModifierFlags)? {
        switch self {
        case .export: return ("e", [.command, .option])
        case .quickExportPNG: return ("e", [.command, .shift, .option])
        case .place: return ("p", [.command, .shift])
        case .cut: return ("x", .command)
        case .copy: return ("c", .command)
        case .paste: return ("v", .command)
        case .pasteInPlace: return ("v", [.command, .shift])
        case .fill: return ("\u{8}", .shift)
        case .freeTransform: return ("t", .command)
        case .imageSize: return ("i", [.command, .option])
        case .canvasSize: return ("c", [.command, .option])
        case .autoEnhance: return ("e", [.command, .shift])
        case .newLayer: return ("n", [.command, .shift])
        case .duplicate: return ("j", .command)
        case .group: return ("g", .command)
        case .ungroup: return ("g", [.command, .shift])
        case .bringFront: return ("]", [.command, .shift])
        case .bringForward: return ("]", .command)
        case .sendBackward: return ("[", .command)
        case .sendBack: return ("[", [.command, .shift])
        case .mergeDown: return ("m", [.command, .shift])
        case .clipping: return ("g", [.command, .option])
        case .lock: return ("/", .command)
        case .hide: return (",", .command)
        case .selectAll: return ("a", .command)
        case .deselect: return ("d", .command)
        case .reselect: return ("d", [.command, .shift])
        case .invert: return ("i", [.command, .shift])
        case .feather: return ("f", [.command, .option])
        case .selectAndMask: return ("r", [.command, .option])
        case .zoomIn: return ("=", .command)
        case .zoomOut: return ("-", .command)
        case .zoomFit: return ("0", .command)
        case .actualPixels: return ("1", .command)
        case .rulers: return ("r", .command)
        case .grid: return ("'", .command)
        case .guides: return (";", .command)
        case .snapping: return (";", [.command, .shift])
        case .compareOriginal: return ("y", [.command, .option])
        case .distractionFree: return ("\t", [])
        case .panelLayers: return ("1", [.command, .option])
        case .panelProperties: return ("2", [.command, .option])
        case .panelColor: return ("3", [.command, .option])
        case .panelAdjust: return ("4", [.command, .option])
        case .panelEffects: return ("5", [.command, .option])
        case .panelBrushes: return ("6", [.command, .option])
        case .panelHistory: return ("7", [.command, .option])
        case .panelExport: return ("8", [.command, .option])
        case .panelNavigator: return ("9", [.command, .option])
        default: return nil
        }
    }

    @MainActor func isEnabled(_ s: EditorState) -> Bool {
        let m = s.model
        switch self {
        case .deselect, .invert, .feather, .expand, .contract, .smooth, .border, .fill, .stroke, .removeObject: return m.selection != nil
        case .reselect: return EditorCommands.reselectBuffer[ObjectIdentifier(m)] != nil
        case .duplicate, .deleteLayer, .group, .bringFront, .bringForward, .sendBackward, .sendBack, .rasterize, .rasterizeFX, .addMask, .clipping, .lock, .hide, .isolate,
             .flipH, .flipV, .rotate90, .copy, .cut, .selectLayerPixels, .zoomLayer, .removeBackground, .denoise:
            return m.activeLayerID != nil
        case .ungroup: return m.activeLayer?.isContainer ?? false
        case .mergeDown: return m.activeLayerID.map { id in (m.siblings(of: id).firstIndex(of: id) ?? 0) > 0 } ?? false
        case .applyMask, .deleteMask, .invertMask: return m.activeLayer?.mask != nil
        case .maskFromSelection, .zoomSelection: return m.selection != nil && m.activeLayerID != nil || (self == .zoomSelection && m.selection != nil)
        case .convertToShape: if case .text? = m.activeLayer?.content { return true }; return false
        case .link, .matchColors, .alignLeft, .alignCenter, .alignRight, .alignTop, .alignMiddle, .alignBottom: return m.orderedSelection.count >= (self == .link || self == .matchColors ? 2 : 1)
        case .distributeH, .distributeV: return m.orderedSelection.count >= 3
        case .exportSlices: return !m.canvas.slices.isEmpty
        case .exportArtboards: return m.rootLayers.contains { m.layer($0)?.isArtboard ?? false }
        default: return true
        }
    }

    @MainActor func isChecked(_ s: EditorState) -> Bool? {
        switch self {
        case .rulers: return s.showRulers
        case .grid: return s.showGrid
        case .guides: return s.showGuides
        case .pixelGrid: return s.showPixelGrid
        case .snapping: return s.snapping
        case .smartGuides: return s.smartGuides
        case .margins: return s.showMargins
        case .compareOriginal: return s.compareMode == .before
        case .compareSplit: return s.compareMode == .split
        case .mirrorView: return s.mirrored
        case .quickMask: return s.quickMask
        case .softProof: return s.softProof != nil
        case .gamutWarning: return s.gamutWarning
        case .distractionFree: return s.distractionFree
        case .toolRail: return s.workspace.showToolRail
        case .leftPanels: return s.workspace.showLeading
        case .rightPanels: return s.workspace.showTrailing
        case .isolate: return s.isolatedLayer != nil
        case .clipping: return s.model.activeLayer?.isClippingMask
        case .lock: return s.model.activeLayer?.isLocked
        case .hide: return s.model.activeLayer.map { !$0.isVisible }
        case .wsPhotography, .wsDesign, .wsPainting, .wsVector: return s.workspace.name == title
        default: return nil
        }
    }

    @MainActor func perform(_ s: EditorState) {
        let m = s.model
        let sel = m.orderedSelection
        let active = m.activeLayerID
        switch self {
        case .place: AppActions.placeFile(s, link: false)
        case .placeLinked: AppActions.placeFile(s, link: true)
        case .importLayers: AppActions.importLayers(s)
        case .importFolder: AppActions.importFolder(s)
        case .export: s.sheet = .export
        case .exportForWeb: if let p = ExportPreset.builtIn.first { EditorCommands.quickExport(s, preset: p) }
        case .quickExportPNG: var p = ExportPreset(name: "PNG", options: ExportOptions()); p.options.format = .png; EditorCommands.quickExport(s, preset: p)
        case .exportArtboards: var o = ExportOptions(); o.scope = .artboards; EditorCommands.quickExport(s, preset: ExportPreset(name: title, options: o))
        case .exportSlices: var o = ExportOptions(); o.scope = .slices; EditorCommands.quickExport(s, preset: ExportPreset(name: title, options: o))
        case .saveToPhotos: AppActions.saveToPhotos(s)
        case .cut: EditorCommands.copy(s, cut: true)
        case .copy: EditorCommands.copy(s)
        case .paste: EditorCommands.paste(s)
        case .pasteInPlace: EditorCommands.paste(s, inPlace: true)
        case .delete: if m.selection != nil, let a = active { m.clearSelection(a) } else { m.removeLayers(sel) }
        case .fill: s.sheet = .fillSelection
        case .stroke: s.sheet = .strokeSelection
        case .freeTransform: s.tool = .move; s.transformHandles = true
        case .flipH: m.transformLayers(sel, CGAffineTransform(scaleX: -1, y: 1), name: title)
        case .flipV: m.transformLayers(sel, CGAffineTransform(scaleX: 1, y: -1), name: title)
        case .rotate90: m.transformLayers(sel, CGAffineTransform(rotationAngle: .pi / 2), name: title)
        case .imageSize: s.sheet = .imageSize
        case .canvasSize: s.sheet = .canvasSize
        case .crop: s.tool = .crop
        case .trim: do { try m.trimTransparent(); s.zoomToFitHandler() } catch { s.show(error: error, context: title) }
        case .revealAll: do { try m.revealAll(); s.zoomToFitHandler() } catch { s.show(error: error, context: title) }
        case .rotateCW: m.rotateCanvas(.clockwise); s.zoomToFitHandler()
        case .rotateCCW: m.rotateCanvas(.counterclockwise); s.zoomToFitHandler()
        case .rotate180: m.rotateCanvas(.halfTurn)
        case .flipCanvasH: m.rotateCanvas(.flipHorizontal)
        case .flipCanvasV: m.rotateCanvas(.flipVertical)
        case .autoEnhance: EditorCommands.autoEnhance(s)
        case .autoWB: EditorCommands.autoCorrect(s, .whiteBalance)
        case .autoExposure: EditorCommands.autoCorrect(s, .exposure)
        case .autoLevels: EditorCommands.autoCorrect(s, .levels)
        case .denoise: EditorCommands.autoCorrect(s, .denoise)
        case .autoStraighten: EditorCommands.autoStraighten(s)
        case .autoCrop: EditorCommands.autoCrop(s)
        case .superRes2x: EditorCommands.superResolution(s, factor: 2)
        case .superRes4x: EditorCommands.superResolution(s, factor: 4)
        case .removeBackground: EditorCommands.removeBackground(s)
        case .matchColors: EditorCommands.matchColors(s)
        case .profile: s.sheet = .assignProfile
        case .softProof: s.softProof = s.softProof == nil ? .sRGB : nil
        case .gamutWarning: s.gamutWarning.toggle(); if s.softProof == nil { s.softProof = .sRGB }
        case .newLayer: EditorCommands.newLayer(s)
        case .newAdjustment: s.reveal(.adjustments)
        case .newColorFill: EditorCommands.newFillLayer(s, gradient: false)
        case .newGradientFill: EditorCommands.newFillLayer(s, gradient: true)
        case .newText: s.tool = .text
        case .newShape: s.tool = .shape
        case .newArtboard: s.tool = .artboard
        case .duplicate: m.duplicateLayers(sel)
        case .deleteLayer: m.removeLayers(sel)
        case .group: _ = m.groupLayers(sel)
        case .ungroup: if let a = active { m.ungroup(a) }
        case .bringFront: m.arrange(sel, .bringToFront)
        case .bringForward: m.arrange(sel, .bringForward)
        case .sendBackward: m.arrange(sel, .sendBackward)
        case .sendBack: m.arrange(sel, .sendToBack)
        case .mergeDown: if let a = active { m.mergeDown(a) }
        case .mergeVisible: m.mergeVisible()
        case .flatten: m.flatten()
        case .rasterize: if let a = active { m.rasterize(a) }
        case .rasterizeFX: if let a = active { m.rasterize(a, bake: true) }
        case .convertToShape: if let a = active { m.convertToVector(a) }
        case .addMask: if let a = active { m.addMask(a, fromSelection: false) }
        case .maskFromSelection: if let a = active { m.addMask(a, fromSelection: true) }
        case .applyMask: if let a = active { m.applyMask(a) }
        case .deleteMask: if let a = active { m.deleteMask(a) }
        case .invertMask: if let a = active { m.perform(title) { m.updateLayer(a) { $0.mask?.isInverted.toggle() } } }
        case .clipping: m.toggleClipping(sel)
        case .lock: m.setLocked(!(m.activeLayer?.isLocked ?? false), for: sel)
        case .hide: m.setVisibility(!(m.activeLayer?.isVisible ?? true), for: sel)
        case .isolate: s.isolatedLayer = s.isolatedLayer == nil ? active : nil
        case .link: m.link(sel)
        case .alignLeft: m.align(sel, .left)
        case .alignCenter: m.align(sel, .hCenter)
        case .alignRight: m.align(sel, .right)
        case .alignTop: m.align(sel, .top)
        case .alignMiddle: m.align(sel, .vCenter)
        case .alignBottom: m.align(sel, .bottom)
        case .distributeH: m.distribute(sel, .horizontalCenters)
        case .distributeV: m.distribute(sel, .verticalCenters)
        case .generateImage: s.sheet = .imagePlayground
        case .generateShape: s.sheet = .generateShape
        case .selectAll: EditorCommands.selectAll(s)
        case .deselect: EditorCommands.deselect(s)
        case .reselect: EditorCommands.reselect(s)
        case .invert: EditorCommands.invertSelection(s)
        case .selectSubject: EditorCommands.selectSubject(s, background: false)
        case .selectBackground: EditorCommands.selectSubject(s, background: true)
        case .selectColorRange: s.tool = .colorSelect
        case .selectLayerPixels: if let a = active { m.selectFromLayer(a) }
        case .feather: s.sheet = .modifySelection(.feather)
        case .expand: s.sheet = .modifySelection(.expand)
        case .contract: s.sheet = .modifySelection(.contract)
        case .smooth: s.sheet = .modifySelection(.smooth)
        case .border: s.sheet = .modifySelection(.border)
        case .selectAndMask: EditorCommands.beginSelectAndMask(s)
        case .quickMask: s.quickMask.toggle(); s.requestRedraw()
        case .saveSelection: s.sheet = .saveSelection
        case .removeObject: EditorCommands.contentAwareFill(s)
        case .zoomIn: s.zoom = min(64, s.zoom * 1.5)
        case .zoomOut: s.zoom = max(0.01, s.zoom / 1.5)
        case .zoomFit: s.zoomToFitHandler()
        case .actualPixels: s.zoom = 1; s.pan = .zero
        case .zoomSelection: if let sel = m.selection { s.zoomToRectHandler(SelectionEngine.bounds(sel).cgRect) }
        case .zoomLayer: if let a = active { s.zoomToRectHandler(m.layerBounds(a)) }
        case .rotateViewLeft: s.viewRotation -= 15
        case .rotateViewRight: s.viewRotation += 15
        case .resetView: s.viewRotation = 0; s.mirrored = false
        case .mirrorView: s.mirrored.toggle()
        case .rulers: s.showRulers.toggle()
        case .grid: s.showGrid.toggle()
        case .guides: s.showGuides.toggle()
        case .pixelGrid: s.showPixelGrid.toggle()
        case .snapping: s.snapping.toggle()
        case .smartGuides: s.smartGuides.toggle()
        case .margins: s.showMargins.toggle()
        case .compareOriginal: s.compareMode = s.compareMode == .before ? .off : .before
        case .compareSplit: s.compareMode = s.compareMode == .split ? .off : .split
        case .distractionFree: s.distractionFree.toggle()
        case .toolRail: s.workspace.showToolRail.toggle()
        case .leftPanels: s.workspace.showLeading.toggle()
        case .rightPanels: s.workspace.showTrailing.toggle()
        case .wsPhotography: s.applyWorkspace(.photography)
        case .wsDesign: s.applyWorkspace(.design)
        case .wsPainting: s.applyWorkspace(.painting)
        case .wsVector: s.applyWorkspace(.vector)
        case .panelLayers: s.reveal(.layers)
        case .panelProperties: s.reveal(.properties)
        case .panelColor: s.reveal(.color)
        case .panelAdjust: s.reveal(.adjustments)
        case .panelEffects: s.reveal(.effects)
        case .panelBrushes: s.reveal(.brushes)
        case .panelHistory: s.reveal(.history)
        case .panelExport: s.reveal(.export)
        case .panelNavigator: s.reveal(.navigator)
        }
        s.requestRedraw()
    }
}
