import Foundation
import CoreGraphics
import Accelerate
import simd

public enum SelectionOp: String, CaseIterable, Sendable, Codable {
    case replace, add, subtract, intersect
    public var displayName: String {
        switch self {
        case .replace: return String(localized: "New Selection")
        case .add: return String(localized: "Add to Selection")
        case .subtract: return String(localized: "Subtract from Selection")
        case .intersect: return String(localized: "Intersect with Selection")
        }
    }
}

/// Selection masks are canvas-sized gray8 rasters (0 = unselected, 255 = selected).
/// A raster with `defaultValue` 255 and no tiles represents "select all" at no memory cost.
public enum SelectionEngine {

    // MARK: Construction

    public static func all(_ size: CGSize) -> RasterImage {
        RasterImage(width: Int(size.width), height: Int(size.height), layout: .gray8, defaultValue: 255)
    }

    /// Rasterizes a path (canvas coordinates) into a selection mask.
    public static func path(_ path: CGPath, canvas: CGSize, antialias: Bool = true, feather: Double = 0, evenOdd: Bool = false) -> RasterImage {
        let w = Int(canvas.width), h = Int(canvas.height)
        let bounds = IntRect(enclosing: path.boundingBoxOfPath.insetBy(dx: -2, dy: -2)).intersection(IntRect(x: 0, y: 0, width: w, height: h))
        var out = RasterImage(width: w, height: h, layout: .gray8)
        guard !bounds.isEmpty else { return out }
        var buf = PixelBuffer(width: bounds.width, height: bounds.height, layout: .gray8)
        buf.draw { ctx in
            ctx.setShouldAntialias(antialias)
            ctx.translateBy(x: CGFloat(-bounds.x), y: CGFloat(-bounds.y))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addPath(path)
            ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
        }
        out.write(buf, at: (bounds.x, bounds.y))
        return feather > 0.01 ? self.feather(out, radius: feather) : out
    }

    public static func rect(_ r: CGRect, canvas: CGSize, feather: Double = 0) -> RasterImage {
        path(CGPath(rect: r.standardized, transform: nil), canvas: canvas, antialias: false, feather: feather)
    }

    public static func ellipse(_ r: CGRect, canvas: CGSize, antialias: Bool = true, feather: Double = 0) -> RasterImage {
        path(CGPath(ellipseIn: r.standardized, transform: nil), canvas: canvas, antialias: antialias, feather: feather)
    }

    public static func polygon(_ pts: [CGPoint], canvas: CGSize, antialias: Bool = true, feather: Double = 0) -> RasterImage {
        let p = CGMutablePath()
        guard pts.count >= 3 else { return RasterImage(width: Int(canvas.width), height: Int(canvas.height), layout: .gray8) }
        p.addLines(between: pts); p.closeSubpath()
        return path(p, canvas: canvas, antialias: antialias, feather: feather)
    }

    /// Single row or column selection.
    public static func row(y: Int, canvas: CGSize) -> RasterImage { rect(CGRect(x: 0, y: CGFloat(y), width: canvas.width, height: 1), canvas: canvas) }
    public static func column(x: Int, canvas: CGSize) -> RasterImage { rect(CGRect(x: CGFloat(x), y: 0, width: 1, height: canvas.height), canvas: canvas) }

    // MARK: Boolean combination

    public static func combine(_ existing: RasterImage?, _ new: RasterImage, op: SelectionOp) -> RasterImage? {
        guard let a = existing, op != .replace else {
            if op == .subtract || op == .intersect { return existing }
            return new
        }
        let w = a.width, h = a.height
        let ab = a.read(region: a.bounds), bb = new.read(region: IntRect(x: 0, y: 0, width: w, height: h))
        var out = PixelBuffer(width: w, height: h, layout: .gray8)
        ab.withBytes { ap in bb.withBytes { bp in out.withMutableBytes { op2 in
            let x = ap.assumingMemoryBound(to: UInt8.self), y = bp.assumingMemoryBound(to: UInt8.self), o = op2.assumingMemoryBound(to: UInt8.self)
            for i in 0..<(w * h) {
                let va = UInt16(x[i]), vb = UInt16(y[i])
                switch op {
                case .add: o[i] = UInt8(max(va, vb))
                case .subtract: o[i] = UInt8(va * (255 - vb) / 255)
                case .intersect: o[i] = UInt8(min(va, vb))
                case .replace: o[i] = UInt8(vb)
                }
            }
        } } }
        return compacted(RasterImage(buffer: out))
    }

    public static func invert(_ s: RasterImage?, canvas: CGSize) -> RasterImage {
        guard let s else { return all(canvas) }
        var buf = s.read(region: s.bounds)
        let n = s.width * s.height
        buf.withMutableBytes { p in
            let b = p.assumingMemoryBound(to: UInt8.self)
            for i in 0..<n { b[i] = 255 - b[i] }
        }
        return compacted(RasterImage(buffer: buf))
    }

    /// Drops tiles that are fully unselected.
    static func compacted(_ r: RasterImage) -> RasterImage { var c = r; c.compact(); return c }

    public static func isEmpty(_ s: RasterImage?) -> Bool {
        guard let s else { return true }
        if s.defaultValue > 0 { return false }
        return s.tiles.values.allSatisfy { $0.isUniform(0) }
    }

    public static func bounds(_ s: RasterImage) -> IntRect {
        if s.defaultValue > 0 { return s.bounds }
        return s.contentBounds()
    }

    // MARK: Modification (vImage)

    static func withPlanar(_ s: RasterImage, _ body: (inout vImage_Buffer, inout vImage_Buffer) -> Void) -> RasterImage {
        var src = s.read(region: s.bounds)
        var dst = PixelBuffer(width: s.width, height: s.height, layout: .gray8)
        let w = s.width, h = s.height
        src.withMutableBytes { sp in dst.withMutableBytes { dp in
            var a = vImage_Buffer(data: sp, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
            var b = vImage_Buffer(data: dp, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
            body(&a, &b)
        } }
        return compacted(RasterImage(buffer: dst))
    }

    /// Gaussian-like feather (three tent passes).
    public static func feather(_ s: RasterImage, radius: Double) -> RasterImage {
        let k = UInt32(max(1, Int(radius.rounded()) * 2 + 1)) | 1
        return withPlanar(s) { a, b in
            vImageTentConvolve_Planar8(&a, &b, nil, 0, 0, k, k, 0, vImage_Flags(kvImageEdgeExtend))
            vImageTentConvolve_Planar8(&b, &a, nil, 0, 0, k, k, 0, vImage_Flags(kvImageEdgeExtend))
            vImageBoxConvolve_Planar8(&a, &b, nil, 0, 0, max(1, k / 2) | 1, max(1, k / 2) | 1, 0, vImage_Flags(kvImageEdgeExtend))
        }
    }

    /// Grows (positive) or shrinks (negative) the selection by `amount` pixels.
    /// Shrinking is implemented as growing the inverse, so both use the same round kernel.
    public static func expand(_ s: RasterImage, by amount: Int) -> RasterImage {
        guard amount != 0 else { return s }
        if amount < 0 {
            let inv = invert(s, canvas: CGSize(width: s.width, height: s.height))
            return invert(dilate(inv, radius: -amount), canvas: CGSize(width: s.width, height: s.height))
        }
        return dilate(s, radius: amount)
    }

    static func dilate(_ s: RasterImage, radius r: Int) -> RasterImage {
        let size = r * 2 + 1
        return withPlanar(s) { a, b in
            if r <= 12 {
                // Round structuring element: 0 = inside the disc (vImage subtracts kernel values).
                var kernel = [UInt8](repeating: 0, count: size * size)
                for y in 0..<size { for x in 0..<size {
                    let dx = x - r, dy = y - r
                    kernel[y * size + x] = dx * dx + dy * dy <= r * r ? 0 : 255
                } }
                vImageDilate_Planar8(&a, &b, 0, 0, kernel, vImagePixelCount(size), vImagePixelCount(size), vImage_Flags(kvImageEdgeExtend))
            } else {
                vImageMax_Planar8(&a, &b, nil, 0, 0, vImagePixelCount(size), vImagePixelCount(size), vImage_Flags(kvImageEdgeExtend))
            }
        }
    }

    /// Rounds off jagged edges: blur then re-threshold with a soft ramp.
    public static func smooth(_ s: RasterImage, radius: Int) -> RasterImage {
        var f = feather(s, radius: Double(max(1, radius)))
        var buf = f.read(region: f.bounds)
        let n = f.width * f.height
        buf.withMutableBytes { p in
            let b = p.assumingMemoryBound(to: UInt8.self)
            for i in 0..<n {
                let v = (Float(b[i]) / 255 - 0.5) * 4 + 0.5
                b[i] = UInt8(min(max(v, 0), 1) * 255)
            }
        }
        f = compacted(RasterImage(buffer: buf))
        return f
    }

    /// A band of `width` pixels along the selection edge.
    public static func border(_ s: RasterImage, width: Int) -> RasterImage {
        let outer = expand(s, by: max(1, width / 2 + width % 2))
        let inner = expand(s, by: -max(1, width / 2))
        return combine(outer, inner, op: .subtract) ?? outer
    }

    /// Applies an affine transform (canvas space) to the selection.
    public static func transform(_ s: RasterImage, _ t: CGAffineTransform) -> RasterImage {
        let img = s.ciImage(colorSpace: nil).yDown(height: CGFloat(s.height)).transformed(by: t)
        let buf = PixelBuffer.render(img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(s.height))),
                                     rect: CGRect(x: 0, y: 0, width: s.width, height: s.height), layout: .gray8, colorSpace: nil)
        return compacted(RasterImage(buffer: buf))
    }

    // MARK: Pixel-based selection

    /// Magic wand: selects pixels similar to the seed (contiguous flood fill or global).
    /// `source` is a canvas-space RGBA buffer; `tolerance` is 0…1.
    public static func magicWand(_ source: PixelBuffer, seed: (x: Int, y: Int), tolerance: Double, contiguous: Bool, antialias: Bool = true) -> RasterImage {
        let w = source.width, h = source.height
        var out = PixelBuffer(width: w, height: h, layout: .gray8)
        guard seed.x >= 0, seed.y >= 0, seed.x < w, seed.y < h else { return RasterImage(buffer: out) }
        let target = source.pixel(x: seed.x, y: seed.y)
        let tol = Float(tolerance)
        func similar(_ i: Int, _ p: UnsafeRawPointer) -> Bool {
            let c = PixelIO.read(p, index: i, layout: source.layout)
            let d = simd_reduce_max(simd_abs(c - target))
            return d <= tol + 1e-4
        }
        source.withBytes { sp in out.withMutableBytes { op in
            let o = op.assumingMemoryBound(to: UInt8.self)
            if !contiguous {
                for i in 0..<(w * h) where similar(i, sp) { o[i] = 255 }
                return
            }
            // Scanline flood fill.
            var stack: [(Int, Int)] = [seed]
            while let (x0, y) = stack.popLast() {
                var x = x0
                if o[y * w + x] != 0 { continue }
                while x > 0 && o[y * w + x - 1] == 0 && similar(y * w + x - 1, sp) { x -= 1 }
                var spanUp = false, spanDown = false
                while x < w && o[y * w + x] == 0 && similar(y * w + x, sp) {
                    o[y * w + x] = 255
                    if y > 0 {
                        let up = (y - 1) * w + x
                        if o[up] == 0 && similar(up, sp) { if !spanUp { stack.append((x, y - 1)); spanUp = true } } else { spanUp = false }
                    }
                    if y < h - 1 {
                        let dn = (y + 1) * w + x
                        if o[dn] == 0 && similar(dn, sp) { if !spanDown { stack.append((x, y + 1)); spanDown = true } } else { spanDown = false }
                    }
                    x += 1
                }
            }
        } }
        let r = compacted(RasterImage(buffer: out))
        return antialias ? feather(r, radius: 0.6) : r
    }

    /// Soft selection of every pixel near `color` (0…1 distance with fuzziness).
    public static func colorRange(_ source: PixelBuffer, color: SIMD4<Float>, tolerance: Double, fuzziness: Double) -> RasterImage {
        let w = source.width, h = source.height
        var out = PixelBuffer(width: w, height: h, layout: .gray8)
        let tgt = color.w > 0 ? SIMD3(color.x, color.y, color.z) / color.w : SIMD3<Float>(0, 0, 0)
        let t0 = Float(tolerance * (1 - fuzziness)), t1 = Float(max(tolerance, 0.001))
        source.withBytes { sp in out.withMutableBytes { op in
            let o = op.assumingMemoryBound(to: UInt8.self)
            for i in 0..<(w * h) {
                let c = PixelIO.read(sp, index: i, layout: source.layout)
                guard c.w > 0.004 else { continue }
                let u = SIMD3(c.x, c.y, c.z) / c.w
                let d = simd_distance(u, tgt) / 1.732
                let v: Float = d <= t0 ? 1 : (d >= t1 ? 0 : 1 - (d - t0) / max(t1 - t0, 1e-4))
                o[i] = UInt8(v * c.w * 255)
            }
        } }
        return compacted(RasterImage(buffer: out))
    }

    /// Selection from an image's alpha (e.g. a rendered layer).
    public static func fromAlpha(_ source: PixelBuffer) -> RasterImage {
        compacted(RasterImage(buffer: source.converted(to: .gray8, grayFromAlpha: true)))
    }

    /// Quick Selection brush dab: grows a region from the brush center using the colors
    /// under the brush, stopping at edges. Returns the updated selection.
    public static func quickSelect(_ source: PixelBuffer, existing: RasterImage?, center: CGPoint, radius: Double, subtract: Bool) -> RasterImage {
        let w = source.width, h = source.height
        let r = max(2, Int(radius))
        let window = IntRect(x: Int(center.x) - r * 3, y: Int(center.y) - r * 3, width: r * 6, height: r * 6).intersection(IntRect(x: 0, y: 0, width: w, height: h))
        guard !window.isEmpty else { return existing ?? RasterImage(width: w, height: h, layout: .gray8) }
        // Statistics of the brushed area.
        var mean = SIMD4<Float>.zero, sq = SIMD4<Float>.zero, n: Float = 0
        for y in max(0, Int(center.y) - r)..<min(h, Int(center.y) + r) {
            for x in max(0, Int(center.x) - r)..<min(w, Int(center.x) + r) where (x - Int(center.x)) * (x - Int(center.x)) + (y - Int(center.y)) * (y - Int(center.y)) <= r * r {
                let c = source.pixel(x: x, y: y); mean += c; sq += c * c; n += 1
            }
        }
        guard n > 0 else { return existing ?? RasterImage(width: w, height: h, layout: .gray8) }
        mean /= n
        let variance = simd_max(sq / n - mean * mean, SIMD4(repeating: 0))
        let tol = min(0.35, max(0.06, simd_reduce_max(variance.squareRoot()) * 2.5 + 0.05))
        var local = PixelBuffer(width: window.width, height: window.height, layout: .gray8)
        let seedX = Int(center.x) - window.x, seedY = Int(center.y) - window.y
        var stack = [(seedX, seedY)]
        local.withMutableBytes { lp in
            let o = lp.assumingMemoryBound(to: UInt8.self)
            while let (x, y) = stack.popLast() {
                guard x >= 0, y >= 0, x < window.width, y < window.height else { continue }
                let i = y * window.width + x
                if o[i] != 0 { continue }
                let c = source.pixel(x: x + window.x, y: y + window.y)
                if simd_reduce_max(simd_abs(c - mean)) > tol { continue }
                o[i] = 255
                stack.append((x + 1, y)); stack.append((x - 1, y)); stack.append((x, y + 1)); stack.append((x, y - 1))
            }
        }
        var region = RasterImage(width: w, height: h, layout: .gray8)
        region.write(local, at: (window.x, window.y))
        region = feather(region, radius: 0.8)
        return combine(existing, region, op: subtract ? .subtract : .add) ?? region
    }

    // MARK: Edge-aware refinement (Select and Mask)

    /// Fast guided filter (He & Sun) refining a mask so edges follow image structure
    /// (hair, fur, translucent boundaries). `radius` in pixels, `epsilon` controls edge
    /// sensitivity. Runs at reduced resolution for large canvases and upsamples a/b.
    public static func refine(_ mask: RasterImage, guide: PixelBuffer, radius: Int, epsilon: Float = 1e-3, contrast: Float = 0, shiftEdge: Float = 0) -> RasterImage {
        let w = mask.width, h = mask.height
        let maxPixels = 4_000_000
        let s = max(1, Int(ceil(sqrt(Double(w * h) / Double(maxPixels)))))
        let lw = (w + s - 1) / s, lh = (h + s - 1) / s
        // Downsample guide (luma) and mask.
        var I = [Float](repeating: 0, count: lw * lh), P = [Float](repeating: 0, count: lw * lh)
        let mbuf = mask.read(region: mask.bounds)
        for y in 0..<lh { for x in 0..<lw {
            var gi: Float = 0, mi: Float = 0, c: Float = 0
            for dy in 0..<s { for dx in 0..<s {
                let sx = x * s + dx, sy = y * s + dy
                guard sx < w, sy < h else { continue }
                let g = guide.pixel(x: sx, y: sy)
                gi += g.w > 0 ? (0.299 * g.x + 0.587 * g.y + 0.114 * g.z) / g.w : 0
                mi += mbuf.pixel(x: sx, y: sy).x
                c += 1
            } }
            I[y * lw + x] = gi / max(c, 1); P[y * lw + x] = mi / max(c, 1)
        } }
        let r = max(1, radius / s)
        let meanI = boxFilter(I, lw, lh, r), meanP = boxFilter(P, lw, lh, r)
        let corrI = boxFilter(zip(I, I).map(*), lw, lh, r), corrIP = boxFilter(zip(I, P).map(*), lw, lh, r)
        var A = [Float](repeating: 0, count: lw * lh), B = A
        for i in 0..<(lw * lh) {
            let varI = corrI[i] - meanI[i] * meanI[i]
            let cov = corrIP[i] - meanI[i] * meanP[i]
            A[i] = cov / (varI + epsilon)
            B[i] = meanP[i] - A[i] * meanI[i]
        }
        let mA = boxFilter(A, lw, lh, r), mB = boxFilter(B, lw, lh, r)
        var out = PixelBuffer(width: w, height: h, layout: .gray8)
        out.withMutableBytes { op in
            let o = op.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                let fy = min(Float(lh - 1), max(0, (Float(y) + 0.5) / Float(s) - 0.5))
                let y0 = Int(fy), y1 = min(lh - 1, y0 + 1), ty = fy - Float(y0)
                for x in 0..<w {
                    let fx = min(Float(lw - 1), max(0, (Float(x) + 0.5) / Float(s) - 0.5))
                    let x0 = Int(fx), x1 = min(lw - 1, x0 + 1), tx = fx - Float(x0)
                    func bl(_ a: [Float]) -> Float {
                        let top = a[y0 * lw + x0] * (1 - tx) + a[y0 * lw + x1] * tx
                        let bot = a[y1 * lw + x0] * (1 - tx) + a[y1 * lw + x1] * tx
                        return top * (1 - ty) + bot * ty
                    }
                    let g = guide.pixel(x: x, y: y)
                    let lum = g.w > 0 ? (0.299 * g.x + 0.587 * g.y + 0.114 * g.z) / g.w : 0
                    var q = bl(mA) * lum + bl(mB) + shiftEdge
                    if contrast > 0 { q = (q - 0.5) * (1 + contrast * 4) + 0.5 }
                    o[y * w + x] = UInt8(min(max(q, 0), 1) * 255)
                }
            }
        }
        return compacted(RasterImage(buffer: out))
    }

    /// O(N) box filter using a summed-area table.
    static func boxFilter(_ a: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var sat = [Double](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row: Double = 0
            for x in 0..<w { row += Double(a[y * w + x]); sat[(y + 1) * (w + 1) + x + 1] = sat[y * (w + 1) + x + 1] + row }
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - r), y1 = min(h - 1, y + r)
            for x in 0..<w {
                let x0 = max(0, x - r), x1 = min(w - 1, x + r)
                let sum = sat[(y1 + 1) * (w + 1) + x1 + 1] - sat[y0 * (w + 1) + x1 + 1] - sat[(y1 + 1) * (w + 1) + x0] + sat[y0 * (w + 1) + x0]
                out[y * w + x] = Float(sum / Double((y1 - y0 + 1) * (x1 - x0 + 1)))
            }
        }
        return out
    }

    /// Removes background color fringing along mask edges ("edge decontamination"):
    /// semi-transparent edge pixels take the color of the nearest fully-selected interior.
    public static func decontaminate(_ image: PixelBuffer, mask: RasterImage, amount: Float) -> PixelBuffer {
        let w = image.width, h = image.height
        var out = image
        let m = mask.read(region: IntRect(x: 0, y: 0, width: w, height: h))
        // Interior color field: blur of color weighted by mask².
        var colors = [SIMD4<Float>](repeating: .zero, count: w * h)
        for i in 0..<(w * h) {
            let a = m.pixel(x: i % w, y: i / w).x
            let c = image.pixel(x: i % w, y: i / w)
            let wgt = a > 0.95 ? Float(1) : 0
            colors[i] = SIMD4(c.x * wgt, c.y * wgt, c.z * wgt, c.w * wgt)
        }
        let blurred = BoxBlur.blur(colors, width: w, height: h, radius: 6)
        out.withMutableBytes { op in
            for i in 0..<(w * h) {
                let a = m.pixel(x: i % w, y: i / w).x
                guard a > 0.02, a < 0.95 else { continue }
                let b = blurred[i]
                guard b.w > 0.01 else { continue }
                let interior = SIMD3(b.x, b.y, b.z) / b.w
                let c = image.pixel(x: i % w, y: i / w)
                let u = c.w > 0 ? SIMD3(c.x, c.y, c.z) / c.w : interior
                let fixed = u + (interior - u) * amount * (1 - a)
                PixelIO.write(op, index: i, layout: image.layout, SIMD4(fixed * c.w, c.w))
            }
        }
        return out
    }
}

/// Gradient-magnitude map used by the magnetic (edge-aware) lasso.
public struct EdgeMap: Sendable {
    public let width: Int, height: Int, scale: Int
    let magnitude: [Float]

    public init(source: PixelBuffer) {
        let s = max(1, Int(ceil(sqrt(Double(source.width * source.height) / 4_000_000))))
        scale = s
        width = source.width / s; height = source.height / s
        var lum = [Float](repeating: 0, count: max(1, width * height))
        for y in 0..<height { for x in 0..<width {
            let c = source.pixel(x: x * s, y: y * s)
            lum[y * width + x] = c.w > 0 ? (0.299 * c.x + 0.587 * c.y + 0.114 * c.z) : 0
        } }
        var mag = [Float](repeating: 0, count: max(1, width * height))
        if width > 2 && height > 2 {
            for y in 1..<(height - 1) { for x in 1..<(width - 1) {
                let i = y * width + x
                let gx = lum[i - width + 1] + 2 * lum[i + 1] + lum[i + width + 1] - lum[i - width - 1] - 2 * lum[i - 1] - lum[i + width - 1]
                let gy = lum[i + width - 1] + 2 * lum[i + width] + lum[i + width + 1] - lum[i - width - 1] - 2 * lum[i - width] - lum[i - width + 1]
                mag[i] = (gx * gx + gy * gy).squareRoot()
            } }
        }
        magnitude = mag
    }

    /// Snaps a canvas point to the strongest edge within `radius` pixels.
    public func snap(_ p: CGPoint, radius: Double) -> CGPoint {
        let cx = Int(p.x) / scale, cy = Int(p.y) / scale, r = max(1, Int(radius) / scale)
        var best = (cx, cy), bestV: Float = -1
        for y in max(1, cy - r)...max(1, min(height - 2, cy + r)) where height > 2 {
            for x in max(1, cx - r)...max(1, min(width - 2, cx + r)) where width > 2 {
                let d2 = Float((x - cx) * (x - cx) + (y - cy) * (y - cy))
                let v = magnitude[y * width + x] - d2 * 0.002
                if v > bestV { bestV = v; best = (x, y) }
            }
        }
        return bestV > 0.05 ? CGPoint(x: best.0 * scale, y: best.1 * scale) : p
    }
}
