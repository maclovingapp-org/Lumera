import Foundation
import CoreGraphics
import FoundationModels

/// Availability of Apple Intelligence features, with the exact reason when unavailable.
public enum IntelligenceAvailability: Sendable, Equatable {
    case available
    case unavailable(String)

    /// On-device language model (Foundation Models) status.
    public static var languageModel: IntelligenceAvailability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return SystemLanguageModel.default.supportsLocale() ? .available
                : .unavailable(String(localized: "Apple Intelligence doesn’t support your current language yet. Change the language in System Settings ▸ General ▸ Language & Region, or use Lumera’s manual shape tools."))
        case .unavailable(.deviceNotEligible):
            return .unavailable(String(localized: "This Mac doesn’t support Apple Intelligence (Apple silicon with Apple Intelligence support is required)."))
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable(String(localized: "Apple Intelligence is turned off. Turn it on in System Settings ▸ Apple Intelligence & Siri."))
        case .unavailable(.modelNotReady):
            return .unavailable(String(localized: "The on-device model is still downloading or isn’t ready yet. Try again later."))
        case .unavailable:
            return .unavailable(String(localized: "The on-device language model is unavailable on this Mac."))
        }
    }

    public var isAvailable: Bool { self == .available }
    public var reason: String? { if case .unavailable(let r) = self { return r }; return nil }
}

/// A constrained, validated shape description produced by guided generation. The model
/// never produces code or SVG; it fills this schema, which Lumera validates before
/// building vector layers.
@Generable(description: "A simple flat vector illustration made of basic geometric primitives on a 100 by 100 canvas.")
public struct GeneratedShape: Sendable {
    @Guide(description: "A short name for the illustration, two or three words.")
    public var name: String
    @Guide(description: "Between 1 and 12 primitives, listed back to front.", .count(1...12))
    public var primitives: [GeneratedPrimitive]
}

@Generable(description: "One geometric primitive.")
public struct GeneratedPrimitive: Sendable {
    @Guide(description: "The primitive type.")
    public var kind: PrimitiveKind
    @Guide(description: "Left edge of the bounding box, 0 to 100.", .range(0...100))
    public var x: Double
    @Guide(description: "Top edge of the bounding box, 0 to 100.", .range(0...100))
    public var y: Double
    @Guide(description: "Width of the bounding box, 1 to 100.", .range(1...100))
    public var width: Double
    @Guide(description: "Height of the bounding box, 1 to 100.", .range(1...100))
    public var height: Double
    @Guide(description: "Number of points or sides for stars and polygons, 3 to 12.", .range(3...12))
    public var points: Int
    @Guide(description: "Rotation in degrees, -180 to 180.", .range(-180...180))
    public var rotation: Double
    @Guide(description: "Fill color as a hex string like #FF8800.")
    public var fillHex: String
    @Guide(description: "Stroke width, 0 for none, up to 8.", .range(0...8))
    public var strokeWidth: Double
    @Guide(description: "Stroke color as a hex string like #222222.")
    public var strokeHex: String
}

@Generable
public enum PrimitiveKind: String, Sendable {
    case rectangle, roundedRectangle, ellipse, triangle, polygon, star, heart, droplet, leaf, cloud, bolt, crescent
}

public enum ShapeGenerator {
    public static let maxPrimitives = 12

    /// Generates primitives for `prompt` with the on-device model.
    @concurrent
    public static func generate(prompt: String) async throws -> GeneratedShape {
        guard IntelligenceAvailability.languageModel.isAvailable else {
            throw LumeraError.featureUnavailable(feature: String(localized: "Shape generation"), reason: IntelligenceAvailability.languageModel.reason ?? "")
        }
        let trimmed = String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !trimmed.isEmpty else { throw LumeraError.invalidParameter(name: "prompt", detail: String(localized: "Describe the shape you want.")) }
        let session = LanguageModelSession(instructions: """
            You design simple, flat, friendly vector icons from geometric primitives on a 100×100 canvas \
            with the origin at the top left. Keep the composition centered, balanced and recognizable. \
            Use a harmonious palette.
            """)
        let signpost = LumeraTrace.signposter.beginInterval("ShapeGeneration")
        defer { LumeraTrace.signposter.endInterval("ShapeGeneration", signpost) }
        let response = try await session.respond(to: "Create: \(trimmed)", generating: GeneratedShape.self)
        return response.content
    }

    /// Validates generated primitives and converts them to vector layers placed in `rect`.
    /// Invalid coordinates, colors or excessive complexity are clamped or dropped.
    public static func layers(from g: GeneratedShape, in rect: CGRect) -> [Layer] {
        let s = min(rect.width, rect.height) / 100
        let origin = CGPoint(x: rect.midX - 50 * s, y: rect.midY - 50 * s)
        var out: [Layer] = []
        for (i, p) in g.primitives.prefix(maxPrimitives).enumerated() {
            let values = [p.x, p.y, p.width, p.height, p.rotation, p.strokeWidth]
            guard values.allSatisfy(\.isFinite) else { continue }
            // Keep every primitive inside the 100×100 design canvas (position and extent together).
            let x = min(max(p.x, 0), 99), y = min(max(p.y, 0), 99)
            let w = min(max(p.width, 1), 100 - x), h = min(max(p.height, 1), 100 - y)
            let frame = CGRect(x: origin.x + x * s, y: origin.y + y * s, width: w * s, height: h * s)
            let kind: ShapeKind
            switch p.kind {
            case .rectangle: kind = .rectangle(cornerRadius: 0)
            case .roundedRectangle: kind = .rectangle(cornerRadius: min(w, h) * s * 0.2)
            case .ellipse: kind = .ellipse
            case .triangle: kind = .polygon(sides: 3)
            case .polygon: kind = .polygon(sides: min(max(p.points, 3), 12))
            case .star: kind = .star(points: min(max(p.points, 3), 12), innerRatio: 0.45)
            case .heart: kind = .smart(.heart)
            case .droplet: kind = .smart(.droplet)
            case .leaf: kind = .smart(.leaf)
            case .cloud: kind = .smart(.cloud)
            case .bolt: kind = .smart(.bolt)
            case .crescent: kind = .smart(.crescent)
            }
            let fill = LColor(hex: p.fillHex) ?? LColor(white: 0.5)
            var strokes: [StrokeStyle] = []
            if p.strokeWidth > 0.1, let sc = LColor(hex: p.strokeHex) { strokes.append(StrokeStyle(paint: .color(sc), width: min(p.strokeWidth, 8) * Double(s))) }
            var layer = Layer(name: "\(g.name.prefix(40)) \(i + 1)", content: .vector(VectorContent(shape: kind, frame: frame, fills: [FillStyle(paint: .color(fill))], strokes: strokes)))
            let r = min(max(p.rotation, -180), 180) * .pi / 180
            if abs(r) > 0.001 {
                layer.transform = CGAffineTransform(translationX: -frame.midX, y: -frame.midY).concatenating(CGAffineTransform(rotationAngle: CGFloat(r))).concatenating(CGAffineTransform(translationX: frame.midX, y: frame.midY))
            }
            out.append(layer)
        }
        return out
    }
}
