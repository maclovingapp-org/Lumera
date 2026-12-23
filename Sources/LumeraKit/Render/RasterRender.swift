import Foundation
import CoreImage
import CoreGraphics

/// Renders Core Image graphs into tiled rasters and contiguous buffers.
public enum RasterRender {
    /// Renders a y-down render-space image covering `size` into a tiled raster.
    /// Tiles are rendered concurrently; fully transparent tiles are dropped.
    public static func raster(from image: CIImage, size: CGSize, layout: PixelLayout, colorSpace: CGColorSpace?,
                              context: CIContext = RenderDevice.shared.backgroundContext) -> RasterImage {
        let w = Int(size.width), h = Int(size.height)
        var out = RasterImage(width: w, height: h, layout: layout)
        let flipped = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(h)))
        let ext = image.extent.isInfinite ? CGRect(x: 0, y: 0, width: w, height: h) : image.extent
        let keys = IntRect(enclosing: ext).intersection(IntRect(x: 0, y: 0, width: w, height: h)).tileKeys
        let results = UnsafeSendableArray<TileBuffer>(count: keys.count)
        let cs = layout == .gray8 ? nil : colorSpace
        LumeraTrace.interval("RenderToRaster") {
            DispatchQueue.concurrentPerform(iterations: keys.count) { i in
                let k = keys[i]
                let tr = k.rect.intersection(IntRect(x: 0, y: 0, width: w, height: h))
                let tile = TileBuffer(layout: layout)
                let ciRect = CGRect(x: tr.x, y: h - tr.y - tr.height, width: tr.width, height: tr.height)
                tile.withMutableBytes { p in
                    context.render(flipped, toBitmap: p, rowBytes: kTileSize * layout.bytesPerPixel, bounds: ciRect, format: layout.ciFormat, colorSpace: cs)
                }
                if layout == .gray8 ? !tile.isUniform(0) : !tile.isTransparent { results.set(i, tile) }
            }
        }
        for (i, k) in keys.enumerated() { if let t = results.get(i) { out.setTile(k, t) } }
        return out
    }

    /// Renders a region of a y-down image into a contiguous buffer (top row first).
    public static func buffer(from image: CIImage, rect: CGRect, layout: PixelLayout, colorSpace: CGColorSpace?,
                              context: CIContext = RenderDevice.shared.backgroundContext) -> PixelBuffer {
        let flipped = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY))
        return PixelBuffer.render(flipped, rect: rect, layout: layout, colorSpace: layout == .gray8 ? nil : colorSpace, context: context)
    }

    /// Renders a y-down image to a CGImage.
    public static func cgImage(from image: CIImage, rect: CGRect, colorSpace: CGColorSpace, depth: BitDepth = .eight,
                               context: CIContext = RenderDevice.shared.backgroundContext) -> CGImage? {
        let flipped = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY))
        return context.createCGImage(flipped, from: rect, format: depth == .eight ? .RGBA8 : .RGBAh, colorSpace: colorSpace)
    }

    /// Resampling algorithms offered for image resizing.
    public enum Resampling: String, CaseIterable, Sendable, Identifiable {
        case nearest, bilinear, bicubic, lanczos
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .nearest: return String(localized: "Nearest Neighbor (hard edges)")
            case .bilinear: return String(localized: "Bilinear (fast)")
            case .bicubic: return String(localized: "Bicubic (smooth)")
            case .lanczos: return String(localized: "Lanczos (sharpest)")
            }
        }
    }

    /// Scales a y-down image by (sx, sy) with the chosen algorithm.
    public static func scale(_ img: CIImage, sx: CGFloat, sy: CGFloat, method: Resampling) -> CIImage {
        switch method {
        case .nearest: return img.samplingNearest().transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        case .bilinear: return img.samplingLinear().transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        case .bicubic:
            return img.applyingFilter("CIBicubicScaleTransform", parameters: ["inputScale": sy, "inputAspectRatio": sx / max(sy, 1e-6), "inputB": 0, "inputC": 0.75])
        case .lanczos:
            return img.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": sy, "inputAspectRatio": sx / max(sy, 1e-6)])
        }
    }
}

extension DocumentPackage {
    /// The stored Quick Look image, or — for packages saved without one (older documents,
    /// external tools) — the composite rendered at `maxSide`. Used by the Quick Look extensions.
    public static func displayImage(at url: URL, maxSide: Double, preferPreview: Bool = false) -> CGImage? {
        if let stored = thumbnail(at: url, preferPreview: preferPreview) { return stored }
        guard let r = try? read(from: url) else { return nil }
        let snap = r.snapshot
        let s = min(1, maxSide / Double(max(snap.canvas.width, snap.canvas.height, 1)))
        let rect = CGRect(x: 0, y: 0, width: max(1, (Double(snap.canvas.width) * s).rounded()), height: max(1, (Double(snap.canvas.height) * s).rounded()))
        return RasterRender.cgImage(from: Compositor.shared.render(snap, RenderRequest(scale: s)).cropped(to: rect), rect: rect,
                                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
    }
}
