import Foundation
import CoreGraphics

/// Restricts where an adjustment applies, in addition to any mask.
public enum AdjustmentConstraint: Codable, Hashable, Sendable {
    /// Luminance range (0…1) with feathering.
    case luminosity(low: Double, high: Double, feather: Double)
    /// Colors within `tolerance` (0…1) of `color`.
    case colorRange(color: LColor, tolerance: Double, feather: Double)
}

/// One nondestructive adjustment (in an adjustment layer or a layer's own stack).
public struct AdjustmentInstance: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: String
    public var params: ParamSet
    public var isEnabled: Bool
    public var amount: Double
    public var constraint: AdjustmentConstraint?

    public init(id: UUID = UUID(), kind: String, params: ParamSet = ParamSet(), isEnabled: Bool = true, amount: Double = 1, constraint: AdjustmentConstraint? = nil) {
        self.id = id; self.kind = kind; self.params = params; self.isEnabled = isEnabled; self.amount = amount; self.constraint = constraint
    }
}

/// One nondestructive effect applied to a layer.
public struct EffectInstance: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var effectID: String
    public var params: ParamSet
    public var isEnabled: Bool
    public var opacity: Double
    public var blendMode: BlendMode
    /// When true the effect output is limited by the layer's mask.
    public var respectsMask: Bool

    public init(id: UUID = UUID(), effectID: String, params: ParamSet = ParamSet(), isEnabled: Bool = true, opacity: Double = 1, blendMode: BlendMode = .normal, respectsMask: Bool = true) {
        self.id = id; self.effectID = effectID; self.params = params; self.isEnabled = isEnabled; self.opacity = opacity; self.blendMode = blendMode; self.respectsMask = respectsMask
    }
}

/// Liquify displacement stored nondestructively on a layer (field of offsets at reduced resolution).
public struct LiquifyField: Codable, Hashable, Sendable {
    /// Grid size in cells.
    public var columns: Int
    public var rows: Int
    /// Size of the area the grid spans (layer-local).
    public var extent: CGRect
    /// Interleaved dx, dy per grid vertex (row-major), in layer-local pixels.
    public var offsets: [Float]
    /// Freeze mask weights per vertex (0 = free, 1 = frozen).
    public var freeze: [Float]

    public init(extent: CGRect, spacing: Double = 8) {
        self.extent = extent
        columns = max(2, Int(ceil(extent.width / spacing)) + 1)
        rows = max(2, Int(ceil(extent.height / spacing)) + 1)
        offsets = [Float](repeating: 0, count: columns * rows * 2)
        freeze = [Float](repeating: 0, count: columns * rows)
    }

    public var isIdentity: Bool { offsets.allSatisfy { $0 == 0 } }

    /// False when a damaged file declares a grid its arrays don't fill.
    var isValid: Bool {
        columns >= 2 && rows >= 2 && columns <= 100_000 && rows <= 100_000 && offsets.count == columns * rows * 2 && freeze.count == columns * rows
            && extent.width > 0 && extent.height > 0
    }
}

/// A node in the layer tree. Layers are small value records; heavy pixel data lives in
/// the document's raster store and is referenced by ID.
public struct Layer: Hashable, Sendable, Identifiable {
    public var id: LayerID
    public var name: String
    public var content: LayerContent
    /// Children, bottom-most first (groups and artboards only).
    public var children: [LayerID]
    public var isVisible: Bool
    public var isLocked: Bool
    public var lockPosition: Bool
    public var lockPixels: Bool
    public var opacity: Double
    public var blendMode: BlendMode
    public var colorTag: ColorTag
    /// Clips this layer to the layer directly below it.
    public var isClippingMask: Bool
    /// Layer-local → parent space.
    public var transform: CGAffineTransform
    public var cornerPin: CornerPin?
    public var warp: WarpMesh?
    public var liquify: LiquifyField?
    public var mask: LayerMask?
    public var adjustments: [AdjustmentInstance]
    public var effects: [EffectInstance]
    public var linkGroup: UUID?
    public var isExpanded: Bool
    /// Fields written by newer Lumera versions, preserved verbatim.
    public var unknownFields: [String: JSONValue]

    public init(id: LayerID = UUID(), name: String, content: LayerContent) {
        self.id = id; self.name = name; self.content = content
        children = []; isVisible = true; isLocked = false; lockPosition = false; lockPixels = false
        opacity = 1; blendMode = content.isContainer ? .passThrough : .normal; colorTag = .none
        isClippingMask = false; transform = .identity; cornerPin = nil; warp = nil; liquify = nil; mask = nil
        adjustments = []; effects = []; linkGroup = nil; isExpanded = true; unknownFields = [:]
        if case .group(let g) = content, !g.isPassThrough { blendMode = .normal }
        if case .artboard = content { blendMode = .normal }
    }

    public var isGroup: Bool { if case .group = content { return true }; return false }
    public var isArtboard: Bool { if case .artboard = content { return true }; return false }
    public var isAdjustmentLayer: Bool { if case .adjustment = content { return true }; return false }
    public var isContainer: Bool { content.isContainer }
    public var canHoldPixels: Bool { if case .raster = content { return true }; return false }
    public var isEditable: Bool { !isLocked }
}

// MARK: - Codable with unknown-field preservation

extension Layer: Codable {
    private static let knownKeys: Set<String> = ["id", "name", "content", "children", "isVisible", "isLocked", "lockPosition", "lockPixels",
        "opacity", "blendMode", "colorTag", "isClippingMask", "transform", "cornerPin", "warp", "liquify", "mask", "adjustments", "effects",
        "linkGroup", "isExpanded"]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        func k(_ s: String) -> AnyCodingKey { AnyCodingKey(s) }
        id = try c.decode(UUID.self, forKey: k("id"))
        name = try c.decodeIfPresent(String.self, forKey: k("name")) ?? String(localized: "Layer")
        content = try c.decode(LayerContent.self, forKey: k("content"))
        children = try c.decodeIfPresent([UUID].self, forKey: k("children")) ?? []
        isVisible = try c.decodeIfPresent(Bool.self, forKey: k("isVisible")) ?? true
        isLocked = try c.decodeIfPresent(Bool.self, forKey: k("isLocked")) ?? false
        lockPosition = try c.decodeIfPresent(Bool.self, forKey: k("lockPosition")) ?? false
        lockPixels = try c.decodeIfPresent(Bool.self, forKey: k("lockPixels")) ?? false
        opacity = min(max(try c.decodeIfPresent(Double.self, forKey: k("opacity")) ?? 1, 0), 1)
        // Unknown blend modes from newer versions degrade to normal instead of failing.
        let bm = try c.decodeIfPresent(String.self, forKey: k("blendMode")) ?? "normal"
        blendMode = BlendMode(rawValue: bm) ?? .normal
        colorTag = ColorTag(rawValue: try c.decodeIfPresent(String.self, forKey: k("colorTag")) ?? "none") ?? .none
        isClippingMask = try c.decodeIfPresent(Bool.self, forKey: k("isClippingMask")) ?? false
        transform = try c.decodeIfPresent(CGAffineTransform.self, forKey: k("transform")) ?? .identity
        cornerPin = try c.decodeIfPresent(CornerPin.self, forKey: k("cornerPin"))
        warp = try c.decodeIfPresent(WarpMesh.self, forKey: k("warp"))
        liquify = try c.decodeIfPresent(LiquifyField.self, forKey: k("liquify"))
        mask = try c.decodeIfPresent(LayerMask.self, forKey: k("mask"))
        adjustments = try c.decodeIfPresent([AdjustmentInstance].self, forKey: k("adjustments")) ?? []
        effects = try c.decodeIfPresent([EffectInstance].self, forKey: k("effects")) ?? []
        linkGroup = try c.decodeIfPresent(UUID.self, forKey: k("linkGroup"))
        isExpanded = try c.decodeIfPresent(Bool.self, forKey: k("isExpanded")) ?? true
        unknownFields = c.unknownFields(excluding: Self.knownKeys)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        func k(_ s: String) -> AnyCodingKey { AnyCodingKey(s) }
        try c.encode(id, forKey: k("id"))
        try c.encode(name, forKey: k("name"))
        try c.encode(content, forKey: k("content"))
        if !children.isEmpty { try c.encode(children, forKey: k("children")) }
        try c.encode(isVisible, forKey: k("isVisible"))
        try c.encode(isLocked, forKey: k("isLocked"))
        if lockPosition { try c.encode(lockPosition, forKey: k("lockPosition")) }
        if lockPixels { try c.encode(lockPixels, forKey: k("lockPixels")) }
        try c.encode(opacity, forKey: k("opacity"))
        try c.encode(blendMode.rawValue, forKey: k("blendMode"))
        if colorTag != .none { try c.encode(colorTag.rawValue, forKey: k("colorTag")) }
        if isClippingMask { try c.encode(isClippingMask, forKey: k("isClippingMask")) }
        if transform != .identity { try c.encode(transform, forKey: k("transform")) }
        try c.encodeIfPresent(cornerPin, forKey: k("cornerPin"))
        try c.encodeIfPresent(warp, forKey: k("warp"))
        try c.encodeIfPresent(liquify, forKey: k("liquify"))
        try c.encodeIfPresent(mask, forKey: k("mask"))
        if !adjustments.isEmpty { try c.encode(adjustments, forKey: k("adjustments")) }
        if !effects.isEmpty { try c.encode(effects, forKey: k("effects")) }
        try c.encodeIfPresent(linkGroup, forKey: k("linkGroup"))
        if !isExpanded { try c.encode(isExpanded, forKey: k("isExpanded")) }
        for (key, v) in unknownFields where !Self.knownKeys.contains(key) { try c.encode(v, forKey: k(key)) }
    }
}
