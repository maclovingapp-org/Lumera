import Foundation
import CoreGraphics
import CoreImage

/// Draws vector shapes with Core Graphics: multiple fills and strokes, stroke alignment,
/// dashes, caps/joins and arrowheads. Image fills resolve through a closure so the
/// renderer stays independent of the asset store.
public enum VectorRenderer {
    public static func draw(_ v: VectorContent, in ctx: CGContext, imageForAsset: (AssetID) -> CGImage? = { _ in nil }) {
        let path = v.path
        let cg = path.cgPath
        let rule: CGPathFillRule = path.fillRule == .evenOdd ? .evenOdd : .winding
        if !v.shape.isOpen {
            for f in v.fills where f.isEnabled && f.opacity > 0 {
                ctx.saveGState()
                ctx.setAlpha(CGFloat(f.opacity))
                ctx.addPath(cg)
                ctx.clip(using: rule)
                fill(f.paint, bounds: cg.boundingBoxOfPath, in: ctx, imageForAsset: imageForAsset)
                ctx.restoreGState()
            }
        }
        for s in v.strokes where s.isEnabled && s.width > 0 && s.opacity > 0 {
            stroke(path, style: s, in: ctx, imageForAsset: imageForAsset)
        }
    }

    static func fill(_ paint: Paint, bounds: CGRect, in ctx: CGContext, imageForAsset: (AssetID) -> CGImage?) {
        switch paint {
        case .color(let c):
            ctx.setFillColor(c.cgColor)
            ctx.fill(bounds.insetBy(dx: -2, dy: -2))
        case .gradient(let g):
            drawGradient(g, in: bounds, ctx: ctx)
        case .image(let asset, let mode):
            guard let img = imageForAsset(asset) else {
                ctx.setFillColor(LColor(white: 0.8).cgColor); ctx.fill(bounds); return
            }
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            var rect = bounds
            switch mode {
            case .stretch: break
            case .fill, .fit:
                let s = mode == .fill ? max(bounds.width / iw, bounds.height / ih) : min(bounds.width / iw, bounds.height / ih)
                rect = CGRect(x: bounds.midX - iw * s / 2, y: bounds.midY - ih * s / 2, width: iw * s, height: ih * s)
            case .tile:
                ctx.saveGState()
                // Draw the image flipped so it appears upright in y-down space.
                var y = bounds.minY
                while y < bounds.maxY {
                    var x = bounds.minX
                    while x < bounds.maxX {
                        drawImageUpright(img, in: CGRect(x: x, y: y, width: iw, height: ih), ctx: ctx)
                        x += iw
                    }
                    y += ih
                }
                ctx.restoreGState()
                return
            }
            drawImageUpright(img, in: rect, ctx: ctx)
        }
    }

    static func drawImageUpright(_ img: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// Draws a gradient filling `rect` (gradient points normalized to rect).
    public static func drawGradient(_ g: GradientSpec, in rect: CGRect, ctx: CGContext) {
        let stops = g.sortedStops
        guard !stops.isEmpty else { return }
        let space = CGColorSpace(name: CGColorSpace.extendedSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let colors = stops.map(\.color.cgColor) as CFArray
        var locs = stops.map { CGFloat($0.location) }
        guard let grad = CGGradient(colorsSpace: space, colors: colors, locations: &locs) else { return }
        let s = CGPoint(x: rect.minX + g.start.x * rect.width, y: rect.minY + g.start.y * rect.height)
        let e = CGPoint(x: rect.minX + g.end.x * rect.width, y: rect.minY + g.end.y * rect.height)
        let opts: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        switch g.type {
        case .linear:
            ctx.drawLinearGradient(grad, start: s, end: e, options: opts)
        case .radial:
            ctx.drawRadialGradient(grad, startCenter: s, startRadius: 0, endCenter: s, endRadius: hypot(e.x - s.x, e.y - s.y), options: opts)
        case .angle:
            CGContextDrawConicGradient(ctx, grad, s, atan2(e.y - s.y, e.x - s.x))
        case .reflected:
            let mirrored = stops.reversed().map { GradientStop(location: (1 - $0.location) / 2, color: $0.color) } + stops.map { GradientStop(location: 0.5 + $0.location / 2, color: $0.color) }
            var ml = mirrored.map { CGFloat($0.location) }
            if let mg = CGGradient(colorsSpace: space, colors: mirrored.map(\.color.cgColor) as CFArray, locations: &ml) {
                ctx.drawLinearGradient(mg, start: CGPoint(x: 2 * s.x - e.x, y: 2 * s.y - e.y), end: e, options: opts)
            }
        case .diamond:
            // Diamond: four linear quadrants clipped by triangles meeting at the center.
            let r = hypot(e.x - s.x, e.y - s.y)
            let a = atan2(e.y - s.y, e.x - s.x)
            for q in 0..<4 {
                let ang = a + CGFloat(q) * .pi / 2
                let dir = CGPoint(x: cos(ang), y: sin(ang)), perp = CGPoint(x: -sin(ang), y: cos(ang))
                let big = max(rect.width, rect.height) * 4
                ctx.saveGState()
                let tri = CGMutablePath()
                tri.move(to: s)
                tri.addLine(to: CGPoint(x: s.x + (dir.x + perp.x) * big, y: s.y + (dir.y + perp.y) * big))
                tri.addLine(to: CGPoint(x: s.x + (dir.x - perp.x) * big, y: s.y + (dir.y - perp.y) * big))
                tri.closeSubpath()
                ctx.addPath(tri); ctx.clip()
                let d = r / sqrt(2)
                ctx.drawLinearGradient(grad, start: s, end: CGPoint(x: s.x + dir.x * d * sqrt(2), y: s.y + dir.y * d * sqrt(2)), options: opts)
                ctx.restoreGState()
            }
        }
    }

    public static func stroke(_ path: VectorPath, style s: StrokeStyle, in ctx: CGContext, imageForAsset: (AssetID) -> CGImage? = { _ in nil }) {
        let cg = path.cgPath
        ctx.saveGState()
        ctx.setAlpha(CGFloat(s.opacity))
        var width = CGFloat(s.width)
        let closedArea = path.subpaths.contains { $0.isClosed }
        switch s.alignment {
        case .center: break
        case .inside where closedArea:
            ctx.addPath(cg); ctx.clip(using: path.fillRule == .evenOdd ? .evenOdd : .winding); width *= 2
        case .outside where closedArea:
            let outer = CGMutablePath()
            outer.addRect(cg.boundingBoxOfPath.insetBy(dx: -width * 4 - 10, dy: -width * 4 - 10))
            outer.addPath(cg)
            ctx.addPath(outer); ctx.clip(using: .evenOdd); width *= 2
        default: break
        }
        ctx.setLineWidth(width)
        ctx.setLineCap(s.cap.cg)
        ctx.setLineJoin(s.join.cg)
        ctx.setMiterLimit(CGFloat(max(1, s.miterLimit)))
        if !s.dash.isEmpty, s.dash.contains(where: { $0 > 0 }) {
            ctx.setLineDash(phase: CGFloat(s.dashPhase), lengths: s.dash.map { CGFloat(max(0, $0)) })
        }
        switch s.paint {
        case .color(let c):
            ctx.setStrokeColor(c.cgColor)
            ctx.addPath(cg); ctx.strokePath()
        default:
            // Non-solid strokes: clip to the stroke outline and fill with the paint.
            let outline = cg.copy(strokingWithWidth: width, lineCap: s.cap.cg, lineJoin: s.join.cg, miterLimit: CGFloat(s.miterLimit))
            ctx.addPath(outline); ctx.clip()
            fill(s.paint, bounds: outline.boundingBoxOfPath, in: ctx, imageForAsset: imageForAsset)
        }
        ctx.restoreGState()
        // Arrowheads on open subpaths.
        if s.startArrow != .none || s.endArrow != .none {
            ctx.saveGState()
            ctx.setAlpha(CGFloat(s.opacity))
            if case .color(let c) = s.paint { ctx.setFillColor(c.cgColor); ctx.setStrokeColor(c.cgColor) }
            ctx.setLineWidth(CGFloat(s.width))
            for sp in path.subpaths where !sp.isClosed && sp.nodes.count >= 2 {
                if s.startArrow != .none, let a = sp.nodes.first, let b = sp.nodes.dropFirst().first {
                    let from = a.outControl ?? b.point
                    drawArrow(s.startArrow, at: a.point, from: from, width: CGFloat(s.width), ctx: ctx)
                }
                if s.endArrow != .none, let z = sp.nodes.last {
                    let y = sp.nodes[sp.nodes.count - 2]
                    let from = z.inControl ?? y.point
                    drawArrow(s.endArrow, at: z.point, from: from, width: CGFloat(s.width), ctx: ctx)
                }
            }
            ctx.restoreGState()
        }
    }

    static func drawArrow(_ kind: ArrowHead, at tip: CGPoint, from: CGPoint, width: CGFloat, ctx: CGContext) {
        let ang = atan2(tip.y - from.y, tip.x - from.x)
        let size = max(6, width * 3.5)
        ctx.saveGState()
        ctx.translateBy(x: tip.x, y: tip.y)
        ctx.rotate(by: ang)
        let p = CGMutablePath()
        switch kind {
        case .none: break
        case .triangle:
            p.move(to: CGPoint(x: size * 0.2, y: 0)); p.addLine(to: CGPoint(x: -size, y: -size * 0.55)); p.addLine(to: CGPoint(x: -size, y: size * 0.55)); p.closeSubpath()
            ctx.addPath(p); ctx.fillPath()
        case .open:
            p.move(to: CGPoint(x: -size, y: -size * 0.6)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: -size, y: size * 0.6))
            ctx.setLineJoin(.round); ctx.setLineCap(.round); ctx.addPath(p); ctx.strokePath()
        case .circle:
            ctx.fillEllipse(in: CGRect(x: -size * 0.45, y: -size * 0.45, width: size * 0.9, height: size * 0.9))
        case .square:
            ctx.fill(CGRect(x: -size * 0.4, y: -size * 0.4, width: size * 0.8, height: size * 0.8))
        case .bar:
            ctx.fill(CGRect(x: -width / 2, y: -size * 0.6, width: max(width, 2), height: size * 1.2))
        }
        ctx.restoreGState()
    }
}
