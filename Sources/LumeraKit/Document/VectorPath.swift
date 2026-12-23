import Foundation
import CoreGraphics

/// How a path node's control handles behave when edited.
public enum NodeKind: String, Codable, Sendable, CaseIterable, Hashable {
    case corner       // no handles or independent handles meeting at an angle
    case smooth       // handles colinear, independent lengths
    case symmetric    // handles colinear, equal lengths
    case disconnected // handles fully independent
}

/// An anchor point with optional Bézier control handles (absolute coordinates).
public struct PathNode: Codable, Hashable, Sendable {
    public var point: CGPoint
    public var inControl: CGPoint?
    public var outControl: CGPoint?
    public var kind: NodeKind

    public init(_ point: CGPoint, in inC: CGPoint? = nil, out outC: CGPoint? = nil, kind: NodeKind = .corner) {
        self.point = point; inControl = inC; outControl = outC; self.kind = kind
    }

    /// Moves the out handle and updates the in handle according to `kind`.
    public mutating func setOutControl(_ p: CGPoint) {
        outControl = p
        let v = CGVector(dx: p.x - point.x, dy: p.y - point.y)
        switch kind {
        case .symmetric: inControl = CGPoint(x: point.x - v.dx, y: point.y - v.dy)
        case .smooth:
            let len = inControl.map { hypot($0.x - point.x, $0.y - point.y) } ?? hypot(v.dx, v.dy)
            let m = hypot(v.dx, v.dy)
            if m > 1e-6 { inControl = CGPoint(x: point.x - v.dx / m * len, y: point.y - v.dy / m * len) }
        case .corner, .disconnected: break
        }
    }

    public mutating func setInControl(_ p: CGPoint) {
        inControl = p
        let v = CGVector(dx: p.x - point.x, dy: p.y - point.y)
        switch kind {
        case .symmetric: outControl = CGPoint(x: point.x - v.dx, y: point.y - v.dy)
        case .smooth:
            let len = outControl.map { hypot($0.x - point.x, $0.y - point.y) } ?? hypot(v.dx, v.dy)
            let m = hypot(v.dx, v.dy)
            if m > 1e-6 { outControl = CGPoint(x: point.x - v.dx / m * len, y: point.y - v.dy / m * len) }
        case .corner, .disconnected: break
        }
    }

    public mutating func translate(dx: CGFloat, dy: CGFloat) {
        point.x += dx; point.y += dy
        inControl = inControl.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        outControl = outControl.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    public func applying(_ t: CGAffineTransform) -> PathNode {
        PathNode(point.applying(t), in: inControl?.applying(t), out: outControl?.applying(t), kind: kind)
    }
}

public struct SubPath: Codable, Hashable, Sendable {
    public var nodes: [PathNode]
    public var isClosed: Bool
    public init(nodes: [PathNode], isClosed: Bool) { self.nodes = nodes; self.isClosed = isClosed }

    public func reversed() -> SubPath {
        SubPath(nodes: nodes.reversed().map { PathNode($0.point, in: $0.outControl, out: $0.inControl, kind: $0.kind) }, isClosed: isClosed)
    }
}

public enum FillRule: String, Codable, Sendable, Hashable { case nonZero, evenOdd }

/// An editable vector path made of Bézier subpaths.
public struct VectorPath: Codable, Hashable, Sendable {
    public var subpaths: [SubPath]
    public var fillRule: FillRule

    public init(subpaths: [SubPath] = [], fillRule: FillRule = .nonZero) { self.subpaths = subpaths; self.fillRule = fillRule }

    public var isEmpty: Bool { subpaths.allSatisfy { $0.nodes.isEmpty } }
    public var nodeCount: Int { subpaths.reduce(0) { $0 + $1.nodes.count } }

    /// Core Graphics path.
    public var cgPath: CGPath {
        let p = CGMutablePath()
        for sp in subpaths where !sp.nodes.isEmpty {
            p.move(to: sp.nodes[0].point)
            let n = sp.nodes.count
            let segs = sp.isClosed ? n : n - 1
            if segs <= 0 { continue }
            for i in 0..<segs {
                let a = sp.nodes[i], b = sp.nodes[(i + 1) % n]
                Self.addSegment(p, from: a, to: b)
            }
            if sp.isClosed { p.closeSubpath() }
        }
        return p
    }

    static func addSegment(_ p: CGMutablePath, from a: PathNode, to b: PathNode) {
        switch (a.outControl, b.inControl) {
        case (nil, nil): p.addLine(to: b.point)
        case (let c1?, let c2?): p.addCurve(to: b.point, control1: c1, control2: c2)
        case (let c1?, nil): p.addQuadCurve(to: b.point, control: c1)
        case (nil, let c2?): p.addQuadCurve(to: b.point, control: c2)
        }
    }

    public var bounds: CGRect {
        let b = cgPath.boundingBoxOfPath
        return b.isNull ? .zero : b
    }

    public func applying(_ t: CGAffineTransform) -> VectorPath {
        VectorPath(subpaths: subpaths.map { SubPath(nodes: $0.nodes.map { $0.applying(t) }, isClosed: $0.isClosed) }, fillRule: fillRule)
    }

    /// Converts an arbitrary CGPath to an editable VectorPath.
    public init(cgPath: CGPath, fillRule: FillRule = .nonZero) {
        var subs: [SubPath] = []
        var cur: [PathNode] = []
        var closed = false
        func flush() { if !cur.isEmpty { subs.append(SubPath(nodes: cur, isClosed: closed)) }; cur = []; closed = false }
        cgPath.applyWithBlock { elPtr in
            let el = elPtr.pointee
            switch el.type {
            case .moveToPoint:
                flush(); cur = [PathNode(el.points[0])]
            case .addLineToPoint:
                cur.append(PathNode(el.points[0]))
            case .addQuadCurveToPoint:
                // Elevate quadratic to cubic.
                guard let last = cur.last else { cur.append(PathNode(el.points[1])); break }
                let q = el.points[0], e = el.points[1], s = last.point
                let c1 = CGPoint(x: s.x + 2.0 / 3.0 * (q.x - s.x), y: s.y + 2.0 / 3.0 * (q.y - s.y))
                let c2 = CGPoint(x: e.x + 2.0 / 3.0 * (q.x - e.x), y: e.y + 2.0 / 3.0 * (q.y - e.y))
                cur[cur.count - 1].outControl = c1
                cur.append(PathNode(e, in: c2, kind: .smooth))
            case .addCurveToPoint:
                if cur.isEmpty { cur.append(PathNode(el.points[0])) }
                cur[cur.count - 1].outControl = el.points[0]
                cur.append(PathNode(el.points[2], in: el.points[1], kind: .smooth))
            case .closeSubpath:
                closed = true
                // Merge a duplicated closing node into the first node.
                if cur.count > 1, let f = cur.first, let l = cur.last, hypot(f.point.x - l.point.x, f.point.y - l.point.y) < 1e-3 {
                    cur[0].inControl = l.inControl
                    cur.removeLast()
                }
                flush()
            @unknown default: break
            }
        }
        flush()
        self.init(subpaths: subs, fillRule: fillRule)
        // Classify node kinds from handle geometry.
        for s in subpaths.indices { for n in subpaths[s].nodes.indices { subpaths[s].nodes[n].kind = Self.classify(subpaths[s].nodes[n]) } }
    }

    static func classify(_ n: PathNode) -> NodeKind {
        guard let i = n.inControl, let o = n.outControl else { return .corner }
        let v1 = CGVector(dx: n.point.x - i.x, dy: n.point.y - i.y), v2 = CGVector(dx: o.x - n.point.x, dy: o.y - n.point.y)
        let l1 = hypot(v1.dx, v1.dy), l2 = hypot(v2.dx, v2.dy)
        guard l1 > 1e-6, l2 > 1e-6 else { return .corner }
        let cross = (v1.dx * v2.dy - v1.dy * v2.dx) / (l1 * l2)
        let dot = (v1.dx * v2.dx + v1.dy * v2.dy) / (l1 * l2)
        if abs(cross) < 0.01 && dot > 0 { return abs(l1 - l2) < 0.5 ? .symmetric : .smooth }
        return .disconnected
    }

    // MARK: Editing operations

    /// Inserts a node on segment `index` of subpath `sub` at parameter t (de Casteljau split).
    public mutating func insertNode(sub: Int, segment: Int, t: CGFloat) {
        guard subpaths.indices.contains(sub) else { return }
        var sp = subpaths[sub]
        let n = sp.nodes.count
        guard n >= 2, segment >= 0, segment < (sp.isClosed ? n : n - 1) else { return }
        let a = sp.nodes[segment], bIdx = (segment + 1) % n, b = sp.nodes[bIdx]
        let p0 = a.point, p1 = a.outControl ?? a.point, p2 = b.inControl ?? b.point, p3 = b.point
        func lerp(_ u: CGPoint, _ v: CGPoint) -> CGPoint { CGPoint(x: u.x + (v.x - u.x) * t, y: u.y + (v.y - u.y) * t) }
        let q0 = lerp(p0, p1), q1 = lerp(p1, p2), q2 = lerp(p2, p3)
        let r0 = lerp(q0, q1), r1 = lerp(q1, q2), s = lerp(r0, r1)
        let isCurve = a.outControl != nil || b.inControl != nil
        sp.nodes[segment].outControl = isCurve ? q0 : nil
        sp.nodes[bIdx].inControl = isCurve ? q2 : nil
        let newNode = PathNode(s, in: isCurve ? r0 : nil, out: isCurve ? r1 : nil, kind: isCurve ? .smooth : .corner)
        sp.nodes.insert(newNode, at: segment + 1)
        subpaths[sub] = sp
    }

    public mutating func removeNode(sub: Int, index: Int) {
        guard subpaths.indices.contains(sub), subpaths[sub].nodes.indices.contains(index) else { return }
        subpaths[sub].nodes.remove(at: index)
        if subpaths[sub].nodes.isEmpty { subpaths.remove(at: sub) }
        else if subpaths[sub].nodes.count < 3 { subpaths[sub].isClosed = false }
    }

    /// Splits an open or closed subpath at a node, producing open subpath(s).
    public mutating func split(sub: Int, at index: Int) {
        guard subpaths.indices.contains(sub), subpaths[sub].nodes.indices.contains(index) else { return }
        let sp = subpaths[sub]
        if sp.isClosed {
            let rotated = Array(sp.nodes[index...] + sp.nodes[..<index]) + [sp.nodes[index]]
            var r = rotated
            r[0].inControl = nil; r[r.count - 1].outControl = nil
            subpaths[sub] = SubPath(nodes: r, isClosed: false)
        } else {
            guard index > 0, index < sp.nodes.count - 1 else { return }
            let first = SubPath(nodes: Array(sp.nodes[...index]), isClosed: false)
            let second = SubPath(nodes: Array(sp.nodes[index...]), isClosed: false)
            subpaths[sub] = first
            subpaths.insert(second, at: sub + 1)
        }
    }

    /// Joins the end of subpath `a` to the start of subpath `b` (both open).
    public mutating func join(_ a: Int, _ b: Int) {
        guard a != b, subpaths.indices.contains(a), subpaths.indices.contains(b), !subpaths[a].isClosed, !subpaths[b].isClosed else { return }
        var merged = subpaths[a]
        merged.nodes.append(contentsOf: subpaths[b].nodes)
        let (lo, hi) = (min(a, b), max(a, b))
        subpaths.remove(at: hi); subpaths.remove(at: lo)
        subpaths.insert(merged, at: lo)
    }

    public mutating func close(sub: Int) { if subpaths.indices.contains(sub), subpaths[sub].nodes.count >= 2 { subpaths[sub].isClosed = true } }
    public mutating func reverse(sub: Int) { if subpaths.indices.contains(sub) { subpaths[sub] = subpaths[sub].reversed() } }

    // MARK: Boolean operations (native CGPath geometry, macOS 14+)

    public enum BooleanOp: String, CaseIterable, Sendable, Codable {
        case union, subtract, intersect, exclude, divide
        public var displayName: String {
            switch self {
            case .union: return String(localized: "Union")
            case .subtract: return String(localized: "Subtract")
            case .intersect: return String(localized: "Intersect")
            case .exclude: return String(localized: "Exclude")
            case .divide: return String(localized: "Divide")
            }
        }
    }

    /// Combines paths. `divide` returns every non-overlapping piece.
    public static func boolean(_ op: BooleanOp, _ paths: [VectorPath]) -> [VectorPath] {
        guard var acc = paths.first?.cgPath else { return [] }
        let rule: CGPathFillRule = paths.first?.fillRule == .evenOdd ? .evenOdd : .winding
        switch op {
        case .union:
            for p in paths.dropFirst() { acc = acc.union(p.cgPath, using: rule) }
            return [VectorPath(cgPath: acc)]
        case .subtract:
            for p in paths.dropFirst() { acc = acc.subtracting(p.cgPath, using: rule) }
            return [VectorPath(cgPath: acc)]
        case .intersect:
            for p in paths.dropFirst() { acc = acc.intersection(p.cgPath, using: rule) }
            return [VectorPath(cgPath: acc)]
        case .exclude:
            for p in paths.dropFirst() { acc = acc.symmetricDifference(p.cgPath, using: rule) }
            return [VectorPath(cgPath: acc, fillRule: .evenOdd)]
        case .divide:
            var pieces: [CGPath] = []
            for (i, p) in paths.enumerated() {
                var piece = p.cgPath
                for (j, q) in paths.enumerated() where j != i { piece = piece.subtracting(q.cgPath, using: rule) }
                pieces.append(piece)
            }
            for i in 0..<paths.count {
                for j in (i + 1)..<max(paths.count, i + 1) where j < paths.count {
                    pieces.append(paths[i].cgPath.intersection(paths[j].cgPath, using: rule))
                }
            }
            return pieces.flatMap { $0.componentsSeparated(using: rule) }.filter { !$0.isEmpty }.map { VectorPath(cgPath: $0) }
        }
    }

    /// Outline of a stroke as a fillable path.
    public func strokeOutline(width: CGFloat, cap: CGLineCap, join: CGLineJoin, miterLimit: CGFloat) -> VectorPath {
        VectorPath(cgPath: cgPath.copy(strokingWithWidth: width, lineCap: cap, lineJoin: join, miterLimit: miterLimit).normalized())
    }

    /// Hit-tests the nearest node within `tolerance`.
    public func nearestNode(to p: CGPoint, tolerance: CGFloat) -> (sub: Int, index: Int)? {
        var best: (Int, Int)?; var bestD = tolerance
        for (s, sp) in subpaths.enumerated() {
            for (i, n) in sp.nodes.enumerated() {
                let d = hypot(n.point.x - p.x, n.point.y - p.y)
                if d <= bestD { bestD = d; best = (s, i) }
            }
        }
        return best.map { (sub: $0.0, index: $0.1) }
    }

    /// Finds the nearest segment and parameter for inserting nodes.
    public func nearestSegment(to p: CGPoint, tolerance: CGFloat) -> (sub: Int, segment: Int, t: CGFloat)? {
        var best: (Int, Int, CGFloat)?; var bestD = tolerance
        for (s, sp) in subpaths.enumerated() {
            let n = sp.nodes.count
            let segs = sp.isClosed ? n : n - 1
            guard segs > 0 else { continue }
            for i in 0..<segs {
                let a = sp.nodes[i], b = sp.nodes[(i + 1) % n]
                let p0 = a.point, p1 = a.outControl ?? a.point, p2 = b.inControl ?? b.point, p3 = b.point
                for k in 0...40 {
                    let t = CGFloat(k) / 40, mt = 1 - t
                    let x = mt * mt * mt * p0.x + 3 * mt * mt * t * p1.x + 3 * mt * t * t * p2.x + t * t * t * p3.x
                    let y = mt * mt * mt * p0.y + 3 * mt * mt * t * p1.y + 3 * mt * t * t * p2.y + t * t * t * p3.y
                    let d = hypot(x - p.x, y - p.y)
                    if d < bestD { bestD = d; best = (s, i, t) }
                }
            }
        }
        return best.map { (sub: $0.0, segment: $0.1, t: $0.2) }
    }
}
