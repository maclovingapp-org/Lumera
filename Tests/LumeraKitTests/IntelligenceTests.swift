import Testing
import Foundation
import CoreGraphics
@testable import LumeraKit

@Suite("On-device intelligence")
struct IntelligenceTests {
    /// Runs the real on-device language model when this Mac has it; skipped otherwise.
    @Test(.enabled(if: IntelligenceAvailability.languageModel.isAvailable, "Apple Intelligence is not available on this Mac"),
          .timeLimit(.minutes(2)))
    func shapeGenerationProducesValidatedVectorLayers() async throws {
        let shape = try await ShapeGenerator.generate(prompt: "a friendly rocket with a round window")
        #expect(!shape.primitives.isEmpty)
        let layers = ShapeGenerator.layers(from: shape, in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        #expect(!layers.isEmpty && layers.count <= ShapeGenerator.maxPrimitives)
        for l in layers {
            guard case .vector(let v) = l.content else { Issue.record("\(l.name) is not a vector layer"); continue }
            #expect(v.frame.minX >= 0 && v.frame.maxX <= 1000.5 && v.frame.minY >= 0 && v.frame.maxY <= 1000.5, "\(l.name) stays inside the target rect")
        }
    }

    @Test func emptyPromptIsRejectedBeforeCallingTheModel() async {
        await #expect(throws: LumeraError.self) { _ = try await ShapeGenerator.generate(prompt: "   ") }
    }

    @Test func hostileGeneratedValuesAreClamped() {
        let bad = GeneratedPrimitive(kind: .star, x: .infinity, y: 5, width: 1e9, height: -4, points: 999, rotation: 1e6, fillHex: "not a color", strokeWidth: .nan, strokeHex: "#zzz")
        let ok = GeneratedPrimitive(kind: .polygon, x: -50, y: 500, width: 1e9, height: -4, points: 999, rotation: 1e6, fillHex: "#ff0000", strokeWidth: 100, strokeHex: "#000000")
        let layers = ShapeGenerator.layers(from: GeneratedShape(name: "Test", primitives: [bad, ok]), in: CGRect(x: 0, y: 0, width: 200, height: 200))
        #expect(layers.count == 1, "Non-finite values drop the primitive")
        let edge = GeneratedPrimitive(kind: .ellipse, x: 80, y: 90, width: 60, height: 40, points: 0, rotation: 0, fillHex: "#00ff00", strokeWidth: 0, strokeHex: "")
        if case .vector(let v) = ShapeGenerator.layers(from: GeneratedShape(name: "Edge", primitives: [edge]), in: CGRect(x: 0, y: 0, width: 200, height: 200)).first?.content {
            #expect(v.frame.maxX <= 200.5 && v.frame.maxY <= 200.5, "position + size stay inside the target: \(v.frame)")
        } else { Issue.record("expected a vector layer") }
        if case .vector(let v) = layers.first?.content {
            #expect(v.frame.width <= 200.5 && v.frame.height >= 1)
            if case .polygon(let sides) = v.shape { #expect(sides == 12) } else { Issue.record("expected a polygon") }
            #expect((v.strokes.first?.width ?? 0) <= 16.5)
        }
    }
}
