import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LumeraKit

/// Layer list with hierarchy, thumbnails, drag-and-drop reordering and layer commands.
struct LayersPanel: View {
    @Bindable var state: EditorState
    @State private var thumbs = ThumbnailCache()
    @State private var renaming: LayerID?
    @State private var renameText = ""
    @State private var kindFilter: String = "all"
    @State private var dropTarget: (id: LayerID, position: DropPosition)?
    @State private var lastClicked: LayerID?
    var model: DocumentModel { state.model }

    enum DropPosition: Equatable { case above, below, inside }

    var rows: [(layer: Layer, depth: Int)] {
        let all = model.displayList()
        let q = state.layerFilter.trimmingCharacters(in: .whitespaces).lowercased()
        return all.filter { row in
            (q.isEmpty || row.layer.name.lowercased().contains(q)) &&
            (kindFilter == "all" || kindName(row.layer) == kindFilter || (kindFilter == "visible" && row.layer.isVisible) || (kindFilter == "tagged" && row.layer.colorTag != .none))
        }
    }

    func kindName(_ l: Layer) -> String {
        switch l.content {
        case .raster, .raw, .placed, .video: return "pixel"
        case .vector: return "shape"
        case .text: return "text"
        case .adjustment, .fill: return "adjustment"
        case .group, .artboard: return "group"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            LayerPropertiesHeader(state: state).padding(8)
            HStack(spacing: 6) {
                TextField("Search Layers", text: $state.layerFilter)
                    .textFieldStyle(.roundedBorder).controlSize(.small)
                    .accessibilityIdentifier("layerSearch")
                Picker("Filter", selection: $kindFilter) {
                    Text("All").tag("all"); Text("Pixel").tag("pixel"); Text("Shapes").tag("shape"); Text("Text").tag("text")
                    Text("Adjustments").tag("adjustment"); Text("Groups").tag("group"); Divider(); Text("Visible").tag("visible"); Text("Color Tagged").tag("tagged")
                }
                .labelsHidden().controlSize(.small).fixedSize()
                .accessibilityLabel(Text("Filter layers"))
            }
            .padding(.horizontal, 8).padding(.bottom, 6)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows, id: \.layer.id) { row in
                            LayerRow(state: state, layer: row.layer, depth: row.depth, thumb: thumbs.image(for: row.layer.id),
                                     isSelected: model.selectedLayerIDs.contains(row.layer.id), isActive: model.activeLayerID == row.layer.id,
                                     renaming: $renaming, renameText: $renameText, dropIndicator: dropTarget?.id == row.layer.id ? dropTarget?.position : nil)
                                .id(row.layer.id)
                                .onTapGesture(count: 2) { renaming = row.layer.id; renameText = row.layer.name }
                                .simultaneousGesture(TapGesture().modifiers(.command).onEnded { model.toggleSelection(row.layer.id); lastClicked = row.layer.id })
                                .simultaneousGesture(TapGesture().modifiers(.shift).onEnded { rangeSelect(to: row.layer.id) })
                                .onTapGesture { if !NSEvent.modifierFlags.contains(.command) && !NSEvent.modifierFlags.contains(.shift) { model.select([row.layer.id]); lastClicked = row.layer.id } }
                                .onDrag { NSItemProvider(object: dragPayload(row.layer.id) as NSString) }
                                .onDrop(of: [.text], delegate: LayerDropDelegate(panel: self, target: row.layer, dropTarget: $dropTarget))
                                .contextMenu { LayerContextMenu(state: state, layerID: row.layer.id) }
                        }
                        if rows.isEmpty {
                            Text(model.layerCount == 0 ? "No layers yet. Add one with the + button." : "No layers match the filter.")
                                .font(.callout).foregroundStyle(.secondary).padding(20)
                        }
                    }
                }
                .onChange(of: model.activeLayerID) { _, id in if let id { withAnimation { proxy.scrollTo(id) } } }
            }
            .accessibilityIdentifier("layersList")
            Divider()
            LayersFooter(state: state).padding(6)
        }
        .onAppear { thumbs.refresh(model, ids: rows.map(\.layer.id)) }
        .onReceive(NotificationCenter.default.publisher(for: .lumeraRenameLayer)) { n in
            if let id = n.object as? UUID, let l = model.layer(id) { renaming = id; renameText = l.name }
        }
        .onChange(of: model.renderRevision) { _, _ in thumbs.refresh(model, ids: rows.map(\.layer.id)) }
        .onChange(of: model.structureRevision) { _, _ in thumbs.refresh(model, ids: rows.map(\.layer.id)) }
    }

    func dragPayload(_ id: LayerID) -> String {
        let ids = model.selectedLayerIDs.contains(id) ? model.orderedSelection : [id]
        return "lumera-layers:" + ids.map(\.uuidString).joined(separator: ",")
    }

    func rangeSelect(to id: LayerID) {
        let ids = rows.map(\.layer.id)
        guard let a = lastClicked.flatMap({ ids.firstIndex(of: $0) }), let b = ids.firstIndex(of: id) else { model.select([id]); return }
        model.select(Set(ids[min(a, b)...max(a, b)]), active: id)
    }

    /// Performs a drop: moves layers above/below/inside the target.
    func performDrop(_ ids: [LayerID], target: Layer, position: DropPosition) {
        let moving = ids.filter { $0 != target.id && !model.isDescendant(target.id, of: $0) }
        guard !moving.isEmpty else { return }
        if position == .inside && target.isContainer {
            model.moveLayers(moving, to: target.id, index: target.children.count)
            return
        }
        let parent = model.parent(of: target.id)
        let kids = model.childIDs(of: parent)
        guard let idx = kids.firstIndex(of: target.id) else { return }
        // The list is displayed top-first; children arrays are bottom-first.
        model.moveLayers(moving, to: parent, index: position == .above ? idx + 1 : idx)
    }
}

struct LayerDropDelegate: DropDelegate {
    let panel: LayersPanel
    let target: Layer
    @Binding var dropTarget: (id: LayerID, position: LayersPanel.DropPosition)?

    func position(_ info: DropInfo) -> LayersPanel.DropPosition {
        let y = info.location.y
        if target.isContainer && y > LM.Size.rowHeight * 0.3 && y < LM.Size.rowHeight * 0.7 { return .inside }
        return y < LM.Size.rowHeight / 2 ? .above : .below
    }
    func dropEntered(info: DropInfo) { dropTarget = (target.id, position(info)) }
    func dropUpdated(info: DropInfo) -> DropProposal? { dropTarget = (target.id, position(info)); return DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { if dropTarget?.id == target.id { dropTarget = nil } }
    func performDrop(info: DropInfo) -> Bool {
        let pos = position(info)
        dropTarget = nil
        guard let item = info.itemProviders(for: [.text]).first else { return false }
        item.loadObject(ofClass: NSString.self) { obj, _ in
            guard let s = obj as? String, s.hasPrefix("lumera-layers:") else { return }
            let ids = s.dropFirst("lumera-layers:".count).split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            Task { @MainActor in panel.performDrop(ids, target: target, position: pos) }
        }
        return true
    }
}

struct LayerRow: View {
    @Bindable var state: EditorState
    let layer: Layer
    let depth: Int
    let thumb: NSImage?
    let isSelected: Bool
    let isActive: Bool
    @Binding var renaming: LayerID?
    @Binding var renameText: String
    let dropIndicator: LayersPanel.DropPosition?
    @Environment(\.lumeraA11y) private var a11y

    var body: some View {
        HStack(spacing: 6) {
            if layer.colorTag != .none {
                Rectangle().fill(layer.colorTag.color.swiftUI).frame(width: 3)
                    .accessibilityLabel(Text("Color tag \(layer.colorTag.displayName)"))
            } else { Color.clear.frame(width: 3) }
            Color.clear.frame(width: CGFloat(depth) * 14)
            if layer.isContainer {
                Button { state.model.perform(String(localized: "Expand")) { state.model.updateLayer(layer.id) { $0.isExpanded.toggle() } } } label: {
                    Image(systemName: layer.isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(layer.isExpanded ? "Collapse group" : "Expand group"))
            } else if layer.isClippingMask {
                Image(systemName: "arrow.turn.left.down").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 12)
                    .accessibilityLabel(Text("Clipped to layer below"))
            } else { Color.clear.frame(width: 12) }
            LayerThumbnail(image: thumb, symbol: layer.content.symbolName, label: "\(layer.content.kindName) thumbnail")
            if let m = layer.mask {
                Image(systemName: m.vector != nil ? "square.dashed" : "circle.lefthalf.filled.inverse")
                    .font(.system(size: 12)).foregroundStyle(m.isEnabled ? .primary : .tertiary)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.25)))
                    .help(m.isEnabled ? "Layer Mask" : "Layer Mask (disabled)")
                    .accessibilityLabel(Text(m.isEnabled ? "Mask" : "Mask disabled"))
                    .onTapGesture { state.model.perform(String(localized: "Toggle Mask")) { state.model.updateLayer(layer.id) { $0.mask?.isEnabled.toggle() } } }
            }
            VStack(alignment: .leading, spacing: 1) {
                if renaming == layer.id {
                    TextField("Name", text: $renameText, onCommit: { state.model.rename(layer.id, to: renameText); renaming = nil })
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                        .onExitCommand { renaming = nil }
                        .accessibilityIdentifier("renameField")
                } else {
                    Text(layer.name).font(.callout).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(layer.isVisible ? .primary : .secondary)
                }
                HStack(spacing: 4) {
                    Text(layer.content.kindName).font(.caption2).foregroundStyle(.secondary)
                    if layer.blendMode != .normal && layer.blendMode != .passThrough { Text(layer.blendMode.displayName).font(.caption2).foregroundStyle(.secondary) }
                    if layer.opacity < 0.999 { Text("\(Int(layer.opacity * 100))%").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                }
            }
            Spacer(minLength: 2)
            if !layer.effects.isEmpty {
                Text("fx").font(.caption.italic().weight(.semibold)).foregroundStyle(.secondary).help("\(layer.effects.count) effects").accessibilityLabel(Text("\(layer.effects.count) effects"))
            }
            if layer.linkGroup != nil { Image(systemName: "link").font(.system(size: 10)).foregroundStyle(.secondary).accessibilityLabel(Text("Linked")) }
            if case .placed(let pc) = layer.content, let rec = state.model.assets[pc.asset], rec.isLinked {
                Image(systemName: state.model.assetStore.linkStatus(rec) == .missing ? "exclamationmark.triangle.fill" : "link.circle")
                    .foregroundStyle(state.model.assetStore.linkStatus(rec) == .missing ? .orange : .secondary).font(.system(size: 11))
                    .help(state.model.assetStore.linkStatus(rec) == .missing ? "Linked file missing — use Relink" : "Linked file")
            }
            Button { state.model.setLocked(!layer.isLocked, for: [layer.id]) } label: {
                Image(systemName: layer.isLocked ? "lock.fill" : "lock.open").font(.system(size: 11)).foregroundStyle(layer.isLocked ? .primary : .tertiary)
            }
            .buttonStyle(.plain).frame(width: 18, height: LM.Size.minHitTarget)
            .help(layer.isLocked ? "Unlock" : "Lock").accessibilityLabel(Text(layer.isLocked ? "Unlock \(layer.name)" : "Lock \(layer.name)"))
            Button { state.model.setVisibility(!layer.isVisible, for: [layer.id]) } label: {
                Image(systemName: layer.isVisible ? "eye" : "eye.slash").font(.system(size: 12)).foregroundStyle(layer.isVisible ? .primary : .tertiary)
            }
            .buttonStyle(.plain).frame(width: 22, height: LM.Size.minHitTarget)
            .help(layer.isVisible ? "Hide" : "Show")
            .accessibilityLabel(Text(layer.isVisible ? "Hide \(layer.name)" : "Show \(layer.name)"))
            .accessibilityIdentifier("visibility-\(layer.name)")
        }
        .padding(.trailing, 8)
        .frame(height: LM.Size.rowHeight)
        .background(isSelected ? Color.accentColor.opacity(isActive ? 0.28 : 0.16) : Color.clear)
        .overlay(alignment: dropIndicator == .below ? .bottom : .top) {
            if let d = dropIndicator, d != .inside { Rectangle().fill(Color.accentColor).frame(height: 2) }
        }
        .overlay { if dropIndicator == .inside { RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: 2) } }
        .overlay(alignment: .leading) {
            if isActive && a11y.differentiateWithoutColor { Image(systemName: "chevron.right.circle.fill").font(.system(size: 8)).offset(x: 4) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(layer.name), \(layer.content.kindName) layer\(layer.isVisible ? "" : ", hidden")\(layer.isLocked ? ", locked" : "")\(isSelected ? ", selected" : "")"))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(named: Text(layer.isVisible ? "Hide" : "Show")) { state.model.setVisibility(!layer.isVisible, for: [layer.id]) }
        .accessibilityAction(named: Text(layer.isLocked ? "Unlock" : "Lock")) { state.model.setLocked(!layer.isLocked, for: [layer.id]) }
        .accessibilityAction(named: Text("Rename")) { renaming = layer.id; renameText = layer.name }
        .accessibilityIdentifier("layerRow-\(layer.name)")
    }
}

/// Blend mode + opacity for the active layer(s).
struct LayerPropertiesHeader: View {
    @Bindable var state: EditorState
    var body: some View {
        let sel = state.model.orderedSelection
        let layer = state.model.activeLayer
        VStack(spacing: 6) {
            HStack {
                Picker("Blend", selection: Binding(get: { layer?.blendMode ?? .normal }, set: { state.model.setBlendMode($0, for: sel) })) {
                    if layer?.isGroup == true { Text(BlendMode.passThrough.displayName).tag(BlendMode.passThrough); Divider() }
                    ForEach(BlendMode.Family.allCases, id: \.self) { fam in
                        ForEach(BlendMode.layerModes.filter { $0.family == fam }) { Text($0.displayName).tag($0) }
                        Divider()
                    }
                }
                .labelsHidden().controlSize(.small)
                .accessibilityLabel(Text("Blend mode"))
                .accessibilityIdentifier("blendModePicker")
                .disabled(layer == nil)
            }
            HStack(spacing: 6) {
                Text("Opacity").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { layer?.opacity ?? 1 }, set: { state.model.setOpacity($0, for: sel, live: true) }), in: 0...1,
                       onEditingChanged: { if !$0 { state.model.endCoalescing() } })
                    .controlSize(.small).disabled(layer == nil)
                    .accessibilityLabel(Text("Layer opacity"))
                    .accessibilityIdentifier("opacitySlider")
                Text("\(Int(((layer?.opacity ?? 1) * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 36, alignment: .trailing)
            }
        }
    }
}

struct LayersFooter: View {
    @Bindable var state: EditorState
    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Button("New Pixel Layer") { EditorCommands.newLayer(state) }
                Menu("New Adjustment Layer") {
                    ForEach(AdjustmentRegistry.categories, id: \.self) { cat in
                        Section(cat) { ForEach(AdjustmentRegistry.all.filter { $0.category == cat }) { d in Button(d.name) { EditorCommands.newAdjustmentLayer(state, kind: d.id) } } }
                    }
                }
                Button("New Color Fill Layer") { EditorCommands.newFillLayer(state, gradient: false) }
                Button("New Gradient Fill Layer") { EditorCommands.newFillLayer(state, gradient: true) }
                Button("New Text Layer") { state.tool = .text }
                Button("New Shape") { state.tool = .shape }
                Button("New Artboard") { state.tool = .artboard }
                Divider()
                Button("Place Image…") { AppActions.placeFile(state, link: false) }
                Button("Generate Image…") { state.sheet = .imagePlayground }
            } label: { Image(systemName: "plus") }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("Add Layer").accessibilityLabel(Text("Add layer")).accessibilityIdentifier("addLayerMenu")
            Button { _ = state.model.groupLayers(state.model.orderedSelection) } label: { Image(systemName: "folder.badge.plus") }
                .buttonStyle(.borderless).help("Group (⌘G)").accessibilityLabel(Text("Group layers")).disabled(state.model.orderedSelection.isEmpty)
            Button { if let id = state.model.activeLayerID { state.model.addMask(id, fromSelection: state.model.selection != nil) } } label: { Image(systemName: "circle.lefthalf.filled.inverse") }
                .buttonStyle(.borderless).help("Add Mask").accessibilityLabel(Text("Add mask")).disabled(state.model.activeLayerID == nil)
            Button { state.reveal(.effects) } label: { Text("fx").italic().fontWeight(.semibold) }
                .buttonStyle(.borderless).help("Effects").accessibilityLabel(Text("Effects"))
            Button { state.model.duplicateLayers(state.model.orderedSelection) } label: { Image(systemName: "plus.square.on.square") }
                .buttonStyle(.borderless).help("Duplicate (⌘J)").accessibilityLabel(Text("Duplicate layers")).disabled(state.model.orderedSelection.isEmpty)
            Spacer()
            Text("\(state.model.layerCount) layers").font(.caption2).foregroundStyle(.secondary)
            Button(role: .destructive) { state.model.removeLayers(state.model.orderedSelection) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Delete Layer").accessibilityLabel(Text("Delete layers")).disabled(state.model.orderedSelection.isEmpty)
                .accessibilityIdentifier("deleteLayerButton")
        }
    }
}

/// Context menu for a layer row.
struct LayerContextMenu: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    var body: some View {
        let m = state.model
        let ids = m.selectedLayerIDs.contains(layerID) ? m.orderedSelection : [layerID]
        let l = m.layer(layerID)
        Group {
            Button("Rename") { NotificationCenter.default.post(name: .lumeraRenameLayer, object: layerID) }
            Button("Duplicate") { m.duplicateLayers(ids) }
            Button("Delete") { m.removeLayers(ids) }
            Divider()
            Button("Group") { _ = m.groupLayers(ids) }
            if l?.isContainer == true { Button("Ungroup") { m.ungroup(layerID) } }
            Button("Merge Down") { m.mergeDown(layerID) }
            if ids.count > 1 { Button("Merge Layers") { _ = m.mergeLayers(ids) } }
            Button("Rasterize") { m.rasterize(layerID) }
            Button("Rasterize with Effects") { m.rasterize(layerID, bake: true) }
            if case .text? = l?.content { Button("Convert to Shape") { m.convertToVector(layerID) } }
            if case .vector? = l?.content { Button("Convert to Path") { m.convertToVector(layerID) } }
            Divider()
            Button(l?.isClippingMask == true ? "Release Clipping Mask" : "Create Clipping Mask") { m.toggleClipping(ids) }
            Menu("Mask") {
                Button("Add Mask (Reveal All)") { m.addMask(layerID, fromSelection: false) }
                Button("Add Mask from Selection") { m.addMask(layerID, fromSelection: true) }.disabled(m.selection == nil)
                Button("Add Vector Mask from Shape Below") { vectorMaskFromBelow() }
                if l?.mask != nil {
                    Button(l?.mask?.isEnabled == true ? "Disable Mask" : "Enable Mask") { m.perform(String(localized: "Toggle Mask")) { m.updateLayer(layerID) { $0.mask?.isEnabled.toggle() } } }
                    Button("Invert Mask") { m.perform(String(localized: "Invert Mask")) { m.updateLayer(layerID) { $0.mask?.isInverted.toggle() } } }
                    Button("Apply Mask") { m.applyMask(layerID) }
                    Button("Select Mask") { m.selectFromLayer(layerID, useMask: true) }
                    Button("Delete Mask") { m.deleteMask(layerID) }
                }
            }
            Button("Select Layer Pixels") { m.selectFromLayer(layerID) }
            Divider()
            Button(l?.isVisible == true ? "Hide" : "Show") { m.setVisibility(!(l?.isVisible ?? true), for: ids) }
            Button(state.isolatedLayer == layerID ? "Exit Isolation" : "Isolate (Solo)") { state.isolatedLayer = state.isolatedLayer == layerID ? nil : layerID }
            Button(l?.isLocked == true ? "Unlock" : "Lock") { m.setLocked(!(l?.isLocked ?? false), for: ids) }
            Button(ids.count > 1 ? "Link Layers" : "Unlink") { if ids.count > 1 { m.link(ids) } else { m.unlink(ids) } }
            Menu("Color Tag") { ForEach(ColorTag.allCases) { t in Button(t.displayName) { m.setColorTag(t, for: ids) } } }
            if case .placed(let pc)? = l?.content {
                Divider()
                Button("Replace Contents…") { AppActions.replaceContents(state, layerID: layerID) }
                if let rec = m.assets[pc.asset], rec.isLinked {
                    Button("Relink…") { AppActions.relink(state, assetID: pc.asset) }
                    Button("Embed") { try? DocumentImporter.embed(pc.asset, in: m) }
                }
            }
            Divider()
            Button("Copy") { m.select(Set(ids)); EditorCommands.copy(state) }
            Button("Export Layer…") { m.select(Set(ids)); var o = ExportOptions(); o.scope = .selectedLayers; AppActions.exportWithPanel(state, options: o) }
        }
    }

    func vectorMaskFromBelow() {
        let m = state.model
        let sibs = m.siblings(of: layerID)
        guard let i = sibs.firstIndex(of: layerID), i > 0, case .vector(let v)? = m.layer(sibs[i - 1])?.content else {
            state.showToast(String(localized: "Place a shape layer directly below to use it as a vector mask."), symbol: "info.circle"); return
        }
        m.addVectorMask(layerID, path: v.path.applying(m.canvasTransform(of: sibs[i - 1])))
    }
}

extension Notification.Name { static let lumeraRenameLayer = Notification.Name("LumeraRenameLayer") }
