import Foundation

/// What a brush stroke does to pixels.
public enum BrushMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case paint, pencil, pixel, eraser, smudge, dodge, burn, saturate, desaturate, sharpen, soften, clone, heal, colorReplace
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .paint: return String(localized: "Paint")
        case .pencil: return String(localized: "Pencil")
        case .pixel: return String(localized: "Pixel")
        case .eraser: return String(localized: "Erase")
        case .smudge: return String(localized: "Smudge")
        case .dodge: return String(localized: "Lighten (Dodge)")
        case .burn: return String(localized: "Darken (Burn)")
        case .saturate: return String(localized: "Saturate")
        case .desaturate: return String(localized: "Desaturate")
        case .sharpen: return String(localized: "Sharpen")
        case .soften: return String(localized: "Soften")
        case .clone: return String(localized: "Clone")
        case .heal: return String(localized: "Repair")
        case .colorReplace: return String(localized: "Color Replace")
        }
    }
    /// Modes that paint a color and respect stroke opacity (vs. modify existing pixels).
    public var isColorPaint: Bool { [.paint, .pencil, .pixel, .eraser].contains(self) }
}

public enum ToneRange: String, Codable, CaseIterable, Sendable { case shadows, midtones, highlights }

public enum BrushTexture: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, grain, canvas, chalk, sponge
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .none: return String(localized: "None")
        case .grain: return String(localized: "Grain")
        case .canvas: return String(localized: "Canvas")
        case .chalk: return String(localized: "Chalk")
        case .sponge: return String(localized: "Sponge")
        }
    }
}

/// Complete brush configuration (a brush preset).
public struct BrushSettings: Codable, Hashable, Sendable {
    public var size: Double = 30
    public var hardness: Double = 0.8
    public var opacity: Double = 1
    public var flow: Double = 1
    public var spacing: Double = 0.12
    public var scatter: Double = 0
    public var angle: Double = 0
    public var roundness: Double = 1
    public var sizeJitter: Double = 0
    public var opacityJitter: Double = 0
    public var texture: BrushTexture = .none
    public var textureDepth: Double = 0.5
    public var wetness: Double = 0
    public var buildup: Bool = false
    public var smoothing: Double = 0.3
    public var pressureSize: Bool = true
    public var pressureOpacity: Bool = false
    public var pressureFlow: Bool = true
    public var tiltAngle: Bool = false
    public var antiAlias: Bool = true
    public var pixelPerfect: Bool = false
    public var strength: Double = 0.5          // smudge/dodge/burn/sponge/sharpen/soften
    public var toneRange: ToneRange = .midtones // dodge/burn
    public var sampleAllLayers: Bool = false    // clone/heal/smudge
    public var tolerance: Double = 0.3          // color replace

    public init() {}

    public static let defaultPaint = BrushSettings()
    public static var pencil: BrushSettings { var b = BrushSettings(); b.size = 4; b.hardness = 1; b.antiAlias = false; b.smoothing = 0; b.pressureSize = false; b.spacing = 0.05; return b }
    public static var pixel: BrushSettings { var b = BrushSettings(); b.size = 1; b.hardness = 1; b.antiAlias = false; b.smoothing = 0; b.pressureSize = false; b.pixelPerfect = true; b.spacing = 0.01; return b }
}

/// Symmetry options for mirrored painting.
public struct SymmetrySettings: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case none, vertical, horizontal, both, radial }
    public var kind: Kind = .none
    public var radialCount: Int = 6
    /// Axis center in canvas coordinates (nil = canvas center).
    public var center: CGPointCodable?
    public init() {}
}

/// Codable CGPoint wrapper usable in Hashable settings.
public struct CGPointCodable: Codable, Hashable, Sendable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// One input sample from mouse or tablet.
public struct StrokeSample: Sendable {
    public var point: CGPoint          // canvas coordinates
    public var pressure: Double        // 0…1 (1 for mouse)
    public var tiltX: Double           // -1…1
    public var tiltY: Double
    public var time: TimeInterval
    public init(point: CGPoint, pressure: Double = 1, tiltX: Double = 0, tiltY: Double = 0, time: TimeInterval = 0) {
        self.point = point; self.pressure = pressure; self.tiltX = tiltX; self.tiltY = tiltY; self.time = time
    }
}

import CoreGraphics
