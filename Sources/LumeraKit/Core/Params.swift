import Foundation
import CoreGraphics

/// A control point on a tone curve, in normalized 0…1 input/output space.
public struct CurvePoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public static let identity: [CurvePoint] = [CurvePoint(0, 0), CurvePoint(1, 1)]
}

/// Monotone cubic (Fritsch–Carlson) interpolation. Guarantees the curve never
/// overshoots between control points, which prevents tonal inversions.
public struct MonotoneCurve: Sendable {
    public let xs: [Double]
    public let ys: [Double]
    private let ms: [Double]

    public init(points: [CurvePoint]) {
        var pts = points.sorted { $0.x < $1.x }
        // Remove duplicate x values, keeping the last.
        var unique: [CurvePoint] = []
        for p in pts { if let l = unique.last, abs(l.x - p.x) < 1e-9 { unique[unique.count - 1] = p } else { unique.append(p) } }
        pts = unique
        if pts.isEmpty { pts = CurvePoint.identity }
        if pts.count == 1 { pts = [CurvePoint(0, pts[0].y), CurvePoint(1, pts[0].y)] }
        xs = pts.map(\.x); ys = pts.map(\.y)
        let n = xs.count
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { d[i] = (ys[i + 1] - ys[i]) / max(xs[i + 1] - xs[i], 1e-9) }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]; m[n - 1] = d[n - 2]
        if n > 2 { for i in 1..<(n - 1) { m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 } }
        for i in 0..<(n - 1) {
            if abs(d[i]) < 1e-12 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / d[i], b = m[i + 1] / d[i]
            let s = a * a + b * b
            if s > 9 { let t = 3 / s.squareRoot(); m[i] = t * a * d[i]; m[i + 1] = t * b * d[i] }
        }
        ms = m
    }

    public func value(at x: Double) -> Double {
        let n = xs.count
        if x <= xs[0] { return ys[0] }
        if x >= xs[n - 1] { return ys[n - 1] }
        var lo = 0, hi = n - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if xs[mid] > x { hi = mid } else { lo = mid } }
        let h = xs[hi] - xs[lo], t = (x - xs[lo]) / h
        let t2 = t * t, t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1, h10 = t3 - 2 * t2 + t, h01 = -2 * t3 + 3 * t2, h11 = t3 - t2
        return h00 * ys[lo] + h10 * h * ms[lo] + h01 * ys[hi] + h11 * h * ms[hi]
    }

    /// Samples the curve into a lookup table of `count` entries, clamped to 0…1.
    public func lut(count: Int = 256) -> [Float] {
        (0..<count).map { Float(min(max(value(at: Double($0) / Double(count - 1)), 0), 1)) }
    }
}

public enum GradientType: String, Codable, CaseIterable, Sendable, Identifiable {
    case linear, radial, angle, reflected, diamond
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .linear: return String(localized: "Linear")
        case .radial: return String(localized: "Radial")
        case .angle: return String(localized: "Angle")
        case .reflected: return String(localized: "Reflected")
        case .diamond: return String(localized: "Diamond")
        }
    }
}

public struct GradientStop: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var location: Double
    public var color: LColor
    public init(id: UUID = UUID(), location: Double, color: LColor) { self.id = id; self.location = location; self.color = color }
}

/// A gradient definition. Points are normalized to the bounds of the filled region.
public struct GradientSpec: Codable, Hashable, Sendable {
    public var type: GradientType
    public var stops: [GradientStop]
    public var start: CGPoint
    public var end: CGPoint

    public init(type: GradientType = .linear, stops: [GradientStop], start: CGPoint = CGPoint(x: 0, y: 0.5), end: CGPoint = CGPoint(x: 1, y: 0.5)) {
        self.type = type; self.stops = stops; self.start = start; self.end = end
    }

    public static func twoColor(_ a: LColor, _ b: LColor, type: GradientType = .linear) -> GradientSpec {
        GradientSpec(type: type, stops: [GradientStop(location: 0, color: a), GradientStop(location: 1, color: b)])
    }

    public var sortedStops: [GradientStop] { stops.sorted { $0.location < $1.location } }

    /// Color at normalized position t along the gradient (gamma-space interpolation).
    public func color(at t: Double) -> LColor {
        let s = sortedStops
        guard let first = s.first, let last = s.last else { return .clear }
        if t <= first.location { return first.color }
        if t >= last.location { return last.color }
        for i in 0..<(s.count - 1) where t >= s[i].location && t <= s[i + 1].location {
            let span = max(s[i + 1].location - s[i].location, 1e-9)
            return s[i].color.mix(s[i + 1].color, (t - s[i].location) / span)
        }
        return last.color
    }
}

/// A parameter value used by adjustments, effects, brushes and tools.
public enum ParamValue: Codable, Hashable, Sendable {
    case number(Double)
    case bool(Bool)
    case color(LColor)
    case point(CGPoint)
    case curve([CurvePoint])
    case string(String)
    case data(Data)
    case gradient(GradientSpec)

    public var number: Double? { if case .number(let v) = self { return v }; return nil }
    public var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var color: LColor? { if case .color(let v) = self { return v }; return nil }
    public var point: CGPoint? { if case .point(let v) = self { return v }; return nil }
    public var curve: [CurvePoint]? { if case .curve(let v) = self { return v }; return nil }
    public var string: String? { if case .string(let v) = self { return v }; return nil }
    public var data: Data? { if case .data(let v) = self { return v }; return nil }
    public var gradient: GradientSpec? { if case .gradient(let v) = self { return v }; return nil }
}

/// Ordered-insensitive parameter dictionary with typed accessors and defaults.
public struct ParamSet: Codable, Hashable, Sendable {
    public var values: [String: ParamValue]
    public init(_ values: [String: ParamValue] = [:]) { self.values = values }

    public subscript(key: String) -> ParamValue? {
        get { values[key] }
        set { values[key] = newValue }
    }

    public func number(_ key: String, _ fallback: Double = 0) -> Double {
        // Documents and presets can hold any number; effects turn some into counts and sizes.
        guard let v = values[key]?.number, v.isFinite else { return fallback }
        return min(max(v, -1e9), 1e9)
    }
    public func bool(_ key: String, _ fallback: Bool = false) -> Bool { values[key]?.bool ?? fallback }
    public func color(_ key: String, _ fallback: LColor = .black) -> LColor { values[key]?.color ?? fallback }
    public func point(_ key: String, _ fallback: CGPoint = .zero) -> CGPoint { values[key]?.point ?? fallback }
    public func curve(_ key: String) -> [CurvePoint] { values[key]?.curve ?? CurvePoint.identity }
    public func string(_ key: String, _ fallback: String = "") -> String { values[key]?.string ?? fallback }
    public func gradient(_ key: String) -> GradientSpec? { values[key]?.gradient }
    public func data(_ key: String) -> Data? { values[key]?.data }

    public mutating func set(_ key: String, _ v: Double) { values[key] = .number(v) }
    public mutating func set(_ key: String, _ v: Bool) { values[key] = .bool(v) }
    public mutating func set(_ key: String, _ v: LColor) { values[key] = .color(v) }
}

/// Describes one editable parameter so inspectors can build controls generically
/// and the engine can validate and clamp incoming values.
public struct ParamSpec: Sendable, Identifiable, Hashable {
    public enum Kind: Sendable, Hashable {
        case slider(min: Double, max: Double, step: Double?)
        case angle
        case toggle
        case color
        case point
        case choice([String])
        case curve
        case gradient
        case lutData
    }
    public var key: String
    public var name: String
    public var kind: Kind
    public var defaultValue: ParamValue
    /// When true the value is a length in pixels and is scaled for reduced-resolution previews.
    public var isSpatial: Bool
    public var unit: String?
    public var id: String { key }

    public init(_ key: String, _ name: String, _ kind: Kind, _ defaultValue: ParamValue, spatial: Bool = false, unit: String? = nil) {
        self.key = key; self.name = name; self.kind = kind; self.defaultValue = defaultValue; self.isSpatial = spatial; self.unit = unit
    }

    public static func slider(_ key: String, _ name: String, _ min: Double, _ max: Double, _ def: Double, spatial: Bool = false, unit: String? = nil, step: Double? = nil) -> ParamSpec {
        ParamSpec(key, name, .slider(min: min, max: max, step: step), .number(def), spatial: spatial, unit: unit)
    }
    public static func toggle(_ key: String, _ name: String, _ def: Bool) -> ParamSpec { ParamSpec(key, name, .toggle, .bool(def)) }
    public static func color(_ key: String, _ name: String, _ def: LColor) -> ParamSpec { ParamSpec(key, name, .color, .color(def)) }
    public static func angle(_ key: String, _ name: String, _ def: Double) -> ParamSpec { ParamSpec(key, name, .angle, .number(def), unit: "°") }
    public static func choice(_ key: String, _ name: String, _ options: [String], _ def: String) -> ParamSpec { ParamSpec(key, name, .choice(options), .string(def)) }
    public static func point(_ key: String, _ name: String, _ def: CGPoint) -> ParamSpec { ParamSpec(key, name, .point, .point(def)) }

    /// Clamps and type-checks a value against this spec. Returns the default for invalid input.
    public func validate(_ value: ParamValue?) -> ParamValue {
        guard let value else { return defaultValue }
        switch (kind, value) {
        case (.slider(let lo, let hi, _), .number(let v)):
            guard v.isFinite else { return defaultValue }
            return .number(min(max(v, lo), hi))
        case (.angle, .number(let v)):
            guard v.isFinite else { return defaultValue }
            return .number(v.truncatingRemainder(dividingBy: 360))
        case (.toggle, .bool): return value
        case (.color, .color(let c)):
            guard [c.red, c.green, c.blue, c.alpha].allSatisfy(\.isFinite) else { return defaultValue }
            return value
        case (.point, .point(let p)):
            guard p.x.isFinite, p.y.isFinite else { return defaultValue }
            return value
        case (.choice(let opts), .string(let s)): return opts.contains(s) ? value : defaultValue
        case (.curve, .curve(let pts)):
            let clean = pts.filter { $0.x.isFinite && $0.y.isFinite }.map { CurvePoint(min(max($0.x, 0), 1), min(max($0.y, 0), 1)) }
            return clean.count >= 2 ? .curve(clean) : defaultValue
        case (.gradient, .gradient(let g)): return g.stops.isEmpty ? defaultValue : value
        case (.lutData, .data): return value
        default: return defaultValue
        }
    }
}
