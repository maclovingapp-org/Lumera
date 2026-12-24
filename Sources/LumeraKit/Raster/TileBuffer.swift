import Foundation
import CoreImage
import os
import Synchronization

/// Edge length of a raster tile in pixels.
public let kTileSize = 256

/// Pixel storage layouts. Color layouts are premultiplied RGBA in the document's
/// storage color space; `gray8` is used for masks and selections (coverage values).
public enum PixelLayout: String, Codable, Sendable, Hashable {
    case rgba8
    case rgba16f
    case gray8

    public var bytesPerPixel: Int {
        switch self { case .rgba8: return 4; case .rgba16f: return 8; case .gray8: return 1 }
    }
    public var channels: Int { self == .gray8 ? 1 : 4 }
    public var ciFormat: CIFormat {
        switch self { case .rgba8: return .RGBA8; case .rgba16f: return .RGBAh; case .gray8: return .L8 }
    }
    public var tileByteCount: Int { kTileSize * kTileSize * bytesPerPixel }

    public init(depth: BitDepth) { self = depth == .eight ? .rgba8 : .rgba16f }
}

/// Integer tile coordinate (column, row).
public struct TileKey: Hashable, Codable, Sendable, Comparable {
    public var x: Int32
    public var y: Int32
    public init(_ x: Int, _ y: Int) { self.x = Int32(x); self.y = Int32(y) }
    public var rect: IntRect { IntRect(x: Int(x) * kTileSize, y: Int(y) * kTileSize, width: kTileSize, height: kTileSize) }
    public static func < (a: TileKey, b: TileKey) -> Bool { (a.y, a.x) < (b.y, b.x) }
}

/// Integer rectangle in pixel coordinates (top-left origin).
public struct IntRect: Hashable, Codable, Sendable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
    public static let zero = IntRect(x: 0, y: 0, width: 0, height: 0)
    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var area: Int { max(width, 0) * max(height, 0) }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    public init(enclosing r: CGRect) {
        guard !r.isNull, !r.isInfinite, r.width.isFinite, r.height.isFinite else { self = .zero; return }
        guard r.minX.isFinite, r.minY.isFinite else { self = .zero; return }
        // Far beyond any canvas, yet safe to convert and to do arithmetic with.
        func clamp(_ v: CGFloat) -> Int { Int(min(max(v, -1e9), 1e9)) }
        let x0 = clamp(floor(r.minX)), y0 = clamp(floor(r.minY))
        let x1 = clamp(ceil(r.maxX)), y1 = clamp(ceil(r.maxY))
        self.init(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    public func intersection(_ o: IntRect) -> IntRect {
        let x0 = max(x, o.x), y0 = max(y, o.y), x1 = min(maxX, o.maxX), y1 = min(maxY, o.maxY)
        return x1 > x0 && y1 > y0 ? IntRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : .zero
    }

    public func union(_ o: IntRect) -> IntRect {
        if isEmpty { return o }
        if o.isEmpty { return self }
        let x0 = min(x, o.x), y0 = min(y, o.y), x1 = max(maxX, o.maxX), y1 = max(maxY, o.maxY)
        return IntRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    public func insetBy(_ d: Int) -> IntRect { IntRect(x: x + d, y: y + d, width: width - 2 * d, height: height - 2 * d) }

    /// Keys of all tiles intersecting this rectangle.
    public var tileKeys: [TileKey] {
        guard !isEmpty else { return [] }
        let tx0 = Int(floor(Double(x) / Double(kTileSize))), ty0 = Int(floor(Double(y) / Double(kTileSize)))
        let tx1 = Int(floor(Double(maxX - 1) / Double(kTileSize))), ty1 = Int(floor(Double(maxY - 1) / Double(kTileSize)))
        var keys: [TileKey] = []
        keys.reserveCapacity((tx1 - tx0 + 1) * (ty1 - ty0 + 1))
        for ty in ty0...ty1 { for tx in tx0...tx1 { keys.append(TileKey(tx, ty)) } }
        return keys
    }
}

/// A fixed-size block of pixel memory. Tiles are shared between the live document,
/// undo history, render snapshots and save snapshots. The rule that keeps this safe:
/// **a frozen tile is never mutated again**. Anything that needs to retain a tile's
/// content (undo records, saves) freezes it; writers copy frozen tiles before mutating.
/// Pixel memory access is serialized by an internal lock so a render thread reading a
/// live (unfrozen) tile never races a paint stroke writing it.
public final class TileBuffer: @unchecked Sendable {
    // @unchecked Sendable: `bytes` is only touched inside `lock`, and `frozen`/`mutations`
    // are atomics. The allocation is owned exclusively by this object.
    public let layout: PixelLayout
    private let bytes: UnsafeMutableRawPointer
    private let lock = OSAllocatedUnfairLock()
    private let frozenFlag = Atomic<Bool>(false)
    private let mutationCounter = Atomic<UInt64>(0)
    /// Unique identity for cache keys.
    public let serial: UInt64

    private static let serialCounter = Atomic<UInt64>(1)

    public init(layout: PixelLayout, fill: UInt8 = 0) {
        self.layout = layout
        bytes = UnsafeMutableRawPointer.allocate(byteCount: layout.tileByteCount, alignment: 16)
        bytes.initializeMemory(as: UInt8.self, repeating: fill, count: layout.tileByteCount)
        serial = Self.serialCounter.add(1, ordering: .relaxed).newValue
    }

    /// Creates a tile by copying raw bytes (must be exactly `layout.tileByteCount`).
    public convenience init?(layout: PixelLayout, data: Data) {
        guard data.count == layout.tileByteCount else { return nil }
        self.init(layout: layout)
        data.withUnsafeBytes { src in
            if let base = src.baseAddress { bytes.copyMemory(from: base, byteCount: layout.tileByteCount) }
        }
    }

    deinit { bytes.deallocate() }

    public var isFrozen: Bool { frozenFlag.load(ordering: .acquiring) }
    public var mutationCount: UInt64 { mutationCounter.load(ordering: .relaxed) }
    /// Content identity used for render/proxy cache keys.
    public var contentKey: String { "\(serial).\(mutationCount)" }

    /// Marks the tile immutable. Idempotent.
    public func freeze() { frozenFlag.store(true, ordering: .releasing) }

    /// Returns an unfrozen deep copy.
    public func copy() -> TileBuffer {
        let t = TileBuffer(layout: layout)
        lock.withLock { t.bytes.copyMemory(from: bytes, byteCount: layout.tileByteCount) }
        return t
    }

    public func withBytes<T>(_ body: (UnsafeRawPointer) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body(UnsafeRawPointer(bytes))
    }

    /// Mutating access. Precondition: the tile is not frozen.
    public func withMutableBytes<T>(_ body: (UnsafeMutableRawPointer) throws -> T) rethrows -> T {
        precondition(!isFrozen, "Attempted to mutate a frozen tile")
        lock.lock(); defer { lock.unlock() }
        mutationCounter.add(1, ordering: .relaxed)
        return try body(bytes)
    }

    public var data: Data { withBytes { Data(bytes: $0, count: layout.tileByteCount) } }

    /// True when every pixel is fully transparent (color layouts) or zero (gray).
    public var isTransparent: Bool {
        withBytes { p in
            switch layout {
            case .rgba8:
                let px = p.assumingMemoryBound(to: UInt32.self)
                for i in 0..<(kTileSize * kTileSize) where px[i] & 0xFF00_0000 != 0 { return false }
                return true
            case .rgba16f:
                let px = p.assumingMemoryBound(to: UInt16.self)
                for i in 0..<(kTileSize * kTileSize) where px[i * 4 + 3] & 0x7FFF != 0 { return false }
                return true
            case .gray8:
                let px = p.assumingMemoryBound(to: UInt64.self)
                for i in 0..<(kTileSize * kTileSize / 8) where px[i] != 0 { return false }
                return true
            }
        }
    }

    /// True when every byte equals `value` (used to drop uniform mask tiles).
    public func isUniform(_ value: UInt8) -> Bool {
        withBytes { p in
            let b = p.assumingMemoryBound(to: UInt8.self)
            for i in 0..<layout.tileByteCount where b[i] != value { return false }
            return true
        }
    }
}
