import Foundation
import Synchronization
import Dispatch

/// Mipmapped display proxies for raster layers. Each level halves the resolution with a
/// 2×2 box filter on premultiplied pixels. Levels are rebuilt incrementally: a proxy tile
/// is recomputed only when one of its four source tiles changed (tracked by content keys).
public final class ProxyPyramid: Sendable {
    public static let shared = ProxyPyramid()

    struct Level {
        var image: RasterImage
        /// Signature of the source tiles each proxy tile was built from.
        var signatures: [TileKey: String]
    }

    private let store = Mutex<[RasterID: [Int: Level]]>([:])

    /// Proxy level for a render scale (0 = full resolution).
    public static func level(forScale s: Double) -> Int {
        guard s > 0, s < 0.5 else { return 0 }
        return min(4, Int(floor(log2(1 / s))))
    }

    public func removeAll() { store.withLock { $0.removeAll() } }
    public func remove(_ id: RasterID) { _ = store.withLock { $0.removeValue(forKey: id) } }

    /// Returns (building or refreshing as needed) the proxy for `level` ≥ 1.
    public func proxy(_ r: RasterImage, id: RasterID, level: Int) -> RasterImage? {
        guard level >= 1, r.layout != .gray8 else { return nil }
        var source = r
        for l in 1...level {
            let existing = store.withLock { $0[id]?[l] }
            let updated = Self.downsample(source, previous: existing)
            store.withLock { dict in
                var levels = dict[id] ?? [:]
                levels[l] = updated
                dict[id] = levels
            }
            source = updated.image
        }
        return source
    }

    static func signature(_ src: RasterImage, _ keys: [TileKey]) -> String {
        keys.map { src.tile($0)?.contentKey ?? "-" }.joined(separator: ",")
    }

    static func downsample(_ src: RasterImage, previous: Level?) -> Level {
        let w = max(1, (src.width + 1) / 2), h = max(1, (src.height + 1) / 2)
        var out: RasterImage
        var sigs: [TileKey: String]
        if let p = previous, p.image.width == w, p.image.height == h {
            out = p.image; sigs = p.signatures
        } else {
            out = RasterImage(width: w, height: h, layout: src.layout); sigs = [:]
        }
        // Destination tiles that could contain content: those whose 2×2 source block has any tile.
        var candidates = Set<TileKey>()
        for k in src.tiles.keys { candidates.insert(TileKey(Int(k.x) / 2, Int(k.y) / 2)) }
        for k in sigs.keys { candidates.insert(k) }
        // Work out which destination tiles changed, then downsample them in parallel.
        var jobs: [(TileKey, [TileKey])] = []
        for dk in candidates {
            let srcKeys = [TileKey(Int(dk.x) * 2, Int(dk.y) * 2), TileKey(Int(dk.x) * 2 + 1, Int(dk.y) * 2),
                           TileKey(Int(dk.x) * 2, Int(dk.y) * 2 + 1), TileKey(Int(dk.x) * 2 + 1, Int(dk.y) * 2 + 1)]
            let sig = signature(src, srcKeys)
            if sigs[dk] == sig { continue }
            sigs[dk] = sig
            if srcKeys.allSatisfy({ src.tile($0) == nil }) { out.setTile(dk, nil); continue }
            jobs.append((dk, srcKeys))
        }
        let built = Mutex<[TileKey: TileBuffer]>([:])
        let layout = src.layout
        let work = jobs
        DispatchQueue.concurrentPerform(iterations: work.count) { i in
            let (dk, srcKeys) = work[i]
            let tile = TileBuffer(layout: layout)
            tile.withMutableBytes { dst in
                for (qi, sk) in srcKeys.enumerated() {
                    guard let st = src.tile(sk) else { continue }
                    let ox = (qi % 2) * (kTileSize / 2), oy = (qi / 2) * (kTileSize / 2)
                    st.withBytes { sp in boxDown(sp, dst, ox: ox, oy: oy, layout: layout) }
                }
            }
            tile.freeze()
            built.withLock { $0[dk] = tile }
        }
        for (dk, tile) in built.withLock({ $0 }) { out.setTile(dk, tile) }
        return Level(image: out, signatures: sigs)
    }

    /// 2×2 box filter of one source tile into a quadrant of the destination tile.
    static func boxDown(_ sp: UnsafeRawPointer, _ dp: UnsafeMutableRawPointer, ox: Int, oy: Int, layout: PixelLayout) {
        let half = kTileSize / 2
        switch layout {
        case .rgba8:
            let s = sp.assumingMemoryBound(to: UInt8.self), d = dp.assumingMemoryBound(to: UInt8.self)
            for y in 0..<half {
                let r0 = (2 * y) * kTileSize * 4, r1 = (2 * y + 1) * kTileSize * 4
                let drow = ((oy + y) * kTileSize + ox) * 4
                for x in 0..<half {
                    let a = r0 + x * 8, b = r1 + x * 8, o = drow + x * 4
                    for c in 0..<4 {
                        let sum = UInt16(s[a + c]) + UInt16(s[a + 4 + c]) + UInt16(s[b + c]) + UInt16(s[b + 4 + c])
                        d[o + c] = UInt8((sum + 2) / 4)
                    }
                }
            }
        case .rgba16f:
            let s = sp.assumingMemoryBound(to: Float16.self), d = dp.assumingMemoryBound(to: Float16.self)
            for y in 0..<half {
                let r0 = (2 * y) * kTileSize * 4, r1 = (2 * y + 1) * kTileSize * 4
                let drow = ((oy + y) * kTileSize + ox) * 4
                for x in 0..<half {
                    let a = r0 + x * 8, b = r1 + x * 8, o = drow + x * 4
                    for c in 0..<4 {
                        let sum = Float(s[a + c]) + Float(s[a + 4 + c]) + Float(s[b + c]) + Float(s[b + 4 + c])
                        d[o + c] = Float16(sum * 0.25)
                    }
                }
            }
        case .gray8:
            let s = sp.assumingMemoryBound(to: UInt8.self), d = dp.assumingMemoryBound(to: UInt8.self)
            for y in 0..<half {
                for x in 0..<half {
                    let sum = UInt16(s[(2 * y) * kTileSize + 2 * x]) + UInt16(s[(2 * y) * kTileSize + 2 * x + 1]) + UInt16(s[(2 * y + 1) * kTileSize + 2 * x]) + UInt16(s[(2 * y + 1) * kTileSize + 2 * x + 1])
                    d[(oy + y) * kTileSize + ox + x] = UInt8((sum + 2) / 4)
                }
            }
        }
    }
}
