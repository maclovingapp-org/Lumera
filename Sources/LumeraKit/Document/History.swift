import Foundation

/// A before/after pair for one tile of a raster.
public struct TileDelta: Sendable {
    public var key: TileKey
    public var before: TileBuffer?
    public var after: TileBuffer?
}

/// A compact, reversible description of one document mutation. History stores these
/// instead of full-document copies; raster edits store only the tiles they touched.
public enum DocumentChange: Sendable {
    case layer(LayerID, before: Layer?, after: Layer?)
    case roots(before: [LayerID], after: [LayerID])
    case raster(RasterID, before: RasterImage?, after: RasterImage?)
    case tiles(RasterID, [TileDelta])
    case canvas(before: CanvasSpec, after: CanvasSpec)
    case selection(before: RasterImage?, after: RasterImage?)
    case asset(AssetID, before: AssetRecord?, after: AssetRecord?)
    case savedSelections(before: [SavedSelection], after: [SavedSelection])
    case swatches(before: [Swatch], after: [Swatch])
    case metadata(before: DocumentMetadata, after: DocumentMetadata)

    /// Identity used to merge coalesced changes (e.g. many slider ticks).
    var mergeKey: String {
        switch self {
        case .layer(let id, _, _): return "layer:\(id)"
        case .roots: return "roots"
        case .raster(let id, _, _): return "raster:\(id)"
        case .tiles(let id, _): return "tiles:\(id)"
        case .canvas: return "canvas"
        case .selection: return "selection"
        case .asset(let id, _, _): return "asset:\(id)"
        case .savedSelections: return "savedSelections"
        case .swatches: return "swatches"
        case .metadata: return "metadata"
        }
    }

    /// Combines `self` (earlier) with `later`, keeping the earliest before and latest after.
    func merged(with later: DocumentChange) -> DocumentChange {
        switch (self, later) {
        case (.layer(let id, let b, _), .layer(_, _, let a)): return .layer(id, before: b, after: a)
        case (.roots(let b, _), .roots(_, let a)): return .roots(before: b, after: a)
        case (.raster(let id, let b, _), .raster(_, _, let a)): return .raster(id, before: b, after: a)
        case (.tiles(let id, let first), .tiles(_, let second)):
            var byKey: [TileKey: TileDelta] = [:]
            var order: [TileKey] = []
            for d in first { byKey[d.key] = d; order.append(d.key) }
            for d in second {
                if var e = byKey[d.key] { e.after = d.after; byKey[d.key] = e } else { byKey[d.key] = d; order.append(d.key) }
            }
            return .tiles(id, order.compactMap { byKey[$0] })
        case (.canvas(let b, _), .canvas(_, let a)): return .canvas(before: b, after: a)
        case (.selection(let b, _), .selection(_, let a)): return .selection(before: b, after: a)
        case (.asset(let id, let b, _), .asset(_, _, let a)): return .asset(id, before: b, after: a)
        case (.savedSelections(let b, _), .savedSelections(_, let a)): return .savedSelections(before: b, after: a)
        case (.swatches(let b, _), .swatches(_, let a)): return .swatches(before: b, after: a)
        case (.metadata(let b, _), .metadata(_, let a)): return .metadata(before: b, after: a)
        default: return later
        }
    }

    /// Approximate retained memory, used to bound history size.
    var byteCost: Int {
        switch self {
        case .layer: return 2048
        case .roots(let b, let a): return (b.count + a.count) * 16
        case .raster(_, let b, let a): return (b?.allocatedBytes ?? 0) + (a?.allocatedBytes ?? 0)
        case .tiles(_, let ds): return ds.reduce(0) { $0 + ($1.before?.layout.tileByteCount ?? 0) + ($1.after?.layout.tileByteCount ?? 0) }
        case .selection(let b, let a): return (b?.allocatedBytes ?? 0) + (a?.allocatedBytes ?? 0)
        default: return 1024
        }
    }
}

public struct HistoryEntry: Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let date: Date
    public internal(set) var changes: [DocumentChange]
    public let coalesceKey: String?
    public var byteCost: Int { changes.reduce(0) { $0 + $1.byteCost } }

    init(name: String, changes: [DocumentChange], coalesceKey: String?) {
        id = UUID(); self.name = name; date = Date(); self.changes = changes; self.coalesceKey = coalesceKey
    }
}

/// Linear undo history with a movable cursor and memory bounds.
public struct History: Sendable {
    public private(set) var entries: [HistoryEntry] = []
    /// Number of entries currently applied. Entries at `cursor...` are redoable.
    public private(set) var cursor: Int = 0
    public var maxEntries: Int = 200
    public var maxBytes: Int = 1 << 30
    /// True while consecutive commits with the same coalesce key merge into one entry.
    var coalescingOpen = false

    public var canUndo: Bool { cursor > 0 }
    public var canRedo: Bool { cursor < entries.count }
    public var undoName: String? { canUndo ? entries[cursor - 1].name : nil }
    public var redoName: String? { canRedo ? entries[cursor].name : nil }
    public var totalBytes: Int { entries.reduce(0) { $0 + $1.byteCost } }

    mutating func commit(_ entry: HistoryEntry) {
        if cursor < entries.count { entries.removeSubrange(cursor...) }
        if coalescingOpen, let key = entry.coalesceKey, let last = entries.last, last.coalesceKey == key {
            var merged = last
            var byKey: [String: Int] = [:]
            for (i, c) in merged.changes.enumerated() { byKey[c.mergeKey] = i }
            for c in entry.changes {
                if let i = byKey[c.mergeKey] { merged.changes[i] = merged.changes[i].merged(with: c) }
                else { byKey[c.mergeKey] = merged.changes.count; merged.changes.append(c) }
            }
            entries[entries.count - 1] = merged
        } else {
            entries.append(entry)
            coalescingOpen = entry.coalesceKey != nil
        }
        cursor = entries.count
        trim()
    }

    mutating func stepBack() -> HistoryEntry? {
        guard canUndo else { return nil }
        cursor -= 1
        coalescingOpen = false
        return entries[cursor]
    }

    mutating func stepForward() -> HistoryEntry? {
        guard canRedo else { return nil }
        let e = entries[cursor]
        cursor += 1
        coalescingOpen = false
        return e
    }

    mutating func endCoalescing() { coalescingOpen = false }

    public mutating func removeAll() { entries.removeAll(); cursor = 0; coalescingOpen = false }

    private mutating func trim() {
        while entries.count > maxEntries || (totalBytes > maxBytes && entries.count > 1) {
            entries.removeFirst()
            cursor = max(0, cursor - 1)
        }
    }
}
