import Foundation
import CoreGraphics
import CoreImage
import Accelerate
import Synchronization

/// A sparse, tiled raster. Missing tiles are implicitly filled with `defaultValue`
/// (transparent for color layouts; 0 = hidden or 255 = revealed for masks).
/// `RasterImage` is a value type; tiles are shared reference buffers governed by the
/// freeze/copy-on-write rule documented on `TileBuffer`.
public struct RasterImage: Sendable {
    public private(set) var width: Int
    public private(set) var height: Int
    public let layout: PixelLayout
    public var defaultValue: UInt8
    public private(set) var tiles: [TileKey: TileBuffer]
    /// Changes on every structural or pixel mutation performed through this value. Revisions are
    /// unique in the process, so caches can't confuse two documents that share raster IDs
    /// (a saved copy, a reverted document) or an undone state with a new one.
    public private(set) var revision: UInt64

    private static let revisionCounter = Atomic<UInt64>(1)
    private static func nextRevision() -> UInt64 { revisionCounter.add(1, ordering: .relaxed).newValue }

    public init(width: Int, height: Int, layout: PixelLayout, defaultValue: UInt8 = 0) {
        self.width = max(1, width); self.height = max(1, height)
        self.layout = layout; self.defaultValue = defaultValue
        tiles = [:]; revision = Self.nextRevision()
    }

    public var bounds: IntRect { IntRect(x: 0, y: 0, width: width, height: height) }
    public var size: CGSize { CGSize(width: width, height: height) }
    public var tileColumns: Int { (width + kTileSize - 1) / kTileSize }
    public var tileRows: Int { (height + kTileSize - 1) / kTileSize }

    /// Approximate memory used by allocated tiles.
    public var allocatedBytes: Int { tiles.count * layout.tileByteCount }

    public func tile(_ key: TileKey) -> TileBuffer? { tiles[key] }

    /// Replaces (or removes, when nil) a tile. Used by undo and file loading.
    public mutating func setTile(_ key: TileKey, _ tile: TileBuffer?) {
        tiles[key] = tile
        revision = Self.nextRevision()
    }

    /// Returns a tile that may be mutated, copying frozen tiles and allocating missing ones.
    public mutating func writableTile(_ key: TileKey) -> TileBuffer {
        if let t = tiles[key], !t.isFrozen { revision = Self.nextRevision(); return t }
        let t = tiles[key]?.copy() ?? TileBuffer(layout: layout, fill: layout == .gray8 ? defaultValue : 0)
        tiles[key] = t
        revision = Self.nextRevision()
        return t
    }

    /// Marks that pixel data changed through a previously obtained writable tile.
    public mutating func touch() { revision = Self.nextRevision() }

    /// Freezes every tile so this value can be retained safely (undo, save snapshots).
    public func freezeAll() { for t in tiles.values { t.freeze() } }

    /// Removes tiles that equal the default value to keep storage sparse.
    public mutating func compact() {
        var removed = false
        for (k, t) in tiles {
            let empty = layout == .gray8 ? t.isUniform(defaultValue) : t.isTransparent
            if empty { tiles[k] = nil; removed = true }
        }
        if removed { revision = Self.nextRevision() }
    }

    /// Bounding box of non-default content (tile-accurate refined to pixels).
    public func contentBounds() -> IntRect {
        var r = IntRect.zero
        for (k, t) in tiles {
            let tr = k.rect.intersection(bounds)
            guard !tr.isEmpty else { continue }
            let pr = Self.pixelBounds(of: t, layout: layout, defaultValue: defaultValue, tileRect: tr, origin: k.rect)
            r = r.union(pr)
        }
        return r
    }

    private static func pixelBounds(of t: TileBuffer, layout: PixelLayout, defaultValue: UInt8, tileRect: IntRect, origin: IntRect) -> IntRect {
        t.withBytes { p in
            var x0 = Int.max, y0 = Int.max, x1 = Int.min, y1 = Int.min
            let bpp = layout.bytesPerPixel
            for y in (tileRect.y - origin.y)..<(tileRect.maxY - origin.y) {
                for x in (tileRect.x - origin.x)..<(tileRect.maxX - origin.x) {
                    let o = (y * kTileSize + x) * bpp
                    let occupied: Bool
                    switch layout {
                    case .rgba8: occupied = p.load(fromByteOffset: o + 3, as: UInt8.self) != 0
                    case .rgba16f: occupied = p.load(fromByteOffset: o + 6, as: UInt16.self) & 0x7FFF != 0
                    case .gray8: occupied = p.load(fromByteOffset: o, as: UInt8.self) != defaultValue
                    }
                    if occupied { x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y) }
                }
            }
            if x0 == Int.max { return .zero }
            return IntRect(x: origin.x + x0, y: origin.y + y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        }
    }

    // MARK: Pixel access (slow path; used by tools, pickers, tests)

    /// Premultiplied RGBA (0…1) at a pixel; gray layouts return (v, v, v, v).
    public func pixel(x: Int, y: Int) -> SIMD4<Float> {
        guard x >= 0, y >= 0, x < width, y < height else { return .zero }
        let key = TileKey(x / kTileSize, y / kTileSize)
        guard let t = tiles[key] else {
            let v = layout == .gray8 ? Float(defaultValue) / 255 : 0
            return SIMD4(repeating: v)
        }
        let lx = x % kTileSize, ly = y % kTileSize
        return t.withBytes { p in PixelIO.read(p, index: ly * kTileSize + lx, layout: layout) }
    }

    /// Writes a premultiplied RGBA value (or gray `.x` for masks).
    public mutating func setPixel(x: Int, y: Int, _ v: SIMD4<Float>) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let t = writableTile(TileKey(x / kTileSize, y / kTileSize))
        let lx = x % kTileSize, ly = y % kTileSize
        t.withMutableBytes { p in PixelIO.write(p, index: ly * kTileSize + lx, layout: layout, v) }
    }

    // MARK: Contiguous regions

    /// Copies a region into a contiguous buffer with the raster's layout.
    public func read(region: IntRect) -> PixelBuffer {
        var buf = PixelBuffer(width: region.width, height: region.height, layout: layout, fill: layout == .gray8 ? defaultValue : 0)
        let bpp = layout.bytesPerPixel
        buf.withMutableBytes { dst in
            for key in region.tileKeys {
                guard let t = tiles[key] else { continue }
                let tr = key.rect.intersection(region)
                if tr.isEmpty { continue }
                t.withBytes { src in
                    for row in 0..<tr.height {
                        let sy = tr.y - key.rect.y + row, sx = tr.x - key.rect.x
                        let dy = tr.y - region.y + row, dx = tr.x - region.x
                        (dst + (dy * region.width + dx) * bpp).copyMemory(from: src + (sy * kTileSize + sx) * bpp, byteCount: tr.width * bpp)
                    }
                }
            }
        }
        return buf
    }

    /// Writes a contiguous buffer into the raster at `origin` (clipped to bounds).
    public mutating func write(_ buf: PixelBuffer, at origin: (x: Int, y: Int), skipEmpty: Bool = true) {
        precondition(buf.layout == layout)
        let region = IntRect(x: origin.x, y: origin.y, width: buf.width, height: buf.height).intersection(bounds)
        let bpp = layout.bytesPerPixel
        buf.withBytes { src in
            for key in region.tileKeys {
                let tr = key.rect.intersection(region)
                if tr.isEmpty { continue }
                if skipEmpty && tiles[key] == nil && Self.regionIsDefault(src, buf: buf, rect: tr, origin: origin, layout: layout, defaultValue: defaultValue) { continue }
                let t = writableTile(key)
                t.withMutableBytes { dst in
                    for row in 0..<tr.height {
                        let dy = tr.y - key.rect.y + row, dx = tr.x - key.rect.x
                        let sy = tr.y - origin.y + row, sx = tr.x - origin.x
                        (dst + (dy * kTileSize + dx) * bpp).copyMemory(from: src + (sy * buf.width + sx) * bpp, byteCount: tr.width * bpp)
                    }
                }
            }
        }
        revision = Self.nextRevision()
    }

    private static func regionIsDefault(_ src: UnsafeRawPointer, buf: PixelBuffer, rect: IntRect, origin: (x: Int, y: Int), layout: PixelLayout, defaultValue: UInt8) -> Bool {
        let bpp = layout.bytesPerPixel
        for row in 0..<rect.height {
            let sy = rect.y - origin.y + row, sx = rect.x - origin.x
            let p = (src + (sy * buf.width + sx) * bpp).assumingMemoryBound(to: UInt8.self)
            for i in 0..<(rect.width * bpp) {
                let expected: UInt8 = layout == .gray8 ? defaultValue : 0
                if p[i] != expected { return false }
            }
        }
        return true
    }

    /// Returns a raster with new dimensions containing this raster's pixels offset by `offset`.
    public func resizedCanvas(width w: Int, height h: Int, offset: (x: Int, y: Int)) -> RasterImage {
        var out = RasterImage(width: w, height: h, layout: layout, defaultValue: defaultValue)
        let buf = read(region: bounds)
        out.write(buf, at: offset)
        return out
    }

    // MARK: Core Graphics / Core Image bridges

    /// Creates a raster by drawing a CGImage into the storage color space.
    public init(cgImage: CGImage, layout: PixelLayout, colorSpace: CGColorSpace) {
        self.init(width: cgImage.width, height: cgImage.height, layout: layout)
        var buf = PixelBuffer(width: cgImage.width, height: cgImage.height, layout: layout)
        buf.draw(colorSpace: colorSpace) { ctx in ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)) }
        write(buf, at: (0, 0))
    }

    /// Creates a raster from a contiguous buffer.
    public init(buffer: PixelBuffer, defaultValue: UInt8 = 0) {
        self.init(width: buffer.width, height: buffer.height, layout: buffer.layout, defaultValue: defaultValue)
        write(buffer, at: (0, 0))
    }

    /// Assembles the full raster into a CGImage (used for export, thumbnails, codecs).
    public func makeCGImage(colorSpace: CGColorSpace) -> CGImage? {
        read(region: bounds).makeCGImage(colorSpace: colorSpace)
    }

    /// A lazily-evaluated Core Image image backed by a tile provider. Core Image asks the
    /// provider only for tiles intersecting the region being rendered.
    public func ciImage(colorSpace: CGColorSpace?) -> CIImage {
        let provider = RasterTileProvider(raster: self)
        let cs: CGColorSpace? = layout == .gray8 ? nil : colorSpace
        let img = CIImage(imageProvider: provider, size: width, height, format: layout.ciFormat, colorSpace: cs,
                          options: [.providerTileSize: [kTileSize, kTileSize]])
        return img
    }
}

/// Supplies tile data to Core Image. Holds an immutable map of tile references.
final class RasterTileProvider: NSObject, @unchecked Sendable {
    // @unchecked Sendable: all stored properties are immutable; TileBuffer is thread-safe.
    let tiles: [TileKey: TileBuffer]
    let layout: PixelLayout
    let defaultValue: UInt8

    init(raster: RasterImage) {
        tiles = raster.tiles; layout = raster.layout; defaultValue = raster.defaultValue
    }

    override func provideImageData(_ data: UnsafeMutableRawPointer, bytesPerRow rowbytes: Int, origin x: Int, _ y: Int, size width: Int, _ height: Int, userInfo info: Any?) {
        let bpp = layout.bytesPerPixel
        let fill: UInt8 = layout == .gray8 ? defaultValue : 0
        let region = IntRect(x: x, y: y, width: width, height: height)
        for row in 0..<height { (data + row * rowbytes).initializeMemory(as: UInt8.self, repeating: fill, count: width * bpp) }
        for key in region.tileKeys {
            guard let t = tiles[key] else { continue }
            let tr = key.rect.intersection(region)
            if tr.isEmpty { continue }
            t.withBytes { src in
                for row in 0..<tr.height {
                    let sy = tr.y - key.rect.y + row, sx = tr.x - key.rect.x
                    let dy = tr.y - y + row, dx = tr.x - x
                    (data + dy * rowbytes + dx * bpp).copyMemory(from: src + (sy * kTileSize + sx) * bpp, byteCount: tr.width * bpp)
                }
            }
        }
    }
}

/// A contiguous pixel buffer used for tool operations and codec bridging.
public struct PixelBuffer: Sendable {
    public let width: Int
    public let height: Int
    public let layout: PixelLayout
    public private(set) var storage: [UInt8]

    public init(width: Int, height: Int, layout: PixelLayout, fill: UInt8 = 0) {
        self.width = max(0, width); self.height = max(0, height); self.layout = layout
        // Always keep at least one byte so the storage base address is never nil.
        storage = [UInt8](repeating: fill, count: max(1, self.width * self.height * layout.bytesPerPixel))
    }

    public init(width: Int, height: Int, layout: PixelLayout, bytes: [UInt8]) {
        precondition(bytes.count == width * height * layout.bytesPerPixel)
        self.width = width; self.height = height; self.layout = layout; storage = bytes.isEmpty ? [0] : bytes
    }

    public var bytesPerRow: Int { width * layout.bytesPerPixel }

    public func withBytes<T>(_ body: (UnsafeRawPointer) throws -> T) rethrows -> T {
        // `storage` is never empty (see init), so the base address is always non-nil.
        try storage.withUnsafeBytes { try body($0.baseAddress.unsafelyUnwrapped) }
    }

    public mutating func withMutableBytes<T>(_ body: (UnsafeMutableRawPointer) throws -> T) rethrows -> T {
        try storage.withUnsafeMutableBytes { try body($0.baseAddress.unsafelyUnwrapped) }
    }

    public func pixel(x: Int, y: Int) -> SIMD4<Float> {
        guard x >= 0, y >= 0, x < width, y < height else { return .zero }
        return withBytes { PixelIO.read($0, index: y * width + x, layout: layout) }
    }

    public mutating func setPixel(x: Int, y: Int, _ v: SIMD4<Float>) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let w = width, l = layout
        withMutableBytes { PixelIO.write($0, index: y * w + x, layout: l, v) }
    }

    /// Bitmap info for a CGContext over this buffer.
    var cgBitmapInfo: UInt32 {
        switch layout {
        case .rgba8: return CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrderDefault.rawValue
        case .rgba16f: return CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        case .gray8: return CGImageAlphaInfo.none.rawValue
        }
    }

    var bitsPerComponent: Int { layout == .rgba16f ? 16 : 8 }

    /// Draws into the buffer with Core Graphics (top-left origin, y down).
    public mutating func draw(colorSpace: CGColorSpace? = nil, flipped: Bool = true, _ body: (CGContext) -> Void) {
        let w = width, h = height, bpr = bytesPerRow, info = cgBitmapInfo, bpc = bitsPerComponent
        let cs: CGColorSpace = layout == .gray8 ? CGColorSpaceCreateDeviceGray() : (colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        withMutableBytes { p in
            guard let ctx = CGContext(data: p, width: w, height: h, bitsPerComponent: bpc, bytesPerRow: bpr, space: cs, bitmapInfo: info) else { return }
            if flipped { ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1) }
            body(ctx)
        }
    }

    /// Wraps the buffer in a CGImage (copying the bytes).
    public func makeCGImage(colorSpace: CGColorSpace) -> CGImage? {
        let cs: CGColorSpace = layout == .gray8 ? CGColorSpaceCreateDeviceGray() : colorSpace
        guard width > 0, height > 0, let provider = CGDataProvider(data: Data(storage.prefix(width * height * layout.bytesPerPixel)) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: layout.bytesPerPixel * 8,
                       bytesPerRow: bytesPerRow, space: cs, bitmapInfo: CGBitmapInfo(rawValue: cgBitmapInfo),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Renders a CIImage region into a new buffer.
    public static func render(_ image: CIImage, rect: CGRect, layout: PixelLayout, colorSpace: CGColorSpace?, context: CIContext = RenderDevice.shared.backgroundContext) -> PixelBuffer {
        var buf = PixelBuffer(width: Int(rect.width), height: Int(rect.height), layout: layout)
        let bpr = buf.bytesPerRow
        buf.withMutableBytes { p in
            context.render(image, toBitmap: p, rowBytes: bpr, bounds: rect, format: layout.ciFormat, colorSpace: layout == .gray8 ? nil : colorSpace)
        }
        return buf
    }

    /// Converts to another layout (color ↔ gray uses luminance / alpha as noted).
    public func converted(to target: PixelLayout, grayFromAlpha: Bool = false) -> PixelBuffer {
        if target == layout { return self }
        var out = PixelBuffer(width: width, height: height, layout: target)
        let n = width * height, l = layout
        withBytes { src in
            out.withMutableBytes { dst in
                for i in 0..<n {
                    var v = PixelIO.read(src, index: i, layout: l)
                    if target == .gray8 {
                        let a = v.w
                        let lum = a > 0 ? (0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z) / a : 0
                        let g = grayFromAlpha ? a : lum * a
                        v = SIMD4(repeating: g)
                    }
                    PixelIO.write(dst, index: i, layout: target, v)
                }
            }
        }
        return out
    }
}

/// Low-level pixel encode/decode helpers.
public enum PixelIO {
    @inline(__always)
    public static func read(_ p: UnsafeRawPointer, index i: Int, layout: PixelLayout) -> SIMD4<Float> {
        switch layout {
        case .rgba8:
            let b = p.assumingMemoryBound(to: UInt8.self) + i * 4
            return SIMD4(Float(b[0]), Float(b[1]), Float(b[2]), Float(b[3])) / 255
        case .rgba16f:
            let h = p.assumingMemoryBound(to: Float16.self) + i * 4
            return SIMD4(Float(h[0]), Float(h[1]), Float(h[2]), Float(h[3]))
        case .gray8:
            let v = Float(p.load(fromByteOffset: i, as: UInt8.self)) / 255
            return SIMD4(repeating: v)
        }
    }

    @inline(__always)
    public static func write(_ p: UnsafeMutableRawPointer, index i: Int, layout: PixelLayout, _ v: SIMD4<Float>) {
        switch layout {
        case .rgba8:
            let b = p.assumingMemoryBound(to: UInt8.self) + i * 4
            let c = (simd_clamp(v, SIMD4(repeating: 0), SIMD4(repeating: 1)) * 255).rounded(.toNearestOrEven)
            b[0] = UInt8(c.x); b[1] = UInt8(c.y); b[2] = UInt8(c.z); b[3] = UInt8(c.w)
        case .rgba16f:
            let h = p.assumingMemoryBound(to: Float16.self) + i * 4
            h[0] = Float16(v.x); h[1] = Float16(v.y); h[2] = Float16(v.z); h[3] = Float16(min(max(v.w, 0), 1))
        case .gray8:
            p.storeBytes(of: UInt8(min(max(v.x, 0), 1) * 255 + 0.5), toByteOffset: i, as: UInt8.self)
        }
    }
}

import simd
