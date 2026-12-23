import Foundation
import CoreText
import CoreGraphics

/// Core Text based typography engine for editable text layers: attributed-string
/// construction (OpenType features, variable axes, tracking, capitalization), layout in
/// point/box/column/path/circle modes, drawing, glyph outlines, and font diagnostics.
public enum TextEngine {

    // MARK: Fonts

    /// Resolves a font, returning the substitute's PostScript name when the requested font is missing.
    public static func font(for a: TextAttributes, scaleForBaseline: Bool = true) -> (CTFont, missing: Bool) {
        var size = CGFloat(max(1, min(a.size, 5000)))
        if a.baselineMode != .normal && scaleForBaseline { size *= 0.66 }
        var attrs: [CFString: Any] = [kCTFontNameAttribute: a.fontName as CFString, kCTFontSizeAttribute: size]
        var features: [[CFString: Any]] = a.features.map { [kCTFontOpenTypeFeatureTag: $0.key as CFString, kCTFontOpenTypeFeatureValue: $0.value] }
        if a.capitalization == .smallCaps { features.append([kCTFontOpenTypeFeatureTag: "smcp" as CFString, kCTFontOpenTypeFeatureValue: 1]) }
        if !features.isEmpty { attrs[kCTFontFeatureSettingsAttribute] = features }
        if !a.variations.isEmpty {
            var v: [NSNumber: NSNumber] = [:]
            for (tag, value) in a.variations { if let code = fourCC(tag) { v[NSNumber(value: code)] = NSNumber(value: value) } }
            attrs[kCTFontVariationAttribute] = v
        }
        let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
        let f = CTFontCreateWithFontDescriptor(desc, size, nil)
        let resolved = CTFontCopyPostScriptName(f) as String
        let missing = resolved != a.fontName && !(CTFontCopyFamilyName(f) as String == a.fontFamily && a.fontName.isEmpty)
        return (f, missing)
    }

    static func fourCC(_ s: String) -> UInt32? {
        let u = Array(s.utf8)
        guard u.count == 4 else { return nil }
        return u.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    /// PostScript names referenced by the text that are not installed.
    public static func missingFonts(_ t: TextContent) -> [String] {
        var out: [String] = []
        for r in t.runs where font(for: r.attributes).missing && !out.contains(r.attributes.fontName) { out.append(r.attributes.fontName) }
        return out
    }

    /// Installed font families (enumerated without any special permission).
    public static func availableFamilies() -> [String] {
        (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Faces (PostScript name, style name) for a family.
    public static func faces(ofFamily family: String) -> [(postScript: String, style: String)] {
        let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let matches = CTFontDescriptorCreateMatchingFontDescriptors(desc, nil) as? [CTFontDescriptor] ?? []
        return matches.compactMap { d in
            guard let ps = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String else { return nil }
            let style = CTFontDescriptorCopyAttribute(d, kCTFontStyleNameAttribute) as? String ?? ps
            return (ps, style)
        }.sorted { $0.style < $1.style }
    }

    /// Variable-font axes for a font (tag, min, max, default, name).
    public static func variationAxes(_ fontName: String) -> [(tag: String, min: Double, max: Double, def: Double, name: String)] {
        let f = CTFontCreateWithName(fontName as CFString, 12, nil)
        guard let axes = CTFontCopyVariationAxes(f) as? [[CFString: Any]] else { return [] }
        return axes.compactMap { a in
            guard let id = (a[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.uint32Value,
                  let mn = (a[kCTFontVariationAxisMinimumValueKey] as? NSNumber)?.doubleValue,
                  let mx = (a[kCTFontVariationAxisMaximumValueKey] as? NSNumber)?.doubleValue,
                  let df = (a[kCTFontVariationAxisDefaultValueKey] as? NSNumber)?.doubleValue else { return nil }
            let tag = String(bytes: [UInt8((id >> 24) & 0xFF), UInt8((id >> 16) & 0xFF), UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)], encoding: .ascii) ?? "????"
            let name = a[kCTFontVariationAxisNameKey] as? String ?? tag
            return (tag, mn, mx, df, name)
        }
    }

    /// OpenType feature tags supported by a font (for the glyph/feature browser).
    public static func openTypeFeatures(_ fontName: String) -> [String] {
        let f = CTFontCreateWithName(fontName as CFString, 12, nil)
        guard let feats = CTFontCopyFeatures(f) as? [[CFString: Any]] else { return [] }
        var tags: Set<String> = []
        for feat in feats {
            if let sel = feat[kCTFontFeatureTypeSelectorsKey] as? [[CFString: Any]] {
                for s in sel { if let t = s[kCTFontOpenTypeFeatureTag] as? String { tags.insert(t) } }
            }
            if let t = feat[kCTFontOpenTypeFeatureTag] as? String { tags.insert(t) }
        }
        return tags.sorted()
    }

    /// All glyphs in a font (for the glyph browser), up to `limit`.
    public static func glyphCount(_ fontName: String) -> Int { CTFontGetGlyphCount(CTFontCreateWithName(fontName as CFString, 12, nil)) }

    // MARK: Attributed string

    public static func attributedString(_ t: TextContent) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in t.runs {
            let a = run.attributes
            var text = run.text
            switch a.capitalization {
            case .allCaps: text = text.uppercased()
            case .lowercase: text = text.lowercased()
            case .titleCase: text = text.capitalized
            case .none, .smallCaps: break
            }
            let (f, _) = font(for: a)
            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): f,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): a.color.cgColor,
                NSAttributedString.Key(kCTLigatureAttributeName as String): a.ligatures,
                NSAttributedString.Key(kCTTrackingAttributeName as String): CGFloat(a.size * a.tracking / 1000),
            ]
            if let k = a.kerning { attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = CGFloat(k) }
            if a.baselineMode != .normal { attrs[NSAttributedString.Key(kCTSuperscriptAttributeName as String)] = a.baselineMode == .superscript ? 1 : -1 }
            if let o = t.outline, o.isEnabled {
                if case .color(let c) = o.paint { attrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = c.cgColor }
                attrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -CGFloat(o.width / max(a.size, 1) * 100)
            }
            // Private keys for manual decoration drawing.
            if a.underline { attrs[.lumeraUnderline] = true }
            if a.strikethrough { attrs[.lumeraStrike] = true }
            if a.baselineShift != 0 { attrs[.lumeraBaselineShift] = CGFloat(a.baselineShift) }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        let p = t.paragraph
        var align: CTTextAlignment
        switch p.alignment { case .left: align = .left; case .center: align = .center; case .right: align = .right; case .justified: align = .justified }
        var lineMult = CGFloat(max(0.3, p.lineHeightMultiple))
        var paraSpacing = CGFloat(p.paragraphSpacing)
        var indent = CGFloat(p.firstLineIndent)
        var tabInterval = CGFloat(max(1, p.tabInterval))
        let style: CTParagraphStyle = withUnsafePointer(to: &align) { alignPtr in
            withUnsafePointer(to: &lineMult) { lm in
                withUnsafePointer(to: &paraSpacing) { ps in
                    withUnsafePointer(to: &indent) { ind in
                        withUnsafePointer(to: &tabInterval) { ti in
                            let settings = [
                                CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignPtr),
                                CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: MemoryLayout<CGFloat>.size, value: lm),
                                CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: MemoryLayout<CGFloat>.size, value: ps),
                                CTParagraphStyleSetting(spec: .firstLineHeadIndent, valueSize: MemoryLayout<CGFloat>.size, value: ind),
                                CTParagraphStyleSetting(spec: .defaultTabInterval, valueSize: MemoryLayout<CGFloat>.size, value: ti)]
                            return CTParagraphStyleCreate(settings, settings.count)
                        }
                    }
                }
            }
        }
        out.addAttribute(NSAttributedString.Key(kCTParagraphStyleAttributeName as String), value: style, range: NSRange(location: 0, length: out.length))
        return out
    }

    // MARK: Layout

    public struct LaidOutFrame {
        public var frame: CTFrame
        public var rect: CGRect
    }

    public struct Layout {
        public var frames: [LaidOutFrame]
        /// Tight bounds of the laid-out text in layer-local (y-down) space.
        public var bounds: CGRect
        public var attributed: NSAttributedString
        public var overflow: Bool
    }

    /// Lays out point, box and multi-column text. Path/circle modes return bounds only.
    public static func layout(_ t: TextContent) -> Layout {
        let attr = attributedString(t)
        let setter = CTFramesetterCreateWithAttributedString(attr)
        switch t.mode {
        case .point(let origin):
            let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, CGSize(width: 100_000, height: 100_000), nil)
            let w = ceil(size.width) + 2, h = ceil(size.height) + 2
            var x = origin.x
            switch t.paragraph.alignment { case .center: x -= w / 2; case .right: x -= w; default: break }
            let rect = CGRect(x: x, y: origin.y, width: w, height: h)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil), nil)
            return Layout(frames: [LaidOutFrame(frame: frame, rect: rect)], bounds: rect, attributed: attr, overflow: false)
        case .box(let box):
            let cols = max(1, min(t.paragraph.columns, 12))
            let gap = CGFloat(t.paragraph.columnGap)
            let colW = max(4, (box.width - gap * CGFloat(cols - 1)) / CGFloat(cols))
            var frames: [LaidOutFrame] = []
            var start = 0
            for c in 0..<cols {
                let r = CGRect(x: box.minX + CGFloat(c) * (colW + gap), y: box.minY, width: colW, height: max(4, box.height))
                let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: CGRect(origin: .zero, size: r.size), transform: nil), nil)
                frames.append(LaidOutFrame(frame: frame, rect: r))
                let vis = CTFrameGetVisibleStringRange(frame)
                start = vis.location + vis.length
                if start >= attr.length { break }
            }
            return Layout(frames: frames, bounds: box, attributed: attr, overflow: start < attr.length)
        case .onPath(let path, _):
            let b = path.bounds.insetBy(dx: -CGFloat(maxSize(t)) * 1.5, dy: -CGFloat(maxSize(t)) * 1.5)
            return Layout(frames: [], bounds: b, attributed: attr, overflow: false)
        case .circle(let c, let r, _, _):
            let m = CGFloat(r) + CGFloat(maxSize(t)) * 1.5
            return Layout(frames: [], bounds: CGRect(x: c.x - m, y: c.y - m, width: 2 * m, height: 2 * m), attributed: attr, overflow: false)
        }
    }

    static func maxSize(_ t: TextContent) -> Double { t.runs.map(\.attributes.size).max() ?? 48 }

    /// Bounds of the text in layer-local space.
    public static func bounds(_ t: TextContent) -> CGRect { layout(t).bounds }

    // MARK: Drawing

    /// Draws text into a y-down context whose CTM maps layer-local space.
    public static func draw(_ t: TextContent, in ctx: CGContext) {
        let lay = layout(t)
        ctx.saveGState()
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)
        switch t.mode {
        case .point, .box:
            for f in lay.frames { drawFrame(f.frame, rect: f.rect, in: ctx) }
        case .onPath(let path, let offset):
            drawOnPath(lay.attributed, path: path.cgPath, startFraction: offset, in: ctx, inside: false)
        case .circle(let c, let r, let start, let inside):
            drawOnPath(lay.attributed, path: circlePath(center: c, radius: r, start: start, inside: inside), startFraction: 0, in: ctx, inside: inside)
        }
        ctx.restoreGState()
    }

    static func drawFrame(_ frame: CTFrame, rect: CGRect, in ctx: CGContext) {
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        ctx.saveGState()
        // Core Text is y-up; flip locally inside the frame rectangle.
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        for (i, line) in lines.enumerated() {
            let o = origins[i]
            drawLine(line, origin: o, in: ctx)
        }
        ctx.restoreGState()
    }

    static func drawLine(_ line: CTLine, origin: CGPoint, in ctx: CGContext) {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        for run in runs {
            let attrs = CTRunGetAttributes(run) as NSDictionary as? [NSAttributedString.Key: Any] ?? [:]
            let shift = attrs[.lumeraBaselineShift] as? CGFloat ?? 0
            ctx.textPosition = CGPoint(x: origin.x, y: origin.y + shift)
            CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
            let underline = attrs[.lumeraUnderline] as? Bool ?? false
            let strike = attrs[.lumeraStrike] as? Bool ?? false
            if underline || strike {
                guard let font = ctFont(attrs) else { continue }
                var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, &leading))
                var pos = CGPoint.zero
                CTRunGetPositions(run, CFRange(location: 0, length: 1), &pos)
                ctx.setFillColor(ctColor(attrs))
                let thick = max(1, CTFontGetUnderlineThickness(font))
                if underline { ctx.fill(CGRect(x: origin.x + pos.x, y: origin.y + shift + CTFontGetUnderlinePosition(font) - thick / 2, width: width, height: thick)) }
                if strike { ctx.fill(CGRect(x: origin.x + pos.x, y: origin.y + shift + CTFontGetXHeight(font) * 0.5 - thick / 2, width: width, height: thick)) }
            }
        }
    }

    /// Flattened polyline with cumulative arc lengths for path text.
    struct ArcPath {
        var points: [CGPoint] = []
        var lengths: [CGFloat] = []
        var total: CGFloat { lengths.last ?? 0 }

        init(_ path: CGPath) {
            var cur = CGPoint.zero, start = CGPoint.zero
            func add(_ p: CGPoint) {
                if let last = points.last { lengths.append((lengths.last ?? 0) + hypot(p.x - last.x, p.y - last.y)) } else { lengths.append(0) }
                points.append(p)
            }
            path.applyWithBlock { e in
                let el = e.pointee
                switch el.type {
                case .moveToPoint: cur = el.points[0]; start = cur; if points.isEmpty { add(cur) }
                case .addLineToPoint: cur = el.points[0]; add(cur)
                case .addQuadCurveToPoint:
                    let c = el.points[0], p = el.points[1], s = cur
                    for i in 1...24 { let t = CGFloat(i) / 24, mt = 1 - t; add(CGPoint(x: mt * mt * s.x + 2 * mt * t * c.x + t * t * p.x, y: mt * mt * s.y + 2 * mt * t * c.y + t * t * p.y)) }
                    cur = p
                case .addCurveToPoint:
                    let c1 = el.points[0], c2 = el.points[1], p = el.points[2], s = cur
                    for i in 1...32 {
                        let t = CGFloat(i) / 32, mt = 1 - t
                        add(CGPoint(x: mt * mt * mt * s.x + 3 * mt * mt * t * c1.x + 3 * mt * t * t * c2.x + t * t * t * p.x,
                                    y: mt * mt * mt * s.y + 3 * mt * mt * t * c1.y + 3 * mt * t * t * c2.y + t * t * t * p.y))
                    }
                    cur = p
                case .closeSubpath: add(start); cur = start
                @unknown default: break
                }
            }
        }

        func pointAndAngle(at d: CGFloat) -> (CGPoint, CGFloat)? {
            guard points.count >= 2, d >= 0, d <= total else { return nil }
            var lo = 0, hi = lengths.count - 1
            while hi - lo > 1 { let m = (lo + hi) / 2; if lengths[m] > d { hi = m } else { lo = m } }
            let a = points[lo], b = points[hi]
            let seg = max(lengths[hi] - lengths[lo], 1e-6)
            let t = (d - lengths[lo]) / seg
            return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), atan2(b.y - a.y, b.x - a.x))
        }
    }

    /// Enumerates glyphs laid along a path: (glyph outline, transform into layer space, color).
    static func forEachPathGlyph(_ attr: NSAttributedString, path: CGPath, startFraction: Double, inside: Bool,
                                 _ body: (CGPath, CGAffineTransform, CGColor) -> Void) {
        let arc = ArcPath(path)
        guard arc.total > 0 else { return }
        let line = CTLineCreateWithAttributedString(attr)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        let startD = CGFloat(min(max(startFraction, 0), 1)) * arc.total
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attrs = CTRunGetAttributes(run) as NSDictionary as? [NSAttributedString.Key: Any] ?? [:]
            guard let font = ctFont(attrs) else { continue }
            let color = ctColor(attrs)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            CTRunGetAdvances(run, CFRange(location: 0, length: count), &advances)
            let ascent = CTFontGetAscent(font)
            for i in 0..<count {
                let mid = startD + positions[i].x + advances[i].width / 2
                guard let (pt, angle) = arc.pointAndAngle(at: mid), let gp = CTFontCreatePathForGlyph(font, glyphs[i], nil) else { continue }
                // Glyph paths are y-up; flip and center horizontally on the path point.
                let t = CGAffineTransform(translationX: -advances[i].width / 2, y: inside ? -ascent : 0)
                    .concatenating(CGAffineTransform(scaleX: 1, y: -1))
                    .concatenating(CGAffineTransform(rotationAngle: angle))
                    .concatenating(CGAffineTransform(translationX: pt.x, y: pt.y))
                body(gp, t, color)
            }
        }
    }

    static func drawOnPath(_ attr: NSAttributedString, path: CGPath, startFraction: Double, in ctx: CGContext, inside: Bool) {
        forEachPathGlyph(attr, path: path, startFraction: startFraction, inside: inside) { gp, t, color in
            ctx.saveGState()
            ctx.concatenate(t)
            ctx.setFillColor(color)
            ctx.addPath(gp)
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    static func circlePath(center c: CGPoint, radius r: Double, start: Double, inside: Bool) -> CGPath {
        let rr = CGFloat(max(1, r))
        let p = CGMutablePath()
        let a0 = CGFloat(start * .pi / 180)
        p.addArc(center: c, radius: rr, startAngle: a0 - .pi / 2, endAngle: a0 - .pi / 2 + (inside ? -2 : 2) * .pi, clockwise: inside)
        return p
    }

    // MARK: Outlines

    /// Converts text to vector outlines in layer-local space.
    public static func outlinePath(_ t: TextContent) -> CGPath {
        let path = CGMutablePath()
        let lay = layout(t)
        switch t.mode {
        case .point, .box:
            for f in lay.frames {
                let lines = CTFrameGetLines(f.frame) as? [CTLine] ?? []
                var origins = [CGPoint](repeating: .zero, count: lines.count)
                CTFrameGetLineOrigins(f.frame, CFRange(location: 0, length: 0), &origins)
                for (i, line) in lines.enumerated() {
                    for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                        let attrs = CTRunGetAttributes(run) as NSDictionary as? [NSAttributedString.Key: Any] ?? [:]
                        guard let font = ctFont(attrs) else { continue }
                        let shift = attrs[.lumeraBaselineShift] as? CGFloat ?? 0
                        let n = CTRunGetGlyphCount(run)
                        var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
                        CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
                        CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
                        for g in 0..<n {
                            guard let gp = CTFontCreatePathForGlyph(font, glyphs[g], nil) else { continue }
                            // y-up frame coords → y-down layer space.
                            let x = f.rect.minX + origins[i].x + pos[g].x
                            let yUp = origins[i].y + pos[g].y + shift
                            let t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: f.rect.maxY - yUp)
                            path.addPath(gp, transform: t)
                        }
                    }
                }
            }
        case .onPath(let p, let offset):
            forEachPathGlyph(lay.attributed, path: p.cgPath, startFraction: offset, inside: false) { gp, t, _ in path.addPath(gp, transform: t) }
        case .circle(let c, let r, let start, let inside):
            forEachPathGlyph(lay.attributed, path: circlePath(center: c, radius: r, start: start, inside: inside), startFraction: 0, inside: inside) { gp, t, _ in path.addPath(gp, transform: t) }
        }
        return path
    }
}

/// Extracts a CTFont from Core Text run attributes (type-checked).
func ctFont(_ attrs: [NSAttributedString.Key: Any]) -> CTFont? {
    guard let v = attrs[NSAttributedString.Key(kCTFontAttributeName as String)], CFGetTypeID(v as CFTypeRef) == CTFontGetTypeID() else { return nil }
    return (v as! CTFont) // Safe: type verified with CFGetTypeID.
}

/// Extracts the foreground CGColor from Core Text run attributes (type-checked).
func ctColor(_ attrs: [NSAttributedString.Key: Any]) -> CGColor {
    guard let v = attrs[NSAttributedString.Key(kCTForegroundColorAttributeName as String)], CFGetTypeID(v as CFTypeRef) == CGColor.typeID else { return CGColor(gray: 0, alpha: 1) }
    return (v as! CGColor) // Safe: type verified with CFGetTypeID.
}

extension TextLayoutMode {
    var anchor: CGPoint {
        switch self {
        case .point(let o): return o
        case .box(let r): return r.origin
        case .onPath(let p, _): return p.bounds.origin
        case .circle(let c, let r, _, _): return CGPoint(x: c.x - CGFloat(r), y: c.y)
        }
    }
}

extension NSAttributedString.Key {
    static let lumeraUnderline = NSAttributedString.Key("LumeraUnderline")
    static let lumeraStrike = NSAttributedString.Key("LumeraStrike")
    static let lumeraBaselineShift = NSAttributedString.Key("LumeraBaselineShift")
}
