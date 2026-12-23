import Foundation
import CoreGraphics
import Observation

/// Summary of what changed, delivered to renderers and UI after each mutation.
public struct ChangeNotice: Sendable {
    public var layers: Set<LayerID> = []
    public var rasters: Set<RasterID> = []
    public var structure = false
    public var canvas = false
    public var selection = false
    /// Canvas-space region affected, when known (nil = unknown/everything).
    public var dirtyRect: CGRect?
    public var reason: Reason = .edit
    public enum Reason: Sendable { case edit, undo, redo, load, live }
}

/// An immutable, thread-safe view of the document for rendering and saving.
public struct DocumentSnapshot: Sendable {
    public var canvas: CanvasSpec
    public var layers: [LayerID: Layer]
    public var rootLayers: [LayerID]
    public var rasters: [RasterID: RasterImage]
    public var assets: [AssetID: AssetRecord]
    public var selection: RasterImage?
    public var savedSelections: [SavedSelection]
    public var swatches: [Swatch]
    public var metadata: DocumentMetadata
    public var unknownManifestFields: [String: JSONValue]
    public var revision: UInt64
    public var assetStore: AssetStore

    public func layer(_ id: LayerID) -> Layer? { layers[id] }

    /// Parent of a layer, or nil for root layers.
    public func parent(of id: LayerID) -> LayerID? {
        for (pid, l) in layers where l.children.contains(id) { return pid }
        return nil
    }

    /// All layers depth-first, bottom-to-top (render order).
    public var allLayersRenderOrder: [Layer] {
        var out: [Layer] = []
        func walk(_ ids: [LayerID]) { for id in ids { if let l = layers[id] { out.append(l); walk(l.children) } } }
        walk(rootLayers)
        return out
    }
}

/// The live, editable document. All mutations go through named transactions that record
/// compact reversible `DocumentChange`s into `history`.
@MainActor
@Observable
public final class DocumentModel {
    public private(set) var canvas: CanvasSpec
    public private(set) var layers: [LayerID: Layer] = [:]
    public private(set) var rootLayers: [LayerID] = []
    @ObservationIgnored public private(set) var rasters: [RasterID: RasterImage] = [:]
    public private(set) var assets: [AssetID: AssetRecord] = [:]
    @ObservationIgnored public private(set) var selection: RasterImage?
    public private(set) var savedSelections: [SavedSelection] = []
    public private(set) var swatches: [Swatch] = []
    public private(set) var metadata = DocumentMetadata()
    public private(set) var history = History()
    @ObservationIgnored public var unknownManifestFields: [String: JSONValue] = [:]
    @ObservationIgnored public let assetStore: AssetStore

    /// UI selection of layers (not part of undo history).
    public var selectedLayerIDs: Set<LayerID> = []
    public var activeLayerID: LayerID?

    /// Incremented on any visual change; observed by SwiftUI for thumbnails & status.
    public private(set) var renderRevision: UInt64 = 0
    /// Incremented on selection changes.
    public private(set) var selectionRevision: UInt64 = 0
    /// Incremented when the layer tree structure changes.
    public private(set) var structureRevision: UInt64 = 0

    /// Called after every mutation (on the main actor).
    @ObservationIgnored public var onChange: ((ChangeNotice) -> Void)?
    /// Called when a history entry is committed, undone or redone (for NSDocument change counts).
    @ObservationIgnored public var onHistoryEvent: ((HistoryEvent) -> Void)?
    public enum HistoryEvent: Sendable { case done, undone, redone }

    @ObservationIgnored private var pending: [DocumentChange] = []
    @ObservationIgnored private var pendingNotice = ChangeNotice()
    @ObservationIgnored private var transactionDepth = 0

    public init(canvas: CanvasSpec, assetStore: AssetStore = AssetStore()) {
        self.canvas = canvas
        self.assetStore = assetStore
    }

    /// Creates a model from a loaded snapshot (no history).
    public init(snapshot s: DocumentSnapshot) {
        canvas = s.canvas; layers = s.layers; rootLayers = s.rootLayers; rasters = s.rasters; assets = s.assets
        selection = s.selection; savedSelections = s.savedSelections; swatches = s.swatches; metadata = s.metadata
        unknownManifestFields = s.unknownManifestFields; assetStore = s.assetStore
        activeLayerID = s.rootLayers.last
        if let a = activeLayerID { selectedLayerIDs = [a] }
    }

    // MARK: Snapshots

    /// Captures the document for rendering (no freezing) or saving (`freeze: true`).
    public func snapshot(freeze: Bool = false) -> DocumentSnapshot {
        if freeze { for r in rasters.values { r.freezeAll() }; selection?.freezeAll() }
        return DocumentSnapshot(canvas: canvas, layers: layers, rootLayers: rootLayers, rasters: rasters, assets: assets,
                                selection: selection, savedSelections: savedSelections, swatches: swatches, metadata: metadata,
                                unknownManifestFields: unknownManifestFields, revision: renderRevision, assetStore: assetStore)
    }

    // MARK: Tree queries

    public func layer(_ id: LayerID?) -> Layer? { id.flatMap { layers[$0] } }
    public var activeLayer: Layer? { layer(activeLayerID) }

    public func parent(of id: LayerID) -> LayerID? {
        for (pid, l) in layers where l.children.contains(id) { return pid }
        return nil
    }

    public func siblings(of id: LayerID) -> [LayerID] {
        if let p = parent(of: id) { return layers[p]?.children ?? [] }
        return rootLayers
    }

    public func childIDs(of parent: LayerID?) -> [LayerID] { parent.map { layers[$0]?.children ?? [] } ?? rootLayers }

    public func ancestors(of id: LayerID) -> [LayerID] {
        var out: [LayerID] = []; var cur = parent(of: id)
        while let c = cur { out.append(c); cur = parent(of: c) }
        return out
    }

    public func isDescendant(_ id: LayerID, of ancestor: LayerID) -> Bool { ancestors(of: id).contains(ancestor) }

    /// Depth-first list for the layers panel: top-most first, with depth.
    public func displayList(includeCollapsed: Bool = false) -> [(layer: Layer, depth: Int)] {
        var out: [(Layer, Int)] = []
        func walk(_ ids: [LayerID], _ depth: Int) {
            for id in ids.reversed() {
                guard let l = layers[id] else { continue }
                out.append((l, depth))
                if l.isContainer && (l.isExpanded || includeCollapsed) { walk(l.children, depth + 1) }
            }
        }
        walk(rootLayers, 0)
        return out
    }

    /// All layer IDs in render order (bottom-most first).
    public var allLayerIDs: [LayerID] {
        var out: [LayerID] = []
        func walk(_ ids: [LayerID]) { for id in ids { out.append(id); if let l = layers[id] { walk(l.children) } } }
        walk(rootLayers)
        return out
    }

    public var layerCount: Int { layers.count }

    /// Whether a layer and all its ancestors are visible.
    public func isEffectivelyVisible(_ id: LayerID) -> Bool {
        guard let l = layers[id], l.isVisible else { return false }
        return ancestors(of: id).allSatisfy { layers[$0]?.isVisible ?? false }
    }

    /// Composite transform from layer-local space to canvas space.
    public func canvasTransform(of id: LayerID) -> CGAffineTransform {
        var t = layers[id]?.transform ?? .identity
        for a in ancestors(of: id) { t = t.concatenating(layers[a]?.transform ?? .identity) }
        return t
    }

    // MARK: Transactions

    /// Runs `body` as one undoable history entry. Nested calls join the outer transaction.
    /// Consecutive transactions with the same `coalesce` key merge (slider drags, nudges)
    /// until `endCoalescing()` is called.
    public func perform<T>(_ name: String, coalesce: String? = nil, _ body: () throws -> T) rethrows -> T {
        transactionDepth += 1
        let result: T
        do {
            result = try body()
        } catch {
            transactionDepth -= 1
            if transactionDepth == 0 {
                // Roll back partial changes so a failed operation never leaves the document half-edited.
                for c in pending.reversed() { apply(c, forward: false) }
                pending.removeAll()
                pendingNotice.reason = .undo
                flushNotice()
            }
            throw error
        }
        transactionDepth -= 1
        if transactionDepth == 0 { commitPending(name: name, coalesce: coalesce) }
        return result
    }

    /// Ends slider/gesture coalescing so the next change starts a new history entry.
    public func endCoalescing() { history.endCoalescing() }

    private func commitPending(name: String, coalesce: String?) {
        guard !pending.isEmpty else { return }
        let entry = HistoryEntry(name: name, changes: pending, coalesceKey: coalesce)
        pending.removeAll()
        history.commit(entry)
        flushNotice()
        onHistoryEvent?(.done)
    }

    private func record(_ change: DocumentChange, notice: (inout ChangeNotice) -> Void) {
        pending.append(change)
        notice(&pendingNotice)
        if transactionDepth == 0 { commitPending(name: String(localized: "Edit"), coalesce: nil) }
    }

    private func flushNotice() {
        var n = pendingNotice
        pendingNotice = ChangeNotice()
        renderRevision &+= 1
        if n.structure { structureRevision &+= 1 }
        if n.selection { selectionRevision &+= 1 }
        if n.reason == .edit, transactionDepth > 0 { n.reason = .live }
        onChange?(n)
    }

    // MARK: Undo / redo

    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }

    public func undo() {
        guard transactionDepth == 0, let e = history.stepBack() else { return }
        for c in e.changes.reversed() { apply(c, forward: false) }
        pendingNotice.reason = .undo
        flushNotice()
        onHistoryEvent?(.undone)
    }

    public func redo() {
        guard transactionDepth == 0, let e = history.stepForward() else { return }
        for c in e.changes { apply(c, forward: true) }
        pendingNotice.reason = .redo
        flushNotice()
        onHistoryEvent?(.redone)
    }

    /// Moves the history cursor to `index` (number of applied entries).
    public func revertHistory(to index: Int) {
        let target = min(max(0, index), history.entries.count)
        while history.cursor > target { undo() }
        while history.cursor < target { redo() }
    }

    public func clearHistory() { history.removeAll() }

    public func setHistoryLimits(maxEntries: Int, maxBytes: Int) { history.maxEntries = maxEntries; history.maxBytes = maxBytes }

    private func apply(_ change: DocumentChange, forward: Bool) {
        switch change {
        case .layer(let id, let before, let after):
            layers[id] = forward ? after : before
            pendingNotice.layers.insert(id); pendingNotice.structure = pendingNotice.structure || (before == nil) != (after == nil)
            if (forward ? after : before) == nil {
                selectedLayerIDs.remove(id)
                if activeLayerID == id { activeLayerID = nil }
            }
            pendingNotice.structure = true
        case .roots(let before, let after):
            rootLayers = forward ? after : before
            pendingNotice.structure = true
        case .raster(let id, let before, let after):
            rasters[id] = forward ? after : before
            pendingNotice.rasters.insert(id)
        case .tiles(let id, let deltas):
            guard rasters[id] != nil else { break }
            for d in deltas { rasters[id]?.setTile(d.key, forward ? d.after : d.before) }
            pendingNotice.rasters.insert(id)
        case .canvas(let before, let after):
            canvas = forward ? after : before
            pendingNotice.canvas = true
        case .selection(let before, let after):
            selection = forward ? after : before
            pendingNotice.selection = true
        case .asset(let id, let before, let after):
            assets[id] = forward ? after : before
            pendingNotice.structure = true
        case .savedSelections(let before, let after):
            savedSelections = forward ? after : before
        case .swatches(let before, let after):
            swatches = forward ? after : before
        case .metadata(let before, let after):
            metadata = forward ? after : before
        }
        if activeLayerID == nil || layers[activeLayerID ?? UUID()] == nil { activeLayerID = rootLayers.last }
    }

    // MARK: Primitive mutations (record into the open transaction)

    /// Replaces a layer record.
    public func setLayer(_ layer: Layer) {
        let before = layers[layer.id]
        guard before != layer else { return }
        layers[layer.id] = layer
        let rasterChanged = before?.content.rasterID != layer.content.rasterID
        record(.layer(layer.id, before: before, after: layer)) {
            $0.layers.insert(layer.id)
            if before == nil || before?.children != layer.children || rasterChanged { $0.structure = true }
        }
    }

    /// Mutates a layer in place.
    public func updateLayer(_ id: LayerID, _ body: (inout Layer) -> Void) {
        guard var l = layers[id] else { return }
        body(&l)
        setLayer(l)
    }

    public func setRootLayers(_ ids: [LayerID]) {
        let before = rootLayers
        guard before != ids else { return }
        rootLayers = ids
        record(.roots(before: before, after: ids)) { $0.structure = true }
    }

    /// Removes a layer record (without detaching from its parent; see `removeLayers`).
    func _removeLayerRecord(_ id: LayerID) {
        guard let before = layers[id] else { return }
        layers[id] = nil
        selectedLayerIDs.remove(id)
        if activeLayerID == id { activeLayerID = nil }
        record(.layer(id, before: before, after: nil)) { $0.layers.insert(id); $0.structure = true }
    }

    /// Replaces a whole raster (used for resize, filters, imports). Stored images are frozen.
    public func setRaster(_ id: RasterID, _ raster: RasterImage?) {
        let before = rasters[id]
        before?.freezeAll()
        raster?.freezeAll()
        rasters[id] = raster
        record(.raster(id, before: before, after: raster)) { $0.rasters.insert(id) }
    }

    public func setCanvas(_ c: CanvasSpec) {
        let before = canvas
        guard before != c else { return }
        canvas = c
        record(.canvas(before: before, after: c)) { $0.canvas = true }
    }

    /// Sets the active selection (canvas-space gray8 raster) or clears it with nil.
    public func setSelection(_ s: RasterImage?) {
        let before = selection
        before?.freezeAll(); s?.freezeAll()
        selection = s
        record(.selection(before: before, after: s)) { $0.selection = true }
    }

    public func setAsset(_ record: AssetRecord?, id: AssetID) {
        let before = assets[id]
        assets[id] = record
        self.record(.asset(id, before: before, after: record)) { $0.structure = true }
    }

    public func setSavedSelections(_ s: [SavedSelection]) {
        let before = savedSelections
        savedSelections = s
        record(.savedSelections(before: before, after: s)) { _ in }
    }

    public func setSwatches(_ s: [Swatch]) {
        let before = swatches
        swatches = s
        record(.swatches(before: before, after: s)) { _ in }
    }

    public func setMetadata(_ m: DocumentMetadata) {
        let before = metadata
        metadata = m
        record(.metadata(before: before, after: m)) { _ in }
    }

    /// Records tile-level raster changes produced by a `RasterEditSession`.
    func recordTiles(_ id: RasterID, _ deltas: [TileDelta], dirty: CGRect?) {
        guard !deltas.isEmpty else { return }
        record(.tiles(id, deltas)) { $0.rasters.insert(id); $0.dirtyRect = dirty }
    }

    /// Adds a raster to the store and returns its ID (part of the open transaction).
    @discardableResult
    public func addRaster(_ raster: RasterImage, id: RasterID = UUID()) -> RasterID {
        setRaster(id, raster)
        return id
    }

    /// Mutates a raster through a closure; recorded as a whole-raster change. Prefer
    /// `beginRasterEdit` for localized edits such as brush strokes.
    public func modifyRaster(_ id: RasterID, _ body: (inout RasterImage) -> Void) {
        guard var r = rasters[id] else { return }
        // Work on unfrozen copies so the "before" image stays intact.
        r.freezeAll()
        body(&r)
        r.compact()
        setRaster(id, r)
    }

    // MARK: Live raster editing (brush strokes)

    /// Starts a tile-tracking edit session on a raster.
    public func beginRasterEdit(_ id: RasterID) -> RasterEditSession? {
        guard rasters[id] != nil else { return nil }
        return RasterEditSession(rasterID: id)
    }

    /// Returns a writable tile for a live session, remembering the original for undo.
    public func writableTile(_ session: RasterEditSession, _ key: TileKey) -> TileBuffer? {
        let id = session.rasterID
        // Read dimensions without holding a copy of the raster, so the mutation below
        // happens in place (no copy-on-write of the tile dictionary).
        guard let cols = rasters[id]?.tileColumns, let rows = rasters[id]?.tileRows else { return nil }
        guard key.x >= 0, key.y >= 0, Int(key.x) < cols, Int(key.y) < rows else { return nil }
        if session.originals[key] == nil {
            let orig = rasters[id]?.tile(key)
            orig?.freeze()
            session.originals[key] = .some(orig)
        }
        return rasters[id]?.writableTile(key)
    }

    /// Publishes live pixel changes to renderers without creating history.
    public func notifyLiveRasterChange(_ session: RasterEditSession, dirty: CGRect?) {
        rasters[session.rasterID]?.touch()
        var n = ChangeNotice()
        n.rasters = [session.rasterID]; n.dirtyRect = dirty; n.reason = .live
        renderRevision &+= 1
        onChange?(n)
    }

    /// Finishes a session, recording one undo entry covering every touched tile.
    public func commitRasterEdit(_ session: RasterEditSession, name: String, dirty: CGRect? = nil) {
        let id = session.rasterID
        guard let layout = rasters[id]?.layout else { return }
        var deltas: [TileDelta] = []
        for (key, orig) in session.originals.sorted(by: { $0.key < $1.key }) {
            var after = rasters[id]?.tile(key)
            if let a = after, layout != .gray8, a.isTransparent { after = nil; rasters[id]?.setTile(key, nil) }
            after?.freeze()
            deltas.append(TileDelta(key: key, before: orig ?? nil, after: after))
        }
        perform(name) { recordTiles(session.rasterID, deltas, dirty: dirty) }
    }

    /// Abandons a live session, restoring original tiles.
    public func cancelRasterEdit(_ session: RasterEditSession) {
        for (key, orig) in session.originals { rasters[session.rasterID]?.setTile(key, orig ?? nil) }
        notifyLiveRasterChange(session, dirty: nil)
    }
}

/// Tracks the original tiles touched during a live raster edit.
@MainActor
public final class RasterEditSession {
    public let rasterID: RasterID
    var originals: [TileKey: TileBuffer?] = [:]
    public var touchedTileCount: Int { originals.count }
    init(rasterID: RasterID) { self.rasterID = rasterID }
}
