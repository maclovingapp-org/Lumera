import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Parsed SVG content. Scripts, event handlers, external references and CSS style sheets
/// are never executed or fetched; unsupported constructs are reported in `warnings`.
public struct SVGDocument: @unchecked Sendable {
    // @unchecked: CGPath/CGImage values are immutable after parsing.
    public struct Shape {
        public var id: String?
        public var path: CGPath
        public var fill: Paint?
        public var fillOpacity: Double
        public var fillRule: FillRule
        public var stroke: StrokeStyle?
        public var opacity: Double
        public var isOpen: Bool
    }
    public struct Text {
        public var id: String?
        public var text: String
        public var origin: CGPoint
        public var fontFamily: String
        public var fontSize: Double
        public var fontWeight: String
        public var color: LColor
        public var anchor: String
        public var transform: CGAffineTransform
        public var opacity: Double
    }
    public struct Image {
        public var id: String?
        public var image: CGImage
        public var rect: CGRect
        public var transform: CGAffineTransform
        public var opacity: Double
    }
    public enum Node {
        case shape(Shape)
        case text(Text)
        case image(Image)
        case group(id: String?, opacity: Double, children: [Node])
    }

    public var size: CGSize
    public var nodes: [Node]
    public var warnings: [String]

    /// Draws the document into a y-down context of `size` (scaled from the SVG's size).
    public func draw(in ctx: CGContext, targetSize: CGSize) {
        ctx.saveGState()
        ctx.scaleBy(x: targetSize.width / max(size.width, 1), y: targetSize.height / max(size.height, 1))
        drawNodes(nodes, ctx)
        ctx.restoreGState()
    }

    func drawNodes(_ nodes: [Node], _ ctx: CGContext) {
        for n in nodes {
            switch n {
            case .shape(let s):
                ctx.saveGState()
                ctx.setAlpha(CGFloat(s.opacity))
                if let f = s.fill, !s.isOpen {
                    ctx.saveGState()
                    ctx.setAlpha(CGFloat(s.opacity * s.fillOpacity))
                    ctx.addPath(s.path)
                    ctx.clip(using: s.fillRule == .evenOdd ? .evenOdd : .winding)
                    VectorRenderer.fill(f, bounds: s.path.boundingBoxOfPath, in: ctx, imageForAsset: { _ in nil })
                    ctx.restoreGState()
                }
                if let st = s.stroke { VectorRenderer.stroke(VectorPath(cgPath: s.path), style: st, in: ctx) }
                ctx.restoreGState()
            case .text(let t):
                ctx.saveGState()
                ctx.concatenate(t.transform)
                ctx.setAlpha(CGFloat(t.opacity))
                TextEngine.draw(t.content, in: ctx)
                ctx.restoreGState()
            case .image(let i):
                ctx.saveGState()
                ctx.concatenate(i.transform)
                ctx.setAlpha(CGFloat(i.opacity))
                VectorRenderer.drawImageUpright(i.image, in: i.rect, ctx: ctx)
                ctx.restoreGState()
            case .group(_, let op, let children):
                ctx.saveGState()
                ctx.setAlpha(CGFloat(op))
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                drawNodes(children, ctx)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
        }
    }
}

extension SVGDocument.Text {
    /// Text content for Lumera's text engine; `origin` is the SVG baseline point.
    var content: TextContent {
        let face = TextEngine.resolvePostScriptName(family: fontFamily, weight: fontWeight)
        let attrs = TextAttributes(fontName: face, fontFamily: fontFamily, size: fontSize, color: color)
        let (font, _) = TextEngine.font(for: attrs)
        let ascent = CTFontGetAscent(font)
        var para = ParagraphAttributes()
        para.alignment = anchor == "middle" ? .center : (anchor == "end" ? .right : .left)
        return TextContent(runs: [TextRun(text, attrs)], paragraph: para, mode: .point(origin: CGPoint(x: origin.x, y: origin.y - ascent - 1)))
    }
}

import CoreText

extension TextEngine {
    /// Finds an installed PostScript name for a family and CSS weight.
    public static func resolvePostScriptName(family: String, weight: String) -> String {
        let fam = family.split(separator: ",").first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: " '\"")) } ?? "Helvetica"
        let generic: [String: String] = ["sans-serif": "Helvetica Neue", "serif": "Times New Roman", "monospace": "Menlo", "system-ui": "Helvetica Neue", "cursive": "Snell Roundhand"]
        let resolved = generic[fam.lowercased()] ?? fam
        let bold = ["bold", "700", "800", "900", "bolder"].contains(weight.lowercased())
        let faces = faces(ofFamily: resolved)
        if let f = faces.first(where: { bold ? $0.style.lowercased().contains("bold") : ["regular", "roman", "book", "medium"].contains($0.style.lowercased()) }) { return f.postScript }
        if let f = faces.first { return f.postScript }
        return "HelveticaNeue"
    }
}

/// SVG parsing and writing.
public enum SVGCodec {
    public static let maxElements = 250_000
    public static let maxPathCommands = 2_000_000

    // MARK: Parse

    public static func parse(_ data: Data) throws -> SVGDocument {
        guard data.count < 200 * 1024 * 1024 else { throw LumeraError.malformedInput(format: "SVG", detail: String(localized: "the file is too large")) }
        let p = SVGParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = p
        let ok = parser.parse()
        if let e = p.fatal { throw e }
        guard ok || !p.root.isEmpty else {
            throw LumeraError.malformedInput(format: "SVG", detail: parser.parserError?.localizedDescription ?? String(localized: "invalid XML"))
        }
        guard p.sawSVGRoot else { throw LumeraError.malformedInput(format: "SVG", detail: String(localized: "no <svg> root element")) }
        return SVGDocument(size: p.size, nodes: p.root, warnings: Array(p.warnings))
    }

    // MARK: Path data

    /// Parses SVG path data into a CGPath (throws on malformed data).
    public static func parsePathData(_ d: String) throws -> CGPath {
        let path = CGMutablePath()
        var scanner = PathScanner(d)
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastCubicCtrl: CGPoint?, lastQuadCtrl: CGPoint?
        var cmd: Character = " "
        var count = 0
        while let c = scanner.nextCommand(current: cmd) {
            count += 1
            // Only a new command may follow a closed path; "Z 5" would otherwise repeat forever.
            if cmd == "Z" || cmd == "z", !scanner.readCommand { throw LumeraError.malformedInput(format: "SVG", detail: "path data") }
            if count > maxPathCommands { throw LumeraError.malformedInput(format: "SVG", detail: String(localized: "path too complex")) }
            cmd = c
            let rel = c.isLowercase
            func pt() throws -> CGPoint {
                guard let x = scanner.number(), let y = scanner.number() else { throw LumeraError.malformedInput(format: "SVG", detail: "path data") }
                return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
            }
            switch c.uppercased().first ?? " " {
            case "M":
                cur = try pt(); start = cur; path.move(to: cur)
                cmd = rel ? "l" : "L" // subsequent pairs are implicit lineto
                lastCubicCtrl = nil; lastQuadCtrl = nil
            case "L":
                cur = try pt(); if path.isEmpty { path.move(to: cur) } else { path.addLine(to: cur) }
                lastCubicCtrl = nil; lastQuadCtrl = nil
            case "H":
                guard let x = scanner.number() else { throw LumeraError.malformedInput(format: "SVG", detail: "H") }
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y); path.addLine(to: cur); lastCubicCtrl = nil; lastQuadCtrl = nil
            case "V":
                guard let y = scanner.number() else { throw LumeraError.malformedInput(format: "SVG", detail: "V") }
                cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y); path.addLine(to: cur); lastCubicCtrl = nil; lastQuadCtrl = nil
            case "C":
                let c1 = try pt(), c2 = try pt(), e = try pt()
                path.addCurve(to: e, control1: c1, control2: c2); lastCubicCtrl = c2; lastQuadCtrl = nil; cur = e
            case "S":
                let c1 = lastCubicCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let c2 = try pt(), e = try pt()
                path.addCurve(to: e, control1: c1, control2: c2); lastCubicCtrl = c2; lastQuadCtrl = nil; cur = e
            case "Q":
                let q = try pt(), e = try pt()
                path.addQuadCurve(to: e, control: q); lastQuadCtrl = q; lastCubicCtrl = nil; cur = e
            case "T":
                let q = lastQuadCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let e = try pt()
                path.addQuadCurve(to: e, control: q); lastQuadCtrl = q; lastCubicCtrl = nil; cur = e
            case "A":
                guard let rx = scanner.number(), let ry = scanner.number(), let rot = scanner.number(), let large = scanner.flag(), let sweep = scanner.flag() else {
                    throw LumeraError.malformedInput(format: "SVG", detail: "arc")
                }
                let e = try pt()
                addArc(path, from: cur, to: e, rx: rx, ry: ry, rotation: rot, largeArc: large, sweep: sweep)
                cur = e; lastCubicCtrl = nil; lastQuadCtrl = nil
            case "Z":
                path.closeSubpath(); cur = start; lastCubicCtrl = nil; lastQuadCtrl = nil
            default:
                throw LumeraError.malformedInput(format: "SVG", detail: String(localized: "unknown path command \(String(describing: c))"))
            }
        }
        return path
    }

    /// Endpoint-parameterized elliptical arc → cubic Béziers (SVG spec F.6).
    static func addArc(_ p: CGMutablePath, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, largeArc: Bool, sweep: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        if rx < 1e-9 || ry < 1e-9 || (p0 == p1) { p.addLine(to: p1); return }
        let phi = rotation * .pi / 180
        let cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1p = cosP * dx + sinP * dy, y1p = -sinP * dx + cosP * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 { let s = sqrt(lambda); rx *= s; ry *= s }
        let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coef = den > 0 ? sqrt(max(0, num / den)) : 0
        if largeArc == sweep { coef = -coef }
        let cxp = coef * rx * y1p / ry, cyp = -coef * ry * x1p / rx
        let cx = cosP * cxp - sinP * cyp + (p0.x + p1.x) / 2, cy = sinP * cxp + cosP * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let t1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dt = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dt > 0 { dt -= 2 * .pi } else if sweep && dt < 0 { dt += 2 * .pi }
        let segs = max(1, Int(ceil(abs(dt) / (.pi / 2))))
        let delta = dt / CGFloat(segs)
        let k = 4.0 / 3.0 * tan(delta / 4)
        var t = t1
        for _ in 0..<segs {
            let c1 = cos(t), s1 = sin(t), c2 = cos(t + delta), s2 = sin(t + delta)
            func map(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: cx + rx * x * cosP - ry * y * sinP, y: cy + rx * x * sinP + ry * y * cosP) }
            let q1 = map(c1 - k * s1, s1 + k * c1), q2 = map(c2 + k * s2, s2 - k * c2), e = map(c2, s2)
            p.addCurve(to: e, control1: q1, control2: q2)
            t += delta
        }
    }

    struct PathScanner {
        let chars: [UInt8]
        var i = 0
        /// Whether the last command was written out rather than repeated implicitly.
        var readCommand = false
        init(_ s: String) { chars = Array(s.utf8) }
        mutating func skipSeparators() { while i < chars.count, chars[i] == 0x20 || chars[i] == 0x2C || chars[i] == 0x0A || chars[i] == 0x09 || chars[i] == 0x0D { i += 1 } }
        mutating func nextCommand(current: Character) -> Character? {
            skipSeparators()
            guard i < chars.count else { return nil }
            let c = chars[i], letter = c | 0x20
            readCommand = letter >= 0x61 && letter <= 0x7A && letter != 0x65 // a letter other than e
            if readCommand { i += 1; return Character(Unicode.Scalar(c)) }
            // Implicit repetition of the previous command.
            return current == " " ? nil : current
        }
        mutating func number() -> CGFloat? {
            skipSeparators()
            let start = i
            var seenDot = false, seenExp = false
            if i < chars.count, chars[i] == 0x2D || chars[i] == 0x2B { i += 1 }
            while i < chars.count {
                let c = chars[i]
                if c >= 0x30 && c <= 0x39 { i += 1 }
                else if c == 0x2E && !seenDot && !seenExp { seenDot = true; i += 1 }
                else if c | 0x20 == 0x65 && !seenExp { seenExp = true; i += 1; if i < chars.count, chars[i] == 0x2D || chars[i] == 0x2B { i += 1 } }
                else { break }
            }
            guard i > start, let v = Double(String(decoding: chars[start..<i], as: UTF8.self)), v.isFinite, abs(v) < 1e9 else { return nil }
            return CGFloat(v)
        }
        mutating func flag() -> Bool? {
            skipSeparators()
            guard i < chars.count else { return nil }
            let c = chars[i]; i += 1
            return c == 0x31 ? true : (c == 0x30 ? false : nil)
        }
    }

    // MARK: Values

    /// A number an SVG attribute may hold. Swift also parses "nan" and "inf", which no document can use or save.
    static func number(_ s: some StringProtocol) -> Double? {
        guard let v = Double(s), v.isFinite, abs(v) < 1e12 else { return nil }
        return v
    }

    static func length(_ s: String?, relativeTo ref: CGFloat = 0) -> CGFloat? {
        guard var t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        var mult: CGFloat = 1
        let units: [(String, CGFloat)] = [("px", 1), ("pt", 4.0 / 3.0), ("pc", 16), ("mm", 96 / 25.4), ("cm", 96 / 2.54), ("in", 96), ("em", 16), ("ex", 8)]
        if t.hasSuffix("%") { t.removeLast(); guard let v = number(t) else { return nil }; return CGFloat(v) / 100 * ref }
        for (u, m) in units where t.hasSuffix(u) { t.removeLast(u.count); mult = m; break }
        guard let v = number(t) else { return nil }
        return CGFloat(v) * mult
    }

    static func isUsable(_ t: CGAffineTransform) -> Bool { [t.a, t.b, t.c, t.d, t.tx, t.ty].allSatisfy { $0.isFinite && abs($0) < 1e12 } }

    static func transform(_ s: String?) -> CGAffineTransform {
        guard let s else { return .identity }
        var t = CGAffineTransform.identity
        let pattern = /(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)/
        for m in s.matches(of: pattern) {
            let args = m.2.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { number($0) }.map { CGFloat($0) }
            var n = CGAffineTransform.identity
            switch m.1 {
            case "matrix" where args.count == 6: n = CGAffineTransform(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
            case "translate" where !args.isEmpty: n = CGAffineTransform(translationX: args[0], y: args.count > 1 ? args[1] : 0)
            case "scale" where !args.isEmpty: n = CGAffineTransform(scaleX: args[0], y: args.count > 1 ? args[1] : args[0])
            case "rotate" where !args.isEmpty:
                let a = args[0] * .pi / 180
                if args.count == 3 { n = CGAffineTransform(translationX: args[1], y: args[2]).rotated(by: a).translatedBy(x: -args[1], y: -args[2]) }
                else { n = CGAffineTransform(rotationAngle: a) }
            case "skewX" where !args.isEmpty: n = CGAffineTransform(a: 1, b: 0, c: tan(args[0] * .pi / 180), d: 1, tx: 0, ty: 0)
            case "skewY" where !args.isEmpty: n = CGAffineTransform(a: 1, b: tan(args[0] * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default: break
            }
            // SVG applies the list left-to-right to the coordinate system: T = T1 · T2 …
            t = n.concatenating(t)
        }
        return isUsable(t) ? t : .identity
    }

    static let namedColors: [String: String] = [
        "black": "#000000", "white": "#ffffff", "red": "#ff0000", "green": "#008000", "blue": "#0000ff", "yellow": "#ffff00", "cyan": "#00ffff",
        "aqua": "#00ffff", "magenta": "#ff00ff", "fuchsia": "#ff00ff", "gray": "#808080", "grey": "#808080", "silver": "#c0c0c0", "maroon": "#800000",
        "olive": "#808000", "lime": "#00ff00", "teal": "#008080", "navy": "#000080", "purple": "#800080", "orange": "#ffa500", "pink": "#ffc0cb",
        "brown": "#a52a2a", "gold": "#ffd700", "indigo": "#4b0082", "violet": "#ee82ee", "coral": "#ff7f50", "salmon": "#fa8072", "tomato": "#ff6347",
        "crimson": "#dc143c", "khaki": "#f0e68c", "beige": "#f5f5dc", "ivory": "#fffff0", "lavender": "#e6e6fa", "turquoise": "#40e0d0", "tan": "#d2b48c",
        "chocolate": "#d2691e", "skyblue": "#87ceeb", "steelblue": "#4682b4", "slategray": "#708090", "darkgray": "#a9a9a9", "lightgray": "#d3d3d3",
        "darkblue": "#00008b", "darkgreen": "#006400", "darkred": "#8b0000", "orchid": "#da70d6", "plum": "#dda0dd", "seagreen": "#2e8b57",
        "royalblue": "#4169e1", "firebrick": "#b22222", "forestgreen": "#228b22", "hotpink": "#ff69b4", "midnightblue": "#191970", "whitesmoke": "#f5f5f5",
        "transparent": "#00000000",
    ]

    static func color(_ s: String?) -> LColor? {
        guard var t = s?.trimmingCharacters(in: .whitespaces).lowercased(), !t.isEmpty, t != "none" else { return nil }
        if let n = namedColors[t] { t = n }
        if t.hasPrefix("#") { return LColor(hex: t) }
        if t.hasPrefix("rgb") {
            let inner = t.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 3 else { return nil }
            func comp(_ p: String) -> Double { p.hasSuffix("%") ? (number(p.dropLast()) ?? 0) / 100 : (number(p) ?? 0) / 255 }
            let a = parts.count > 3 ? (number(parts[3]) ?? 1) : 1
            return LColor(red: comp(parts[0]), green: comp(parts[1]), blue: comp(parts[2]), alpha: min(max(a, 0), 1))
        }
        return nil
    }

    // MARK: Write

    public struct WriteOptions: Sendable {
        public var textAsOutlines = false
        public var embedRasterLayers = true
        public init() {}
    }

    /// Serializes a document to SVG. Vector and text layers stay vector; other layers are
    /// embedded as PNG images rendered by Lumera's compositor.
    public static func write(_ snap: DocumentSnapshot, options: WriteOptions = WriteOptions(), rasterize: (LayerID) -> (CGImage, CGRect)?) -> (String, [String]) {
        var warnings: [String] = []
        var defs: [String] = []
        var gradCount = 0
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
        func num(_ v: CGFloat, _ digits: Int = 3) -> String {
            let d = Double(v)
            guard d.isFinite, abs(d) < 1e15 else { return "0" }
            return d == d.rounded() ? String(Int(d)) : String(format: "%.\(digits)f", d)
        }
        func colorStr(_ c: LColor) -> String { String(format: "#%02x%02x%02x", Int(min(max(c.red, 0), 1) * 255 + 0.5), Int(min(max(c.green, 0), 1) * 255 + 0.5), Int(min(max(c.blue, 0), 1) * 255 + 0.5)) }
        func paintAttr(_ p: Paint, bounds: CGRect) -> (String, Double) {
            switch p {
            case .color(let c): return (colorStr(c), c.alpha)
            case .gradient(let g):
                gradCount += 1
                let id = "lg\(gradCount)"
                let stops = g.sortedStops.map { "<stop offset=\"\(num($0.location))\" stop-color=\"\(colorStr($0.color))\" stop-opacity=\"\(num($0.color.alpha))\"/>" }.joined()
                if g.type == .radial {
                    let r = hypot(g.end.x - g.start.x, g.end.y - g.start.y)
                    defs.append("<radialGradient id=\"\(id)\" cx=\"\(num(g.start.x))\" cy=\"\(num(g.start.y))\" r=\"\(num(r))\">\(stops)</radialGradient>")
                } else {
                    if g.type != .linear { warnings.append(String(localized: "\(g.type.displayName) gradients are exported as linear gradients in SVG.")) }
                    defs.append("<linearGradient id=\"\(id)\" x1=\"\(num(g.start.x))\" y1=\"\(num(g.start.y))\" x2=\"\(num(g.end.x))\" y2=\"\(num(g.end.y))\">\(stops)</linearGradient>")
                }
                return ("url(#\(id))", 1)
            case .image:
                warnings.append(String(localized: "Image fills are exported as gray in SVG."))
                return ("#808080", 1)
            }
        }
        func pathData(_ p: CGPath) -> String {
            var out = ""
            p.applyWithBlock { e in
                let el = e.pointee
                switch el.type {
                case .moveToPoint: out += "M\(num(el.points[0].x)) \(num(el.points[0].y))"
                case .addLineToPoint: out += "L\(num(el.points[0].x)) \(num(el.points[0].y))"
                case .addQuadCurveToPoint: out += "Q\(num(el.points[0].x)) \(num(el.points[0].y)) \(num(el.points[1].x)) \(num(el.points[1].y))"
                case .addCurveToPoint: out += "C\(num(el.points[0].x)) \(num(el.points[0].y)) \(num(el.points[1].x)) \(num(el.points[1].y)) \(num(el.points[2].x)) \(num(el.points[2].y))"
                case .closeSubpath: out += "Z"
                @unknown default: break
                }
            }
            return out
        }
        func matrix(_ t: CGAffineTransform) -> String {
            t.isIdentity ? "" : " transform=\"matrix(\(num(t.a, 8)) \(num(t.b, 8)) \(num(t.c, 8)) \(num(t.d, 8)) \(num(t.tx)) \(num(t.ty)))\""
        }
        func blend(_ m: BlendMode) -> String {
            let map: [BlendMode: String] = [.multiply: "multiply", .screen: "screen", .overlay: "overlay", .darken: "darken", .lighten: "lighten",
                                            .colorDodge: "color-dodge", .colorBurn: "color-burn", .hardLight: "hard-light", .softLight: "soft-light",
                                            .difference: "difference", .exclusion: "exclusion", .hue: "hue", .saturation: "saturation", .color: "color", .luminosity: "luminosity"]
            if let v = map[m] { return " style=\"mix-blend-mode:\(v)\"" }
            if m != .normal && m != .passThrough { warnings.append(String(localized: "Blend mode \(m.displayName) has no SVG equivalent and was exported as Normal.")) }
            return ""
        }
        func node(_ id: LayerID, depth: Int) -> String {
            guard let l = snap.layers[id], l.isVisible else { return "" }
            let ind = String(repeating: "  ", count: depth)
            let op = l.opacity < 0.999 ? " opacity=\"\(num(l.opacity))\"" : ""
            let name = " id=\"\(esc(l.name.replacingOccurrences(of: " ", with: "_")))-\(l.id.uuidString.prefix(6))\""
            switch l.content {
            case .group, .artboard:
                let inner = l.children.map { node($0, depth: depth + 1) }.joined()
                return "\(ind)<g\(name)\(op)\(matrix(l.transform))\(blend(l.blendMode))>\n\(inner)\(ind)</g>\n"
            case .vector(let v) where l.effects.isEmpty && l.mask == nil:
                let d = pathData(v.path.cgPath)
                var attrs = ""
                if let f = v.fills.first(where: \.isEnabled), !v.shape.isOpen {
                    let (pv, pa) = paintAttr(f.paint, bounds: v.path.bounds)
                    attrs += " fill=\"\(pv)\""
                    if f.opacity * pa < 0.999 { attrs += " fill-opacity=\"\(num(f.opacity * pa))\"" }
                    if v.path.fillRule == .evenOdd { attrs += " fill-rule=\"evenodd\"" }
                    if v.fills.filter(\.isEnabled).count > 1 { warnings.append(String(localized: "Only the first fill of “\(l.name)” is exported to SVG.")) }
                } else { attrs += " fill=\"none\"" }
                if let s = v.strokes.first(where: \.isEnabled) {
                    let (sv, sa) = paintAttr(s.paint, bounds: v.path.bounds)
                    attrs += " stroke=\"\(sv)\" stroke-width=\"\(num(s.width))\" stroke-linecap=\"\(s.cap.rawValue)\" stroke-linejoin=\"\(s.join.rawValue)\""
                    if s.opacity * sa < 0.999 { attrs += " stroke-opacity=\"\(num(s.opacity * sa))\"" }
                    if !s.dash.isEmpty { attrs += " stroke-dasharray=\"\(s.dash.map { num($0) }.joined(separator: " "))\"" }
                    if s.alignment != .center { warnings.append(String(localized: "Inside/outside stroke alignment is exported as centered in SVG.")) }
                }
                return "\(ind)<path\(name) d=\"\(d)\"\(attrs)\(op)\(matrix(l.transform))\(blend(l.blendMode))/>\n"
            case .text(let t) where !options.textAsOutlines && l.effects.isEmpty && l.mask == nil:
                if case .point(let o) = t.mode, let run = t.runs.first {
                    let a = run.attributes
                    let (font, _) = TextEngine.font(for: a)
                    let baseline = o.y + CTFontGetAscent(font) + 1
                    let lines = t.plainText.components(separatedBy: "\n")
                    let lh = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
                    let spans = lines.enumerated().map { i, line in "<tspan x=\"\(num(o.x))\" y=\"\(num(baseline + lh * CGFloat(i) * CGFloat(t.paragraph.lineHeightMultiple)))\">\(esc(line))</tspan>" }.joined()
                    if t.runs.count > 1 { warnings.append(String(localized: "Mixed formatting in “\(l.name)” is simplified in SVG.")) }
                    return "\(ind)<text\(name) font-family=\"\(esc(a.fontFamily))\" font-size=\"\(num(a.size))\" fill=\"\(colorStr(a.color))\"\(op)\(matrix(l.transform))\(blend(l.blendMode))>\(spans)</text>\n"
                }
                let outline = TextEngine.outlinePath(t)
                let color = t.runs.first?.attributes.color ?? .black
                return "\(ind)<path\(name) d=\"\(pathData(outline))\" fill=\"\(colorStr(color))\"\(op)\(matrix(l.transform))/>\n"
            case .text(let t) where options.textAsOutlines && l.effects.isEmpty:
                let color = t.runs.first?.attributes.color ?? .black
                return "\(ind)<path\(name) d=\"\(pathData(TextEngine.outlinePath(t)))\" fill=\"\(colorStr(color))\"\(op)\(matrix(l.transform))/>\n"
            case .adjustment:
                warnings.append(String(localized: "Adjustment layers can’t be represented in SVG and were omitted."))
                return ""
            default:
                guard options.embedRasterLayers, let (img, rect) = rasterize(id) else { return "" }
                let d = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { return "" }
                CGImageDestinationAddImage(dest, img, nil)
                guard CGImageDestinationFinalize(dest) else { return "" }
                let b64 = (d as Data).base64EncodedString()
                return "\(ind)<image\(name) x=\"\(num(rect.minX))\" y=\"\(num(rect.minY))\" width=\"\(num(rect.width))\" height=\"\(num(rect.height))\" href=\"data:image/png;base64,\(b64)\"\(op)\(blend(l.blendMode))/>\n"
            }
        }
        let body = snap.rootLayers.map { node($0, depth: 1) }.joined()
        let w = snap.canvas.width, h = snap.canvas.height
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        s += "<!-- Created with Lumera -->\n"
        s += "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"\(w)\" height=\"\(h)\" viewBox=\"0 0 \(w) \(h)\">\n"
        if !defs.isEmpty { s += "  <defs>\(defs.joined())</defs>\n" }
        s += body
        s += "</svg>\n"
        return (s, Array(Set(warnings)).sorted())
    }
}

/// XMLParser delegate building the SVG node tree with inherited presentation attributes.
final class SVGParserDelegate: NSObject, XMLParserDelegate {
    struct Style {
        var fill: String? = "#000000"
        var fillOpacity: Double = 1
        var fillRule: String = "nonzero"
        var stroke: String? = nil
        var strokeWidth: Double = 1
        var strokeOpacity: Double = 1
        var lineCap = "butt", lineJoin = "miter"
        var dash: [Double] = []
        var fontFamily = "Helvetica", fontSize = 16.0, fontWeight = "normal", textAnchor = "start"
        var transform = CGAffineTransform.identity
    }
    struct Frame { var style: Style; var id: String?; var opacity: Double; var children: [SVGDocument.Node]; var isDefs: Bool; var name: String }

    var stack: [Frame] = []
    var root: [SVGDocument.Node] = []
    var size = CGSize(width: 100, height: 100)
    var viewBoxTransform = CGAffineTransform.identity
    var sawSVGRoot = false
    var warnings = Set<String>()
    var fatal: LumeraError?
    var elementCount = 0
    var gradients: [String: GradientSpec] = [:]
    var gradientUnitsUser: [String: Bool] = [:]
    var currentGradient: (id: String, spec: GradientSpec, user: Bool)?
    var textBuffer = ""
    var textAttrs: [String: String]?
    var textFrameStyle: Style?
    var skipDepth = 0
    var shapeDefs: [String: SVGDocument.Node] = [:]

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes rawAttrs: [String: String] = [:]) {
        elementCount += 1
        if elementCount > SVGCodec.maxElements { fatal = .malformedInput(format: "SVG", detail: String(localized: "too many elements")); parser.abortParsing(); return }
        if skipDepth > 0 { skipDepth += 1; return }
        var attrs = rawAttrs
        if let styleAttr = attrs["style"] {
            for decl in styleAttr.split(separator: ";") {
                let kv = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { attrs[kv[0]] = kv[1] }
            }
        }
        let local = name.split(separator: ":").last.map(String.init) ?? name
        // Never execute or fetch anything.
        if ["script", "foreignObject", "iframe", "animate", "animateTransform", "set", "style", "filter", "mask", "clipPath", "pattern", "symbol", "marker"].contains(local) {
            if local != "style" && local != "script" { warnings.insert(String(localized: "Unsupported SVG element <\(local)> was skipped.")) }
            if local == "style" { warnings.insert(String(localized: "CSS style sheets are not applied; inline styles are.")) }
            skipDepth = 1
            return
        }
        var style = stack.last?.style ?? Style()
        if let v = attrs["fill"] { style.fill = v == "none" ? nil : v }
        if let v = attrs["fill-opacity"], let d = SVGCodec.number(v) { style.fillOpacity = d }
        if let v = attrs["fill-rule"] { style.fillRule = v }
        if let v = attrs["stroke"] { style.stroke = v == "none" ? nil : v }
        if let v = attrs["stroke-width"], let d = SVGCodec.length(v) { style.strokeWidth = Double(d) }
        if let v = attrs["stroke-opacity"], let d = SVGCodec.number(v) { style.strokeOpacity = d }
        if let v = attrs["stroke-linecap"] { style.lineCap = v }
        if let v = attrs["stroke-linejoin"] { style.lineJoin = v }
        if let v = attrs["stroke-dasharray"], v != "none" { style.dash = v.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { SVGCodec.number($0) }.map { max(0, $0) }; if style.dash.allSatisfy({ $0 == 0 }) { style.dash = [] } }
        if let v = attrs["font-family"] { style.fontFamily = v }
        if let v = attrs["font-size"], let d = SVGCodec.length(v) { style.fontSize = Double(d) }
        if let v = attrs["font-weight"] { style.fontWeight = v }
        if let v = attrs["text-anchor"] { style.textAnchor = v }
        let own = SVGCodec.transform(attrs["transform"])
        let combined = own.concatenating(style.transform)
        if SVGCodec.isUsable(combined) { style.transform = combined }
        let opacity = min(max(attrs["opacity"].flatMap { SVGCodec.number($0) } ?? 1, 0), 1)
        let inDefs = stack.last?.isDefs ?? false

        switch local {
        case "svg":
            if !sawSVGRoot {
                sawSVGRoot = true
                let vb = attrs["viewBox"]?.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { SVGCodec.number($0) }
                let vbSize: (Double, Double)? = { if let v = vb, v.count == 4 { return (v[2], v[3]) }; return nil }()
                let w = SVGCodec.length(attrs["width"], relativeTo: 100) ?? CGFloat(vbSize?.0 ?? 100)
                let h = SVGCodec.length(attrs["height"], relativeTo: 100) ?? CGFloat(vbSize?.1 ?? 100)
                size = CGSize(width: max(1, min(w, 30000)), height: max(1, min(h, 30000)))
                if let vb, vb.count == 4, vb[2] > 0, vb[3] > 0 {
                    let s = min(size.width / CGFloat(vb[2]), size.height / CGFloat(vb[3]))
                    viewBoxTransform = CGAffineTransform(translationX: -CGFloat(vb[0]), y: -CGFloat(vb[1])).concatenating(CGAffineTransform(scaleX: s, y: s))
                        .concatenating(CGAffineTransform(translationX: (size.width - CGFloat(vb[2]) * s) / 2, y: (size.height - CGFloat(vb[3]) * s) / 2))
                }
                if !SVGCodec.isUsable(viewBoxTransform) { viewBoxTransform = .identity }
                style.transform = own.concatenating(viewBoxTransform)
            }
            stack.append(Frame(style: style, id: attrs["id"], opacity: opacity, children: [], isDefs: false, name: local))
        case "g", "a", "switch":
            stack.append(Frame(style: style, id: attrs["id"], opacity: opacity, children: [], isDefs: inDefs, name: local))
        case "defs":
            stack.append(Frame(style: style, id: nil, opacity: 1, children: [], isDefs: true, name: local))
        case "linearGradient", "radialGradient":
            let id = attrs["id"] ?? UUID().uuidString
            let user = attrs["gradientUnits"] == "userSpaceOnUse"
            var spec: GradientSpec
            if let href = (attrs["xlink:href"] ?? attrs["href"]), href.hasPrefix("#"), let base = gradients[String(href.dropFirst())] { spec = base } else { spec = GradientSpec(stops: []) }
            if local == "linearGradient" {
                spec.type = .linear
                spec.start = CGPoint(x: SVGCodec.length(attrs["x1"], relativeTo: 1) ?? spec.start.x, y: SVGCodec.length(attrs["y1"], relativeTo: 1) ?? 0)
                spec.end = CGPoint(x: SVGCodec.length(attrs["x2"], relativeTo: 1) ?? (attrs["x2"] == nil ? 1 : spec.end.x), y: SVGCodec.length(attrs["y2"], relativeTo: 1) ?? 0)
                if attrs["x1"] == nil && attrs["x2"] == nil { spec.start = CGPoint(x: 0, y: 0); spec.end = CGPoint(x: 1, y: 0) }
            } else {
                spec.type = .radial
                let cx = SVGCodec.length(attrs["cx"], relativeTo: 1) ?? 0.5, cy = SVGCodec.length(attrs["cy"], relativeTo: 1) ?? 0.5
                let r = SVGCodec.length(attrs["r"], relativeTo: 1) ?? 0.5
                spec.start = CGPoint(x: cx, y: cy); spec.end = CGPoint(x: cx + r, y: cy)
            }
            currentGradient = (id, spec, user)
            stack.append(Frame(style: style, id: id, opacity: 1, children: [], isDefs: true, name: local))
        case "stop":
            guard var g = currentGradient else { break }
            var off = attrs["offset"].map { $0.hasSuffix("%") ? (SVGCodec.number($0.dropLast()) ?? 0) / 100 : (SVGCodec.number($0) ?? 0) } ?? 0
            off = min(max(off, 0), 1)
            var c = SVGCodec.color(attrs["stop-color"]) ?? .black
            if let o = attrs["stop-opacity"].flatMap({ SVGCodec.number($0) }) { c.alpha *= o }
            g.spec.stops.append(GradientStop(location: off, color: c))
            currentGradient = g
            stack.append(Frame(style: style, id: nil, opacity: 1, children: [], isDefs: true, name: local))
        case "path", "rect", "circle", "ellipse", "line", "polyline", "polygon":
            if let path = makePath(local, attrs) {
                let t = style.transform
                var tt = t
                let final = path.copy(using: &tt) ?? path
                if let shape = makeShape(final, style: style, opacity: opacity, id: attrs["id"], open: local == "line" || local == "polyline") {
                    if inDefs, let id = attrs["id"] { shapeDefs[id] = .shape(shape) } else { stack[stack.count - 1].children.append(.shape(shape)) }
                }
            } else if !(local == "path" && (attrs["d"] ?? "").isEmpty) {
                warnings.insert(String(localized: "A malformed <\(local)> element was skipped."))
            }
            stack.append(Frame(style: style, id: nil, opacity: 1, children: [], isDefs: inDefs, name: local))
        case "text":
            textBuffer = ""
            textAttrs = attrs
            textFrameStyle = style
            stack.append(Frame(style: style, id: attrs["id"], opacity: opacity, children: [], isDefs: inDefs, name: local))
        case "tspan":
            if !textBuffer.isEmpty, !textBuffer.hasSuffix(" ") { textBuffer += " " }
            stack.append(Frame(style: style, id: nil, opacity: 1, children: [], isDefs: inDefs, name: local))
        case "image":
            let href = attrs["xlink:href"] ?? attrs["href"] ?? ""
            if href.hasPrefix("data:image"), let comma = href.firstIndex(of: ","), let data = Data(base64Encoded: String(href[href.index(after: comma)...]), options: .ignoreUnknownCharacters),
               let decoded = try? ImageCodec.decode(data: data, maxPixels: 30_000_000) {
                let rect = CGRect(x: SVGCodec.length(attrs["x"]) ?? 0, y: SVGCodec.length(attrs["y"]) ?? 0,
                                  width: SVGCodec.length(attrs["width"]) ?? CGFloat(decoded.image.width), height: SVGCodec.length(attrs["height"]) ?? CGFloat(decoded.image.height))
                stack[stack.count - 1].children.append(.image(SVGDocument.Image(id: attrs["id"], image: decoded.image, rect: rect, transform: style.transform, opacity: opacity)))
            } else if !href.isEmpty {
                warnings.insert(String(localized: "External images referenced by the SVG were not loaded."))
            }
            stack.append(Frame(style: style, id: nil, opacity: 1, children: [], isDefs: inDefs, name: local))
        case "use":
            let href = attrs["xlink:href"] ?? attrs["href"] ?? ""
            if href.hasPrefix("#"), let node = shapeDefs[String(href.dropFirst())], case .shape(var s) = node {
                let tx = SVGCodec.length(attrs["x"]) ?? 0, ty = SVGCodec.length(attrs["y"]) ?? 0
                var t = CGAffineTransform(translationX: tx, y: ty).concatenating(style.transform)
                s.path = s.path.copy(using: &t) ?? s.path
                stack[stack.count - 1].children.append(.shape(s))
            } else if !href.isEmpty { warnings.insert(String(localized: "Some <use> references could not be resolved.")) }
            stack.append(Frame(style: style, id: nil, opacity: 1, children: [], isDefs: inDefs, name: local))
        default:
            stack.append(Frame(style: style, id: nil, opacity: 1, children: [], isDefs: inDefs, name: local))
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if textAttrs != nil && skipDepth == 0 { textBuffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if skipDepth > 0 { skipDepth -= 1; return }
        guard let frame = stack.popLast() else { return }
        let local = frame.name
        if local == "linearGradient" || local == "radialGradient", let g = currentGradient {
            gradients[g.id] = g.spec
            gradientUnitsUser[g.id] = g.user
            currentGradient = nil
            return
        }
        if local == "text", let attrs = textAttrs, let style = textFrameStyle {
            let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            if !text.isEmpty {
                let x = SVGCodec.length(attrs["x"]?.split(separator: " ").first.map(String.init)) ?? 0
                let y = SVGCodec.length(attrs["y"]?.split(separator: " ").first.map(String.init)) ?? 0
                var c = resolveColor(style.fill) ?? .black
                c.alpha *= style.fillOpacity
                let t = SVGDocument.Text(id: frame.id, text: text, origin: CGPoint(x: x, y: y), fontFamily: style.fontFamily, fontSize: style.fontSize,
                                         fontWeight: style.fontWeight, color: c, anchor: style.textAnchor, transform: style.transform, opacity: frame.opacity)
                if !stack.isEmpty { stack[stack.count - 1].children.append(.text(t)) }
            }
            textAttrs = nil; textFrameStyle = nil; textBuffer = ""
            return
        }
        guard ["svg", "g", "a", "switch"].contains(local) else {
            // Leaf elements: bubble children (none) up.
            if !frame.children.isEmpty, !stack.isEmpty { stack[stack.count - 1].children.append(contentsOf: frame.children) }
            return
        }
        if frame.isDefs { return }
        let node = SVGDocument.Node.group(id: frame.id, opacity: frame.opacity, children: frame.children)
        if stack.isEmpty {
            if local == "svg" { root.append(contentsOf: frame.opacity < 0.999 ? [node] : frame.children) } else { root.append(node) }
        } else if local == "svg" {
            stack[stack.count - 1].children.append(node)
        } else {
            stack[stack.count - 1].children.append(frame.children.count == 1 && frame.opacity >= 0.999 && frame.id == nil ? frame.children[0] : node)
        }
    }

    func resolveColor(_ v: String?) -> LColor? {
        guard let v else { return nil }
        if v.hasPrefix("url(") { return nil }
        return SVGCodec.color(v)
    }

    func resolvePaint(_ v: String?, bounds: CGRect) -> Paint? {
        guard let v else { return nil }
        if v.hasPrefix("url(#") {
            let id = String(v.dropFirst(5).prefix { $0 != ")" })
            guard var g = gradients[id], !g.stops.isEmpty else { return .color(.black) }
            if gradientUnitsUser[id] == true, bounds.width > 0, bounds.height > 0 {
                g.start = CGPoint(x: (g.start.x - bounds.minX) / bounds.width, y: (g.start.y - bounds.minY) / bounds.height)
                g.end = CGPoint(x: (g.end.x - bounds.minX) / bounds.width, y: (g.end.y - bounds.minY) / bounds.height)
            }
            return .gradient(g)
        }
        return SVGCodec.color(v).map { .color($0) }
    }

    func makeShape(_ path: CGPath, style: Style, opacity: Double, id: String?, open: Bool) -> SVGDocument.Shape? {
        let b = path.boundingBoxOfPath
        let fill = open ? nil : resolvePaint(style.fill, bounds: b)
        var stroke: StrokeStyle?
        if let sp = resolvePaint(style.stroke, bounds: b) {
            let scale = sqrt(abs(style.transform.a * style.transform.d - style.transform.b * style.transform.c))
            stroke = StrokeStyle(paint: sp, width: style.strokeWidth * Double(scale), alignment: .center,
                                 cap: LineCapStyle(rawValue: style.lineCap) ?? .butt, join: LineJoinStyle(rawValue: style.lineJoin) ?? .miter,
                                 dash: style.dash.map { $0 * Double(scale) }, opacity: style.strokeOpacity)
        }
        if fill == nil && stroke == nil { return nil }
        return SVGDocument.Shape(id: id, path: path, fill: fill, fillOpacity: style.fillOpacity, fillRule: style.fillRule == "evenodd" ? .evenOdd : .nonZero,
                                 stroke: stroke, opacity: opacity, isOpen: open)
    }

    func makePath(_ el: String, _ a: [String: String]) -> CGPath? {
        func L(_ k: String, _ ref: CGFloat = 0) -> CGFloat { SVGCodec.length(a[k], relativeTo: ref) ?? 0 }
        switch el {
        case "path":
            guard let d = a["d"], !d.isEmpty else { return nil }
            return try? SVGCodec.parsePathData(d)
        case "rect":
            let r = CGRect(x: L("x", size.width), y: L("y", size.height), width: L("width", size.width), height: L("height", size.height))
            guard r.width > 0, r.height > 0 else { return nil }
            var rx = SVGCodec.length(a["rx"]), ry = SVGCodec.length(a["ry"])
            if rx == nil { rx = ry }; if ry == nil { ry = rx }
            let crx = max(0, min(rx ?? 0, r.width / 2)), cry = max(0, min(ry ?? 0, r.height / 2))
            return crx > 0 ? CGPath(roundedRect: r, cornerWidth: crx, cornerHeight: cry, transform: nil) : CGPath(rect: r, transform: nil)
        case "circle":
            let r = L("r", min(size.width, size.height)); guard r > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: L("cx", size.width) - r, y: L("cy", size.height) - r, width: 2 * r, height: 2 * r), transform: nil)
        case "ellipse":
            let rx = L("rx", size.width), ry = L("ry", size.height); guard rx > 0, ry > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: L("cx", size.width) - rx, y: L("cy", size.height) - ry, width: 2 * rx, height: 2 * ry), transform: nil)
        case "line":
            let p = CGMutablePath(); p.move(to: CGPoint(x: L("x1"), y: L("y1"))); p.addLine(to: CGPoint(x: L("x2"), y: L("y2"))); return p
        case "polyline", "polygon":
            let nums = (a["points"] ?? "").split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { SVGCodec.number($0) }
            guard nums.count >= 4 else { return nil }
            let p = CGMutablePath()
            p.addLines(between: stride(from: 0, to: nums.count - 1, by: 2).map { CGPoint(x: nums[$0], y: nums[$0 + 1]) })
            if el == "polygon" { p.closeSubpath() }
            return p
        default: return nil
        }
    }
}
