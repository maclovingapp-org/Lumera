import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import Synchronization

/// Bounded LRU cache for rendered intermediates (vector/text rasterizations, decoded
/// assets). Responds to memory pressure through `QualityGovernor`.
public final class RenderCache: Sendable {
    public static let shared = RenderCache()

    private struct Entry { var image: CIImage; var cost: Int; var tick: UInt64; var slot: String? }
    private struct State { var entries: [String: Entry] = [:]; var slots: [String: String] = [:]; var total = 0; var tick: UInt64 = 0; var hits = 0; var misses = 0 }
    private let state = Mutex(State())

    private init() {
        QualityGovernor.shared.observe { [weak self] tier in if tier > .full { self?.trim(to: QualityGovernor.shared.cacheBudgetBytes / 2) } }
    }

    public func image(_ key: String) -> CIImage? {
        state.withLock { s in
            s.tick &+= 1
            if var e = s.entries[key] { e.tick = s.tick; s.entries[key] = e; s.hits += 1; return e.image }
            s.misses += 1
            return nil
        }
    }

    /// `slot` marks entries that replace each other: storing a new one drops the previous one.
    /// Raster images use it, because every entry keeps that version's pixels in memory.
    public func store(_ key: String, _ image: CIImage, cost: Int, slot: String? = nil) {
        let budget = QualityGovernor.shared.cacheBudgetBytes
        state.withLock { s in
            s.tick &+= 1
            if let old = s.entries[key] { s.total -= old.cost }
            if let slot {
                if let old = s.slots[slot], old != key, let e = s.entries.removeValue(forKey: old) { s.total -= e.cost }
                s.slots[slot] = key
            }
            s.entries[key] = Entry(image: image, cost: cost, tick: s.tick, slot: slot)
            s.total += cost
        }
        trim(to: budget)
    }

    public func trim(to budget: Int) {
        state.withLock { s in
            guard s.total > budget else { return }
            let sorted = s.entries.sorted { $0.value.tick < $1.value.tick }
            for (k, e) in sorted where s.total > budget {
                s.entries[k] = nil
                if let slot = e.slot, s.slots[slot] == k { s.slots[slot] = nil }
                s.total -= e.cost
            }
        }
    }

    /// Drops the entries whose key contains one of `ids` (layers and rasters of a closed document).
    func remove(matching ids: Set<UUID>) {
        state.withLock { s in
            for (k, e) in s.entries where k.split(separator: ":").contains(where: { UUID(uuidString: String($0)).map(ids.contains) ?? false }) {
                s.entries[k] = nil
                s.total -= e.cost
                if let slot = e.slot, s.slots[slot] == k { s.slots[slot] = nil }
            }
        }
    }

    /// Releases everything the shared caches hold for a document that was closed.
    public static func release(_ snap: DocumentSnapshot) {
        shared.remove(matching: Set(snap.rasters.keys).union(snap.layers.keys))
        for id in snap.rasters.keys { ProxyPyramid.shared.remove(id) }
        for id in snap.assets.keys {
            AssetImageCache.shared.invalidate(id)
            VideoFrameCache.shared.remove(id)
            RawCodec.invalidate(id)
        }
    }

    public func removeAll() { state.withLock { $0 = State() } }

    public var statistics: (entries: Int, bytes: Int, hits: Int, misses: Int) {
        state.withLock { ($0.entries.count, $0.total, $0.hits, $0.misses) }
    }
}

/// Decoded CGImages for placed/image-fill assets, keyed by asset ID.
public final class AssetImageCache: Sendable {
    public static let shared = AssetImageCache()
    private let images = Mutex<[AssetID: CGImage]>([:])
    private let pdfs = Mutex<[AssetID: PDFBox]>([:])

    public func image(for record: AssetRecord, store: AssetStore) -> CGImage? {
        if let i = images.withLock({ $0[record.id] }) { return i }
        guard let data = try? store.data(for: record),
              let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        images.withLock { $0[record.id] = img }
        return img
    }

    public func pdf(for record: AssetRecord, store: AssetStore) -> CGPDFDocument? {
        if let d = pdfs.withLock({ $0[record.id] }) { return d.document }
        guard let data = try? store.data(for: record), let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return nil }
        let box = PDFBox(doc)
        pdfs.withLock { $0[record.id] = box }
        return doc
    }

    public func invalidate(_ id: AssetID) {
        images.withLock { $0[id] = nil }
        pdfs.withLock { $0[id] = nil }
    }
}

/// Holds a parsed PDF. CGPDFDocument is immutable after creation and Core Graphics documents
/// it as safe to draw from multiple threads.
final class PDFBox: @unchecked Sendable {
    let document: CGPDFDocument
    init(_ d: CGPDFDocument) { document = d }
}
