import Foundation
import CoreGraphics

public typealias LayerID = UUID
public typealias RasterID = UUID
public typealias AssetID = UUID

// MARK: - Paint, strokes

/// What a fill paints with.
public enum Paint: Codable, Hashable, Sendable {
    case color(LColor)
    case gradient(GradientSpec)
    case image(asset: AssetID, mode: ImageFillMode)
    public static let black = Paint.color(.black)
}

public enum ImageFillMode: String, Codable, Sendable, CaseIterable { case fill, fit, stretch, tile }

public struct FillStyle: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var paint: Paint
    public var opacity: Double
    public var isEnabled: Bool
    public init(id: UUID = UUID(), paint: Paint, opacity: Double = 1, isEnabled: Bool = true) {
        self.id = id; self.paint = paint; self.opacity = opacity; self.isEnabled = isEnabled
    }
}

public enum StrokeAlignment: String, Codable, Sendable, CaseIterable { case center, inside, outside }
public enum LineCapStyle: String, Codable, Sendable, CaseIterable {
    case butt, round, square
    public var cg: CGLineCap { switch self { case .butt: return .butt; case .round: return .round; case .square: return .square } }
}
public enum LineJoinStyle: String, Codable, Sendable, CaseIterable {
    case miter, round, bevel
    public var cg: CGLineJoin { switch self { case .miter: return .miter; case .round: return .round; case .bevel: return .bevel } }
}
public enum ArrowHead: String, Codable, Sendable, CaseIterable { case none, triangle, open, circle, square, bar }

public struct StrokeStyle: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var paint: Paint
    public var width: Double
    public var alignment: StrokeAlignment
    public var cap: LineCapStyle
    public var join: LineJoinStyle
    public var miterLimit: Double
    public var dash: [Double]
    public var dashPhase: Double
    public var startArrow: ArrowHead
    public var endArrow: ArrowHead
    public var opacity: Double
    public var isEnabled: Bool

    public init(id: UUID = UUID(), paint: Paint = .black, width: Double = 2, alignment: StrokeAlignment = .center,
                cap: LineCapStyle = .round, join: LineJoinStyle = .round, miterLimit: Double = 10, dash: [Double] = [],
                dashPhase: Double = 0, startArrow: ArrowHead = .none, endArrow: ArrowHead = .none, opacity: Double = 1, isEnabled: Bool = true) {
        self.id = id; self.paint = paint; self.width = width; self.alignment = alignment; self.cap = cap; self.join = join
        self.miterLimit = miterLimit; self.dash = dash; self.dashPhase = dashPhase; self.startArrow = startArrow; self.endArrow = endArrow
        self.opacity = opacity; self.isEnabled = isEnabled
    }
}

// MARK: - Content payloads

public struct RasterContent: Codable, Hashable, Sendable {
    public var raster: RasterID
    public init(raster: RasterID) { self.raster = raster }
}

public struct VectorContent: Codable, Hashable, Sendable {
    public var shape: ShapeKind
    /// Bounding rectangle for parametric shapes (layer-local).
    public var frame: CGRect
    /// Explicit path for `.path` shapes (layer-local).
    public var customPath: VectorPath
    public var fills: [FillStyle]
    public var strokes: [StrokeStyle]

    public init(shape: ShapeKind, frame: CGRect, customPath: VectorPath = VectorPath(), fills: [FillStyle] = [], strokes: [StrokeStyle] = []) {
        self.shape = shape; self.frame = frame; self.customPath = customPath; self.fills = fills; self.strokes = strokes
    }

    /// The effective editable path.
    public var path: VectorPath {
        if case .path = shape { return customPath }
        return shape.makePath(in: frame)
    }

    /// Converts a parametric shape to a free path so its nodes can be edited.
    public mutating func convertToPath() {
        if case .path = shape { return }
        customPath = shape.makePath(in: frame)
        shape = .path
    }

    public var bounds: CGRect {
        let b = path.bounds
        let maxStroke = strokes.filter(\.isEnabled).map(\.width).max() ?? 0
        return b.insetBy(dx: -CGFloat(maxStroke) - 2, dy: -CGFloat(maxStroke) - 2)
    }
}

public enum TextCapitalization: String, Codable, Sendable, CaseIterable { case none, allCaps, smallCaps, lowercase, titleCase }
public enum BaselineMode: String, Codable, Sendable, CaseIterable { case normal, superscript, `subscript` }
public enum TextAlignment: String, Codable, Sendable, CaseIterable { case left, center, right, justified }

/// Character-level typography attributes.
public struct TextAttributes: Codable, Hashable, Sendable {
    public var fontName: String          // PostScript name
    public var fontFamily: String
    public var size: Double
    public var color: LColor
    public var tracking: Double          // 1/1000 em
    public var kerning: Double?          // points, nil = font metrics
    public var baselineShift: Double
    public var baselineMode: BaselineMode
    public var capitalization: TextCapitalization
    public var underline: Bool
    public var strikethrough: Bool
    public var ligatures: Int            // 0 none, 1 standard, 2 all
    /// OpenType feature tags, e.g. "ss01", "onum", "smcp", "frac", with values.
    public var features: [String: Int]
    /// Variable-font axis values keyed by 4-char tag ("wght", "wdth", "opsz").
    public var variations: [String: Double]

    public init(fontName: String = "HelveticaNeue", fontFamily: String = "Helvetica Neue", size: Double = 48, color: LColor = .black,
                tracking: Double = 0, kerning: Double? = nil, baselineShift: Double = 0, baselineMode: BaselineMode = .normal,
                capitalization: TextCapitalization = .none, underline: Bool = false, strikethrough: Bool = false,
                ligatures: Int = 1, features: [String: Int] = [:], variations: [String: Double] = [:]) {
        self.fontName = fontName; self.fontFamily = fontFamily; self.size = size; self.color = color; self.tracking = tracking
        self.kerning = kerning; self.baselineShift = baselineShift; self.baselineMode = baselineMode; self.capitalization = capitalization
        self.underline = underline; self.strikethrough = strikethrough; self.ligatures = ligatures; self.features = features; self.variations = variations
    }
}

public struct TextRun: Codable, Hashable, Sendable {
    public var text: String
    public var attributes: TextAttributes
    public init(_ text: String, _ attributes: TextAttributes) { self.text = text; self.attributes = attributes }
}

public struct ParagraphAttributes: Codable, Hashable, Sendable {
    public var alignment: TextAlignment
    public var lineHeightMultiple: Double
    public var paragraphSpacing: Double
    public var firstLineIndent: Double
    public var tabInterval: Double
    public var columns: Int
    public var columnGap: Double
    public init(alignment: TextAlignment = .left, lineHeightMultiple: Double = 1.0, paragraphSpacing: Double = 0, firstLineIndent: Double = 0,
                tabInterval: Double = 36, columns: Int = 1, columnGap: Double = 18) {
        self.alignment = alignment; self.lineHeightMultiple = lineHeightMultiple; self.paragraphSpacing = paragraphSpacing
        self.firstLineIndent = firstLineIndent; self.tabInterval = tabInterval; self.columns = columns; self.columnGap = columnGap
    }
}

/// How text is laid out.
public enum TextLayoutMode: Codable, Hashable, Sendable {
    /// Single-origin text that grows with its content; origin is the top-left of the first line box.
    case point(origin: CGPoint)
    /// Wrapped text inside a fixed box.
    case box(frame: CGRect)
    /// Text flowing along a path starting at `offset` (0…1 of the path length).
    case onPath(path: VectorPath, offset: Double)
    /// Text around a circle. `inside` flips glyphs to read on the inner edge.
    case circle(center: CGPoint, radius: Double, startAngle: Double, inside: Bool)
}

public struct TextContent: Codable, Hashable, Sendable {
    public var runs: [TextRun]
    public var paragraph: ParagraphAttributes
    public var mode: TextLayoutMode
    public var outline: StrokeStyle?

    public init(runs: [TextRun], paragraph: ParagraphAttributes = ParagraphAttributes(), mode: TextLayoutMode, outline: StrokeStyle? = nil) {
        self.runs = runs; self.paragraph = paragraph; self.mode = mode; self.outline = outline
    }

    public var plainText: String { runs.map(\.text).joined() }

    /// Applies an attribute change to every run.
    public mutating func updateAllRuns(_ body: (inout TextAttributes) -> Void) {
        for i in runs.indices { body(&runs[i].attributes) }
    }

    /// Replaces the full text keeping the first run's attributes.
    public mutating func setPlainText(_ s: String) {
        let attrs = runs.first?.attributes ?? TextAttributes()
        runs = [TextRun(s, attrs)]
    }
}

public struct VideoContent: Codable, Hashable, Sendable {
    public var asset: AssetID
    public var naturalSize: CGSize
    public var duration: Double
    public var inPoint: Double
    public var outPoint: Double
    /// Time (in source seconds) displayed in the static canvas and used as the poster frame.
    public var currentTime: Double
    public var isMuted: Bool
    public var volume: Double
    public var playbackRate: Double
    public var loops: Bool
    /// Offset of this layer's start on the document timeline (seconds).
    public var timelineStart: Double

    public init(asset: AssetID, naturalSize: CGSize, duration: Double) {
        self.asset = asset; self.naturalSize = naturalSize; self.duration = duration
        inPoint = 0; outPoint = duration; currentTime = 0; isMuted = false; volume = 1; playbackRate = 1; loops = true; timelineStart = 0
    }

    public var trimmedDuration: Double { max(0, outPoint - inPoint) / max(playbackRate, 0.01) }

    /// Maps a document timeline time to a source time, or nil when outside the clip.
    public func sourceTime(forTimeline t: Double) -> Double? {
        let local = (t - timelineStart) * playbackRate
        let span = outPoint - inPoint
        guard span > 0 else { return inPoint }
        if local < 0 { return nil }
        if local > span { return loops ? inPoint + local.truncatingRemainder(dividingBy: span) : nil }
        return inPoint + local
    }
}

/// Camera RAW development settings (applied through the system RAW pipeline).
public struct RawSettings: Codable, Hashable, Sendable {
    public var exposure: Double = 0
    public var temperature: Double? = nil   // Kelvin; nil = as shot
    public var tint: Double? = nil
    public var contrast: Double = 0
    public var boostAmount: Double = 1
    public var shadowBoost: Double = 0
    public var highlightRecovery: Bool = true
    public var localToneMap: Double = 0
    public var luminanceNoiseReduction: Double = 0
    public var colorNoiseReduction: Double = 0
    public var sharpness: Double = 0
    public var detail: Double = 0
    public var lensCorrection: Bool = true
    public var moireReduction: Double = 0
    public init() {}
}

public struct CameraMetadata: Codable, Hashable, Sendable {
    public var make: String?
    public var model: String?
    public var lens: String?
    public var iso: Double?
    public var exposureTime: Double?
    public var fNumber: Double?
    public var focalLength: Double?
    public var captureDate: Date?
    public init() {}
}

public struct RawContent: Codable, Hashable, Sendable {
    public var asset: AssetID
    public var naturalSize: CGSize
    public var settings: RawSettings
    public var metadata: CameraMetadata
    public init(asset: AssetID, naturalSize: CGSize, settings: RawSettings = RawSettings(), metadata: CameraMetadata = CameraMetadata()) {
        self.asset = asset; self.naturalSize = naturalSize; self.settings = settings; self.metadata = metadata
    }
}

public enum PlacedKind: String, Codable, Sendable { case image, pdf, svg, lumera }

/// Smart-object-like placed content: a linked or embedded source rendered on demand at
/// any scale (vector sources stay sharp). Replaceable in mockups.
public struct PlacedContent: Codable, Hashable, Sendable {
    public var asset: AssetID
    public var kind: PlacedKind
    public var naturalSize: CGSize
    public var pageIndex: Int
    /// Optional placeholder label shown when the asset is missing (template slots).
    public var slotName: String?
    public init(asset: AssetID, kind: PlacedKind, naturalSize: CGSize, pageIndex: Int = 0, slotName: String? = nil) {
        self.asset = asset; self.kind = kind; self.naturalSize = naturalSize; self.pageIndex = pageIndex; self.slotName = slotName
    }
}

public enum FillLayerKind: Codable, Hashable, Sendable {
    case solid(LColor)
    case gradient(GradientSpec)
    case pattern(generator: String, params: ParamSet)
}

public struct GroupContent: Codable, Hashable, Sendable {
    public var isPassThrough: Bool
    public init(isPassThrough: Bool = true) { self.isPassThrough = isPassThrough }
}

public struct ArtboardContent: Codable, Hashable, Sendable {
    public var frame: CGRect
    public var background: LColor?
    public var clipsContent: Bool
    public var presetName: String?
    public init(frame: CGRect, background: LColor? = .white, clipsContent: Bool = true, presetName: String? = nil) {
        self.frame = frame; self.background = background; self.clipsContent = clipsContent; self.presetName = presetName
    }
}

/// Everything a layer can contain.
public enum LayerContent: Codable, Hashable, Sendable {
    case raster(RasterContent)
    case raw(RawContent)
    case vector(VectorContent)
    case text(TextContent)
    case video(VideoContent)
    case adjustment([AdjustmentInstance])
    case fill(FillLayerKind)
    case group(GroupContent)
    case artboard(ArtboardContent)
    case placed(PlacedContent)

    public var kindName: String {
        switch self {
        case .raster: return String(localized: "Image")
        case .raw: return String(localized: "RAW")
        case .vector: return String(localized: "Shape")
        case .text: return String(localized: "Text")
        case .video: return String(localized: "Video")
        case .adjustment: return String(localized: "Adjustment")
        case .fill: return String(localized: "Fill")
        case .group: return String(localized: "Group")
        case .artboard: return String(localized: "Artboard")
        case .placed: return String(localized: "Placed")
        }
    }

    public var symbolName: String {
        switch self {
        case .raster: return "photo"
        case .raw: return "camera.aperture"
        case .vector: return "square.on.circle"
        case .text: return "textformat"
        case .video: return "film"
        case .adjustment: return "slider.horizontal.3"
        case .fill: return "drop.fill"
        case .group: return "folder"
        case .artboard: return "rectangle.on.rectangle"
        case .placed: return "doc.richtext"
        }
    }

    public var isContainer: Bool {
        switch self { case .group, .artboard: return true; default: return false }
    }

    public var rasterID: RasterID? { if case .raster(let r) = self { return r.raster }; return nil }
}

// MARK: - Blend modes, tags

/// Professional blend modes. Implemented by Lumera's own compositing kernel following the
/// W3C Compositing and Blending Level 1 formulas, plus dissolve and the linear/vivid/pin/
/// hard-mix/darker/lighter-color families.
public enum BlendMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case passThrough, normal, dissolve
    case darken, multiply, colorBurn, linearBurn, darkerColor
    case lighten, screen, colorDodge, linearDodge, lighterColor
    case overlay, softLight, hardLight, vividLight, linearLight, pinLight, hardMix
    case difference, exclusion, subtract, divide
    case hue, saturation, color, luminosity

    public var id: String { rawValue }

    public enum Family: String, CaseIterable, Sendable { case basic, darken, lighten, contrast, inversion, component }

    public var family: Family {
        switch self {
        case .passThrough, .normal, .dissolve: return .basic
        case .darken, .multiply, .colorBurn, .linearBurn, .darkerColor: return .darken
        case .lighten, .screen, .colorDodge, .linearDodge, .lighterColor: return .lighten
        case .overlay, .softLight, .hardLight, .vividLight, .linearLight, .pinLight, .hardMix: return .contrast
        case .difference, .exclusion, .subtract, .divide: return .inversion
        case .hue, .saturation, .color, .luminosity: return .component
        }
    }

    /// Index passed to the compositing kernel.
    public var kernelIndex: Int {
        switch self {
        case .passThrough, .normal: return 0
        case .dissolve: return 1
        case .darken: return 2
        case .multiply: return 3
        case .colorBurn: return 4
        case .linearBurn: return 5
        case .darkerColor: return 6
        case .lighten: return 7
        case .screen: return 8
        case .colorDodge: return 9
        case .linearDodge: return 10
        case .lighterColor: return 11
        case .overlay: return 12
        case .softLight: return 13
        case .hardLight: return 14
        case .vividLight: return 15
        case .linearLight: return 16
        case .pinLight: return 17
        case .hardMix: return 18
        case .difference: return 19
        case .exclusion: return 20
        case .subtract: return 21
        case .divide: return 22
        case .hue: return 23
        case .saturation: return 24
        case .color: return 25
        case .luminosity: return 26
        }
    }

    public var displayName: String {
        switch self {
        case .passThrough: return String(localized: "Pass Through")
        case .normal: return String(localized: "Normal")
        case .dissolve: return String(localized: "Dissolve")
        case .darken: return String(localized: "Darken")
        case .multiply: return String(localized: "Multiply")
        case .colorBurn: return String(localized: "Color Burn")
        case .linearBurn: return String(localized: "Linear Burn")
        case .darkerColor: return String(localized: "Darker Color")
        case .lighten: return String(localized: "Lighten")
        case .screen: return String(localized: "Screen")
        case .colorDodge: return String(localized: "Color Dodge")
        case .linearDodge: return String(localized: "Add (Linear Dodge)")
        case .lighterColor: return String(localized: "Lighter Color")
        case .overlay: return String(localized: "Overlay")
        case .softLight: return String(localized: "Soft Light")
        case .hardLight: return String(localized: "Hard Light")
        case .vividLight: return String(localized: "Vivid Light")
        case .linearLight: return String(localized: "Linear Light")
        case .pinLight: return String(localized: "Pin Light")
        case .hardMix: return String(localized: "Hard Mix")
        case .difference: return String(localized: "Difference")
        case .exclusion: return String(localized: "Exclusion")
        case .subtract: return String(localized: "Subtract")
        case .divide: return String(localized: "Divide")
        case .hue: return String(localized: "Hue")
        case .saturation: return String(localized: "Saturation")
        case .color: return String(localized: "Color")
        case .luminosity: return String(localized: "Luminosity")
        }
    }

    /// Modes offered for non-group layers (pass-through is group-only).
    public static var layerModes: [BlendMode] { allCases.filter { $0 != .passThrough } }
}

public enum ColorTag: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, red, orange, yellow, green, blue, violet, gray
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .none: return String(localized: "No Tag")
        case .red: return String(localized: "Red")
        case .orange: return String(localized: "Orange")
        case .yellow: return String(localized: "Yellow")
        case .green: return String(localized: "Green")
        case .blue: return String(localized: "Blue")
        case .violet: return String(localized: "Violet")
        case .gray: return String(localized: "Gray")
        }
    }
    public var color: LColor {
        switch self {
        case .none: return .clear
        case .red: return LColor(red: 0.95, green: 0.3, blue: 0.3)
        case .orange: return LColor(red: 0.98, green: 0.6, blue: 0.2)
        case .yellow: return LColor(red: 0.96, green: 0.85, blue: 0.25)
        case .green: return LColor(red: 0.3, green: 0.8, blue: 0.4)
        case .blue: return LColor(red: 0.25, green: 0.55, blue: 0.98)
        case .violet: return LColor(red: 0.62, green: 0.4, blue: 0.95)
        case .gray: return LColor(white: 0.6)
        }
    }
}

// MARK: - Masks

public struct LayerMask: Codable, Hashable, Sendable {
    /// Bitmap mask (gray8 raster in layer-local space). Missing tiles use the raster's default.
    public var bitmap: RasterID?
    /// Vector mask path (layer-local).
    public var vector: VectorPath?
    public var isEnabled: Bool
    public var isInverted: Bool
    /// 0…1: how strongly the mask hides content.
    public var density: Double
    /// Gaussian feather radius in pixels.
    public var feather: Double
    /// When true the mask moves with the layer content.
    public var isLinked: Bool

    public init(bitmap: RasterID? = nil, vector: VectorPath? = nil) {
        self.bitmap = bitmap; self.vector = vector
        isEnabled = true; isInverted = false; density = 1; feather = 0; isLinked = true
    }

    public var isEmpty: Bool { bitmap == nil && vector == nil }
}

/// A four-corner perspective (corner-pin) distortion in layer-local normalized space.
public struct CornerPin: Codable, Hashable, Sendable {
    public var topLeft, topRight, bottomRight, bottomLeft: CGPoint
    public init(topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint) {
        self.topLeft = topLeft; self.topRight = topRight; self.bottomRight = bottomRight; self.bottomLeft = bottomLeft
    }
    /// Identity pin for a rectangle.
    public init(rect r: CGRect) {
        self.init(topLeft: CGPoint(x: r.minX, y: r.minY), topRight: CGPoint(x: r.maxX, y: r.minY),
                  bottomRight: CGPoint(x: r.maxX, y: r.maxY), bottomLeft: CGPoint(x: r.minX, y: r.maxY))
    }
    public var points: [CGPoint] { [topLeft, topRight, bottomRight, bottomLeft] }
}

/// A mesh warp: a grid of control points (row-major) in layer-local space.
public struct WarpMesh: Codable, Hashable, Sendable {
    public var columns: Int
    public var rows: Int
    public var points: [CGPoint]
    public var sourceRect: CGRect

    public init(rect: CGRect, columns: Int = 4, rows: Int = 4) {
        self.columns = max(2, columns); self.rows = max(2, rows); sourceRect = rect
        var pts: [CGPoint] = []
        for r in 0..<self.rows { for c in 0..<self.columns {
            pts.append(CGPoint(x: rect.minX + rect.width * CGFloat(c) / CGFloat(self.columns - 1),
                               y: rect.minY + rect.height * CGFloat(r) / CGFloat(self.rows - 1)))
        } }
        points = pts
    }

    /// False when a damaged file declares a grid its points don't fill.
    var isValid: Bool { columns >= 2 && rows >= 2 && columns <= 1000 && rows <= 1000 && points.count == columns * rows }

    public var isIdentity: Bool { self == WarpMesh(rect: sourceRect, columns: columns, rows: rows) }
}
