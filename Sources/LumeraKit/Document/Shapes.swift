import Foundation
import CoreGraphics

/// Parametric shapes. Each shape generates an editable path inside a bounding rectangle.
/// Editing anchors converts a parametric shape into a free `.path`.
public enum ShapeKind: Codable, Hashable, Sendable {
    case rectangle(cornerRadius: Double)
    case ellipse
    case polygon(sides: Int)
    case star(points: Int, innerRatio: Double)
    case line
    case arrow(headLength: Double, shaftWidth: Double)
    case speechBubble(cornerRadius: Double, tailPosition: Double)
    case smart(SmartShape)
    case path

    public var displayName: String {
        switch self {
        case .rectangle(let r): return r > 0 ? String(localized: "Rounded Rectangle") : String(localized: "Rectangle")
        case .ellipse: return String(localized: "Ellipse")
        case .polygon: return String(localized: "Polygon")
        case .star: return String(localized: "Star")
        case .line: return String(localized: "Line")
        case .arrow: return String(localized: "Arrow")
        case .speechBubble: return String(localized: "Speech Bubble")
        case .smart(let s): return s.displayName
        case .path: return String(localized: "Path")
        }
    }

    public var isParametric: Bool { if case .path = self { return false }; return true }
    /// Open shapes are stroked only (lines).
    public var isOpen: Bool { if case .line = self { return true }; return false }

    /// Generates the path for this shape within `rect`.
    public func makePath(in rect: CGRect) -> VectorPath {
        let r = rect.standardized
        switch self {
        case .rectangle(let radius):
            let rr = min(CGFloat(radius), min(r.width, r.height) / 2)
            if rr <= 0 { return VectorPath(cgPath: CGPath(rect: r, transform: nil)) }
            return VectorPath(cgPath: CGPath(roundedRect: r, cornerWidth: rr, cornerHeight: rr, transform: nil))
        case .ellipse:
            return VectorPath(cgPath: CGPath(ellipseIn: r, transform: nil))
        case .polygon(let sides):
            return Self.regularPolygon(in: r, sides: max(3, min(sides, 64)))
        case .star(let pts, let inner):
            return Self.star(in: r, points: max(3, min(pts, 64)), inner: CGFloat(min(max(inner, 0.05), 0.95)))
        case .line:
            return VectorPath(subpaths: [SubPath(nodes: [PathNode(CGPoint(x: r.minX, y: r.midY)), PathNode(CGPoint(x: r.maxX, y: r.midY))], isClosed: false)])
        case .arrow(let head, let shaft):
            let h = min(CGFloat(head), r.width * 0.9), s = CGFloat(min(max(shaft, 0.05), 1)) * r.height
            let y0 = r.midY - s / 2, y1 = r.midY + s / 2, hx = r.maxX - h
            let pts = [CGPoint(x: r.minX, y: y0), CGPoint(x: hx, y: y0), CGPoint(x: hx, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                       CGPoint(x: hx, y: r.maxY), CGPoint(x: hx, y: y1), CGPoint(x: r.minX, y: y1)]
            return VectorPath(subpaths: [SubPath(nodes: pts.map { PathNode($0) }, isClosed: true)])
        case .speechBubble(let radius, let tail):
            let body = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * 0.78)
            let rr = max(0, min(CGFloat(radius), min(body.width, body.height) / 2))
            let p = CGMutablePath()
            p.addPath(CGPath(roundedRect: body, cornerWidth: rr, cornerHeight: rr, transform: nil))
            let tx = body.minX + body.width * CGFloat(min(max(tail, 0.1), 0.9))
            let tailPath = CGMutablePath()
            tailPath.move(to: CGPoint(x: tx - body.width * 0.08, y: body.maxY - 1))
            tailPath.addLine(to: CGPoint(x: tx - body.width * 0.12, y: r.maxY))
            tailPath.addLine(to: CGPoint(x: tx + body.width * 0.06, y: body.maxY - 1))
            tailPath.closeSubpath()
            return VectorPath(cgPath: p.union(tailPath))
        case .smart(let s):
            return s.makePath(in: r)
        case .path:
            return VectorPath()
        }
    }

    static func regularPolygon(in r: CGRect, sides: Int) -> VectorPath {
        let c = CGPoint(x: r.midX, y: r.midY)
        let nodes = (0..<sides).map { i -> PathNode in
            let a = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / CGFloat(sides)
            return PathNode(CGPoint(x: c.x + cos(a) * r.width / 2, y: c.y + sin(a) * r.height / 2))
        }
        return VectorPath(subpaths: [SubPath(nodes: nodes, isClosed: true)])
    }

    static func star(in r: CGRect, points: Int, inner: CGFloat) -> VectorPath {
        let c = CGPoint(x: r.midX, y: r.midY)
        var nodes: [PathNode] = []
        for i in 0..<(points * 2) {
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(points)
            let k: CGFloat = i % 2 == 0 ? 1 : inner
            nodes.append(PathNode(CGPoint(x: c.x + cos(a) * r.width / 2 * k, y: c.y + sin(a) * r.height / 2 * k)))
        }
        return VectorPath(subpaths: [SubPath(nodes: nodes, isClosed: true)])
    }
}

/// Lumera's original smart-shape library. Every shape is constructed procedurally.
public enum SmartShape: String, Codable, CaseIterable, Sendable, Identifiable {
    case heart, cloud, gear, burst, cross, crescent, droplet, bolt, ribbonBanner, tag, shield, chevron, ring, flower, leaf, bookmark, sparkle, frame
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .heart: return String(localized: "Heart")
        case .cloud: return String(localized: "Cloud")
        case .gear: return String(localized: "Gear")
        case .burst: return String(localized: "Burst")
        case .cross: return String(localized: "Cross")
        case .crescent: return String(localized: "Crescent")
        case .droplet: return String(localized: "Droplet")
        case .bolt: return String(localized: "Bolt")
        case .ribbonBanner: return String(localized: "Banner")
        case .tag: return String(localized: "Tag")
        case .shield: return String(localized: "Shield")
        case .chevron: return String(localized: "Chevron")
        case .ring: return String(localized: "Ring")
        case .flower: return String(localized: "Flower")
        case .leaf: return String(localized: "Leaf")
        case .bookmark: return String(localized: "Bookmark")
        case .sparkle: return String(localized: "Sparkle")
        case .frame: return String(localized: "Frame")
        }
    }

    public var category: String {
        switch self {
        case .heart, .flower, .leaf, .droplet, .cloud: return String(localized: "Organic")
        case .gear, .cross, .ring, .frame, .chevron: return String(localized: "Geometric")
        case .burst, .sparkle, .bolt, .crescent: return String(localized: "Symbols")
        case .ribbonBanner, .tag, .shield, .bookmark: return String(localized: "Badges")
        }
    }

    public func makePath(in r: CGRect) -> VectorPath {
        let w = r.width, h = r.height, x = r.minX, y = r.minY
        func P(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: x + u * w, y: y + v * h) }
        let p = CGMutablePath()
        switch self {
        case .heart:
            p.move(to: P(0.5, 0.95))
            p.addCurve(to: P(0.0, 0.32), control1: P(0.22, 0.78), control2: P(0.0, 0.58))
            p.addCurve(to: P(0.5, 0.18), control1: P(0.0, 0.05), control2: P(0.38, -0.02))
            p.addCurve(to: P(1.0, 0.32), control1: P(0.62, -0.02), control2: P(1.0, 0.05))
            p.addCurve(to: P(0.5, 0.95), control1: P(1.0, 0.58), control2: P(0.78, 0.78))
            p.closeSubpath()
        case .cloud:
            let circles: [(CGFloat, CGFloat, CGFloat)] = [(0.25, 0.62, 0.2), (0.45, 0.45, 0.26), (0.68, 0.5, 0.22), (0.82, 0.66, 0.16), (0.5, 0.7, 0.22)]
            var acc: CGPath = CGMutablePath()
            for (cx, cy, cr) in circles {
                let e = CGPath(ellipseIn: CGRect(x: x + (cx - cr) * w, y: y + (cy - cr * w / max(h, 1)) * h, width: 2 * cr * w, height: 2 * cr * w), transform: nil)
                acc = acc.isEmpty ? e : acc.union(e)
            }
            acc = acc.union(CGPath(rect: CGRect(x: x + 0.25 * w, y: y + 0.62 * h, width: 0.57 * w, height: 0.24 * h), transform: nil))
            return VectorPath(cgPath: acc)
        case .gear:
            let teeth = 10
            let c = P(0.5, 0.5)
            var pts: [CGPoint] = []
            for i in 0..<(teeth * 4) {
                let a = CGFloat(i) / CGFloat(teeth * 4) * 2 * .pi
                let rOut = (i % 4 == 1 || i % 4 == 2) ? 0.5 : 0.4
                pts.append(CGPoint(x: c.x + cos(a) * w * rOut, y: c.y + sin(a) * h * rOut))
            }
            p.addLines(between: pts); p.closeSubpath()
            p.addEllipse(in: CGRect(x: x + 0.34 * w, y: y + 0.34 * h, width: 0.32 * w, height: 0.32 * h))
            return VectorPath(cgPath: p, fillRule: .evenOdd)
        case .burst:
            return ShapeKind.star(in: r, points: 16, inner: 0.72)
        case .cross:
            let t: CGFloat = 0.3
            let pts = [P(t, 0), P(1 - t, 0), P(1 - t, t), P(1, t), P(1, 1 - t), P(1 - t, 1 - t), P(1 - t, 1), P(t, 1), P(t, 1 - t), P(0, 1 - t), P(0, t), P(t, t)]
            p.addLines(between: pts); p.closeSubpath()
        case .crescent:
            let outer = CGPath(ellipseIn: r, transform: nil)
            let inner = CGPath(ellipseIn: CGRect(x: x + 0.28 * w, y: y - 0.05 * h, width: w, height: h), transform: nil)
            return VectorPath(cgPath: outer.subtracting(inner))
        case .droplet:
            p.move(to: P(0.5, 0))
            p.addCurve(to: P(0.9, 0.62), control1: P(0.62, 0.22), control2: P(0.9, 0.4))
            p.addCurve(to: P(0.1, 0.62), control1: P(0.9, 1.12), control2: P(0.1, 1.12))
            p.addCurve(to: P(0.5, 0), control1: P(0.1, 0.4), control2: P(0.38, 0.22))
            p.closeSubpath()
        case .bolt:
            p.addLines(between: [P(0.58, 0), P(0.15, 0.58), P(0.45, 0.58), P(0.36, 1), P(0.85, 0.4), P(0.55, 0.4), P(0.7, 0)]); p.closeSubpath()
        case .ribbonBanner:
            p.addLines(between: [P(0, 0.2), P(1, 0.2), P(0.9, 0.5), P(1, 0.8), P(0, 0.8), P(0.1, 0.5)]); p.closeSubpath()
        case .tag:
            p.addLines(between: [P(0, 0.25), P(0.72, 0.25), P(1, 0.5), P(0.72, 0.75), P(0, 0.75)]); p.closeSubpath()
            p.addEllipse(in: CGRect(x: x + 0.72 * w, y: y + 0.44 * h, width: 0.08 * w, height: 0.12 * h))
            return VectorPath(cgPath: p, fillRule: .evenOdd)
        case .shield:
            p.move(to: P(0.5, 0))
            p.addLine(to: P(1, 0.14))
            p.addCurve(to: P(0.5, 1), control1: P(1, 0.62), control2: P(0.78, 0.86))
            p.addCurve(to: P(0, 0.14), control1: P(0.22, 0.86), control2: P(0, 0.62))
            p.closeSubpath()
        case .chevron:
            p.addLines(between: [P(0, 0), P(0.55, 0), P(1, 0.5), P(0.55, 1), P(0, 1), P(0.45, 0.5)]); p.closeSubpath()
        case .ring:
            p.addEllipse(in: r)
            p.addEllipse(in: r.insetBy(dx: w * 0.22, dy: h * 0.22))
            return VectorPath(cgPath: p, fillRule: .evenOdd)
        case .flower:
            var acc: CGPath = CGPath(ellipseIn: CGRect(x: x + 0.35 * w, y: y + 0.35 * h, width: 0.3 * w, height: 0.3 * h), transform: nil)
            for i in 0..<6 {
                let a = CGFloat(i) / 6 * 2 * .pi
                var t = CGAffineTransform(translationX: x + 0.5 * w, y: y + 0.5 * h).rotated(by: a)
                let petal = CGPath(ellipseIn: CGRect(x: -0.1 * w, y: -0.5 * h, width: 0.2 * w, height: 0.36 * h), transform: &t)
                acc = acc.union(petal)
            }
            return VectorPath(cgPath: acc)
        case .leaf:
            p.move(to: P(0.05, 0.95))
            p.addCurve(to: P(0.95, 0.05), control1: P(0.0, 0.3), control2: P(0.45, 0.02))
            p.addCurve(to: P(0.05, 0.95), control1: P(0.98, 0.55), control2: P(0.7, 1.0))
            p.closeSubpath()
        case .bookmark:
            p.addLines(between: [P(0.15, 0), P(0.85, 0), P(0.85, 1), P(0.5, 0.75), P(0.15, 1)]); p.closeSubpath()
        case .sparkle:
            p.move(to: P(0.5, 0))
            p.addQuadCurve(to: P(1, 0.5), control: P(0.56, 0.44))
            p.addQuadCurve(to: P(0.5, 1), control: P(0.56, 0.56))
            p.addQuadCurve(to: P(0, 0.5), control: P(0.44, 0.56))
            p.addQuadCurve(to: P(0.5, 0), control: P(0.44, 0.44))
            p.closeSubpath()
        case .frame:
            p.addRect(r)
            p.addRect(r.insetBy(dx: w * 0.12, dy: h * 0.12))
            return VectorPath(cgPath: p, fillRule: .evenOdd)
        }
        return VectorPath(cgPath: p)
    }
}
