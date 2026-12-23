import Foundation
import CoreImage
import CoreGraphics

/// Liquify warp brushes operating on a nondestructive displacement field.
/// The field stores backward offsets: output(p) = input(p + d(p)).
public enum Liquify {
    public enum Brush: String, CaseIterable, Sendable, Identifiable {
        case push, twirlClockwise, twirlCounterclockwise, pinch, bloat, reconstruct, freeze, thaw
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .push: return String(localized: "Push")
            case .twirlClockwise: return String(localized: "Twirl Right")
            case .twirlCounterclockwise: return String(localized: "Twirl Left")
            case .pinch: return String(localized: "Pinch")
            case .bloat: return String(localized: "Bloat")
            case .reconstruct: return String(localized: "Reconstruct")
            case .freeze: return String(localized: "Freeze")
            case .thaw: return String(localized: "Thaw")
            }
        }
        public var symbol: String {
            switch self {
            case .push: return "hand.point.up.left"
            case .twirlClockwise: return "arrow.clockwise"
            case .twirlCounterclockwise: return "arrow.counterclockwise"
            case .pinch: return "arrow.down.right.and.arrow.up.left"
            case .bloat: return "arrow.up.left.and.arrow.down.right"
            case .reconstruct: return "arrow.uturn.backward"
            case .freeze: return "snowflake"
            case .thaw: return "sun.max"
            }
        }
    }

    /// Applies one brush dab to the field. `center`/`delta` are layer-local pixels.
    public static func dab(_ field: inout LiquifyField, brush: Brush, center: CGPoint, delta: CGVector, radius: Double, pressure: Double) {
        let spacingX = field.extent.width / CGFloat(field.columns - 1), spacingY = field.extent.height / CGFloat(field.rows - 1)
        let r = CGFloat(max(1, radius))
        let c0 = max(0, Int(floor((center.x - r - field.extent.minX) / spacingX)))
        let c1 = min(field.columns - 1, Int(ceil((center.x + r - field.extent.minX) / spacingX)))
        let r0 = max(0, Int(floor((center.y - r - field.extent.minY) / spacingY)))
        let r1 = min(field.rows - 1, Int(ceil((center.y + r - field.extent.minY) / spacingY)))
        guard c0 <= c1, r0 <= r1 else { return }
        let strength = Float(min(max(pressure, 0), 1))
        let original = field.offsets
        for row in r0...r1 {
            for col in c0...c1 {
                let px = field.extent.minX + CGFloat(col) * spacingX, py = field.extent.minY + CGFloat(row) * spacingY
                let dx = px - center.x, dy = py - center.y
                let d = sqrt(dx * dx + dy * dy)
                if d > r { continue }
                // Smooth falloff (cosine window).
                var w = Float(0.5 + 0.5 * cos(Double(d / r) * .pi)) * strength
                let vi = row * field.columns + col
                if brush == .freeze { field.freeze[vi] = min(1, field.freeze[vi] + w); continue }
                if brush == .thaw { field.freeze[vi] = max(0, field.freeze[vi] - w); continue }
                w *= (1 - field.freeze[vi])
                if w <= 0 { continue }
                let oi = vi * 2
                var ox = field.offsets[oi], oy = field.offsets[oi + 1]
                switch brush {
                case .push:
                    // Sample the existing field upstream so repeated pushes accumulate smoothly.
                    let (ux, uy) = sample(original, field, x: px - delta.dx * CGFloat(w), y: py - delta.dy * CGFloat(w))
                    ox = ux - Float(delta.dx) * w; oy = uy - Float(delta.dy) * w
                case .twirlClockwise, .twirlCounterclockwise:
                    let angle = Double(w) * 0.08 * (brush == .twirlClockwise ? -1 : 1)
                    let cs = CGFloat(cos(angle)), sn = CGFloat(sin(angle))
                    let rx = dx * cs - dy * sn, ry = dx * sn + dy * cs
                    ox += Float(rx - dx); oy += Float(ry - dy)
                case .pinch:
                    ox += Float(dx) * w * 0.04; oy += Float(dy) * w * 0.04
                case .bloat:
                    ox -= Float(dx) * w * 0.04; oy -= Float(dy) * w * 0.04
                case .reconstruct:
                    ox *= (1 - w * 0.15); oy *= (1 - w * 0.15)
                case .freeze, .thaw: break
                }
                field.offsets[oi] = ox; field.offsets[oi + 1] = oy
            }
        }
    }

    /// Bilinear sample of the field at a local position.
    static func sample(_ offsets: [Float], _ f: LiquifyField, x: CGFloat, y: CGFloat) -> (Float, Float) {
        let gx = Float((x - f.extent.minX) / (f.extent.width / CGFloat(f.columns - 1)))
        let gy = Float((y - f.extent.minY) / (f.extent.height / CGFloat(f.rows - 1)))
        let x0 = max(0, min(f.columns - 1, Int(floor(gx)))), y0 = max(0, min(f.rows - 1, Int(floor(gy))))
        let x1 = min(f.columns - 1, x0 + 1), y1 = min(f.rows - 1, y0 + 1)
        let tx = max(0, min(1, gx - Float(x0))), ty = max(0, min(1, gy - Float(y0)))
        func at(_ c: Int, _ r: Int) -> (Float, Float) { let i = (r * f.columns + c) * 2; return (offsets[i], offsets[i + 1]) }
        let a = at(x0, y0), b = at(x1, y0), c = at(x0, y1), d = at(x1, y1)
        let top = (a.0 + (b.0 - a.0) * tx, a.1 + (b.1 - a.1) * tx), bot = (c.0 + (d.0 - c.0) * tx, c.1 + (d.1 - c.1) * tx)
        return (top.0 + (bot.0 - top.0) * ty, top.1 + (bot.1 - top.1) * ty)
    }

    /// Displacement field as a float image in layer-local (y-down) space.
    static func fieldImage(_ f: LiquifyField) -> CIImage {
        var data = [Float](repeating: 0, count: f.columns * f.rows * 4)
        for i in 0..<(f.columns * f.rows) { data[i * 4] = f.offsets[i * 2]; data[i * 4 + 1] = f.offsets[i * 2 + 1]; data[i * 4 + 3] = 1 }
        let bytes = data.withUnsafeBufferPointer { Data(buffer: $0) }
        let img = CIImage(bitmapData: bytes, bytesPerRow: f.columns * 16, size: CGSize(width: f.columns, height: f.rows), format: .RGBAf, colorSpace: nil)
        let sx = f.extent.width / CGFloat(f.columns - 1), sy = f.extent.height / CGFloat(f.rows - 1)
        return img.yDown(height: CGFloat(f.rows))
            .transformed(by: CGAffineTransform(translationX: -0.5, y: -0.5))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: f.extent.minX, y: f.extent.minY))
            .clampedToExtent()
    }

    public static func apply(_ f: LiquifyField, to img: CIImage) -> CIImage {
        guard let k = Kernels.displace else { return img }
        let field = fieldImage(f)
        var maxD: Float = 0
        for v in f.offsets { maxD = max(maxD, abs(v)) }
        let m = CGFloat(maxD) + 2
        let extent = img.extent
        return k.apply(extent: extent, roiCallback: { index, rect in
            index == 0 ? rect.insetBy(dx: -m, dy: -m) : rect.insetBy(dx: -f.extent.width / CGFloat(f.columns), dy: -f.extent.height / CGFloat(f.rows))
        }, arguments: [img, field, 1.0]) ?? img
    }
}

/// Mesh warp: maps a regular source grid onto user-moved control points using an
/// inverse bilinear lookup field evaluated on the CPU and applied on the GPU.
public enum MeshWarp {
    public static func apply(_ mesh: WarpMesh, to img: CIImage) -> CIImage {
        guard let k = Kernels.displace else { return img }
        let out = CGRect.bounding(mesh.points).insetBy(dx: -1, dy: -1)
        guard out.width > 1, out.height > 1 else { return img }
        let res = 64
        var field = LiquifyField(extent: out, spacing: Double(max(out.width, out.height)) / Double(res))
        let sx = out.width / CGFloat(field.columns - 1), sy = out.height / CGFloat(field.rows - 1)
        for r in 0..<field.rows {
            for c in 0..<field.columns {
                let q = CGPoint(x: out.minX + CGFloat(c) * sx, y: out.minY + CGFloat(r) * sy)
                let i = (r * field.columns + c) * 2
                // Nodes just outside the mesh extrapolate from the nearest boundary cell, so the
                // interpolated field stays smooth up to the edge (their samples fall outside the
                // cropped source and read as transparent).
                if let s = inverse(mesh, q) ?? inverse(mesh, q, tolerance: 0.35) {
                    field.offsets[i] = Float(s.x - q.x); field.offsets[i + 1] = Float(s.y - q.y)
                } else {
                    // Outside the mesh: sample far outside the source (transparent).
                    field.offsets[i] = 1e6; field.offsets[i + 1] = 1e6
                }
            }
        }
        let fimg = Liquify.fieldImage(field)
        let src = img.cropped(to: mesh.sourceRect)
        // The ROI includes a transparent margin: samples that land outside the source read as
        // transparent rather than being clamped to the source's edge pixels.
        let roi = mesh.sourceRect.insetBy(dx: -2, dy: -2)
        return k.apply(extent: out, roiCallback: { index, rect in index == 0 ? roi : rect.insetBy(dx: -sx, dy: -sy) }, arguments: [src, fimg, 1.0]) ?? img
    }

    /// Finds the source point for an output point by inverting each bilinear patch.
    static func inverse(_ m: WarpMesh, _ q: CGPoint, tolerance t: CGFloat = 0) -> CGPoint? {
        let cellW = m.sourceRect.width / CGFloat(m.columns - 1), cellH = m.sourceRect.height / CGFloat(m.rows - 1)
        for r in 0..<(m.rows - 1) {
            for c in 0..<(m.columns - 1) {
                let p00 = m.points[r * m.columns + c], p10 = m.points[r * m.columns + c + 1]
                let p01 = m.points[(r + 1) * m.columns + c], p11 = m.points[(r + 1) * m.columns + c + 1]
                let minX = min(p00.x, p10.x, p01.x, p11.x), maxX = max(p00.x, p10.x, p01.x, p11.x)
                let minY = min(p00.y, p10.y, p01.y, p11.y), maxY = max(p00.y, p10.y, p01.y, p11.y)
                if t > 0 && !(r == 0 || c == 0 || r == m.rows - 2 || c == m.columns - 2) { continue }
                let padX = 0.5 + t * (maxX - minX), padY = 0.5 + t * (maxY - minY)
                guard q.x >= minX - padX, q.x <= maxX + padX, q.y >= minY - padY, q.y <= maxY + padY else { continue }
                // Newton iteration for (u, v).
                var u: CGFloat = 0.5, v: CGFloat = 0.5
                for _ in 0..<12 {
                    let px = (1 - u) * (1 - v) * p00.x + u * (1 - v) * p10.x + (1 - u) * v * p01.x + u * v * p11.x
                    let py = (1 - u) * (1 - v) * p00.y + u * (1 - v) * p10.y + (1 - u) * v * p01.y + u * v * p11.y
                    let ex = px - q.x, ey = py - q.y
                    let dxu = (1 - v) * (p10.x - p00.x) + v * (p11.x - p01.x), dyu = (1 - v) * (p10.y - p00.y) + v * (p11.y - p01.y)
                    let dxv = (1 - u) * (p01.x - p00.x) + u * (p11.x - p10.x), dyv = (1 - u) * (p01.y - p00.y) + u * (p11.y - p10.y)
                    let det = dxu * dyv - dxv * dyu
                    if abs(det) < 1e-9 { break }
                    u -= (ex * dyv - ey * dxv) / det
                    v -= (ey * dxu - ex * dyu) / det
                }
                if u >= -0.001 - t && u <= 1.001 + t && v >= -0.001 - t && v <= 1.001 + t {
                    return CGPoint(x: m.sourceRect.minX + (CGFloat(c) + u) * cellW, y: m.sourceRect.minY + (CGFloat(r) + v) * cellH)
                }
            }
        }
        return nil
    }
}
