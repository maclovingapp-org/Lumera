import Foundation
import CoreGraphics

public enum BlendingSpace: String, Codable, Sendable, CaseIterable {
    /// Blend gamma-encoded values (matches most editors and PSD behavior).
    case perceptual
    /// Blend linear-light values (physically accurate light mixing).
    case linear
    public var displayName: String { self == .perceptual ? String(localized: "Perceptual (gamma)") : String(localized: "Linear light") }
}

/// A named rectangular export region.
public struct ExportSlice: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var rect: CGRect
    public init(id: UUID = UUID(), name: String, rect: CGRect) { self.id = id; self.name = name; self.rect = rect }
}

public struct Guide: Codable, Hashable, Sendable, Identifiable {
    public enum Axis: String, Codable, Sendable { case horizontal, vertical }
    public var id: UUID
    public var axis: Axis
    public var position: Double
    public init(id: UUID = UUID(), axis: Axis, position: Double) { self.id = id; self.axis = axis; self.position = position }
}

public struct GridSettings: Codable, Hashable, Sendable {
    public var spacing: Double = 50
    public var subdivisions: Int = 4
    public var color: LColor = LColor(red: 0.3, green: 0.6, blue: 1, alpha: 0.35)
    public init() {}
}

public struct PrintMarks: Codable, Hashable, Sendable {
    public var margin: Double = 0
    public var bleed: Double = 0
    public init() {}
}

/// Document-wide canvas definition.
public struct CanvasSpec: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    /// Pixels per inch.
    public var resolution: Double
    public var colorProfile: ColorProfile
    public var bitDepth: BitDepth
    public var blendingSpace: BlendingSpace
    public var guides: [Guide]
    public var grid: GridSettings
    public var printMarks: PrintMarks
    /// Duration of the document timeline when video layers exist (seconds).
    public var timelineDuration: Double
    public var frameRate: Double
    /// Named export regions ("slices") in canvas coordinates.
    public var slices: [ExportSlice]

    public init(width: Int, height: Int, resolution: Double = 72, colorProfile: ColorProfile = .sRGB, bitDepth: BitDepth = .eight) {
        self.width = width; self.height = height; self.resolution = resolution; self.colorProfile = colorProfile; self.bitDepth = bitDepth
        blendingSpace = .perceptual; guides = []; grid = GridSettings(); printMarks = PrintMarks(); timelineDuration = 0; frameRate = 30; slices = []
    }

    private enum CodingKeys: String, CodingKey {
        case width, height, resolution, colorProfile, bitDepth, blendingSpace, guides, grid, printMarks, timelineDuration, frameRate, slices
    }

    /// Tolerant decoding: optional fields fall back to defaults so documents from older
    /// or newer versions keep opening.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        guard width > 0, height > 0, width <= 100_000, height <= 100_000 else {
            throw DecodingError.dataCorruptedError(forKey: .width, in: c, debugDescription: "Invalid canvas size")
        }
        // Values that would divide by zero or overflow later fall back to defaults.
        func sane(_ v: Double?, _ range: ClosedRange<Double>, _ fallback: Double) -> Double { v.flatMap { range.contains($0) ? $0 : nil } ?? fallback }
        resolution = sane(try c.decodeIfPresent(Double.self, forKey: .resolution), 0.1...60_000, 72)
        colorProfile = (try? c.decodeIfPresent(ColorProfile.self, forKey: .colorProfile)) ?? .sRGB
        bitDepth = (try? c.decodeIfPresent(BitDepth.self, forKey: .bitDepth)) ?? .eight
        blendingSpace = (try? c.decodeIfPresent(BlendingSpace.self, forKey: .blendingSpace)) ?? .perceptual
        guides = (try? c.decodeIfPresent([Guide].self, forKey: .guides)) ?? []
        grid = (try? c.decodeIfPresent(GridSettings.self, forKey: .grid)) ?? GridSettings()
        printMarks = (try? c.decodeIfPresent(PrintMarks.self, forKey: .printMarks)) ?? PrintMarks()
        timelineDuration = sane(try c.decodeIfPresent(Double.self, forKey: .timelineDuration), 0...1_000_000, 0)
        frameRate = sane(try c.decodeIfPresent(Double.self, forKey: .frameRate), 0.1...1000, 30)
        slices = (try? c.decodeIfPresent([ExportSlice].self, forKey: .slices)) ?? []
    }

    public var size: CGSize { CGSize(width: width, height: height) }
    public var rect: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    public var pixelLayout: PixelLayout { PixelLayout(depth: bitDepth) }

    /// Estimated memory (bytes) for one fully-painted layer.
    public var bytesPerFullLayer: Int { width * height * bitDepth.bytesPerPixel }

    /// Validates dimensions against engine and hardware limits.
    public static func validate(width: Int, height: Int, depth: BitDepth) throws {
        guard width >= 1, height >= 1 else { throw LumeraError.invalidDimensions(width: width, height: height) }
        let limit = RenderDevice.shared.maxCanvasDimension
        guard width <= limit, height <= limit else { throw LumeraError.dimensionsTooLarge(width: width, height: height, limit: limit) }
        let bytes = Double(width) * Double(height) * Double(depth.bytesPerPixel)
        // Refuse canvases whose single full layer would exceed 40% of physical memory.
        if bytes > Double(ProcessInfo.processInfo.physicalMemory) * 0.4 {
            throw LumeraError.dimensionsTooLarge(width: width, height: height, limit: limit)
        }
    }
}

/// Where an asset's bytes live.
public enum AssetStorage: Codable, Hashable, Sendable {
    /// Stored inside the document package at `Assets/<filename>`.
    case embedded(filename: String)
    /// Referenced externally via a security-scoped bookmark.
    case linked(bookmark: Data, lastKnownPath: String, fileSize: Int64, modified: Date?)
}

public struct AssetRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: AssetID
    public var displayName: String
    public var typeIdentifier: String
    public var storage: AssetStorage
    public var byteCount: Int64

    public init(id: AssetID = UUID(), displayName: String, typeIdentifier: String, storage: AssetStorage, byteCount: Int64) {
        self.id = id; self.displayName = displayName; self.typeIdentifier = typeIdentifier; self.storage = storage; self.byteCount = byteCount
    }

    public var isLinked: Bool { if case .linked = storage { return true }; return false }
}

/// A saved selection channel.
public struct SavedSelection: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var raster: RasterID
    public init(id: UUID = UUID(), name: String, raster: RasterID) { self.id = id; self.name = name; self.raster = raster }
}

extension SavedSelection: Codable {}

/// Swatch collection stored in documents and presets.
public struct Swatch: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var color: LColor
    public init(id: UUID = UUID(), name: String, color: LColor) { self.id = id; self.name = name; self.color = color }
}

/// Document metadata (XMP-like subset) preserved on save and optionally on export.
public struct DocumentMetadata: Codable, Hashable, Sendable {
    public var title: String?
    public var author: String?
    public var copyright: String?
    public var keywords: [String] = []
    public var sourceEXIF: [String: JSONValue] = [:]
    public var createdWith: String = "Lumera"
    public var created: Date = Date()
    public init() {}
}
