import AppKit
import LumeraKit

/// Transparent overlay drawn above the artwork in view coordinates: guides, grids, rulers,
/// handles, selection previews, paths, brush cursors. Kept separate from the Metal pass so
/// overlays never contaminate the color-managed artwork render.
final class CanvasOverlayView: NSView {
    weak var canvas: CanvasView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static let accent = NSColor.controlAccentColor
    var state: EditorState? { canvas?.state }

    /// Eight handle points: TL, T, TR, R, BR, B, BL, L.
    static func handlePoints(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let canvas, let state = state, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t = canvas.docToView
        let model = state.model
        let canvasRect = model.canvas.rect
        let quad = [CGPoint(x: 0, y: 0), CGPoint(x: canvasRect.maxX, y: 0), CGPoint(x: canvasRect.maxX, y: canvasRect.maxY), CGPoint(x: 0, y: canvasRect.maxY)].map { $0.applying(t) }
        let hc = AccessibilityPrefs.increaseContrast
        let line: CGFloat = hc ? 1.5 : 1

        // Canvas outline.
        ctx.setStrokeColor(NSColor.separatorColor.cgColor)
        ctx.setLineWidth(1)
        ctx.addLines(between: quad + [quad[0]]); ctx.strokePath()

        // Pixel grid at high zoom.
        if state.showPixelGrid && state.zoom >= 8 && state.viewRotation == 0 {
            ctx.setStrokeColor(NSColor(white: 0.5, alpha: 0.35).cgColor)
            ctx.setLineWidth(0.5)
            let vis = canvas.visibleDocRect.intersection(canvasRect)
            if !vis.isNull {
                for x in Int(vis.minX)...Int(vis.maxX) { let a = CGPoint(x: CGFloat(x), y: vis.minY).applying(t), b = CGPoint(x: CGFloat(x), y: vis.maxY).applying(t); ctx.move(to: a); ctx.addLine(to: b) }
                for y in Int(vis.minY)...Int(vis.maxY) { let a = CGPoint(x: vis.minX, y: CGFloat(y)).applying(t), b = CGPoint(x: vis.maxX, y: CGFloat(y)).applying(t); ctx.move(to: a); ctx.addLine(to: b) }
                ctx.strokePath()
            }
        }

        // Grid.
        if state.showGrid {
            let g = model.canvas.grid
            let step = max(2, g.spacing)
            ctx.setStrokeColor(g.color.cgColor)
            ctx.setLineWidth(line)
            var x = 0.0
            while x <= Double(canvasRect.maxX) { ctx.move(to: CGPoint(x: x, y: 0).applying(t)); ctx.addLine(to: CGPoint(x: x, y: Double(canvasRect.maxY)).applying(t)); x += step }
            var y = 0.0
            while y <= Double(canvasRect.maxY) { ctx.move(to: CGPoint(x: 0, y: y).applying(t)); ctx.addLine(to: CGPoint(x: Double(canvasRect.maxX), y: y).applying(t)); y += step }
            ctx.strokePath()
        }

        // Margins and bleed.
        if state.showMargins {
            let m = model.canvas.printMarks
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            if m.margin > 0 { ctx.setStrokeColor(NSColor.systemTeal.cgColor); strokeRect(ctx, canvasRect.insetBy(dx: m.margin, dy: m.margin), t) }
            if m.bleed > 0 { ctx.setStrokeColor(NSColor.systemRed.cgColor); strokeRect(ctx, canvasRect.insetBy(dx: -m.bleed, dy: -m.bleed), t) }
            ctx.setLineDash(phase: 0, lengths: [])
        }

        // Guides.
        if state.showGuides {
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(line)
            for g in model.canvas.guides {
                if g.axis == .vertical { ctx.move(to: CGPoint(x: g.position, y: -1e5).applying(t)); ctx.addLine(to: CGPoint(x: g.position, y: 1e5).applying(t)) }
                else { ctx.move(to: CGPoint(x: -1e5, y: g.position).applying(t)); ctx.addLine(to: CGPoint(x: 1e5, y: g.position).applying(t)) }
            }
            ctx.strokePath()
        }

        // Slices and artboard labels.
        for s in model.canvas.slices {
            ctx.setStrokeColor(NSColor.systemOrange.cgColor); ctx.setLineWidth(1); strokeRect(ctx, s.rect, t)
            label(s.name, at: s.rect.origin.applying(t), ctx: ctx, color: .systemOrange)
        }
        for id in model.rootLayers {
            if let l = model.layer(id), case .artboard(let ab) = l.content {
                label("\(l.name)  \(Int(ab.frame.width))×\(Int(ab.frame.height))", at: CGPoint(x: ab.frame.minX, y: ab.frame.minY).applying(t).offsetBy(dy: -18), ctx: ctx, color: .secondaryLabelColor)
            }
        }

        // Smart guides.
        if !canvas.interaction.smartGuideLines.isEmpty {
            ctx.setStrokeColor(NSColor.systemPink.cgColor); ctx.setLineWidth(1)
            for (a, b) in canvas.interaction.smartGuideLines { ctx.move(to: a.applying(t)); ctx.addLine(to: b.applying(t)) }
            ctx.strokePath()
        }

        drawToolOverlay(ctx, t: t, state: state, canvas: canvas)

        // Split compare divider.
        if state.compareMode == .split {
            let x = bounds.width * CGFloat(state.splitPosition)
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: bounds.height)); ctx.strokePath()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.4).cgColor); ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x + 1.5, y: 0)); ctx.addLine(to: CGPoint(x: x + 1.5, y: bounds.height)); ctx.strokePath()
            label(String(localized: "Original"), at: CGPoint(x: x - 70, y: 12), ctx: ctx, color: .white)
            label(String(localized: "Edited"), at: CGPoint(x: x + 10, y: 12), ctx: ctx, color: .white)
        }

        if state.showRulers { drawRulers(ctx, t: t) }
    }

    func strokeRect(_ ctx: CGContext, _ r: CGRect, _ t: CGAffineTransform) {
        let q = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(t) }
        ctx.addLines(between: q + [q[0]]); ctx.strokePath()
    }

    func label(_ s: String, at p: CGPoint, ctx: CGContext, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: color]
        (s as NSString).draw(at: p, withAttributes: attrs)
    }

    func drawHandles(_ ctx: CGContext, rect r: CGRect, t: CGAffineTransform, rotateZone: Bool) {
        let accent = Self.accent.cgColor
        ctx.setStrokeColor(accent); ctx.setLineWidth(1)
        strokeRect(ctx, r, t)
        for p in Self.handlePoints(r) {
            let v = p.applying(t)
            let hr = CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8)
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(hr)
            ctx.setStrokeColor(accent); ctx.stroke(hr)
        }
    }

    func drawToolOverlay(_ ctx: CGContext, t: CGAffineTransform, state: EditorState, canvas: CanvasView) {
        let model = state.model
        let inter = canvas.interaction
        let accent = Self.accent.cgColor

        // Selected layer bounds / transform handles.
        if state.tool == .move && state.selectMask == nil {
            let b = inter.selectionBounds()
            if !b.isNull && b.width > 0 { drawHandles(ctx, rect: b, t: t, rotateZone: true) }
        } else if state.tool != .crop {
            for id in model.orderedSelection.prefix(20) {
                let b = model.layerBounds(id)
                guard !b.isNull, b.width > 0 else { continue }
                ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor); ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [3, 3]); strokeRect(ctx, b, t); ctx.setLineDash(phase: 0, lengths: [])
            }
        }

        // Marquee preview.
        if let a = inter.dragStart, let b = inter.dragCurrent, [.marqueeRect, .marqueeEllipse, .zoom, .artboard, .slice, .shape, .gradient].contains(state.tool), inter.handle != .moveSelection {
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            ctx.setStrokeColor(accent); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [4, 3])
            if state.tool == .gradient {
                ctx.move(to: a.applying(t)); ctx.addLine(to: b.applying(t)); ctx.strokePath()
            } else if state.tool == .marqueeEllipse {
                let q = r.applying(t); ctx.strokeEllipse(in: q)
            } else if state.tool == .shape {
                ctx.setLineDash(phase: 0, lengths: [])
                ctx.saveGState(); ctx.concatenate(t)
                ctx.addPath(state.shapeKind.makePath(in: r).cgPath)
                ctx.setLineWidth(1 / CGFloat(state.zoom)); ctx.strokePath()
                ctx.restoreGState()
            } else { strokeRect(ctx, r, t) }
            ctx.setLineDash(phase: 0, lengths: [])
            label("\(Int(r.width)) × \(Int(r.height))", at: b.applying(t).offsetBy(dx: 12, dy: 12), ctx: ctx, color: .labelColor)
        }

        // Lasso / polygon.
        let lasso = inter.lassoPoints.isEmpty ? inter.polygonPoints : inter.lassoPoints
        if !lasso.isEmpty {
            ctx.setStrokeColor(accent); ctx.setLineWidth(1.5)
            ctx.addLines(between: lasso.map { $0.applying(t) } + (inter.polygonPoints.isEmpty ? [] : [canvas.cursorViewPoint ?? lasso[lasso.count - 1].applying(t)]))
            ctx.strokePath()
        }

        // Crop UI.
        if state.tool == .crop, let cs = state.cropState {
            let r = cs.rect
            let full = CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)
            ctx.saveGState()
            ctx.addRect(bounds)
            let q = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(t) }
            ctx.addLines(between: q); ctx.closePath()
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
            _ = full
            if cs.showGrid {
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor); ctx.setLineWidth(0.75)
                for i in 1...2 {
                    let fx = r.minX + r.width * CGFloat(i) / 3, fy = r.minY + r.height * CGFloat(i) / 3
                    ctx.move(to: CGPoint(x: fx, y: r.minY).applying(t)); ctx.addLine(to: CGPoint(x: fx, y: r.maxY).applying(t))
                    ctx.move(to: CGPoint(x: r.minX, y: fy).applying(t)); ctx.addLine(to: CGPoint(x: r.maxX, y: fy).applying(t))
                }
                ctx.strokePath()
            }
            if abs(cs.angle) > 0.01 {
                // Preview of the straightening rotation as a rotated frame.
                let c = CGPoint(x: r.midX, y: r.midY)
                let rot = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: CGFloat(cs.angle * .pi / 180))).concatenating(CGAffineTransform(translationX: c.x, y: c.y))
                ctx.setStrokeColor(NSColor.systemYellow.cgColor); ctx.setLineWidth(1)
                strokeRect(ctx, model.canvas.rect, rot.concatenating(t))
            }
            drawHandles(ctx, rect: r, t: t, rotateZone: false)
            label("\(Int(r.width)) × \(Int(r.height))  \(String(format: "%.1f°", cs.angle))", at: CGPoint(x: r.minX, y: r.maxY).applying(t).offsetBy(dy: 6), ctx: ctx, color: .white)
            if let (a, b) = inter.horizonLine {
                ctx.setStrokeColor(NSColor.systemYellow.cgColor); ctx.setLineWidth(2)
                ctx.move(to: a.applying(t)); ctx.addLine(to: b.applying(t)); ctx.strokePath()
            }
        }

        // Pen path in progress.
        if let path = inter.penPath {
            ctx.saveGState(); ctx.concatenate(t)
            ctx.addPath(path.cgPath); ctx.setStrokeColor(accent); ctx.setLineWidth(1.5 / CGFloat(state.zoom)); ctx.strokePath()
            ctx.restoreGState()
            drawNodes(ctx, path: path, t: t, selected: nil)
        }
        if !inter.freeformPoints.isEmpty {
            ctx.setStrokeColor(accent); ctx.setLineWidth(1.5)
            ctx.addLines(between: inter.freeformPoints.map { $0.applying(t) }); ctx.strokePath()
        }

        // Node editing.
        if state.tool == .nodeEdit, let (_, v, lt) = inter.activeVector() {
            let full = lt.concatenating(t)
            ctx.saveGState(); ctx.concatenate(full)
            ctx.addPath(v.path.cgPath); ctx.setStrokeColor(accent); ctx.setLineWidth(1 / max(0.01, CGFloat(state.zoom))); ctx.strokePath()
            ctx.restoreGState()
            drawNodes(ctx, path: v.path, t: full, selected: inter.selectedNode.map { ($0.sub, $0.index) })
        }

        // Mesh warp grid.
        if state.tool == .warp, let id = model.activeLayerID, let mesh = model.layer(id)?.warp {
            let lt = model.canvasTransform(of: id).concatenating(t)
            ctx.setStrokeColor(accent); ctx.setLineWidth(1)
            for r in 0..<mesh.rows { ctx.addLines(between: (0..<mesh.columns).map { mesh.points[r * mesh.columns + $0].applying(lt) }) }
            for c in 0..<mesh.columns { ctx.addLines(between: (0..<mesh.rows).map { mesh.points[$0 * mesh.columns + c].applying(lt) }) }
            ctx.strokePath()
            for p in mesh.points { let v = p.applying(lt); ctx.setFillColor(NSColor.white.cgColor); ctx.fillEllipse(in: CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8)); ctx.setStrokeColor(accent); ctx.strokeEllipse(in: CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8)) }
        }

        // Clone source crosshair.
        if (state.tool == .clone || state.tool == .heal), let src = state.cloneSource {
            var p = src
            if let off = state.cloneOffset, let c = canvas.cursorViewPoint { let d = canvas.toDoc(c); p = CGPoint(x: d.x + off.dx, y: d.y + off.dy) }
            let v = p.applying(t)
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(1.5)
            ctx.move(to: CGPoint(x: v.x - 8, y: v.y)); ctx.addLine(to: CGPoint(x: v.x + 8, y: v.y)); ctx.move(to: CGPoint(x: v.x, y: v.y - 8)); ctx.addLine(to: CGPoint(x: v.x, y: v.y + 8)); ctx.strokePath()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor); ctx.setLineWidth(0.75)
            ctx.strokeEllipse(in: CGRect(x: v.x - 10, y: v.y - 10, width: 20, height: 20))
        }

        // Remove-object painting preview.
        if state.tool == .remove, !inter.removeSession.isEmpty {
            ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(CGFloat(state.brushByTool[.remove]?.size ?? 40) * CGFloat(state.zoom))
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.addLines(between: inter.removeSession.map { $0.applying(t) }); ctx.strokePath()
        }

        // Brush cursor.
        if let c = canvas.cursorViewPoint, state.tool.isBrushLike || state.selectMask != nil {
            let size = state.selectMask?.brushSize ?? (state.tool == .liquify ? (state.brushByTool[.liquify]?.size ?? 100) : state.brush.size)
            let r = CGFloat(size) * CGFloat(state.zoom) / 2
            let circle = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
            ctx.setLineWidth(1)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.7).cgColor); ctx.strokeEllipse(in: circle.insetBy(dx: -0.5, dy: -0.5))
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor); ctx.strokeEllipse(in: circle.insetBy(dx: 0.5, dy: 0.5))
            if state.brush.hardness < 0.95 && state.tool.brushMode != nil {
                let ir = r * CGFloat(state.brush.hardness)
                ctx.setLineDash(phase: 0, lengths: [2, 2]); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
                ctx.strokeEllipse(in: CGRect(x: c.x - ir, y: c.y - ir, width: 2 * ir, height: 2 * ir)); ctx.setLineDash(phase: 0, lengths: [])
            }
            if state.symmetry.kind != .none {
                let sc = state.symmetry.center.map { CGPoint(x: $0.x, y: $0.y) } ?? CGPoint(x: CGFloat(model.canvas.width) / 2, y: CGFloat(model.canvas.height) / 2)
                ctx.setStrokeColor(NSColor.systemPurple.withAlphaComponent(0.6).cgColor); ctx.setLineDash(phase: 0, lengths: [6, 4])
                if state.symmetry.kind == .vertical || state.symmetry.kind == .both { ctx.move(to: CGPoint(x: sc.x, y: 0).applying(t)); ctx.addLine(to: CGPoint(x: sc.x, y: CGFloat(model.canvas.height)).applying(t)) }
                if state.symmetry.kind == .horizontal || state.symmetry.kind == .both { ctx.move(to: CGPoint(x: 0, y: sc.y).applying(t)); ctx.addLine(to: CGPoint(x: CGFloat(model.canvas.width), y: sc.y).applying(t)) }
                ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])
            }
        }
    }

    func drawNodes(_ ctx: CGContext, path: VectorPath, t: CGAffineTransform, selected: (Int, Int)?) {
        let accent = Self.accent.cgColor
        for (s, sp) in path.subpaths.enumerated() {
            for (i, n) in sp.nodes.enumerated() {
                let v = n.point.applying(t)
                let isSel = selected.map { $0.0 == s && $0.1 == i } ?? false
                for h in [n.inControl, n.outControl].compactMap({ $0 }) {
                    let hv = h.applying(t)
                    ctx.setStrokeColor(accent); ctx.setLineWidth(1)
                    ctx.move(to: v); ctx.addLine(to: hv); ctx.strokePath()
                    ctx.setFillColor(NSColor.white.cgColor); ctx.fillEllipse(in: CGRect(x: hv.x - 3, y: hv.y - 3, width: 6, height: 6))
                    ctx.setStrokeColor(accent); ctx.strokeEllipse(in: CGRect(x: hv.x - 3, y: hv.y - 3, width: 6, height: 6))
                }
                let r = CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8)
                ctx.setFillColor(isSel ? accent : NSColor.white.cgColor)
                if n.kind == .corner { ctx.fill(r); ctx.setStrokeColor(accent); ctx.stroke(r) }
                else { ctx.fillEllipse(in: r); ctx.setStrokeColor(accent); ctx.strokeEllipse(in: r) }
            }
        }
    }

    func drawRulers(_ ctx: CGContext, t: CGAffineTransform) {
        guard let state else { return }
        let thickness: CGFloat = 18
        let bg = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        ctx.setFillColor(bg)
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: thickness))
        ctx.fill(CGRect(x: 0, y: 0, width: thickness, height: bounds.height))
        ctx.setStrokeColor(NSColor.separatorColor.cgColor); ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: thickness)); ctx.addLine(to: CGPoint(x: bounds.width, y: thickness))
        ctx.move(to: CGPoint(x: thickness, y: 0)); ctx.addLine(to: CGPoint(x: thickness, y: bounds.height)); ctx.strokePath()
        guard state.viewRotation == 0 else { return }
        // Choose a tick spacing of ~60 points on screen.
        let raw = 60 / max(state.zoom, 0.001)
        let mag = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? raw
        let inv = t.inverted()
        let x0 = CGPoint(x: thickness, y: 0).applying(inv).x, x1 = CGPoint(x: bounds.width, y: 0).applying(inv).x
        let lo = min(x0, x1), hi = max(x0, x1)
        var v = floor(Double(lo) / step) * step
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        ctx.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
        while v <= Double(hi) {
            let x = CGPoint(x: v, y: 0).applying(t).x
            ctx.move(to: CGPoint(x: x, y: thickness - 7)); ctx.addLine(to: CGPoint(x: x, y: thickness))
            ("\(Int(v))" as NSString).draw(at: CGPoint(x: x + 2, y: 1), withAttributes: attrs)
            v += step
        }
        let y0 = CGPoint(x: 0, y: thickness).applying(inv).y, y1 = CGPoint(x: 0, y: bounds.height).applying(inv).y
        var w = floor(Double(min(y0, y1)) / step) * step
        while w <= Double(max(y0, y1)) {
            let y = CGPoint(x: 0, y: w).applying(t).y
            ctx.move(to: CGPoint(x: thickness - 7, y: y)); ctx.addLine(to: CGPoint(x: thickness, y: y))
            ("\(Int(w))" as NSString).draw(at: CGPoint(x: 1, y: y + 1), withAttributes: attrs)
            w += step
        }
        ctx.strokePath()
    }
}

extension CGPoint {
    func offsetBy(dx: CGFloat = 0, dy: CGFloat = 0) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
}
