import Foundation
import CoreGraphics

/// Layer-tree editing operations. Each public method is one named undoable transaction.
@MainActor
extension DocumentModel {

    // MARK: Insert

    /// Inserts `layer` into `parent` (nil = root) at `index` (bottom = 0). Clamped.
    public func insertLayer(_ layer: Layer, parent: LayerID?, index: Int) {
        var l = layer
        if l.name.isEmpty { l.name = uniqueName(for: layer.content.kindName) }
        setLayer(l)
        var kids = childIDs(of: parent)
        kids.removeAll { $0 == l.id }
        kids.insert(l.id, at: min(max(0, index), kids.count))
        setChildren(kids, of: parent)
    }

    /// Adds a layer directly above the active layer (or at the top), selecting it.
    @discardableResult
    public func addLayer(_ layer: Layer, name actionName: String? = nil, above reference: LayerID? = nil) -> LayerID {
        perform(actionName ?? String(localized: "Add Layer")) {
            let ref = reference ?? activeLayerID
            if let ref, let refLayer = layers[ref] {
                if refLayer.isContainer && refLayer.isExpanded && reference == nil {
                    insertLayer(layer, parent: ref, index: refLayer.children.count)
                } else {
                    let p = parent(of: ref)
                    let idx = (childIDs(of: p).firstIndex(of: ref) ?? childIDs(of: p).count - 1) + 1
                    insertLayer(layer, parent: p, index: idx)
                }
            } else {
                insertLayer(layer, parent: nil, index: rootLayers.count)
            }
        }
        select([layer.id])
        return layer.id
    }

    func setChildren(_ ids: [LayerID], of parent: LayerID?) {
        if let p = parent { updateLayer(p) { $0.children = ids } } else { setRootLayers(ids) }
    }

    /// Creates an empty transparent raster layer the size of the canvas.
    @discardableResult
    public func addEmptyRasterLayer(name: String? = nil) -> LayerID {
        let rid = UUID()
        let layer = Layer(name: name ?? uniqueName(for: String(localized: "Layer")), content: .raster(RasterContent(raster: rid)))
        return perform(String(localized: "New Layer")) {
            addRaster(RasterImage(width: canvas.width, height: canvas.height, layout: canvas.pixelLayout), id: rid)
            return addLayer(layer)
        }
    }

    /// Adds a raster layer from a CGImage, centered on the canvas.
    @discardableResult
    public func addImageLayer(_ image: CGImage, name: String, at origin: CGPoint? = nil) -> LayerID {
        let rid = UUID()
        let raster = RasterImage(cgImage: image, layout: canvas.pixelLayout, colorSpace: canvas.colorProfile.storageColorSpace)
        var layer = Layer(name: name, content: .raster(RasterContent(raster: rid)))
        let o = origin ?? CGPoint(x: (CGFloat(canvas.width) - CGFloat(image.width)) / 2, y: (CGFloat(canvas.height) - CGFloat(image.height)) / 2)
        layer.transform = CGAffineTransform(translationX: o.x.rounded(), y: o.y.rounded())
        return perform(String(localized: "Add Image")) {
            addRaster(raster, id: rid)
            return addLayer(layer)
        }
    }

    public func uniqueName(for base: String) -> String {
        let names = Set(layers.values.map(\.name))
        if !names.contains(base) { return base }
        var i = 2
        while names.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }

    // MARK: Selection (UI state, not undoable)

    public func select(_ ids: Set<LayerID>, active: LayerID? = nil) {
        selectedLayerIDs = ids.filter { layers[$0] != nil }
        activeLayerID = active ?? (ids.count == 1 ? ids.first : (activeLayerID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first))
    }

    public func toggleSelection(_ id: LayerID) {
        if selectedLayerIDs.contains(id) { selectedLayerIDs.remove(id) } else { selectedLayerIDs.insert(id) }
        activeLayerID = id
    }

    /// Selected layers ordered bottom-to-top, excluding descendants of selected groups.
    public var orderedSelection: [LayerID] {
        let sel = selectedLayerIDs
        return allLayerIDs.filter { id in sel.contains(id) && !ancestors(of: id).contains(where: sel.contains) }
    }

    // MARK: Delete / duplicate

    public func removeLayers(_ ids: [LayerID], name: String? = nil) {
        let targets = ids.filter { layers[$0] != nil }
        guard !targets.isEmpty else { return }
        perform(name ?? String(localized: "Delete Layers")) {
            for id in targets where layers[id] != nil {
                let p = parent(of: id)
                var kids = childIDs(of: p); kids.removeAll { $0 == id }
                setChildren(kids, of: p)
                purgeSubtree(id)
            }
        }
        if activeLayerID == nil { activeLayerID = rootLayers.last }
        selectedLayerIDs = activeLayerID.map { [$0] } ?? []
    }

    private func purgeSubtree(_ id: LayerID) {
        guard let l = layers[id] else { return }
        for c in l.children { purgeSubtree(c) }
        for r in rasterIDs(in: l) where !isRasterReferenced(r, excluding: id) { setRaster(r, nil) }
        _removeLayerRecord(id)
    }

    /// Raster IDs referenced by a layer (content and mask).
    public func rasterIDs(in l: Layer) -> [RasterID] {
        var out: [RasterID] = []
        if let r = l.content.rasterID { out.append(r) }
        if let m = l.mask?.bitmap { out.append(m) }
        return out
    }

    func isRasterReferenced(_ r: RasterID, excluding: LayerID) -> Bool {
        layers.values.contains { $0.id != excluding && rasterIDs(in: $0).contains(r) } || savedSelections.contains { $0.raster == r }
    }

    @discardableResult
    public func duplicateLayers(_ ids: [LayerID]) -> [LayerID] {
        var newIDs: [LayerID] = []
        perform(String(localized: "Duplicate")) {
            for id in ids {
                guard let copy = deepCopy(id) else { continue }
                let p = parent(of: id)
                let idx = (childIDs(of: p).firstIndex(of: id) ?? 0) + 1
                var kids = childIDs(of: p); kids.insert(copy, at: min(idx, kids.count))
                setChildren(kids, of: p)
                newIDs.append(copy)
            }
        }
        select(Set(newIDs), active: newIDs.last)
        return newIDs
    }

    /// Deep-copies a layer subtree (including raster data) and returns the new root ID.
    /// The copy is not attached to any parent.
    func deepCopy(_ id: LayerID, suffix: Bool = true) -> LayerID? {
        guard var l = layers[id] else { return nil }
        let newID = UUID()
        l.id = newID
        if suffix { l.name = uniqueName(for: l.name + String(localized: " copy")) }
        if case .raster(var rc) = l.content, let r = rasters[rc.raster] {
            let nr = UUID(); r.freezeAll(); setRaster(nr, r); rc.raster = nr; l.content = .raster(rc)
        }
        if var m = l.mask, let b = m.bitmap, let r = rasters[b] {
            let nr = UUID(); r.freezeAll(); setRaster(nr, r); m.bitmap = nr; l.mask = m
        }
        l.children = l.children.compactMap { deepCopy($0, suffix: false) }
        setLayer(l)
        return newID
    }

    // MARK: Grouping

    @discardableResult
    public func groupLayers(_ ids: [LayerID], name: String? = nil) -> LayerID? {
        let ordered = allLayerIDs.filter { ids.contains($0) }
        guard let top = ordered.last else { return nil }
        let group = Layer(name: name ?? uniqueName(for: String(localized: "Group")), content: .group(GroupContent()))
        perform(String(localized: "Group Layers")) {
            let p = parent(of: top)
            let siblings = childIDs(of: p)
            let topIndex = siblings.firstIndex(of: top) ?? siblings.count
            let remainingBelow = siblings[..<topIndex].filter { !ordered.contains($0) }.count
            for id in ordered {
                let pp = parent(of: id)
                var kids = childIDs(of: pp); kids.removeAll { $0 == id }; setChildren(kids, of: pp)
            }
            var g = group; g.children = ordered
            setLayer(g)
            var kids = childIDs(of: p)
            kids.insert(g.id, at: min(remainingBelow, kids.count))
            setChildren(kids, of: p)
        }
        select([group.id])
        return group.id
    }

    public func ungroup(_ id: LayerID) {
        guard let g = layers[id], g.isContainer else { return }
        perform(String(localized: "Ungroup")) {
            let p = parent(of: id)
            var kids = childIDs(of: p)
            let idx = kids.firstIndex(of: id) ?? kids.count
            kids.remove(at: idx)
            kids.insert(contentsOf: g.children, at: idx)
            setChildren(kids, of: p)
            // Children inherit the group's transform.
            for c in g.children where g.transform != .identity { updateLayer(c) { $0.transform = $0.transform.concatenating(g.transform) } }
            _removeLayerRecord(id)
        }
        select(Set(g.children), active: g.children.last)
    }

    // MARK: Reordering

    /// Moves layers into `parent` at `index` (bottom = 0), preserving their relative order.
    public func moveLayers(_ ids: [LayerID], to parent: LayerID?, index: Int) {
        let ordered = allLayerIDs.filter { ids.contains($0) }
        // Prevent moving a container into itself or its descendants.
        if let parent, ordered.contains(where: { $0 == parent || isDescendant(parent, of: $0) }) { return }
        if let parent, let p = layers[parent], !p.isContainer { return }
        perform(String(localized: "Move Layers")) {
            var insertAt = index
            for id in ordered {
                let pp = self.parent(of: id)
                var kids = childIDs(of: pp)
                if let i = kids.firstIndex(of: id) {
                    if pp == parent && i < insertAt { insertAt -= 1 }
                    kids.remove(at: i)
                }
                setChildren(kids, of: pp)
            }
            var kids = childIDs(of: parent)
            let at = min(max(0, insertAt), kids.count)
            kids.insert(contentsOf: ordered, at: at)
            setChildren(kids, of: parent)
        }
    }

    public enum Arrange { case bringForward, sendBackward, bringToFront, sendToBack }

    public func arrange(_ ids: [LayerID], _ how: Arrange) {
        guard let first = ids.first else { return }
        let p = parent(of: first)
        let kids = childIDs(of: p)
        let indices = ids.compactMap { kids.firstIndex(of: $0) }
        guard let lo = indices.min(), let hi = indices.max() else { return }
        switch how {
        case .bringForward: moveLayers(ids, to: p, index: min(kids.count, hi + 2))
        case .sendBackward: moveLayers(ids, to: p, index: max(0, lo - 1))
        case .bringToFront: moveLayers(ids, to: p, index: kids.count)
        case .sendToBack: moveLayers(ids, to: p, index: 0)
        }
    }

    // MARK: Property helpers (coalescing for continuous controls)

    public func setOpacity(_ v: Double, for ids: [LayerID], live: Bool = false) {
        perform(String(localized: "Change Opacity"), coalesce: live ? "opacity:\(ids)" : nil) {
            for id in ids { updateLayer(id) { $0.opacity = min(max(v, 0), 1) } }
        }
    }

    public func setBlendMode(_ m: BlendMode, for ids: [LayerID]) {
        perform(String(localized: "Change Blend Mode")) {
            for id in ids { updateLayer(id) { l in l.blendMode = (m == .passThrough && !l.isGroup) ? .normal : m } }
        }
    }

    public func setVisibility(_ visible: Bool, for ids: [LayerID]) {
        perform(visible ? String(localized: "Show Layers") : String(localized: "Hide Layers")) {
            for id in ids { updateLayer(id) { $0.isVisible = visible } }
        }
    }

    public func setLocked(_ locked: Bool, for ids: [LayerID]) {
        perform(locked ? String(localized: "Lock Layers") : String(localized: "Unlock Layers")) {
            for id in ids { updateLayer(id) { $0.isLocked = locked } }
        }
    }

    public func rename(_ id: LayerID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        perform(String(localized: "Rename Layer")) { updateLayer(id) { $0.name = String(trimmed.prefix(255)) } }
    }

    public func setColorTag(_ tag: ColorTag, for ids: [LayerID]) {
        perform(String(localized: "Set Color Tag")) { for id in ids { updateLayer(id) { $0.colorTag = tag } } }
    }

    public func toggleClipping(_ ids: [LayerID]) {
        perform(String(localized: "Clipping Mask")) { for id in ids { updateLayer(id) { $0.isClippingMask.toggle() } } }
    }

    /// Links layers so they move together.
    public func link(_ ids: [LayerID]) {
        let g = UUID()
        perform(String(localized: "Link Layers")) { for id in ids { updateLayer(id) { $0.linkGroup = ids.count > 1 ? g : nil } } }
    }

    public func unlink(_ ids: [LayerID]) {
        perform(String(localized: "Unlink Layers")) { for id in ids { updateLayer(id) { $0.linkGroup = nil } } }
    }

    /// Layers linked with any of `ids` (including themselves).
    public func expandLinked(_ ids: [LayerID]) -> [LayerID] {
        let groups = Set(ids.compactMap { layers[$0]?.linkGroup })
        guard !groups.isEmpty else { return ids }
        let linked = layers.values.filter { $0.linkGroup.map(groups.contains) ?? false }.map(\.id)
        return Array(Set(ids).union(linked))
    }

    /// Translates layers in canvas space (respecting position locks and links).
    public func translate(_ ids: [LayerID], by d: CGVector, live: Bool = false) {
        let targets = expandLinked(ids).filter { !(layers[$0]?.lockPosition ?? true) && !(layers[$0]?.isLocked ?? true) }
        perform(String(localized: "Move"), coalesce: live ? "move:\(targets.sorted { $0.uuidString < $1.uuidString })" : nil) {
            for id in targets { translateSubtree(id, d) }
        }
    }

    private func translateSubtree(_ id: LayerID, _ d: CGVector) {
        guard let l = layers[id] else { return }
        switch l.content {
        case .group:
            for c in l.children { translateSubtree(c, d) }
        case .artboard(var ab):
            ab.frame = ab.frame.offsetBy(dx: d.dx, dy: d.dy)
            updateLayer(id) { $0.content = .artboard(ab) }
            for c in l.children { translateSubtree(c, d) }
        case .adjustment, .fill:
            // Full-canvas layers only move their masks.
            updateLayer(id) { $0.transform = $0.transform.concatenating(CGAffineTransform(translationX: d.dx, y: d.dy)) }
        default:
            updateLayer(id) { $0.transform = $0.transform.concatenating(CGAffineTransform(translationX: d.dx, y: d.dy)) }
        }
    }
}
