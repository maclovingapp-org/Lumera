import Foundation
import CoreImage

/// Parser for Adobe/Resolve `.cube` 3D LUT files (text format). Hardened against hostile input:
/// sizes are bounded, every value is validated, and malformed files throw.
public struct CubeLUT: Sendable, Equatable {
    public var title: String
    public var size: Int
    /// RGBA float data in CIColorCube order (red fastest).
    public var data: [Float]
    public var domainMin: SIMD3<Float>
    public var domainMax: SIMD3<Float>

    public static let maxSize = 65

    public init(title: String, size: Int, data: [Float], domainMin: SIMD3<Float> = .zero, domainMax: SIMD3<Float> = .one) {
        self.title = title; self.size = size; self.data = data; self.domainMin = domainMin; self.domainMax = domainMax
    }

    public static func parse(_ text: String) throws -> CubeLUT {
        var title = "LUT"
        var size = 0
        var values: [Float] = []
        var dmin = SIMD3<Float>(0, 0, 0), dmax = SIMD3<Float>(1, 1, 1)
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            switch head.uppercased() {
            case "TITLE":
                title = String(line.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            case "LUT_3D_SIZE":
                guard parts.count == 2, let s = Int(parts[1]), s >= 2, s <= maxSize else {
                    throw LumeraError.malformedInput(format: "CUBE", detail: String(localized: "unsupported LUT size"))
                }
                size = s
                values.reserveCapacity(s * s * s * 4)
            case "LUT_1D_SIZE":
                throw LumeraError.malformedInput(format: "CUBE", detail: String(localized: "1D LUTs are not supported; use Curves instead"))
            case "DOMAIN_MIN", "DOMAIN_MAX":
                guard parts.count == 4, let a = Float(parts[1]), let b = Float(parts[2]), let c = Float(parts[3]) else {
                    throw LumeraError.malformedInput(format: "CUBE", detail: "domain")
                }
                if head.uppercased() == "DOMAIN_MIN" { dmin = SIMD3(a, b, c) } else { dmax = SIMD3(a, b, c) }
            default:
                guard parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]),
                      r.isFinite, g.isFinite, b.isFinite else {
                    throw LumeraError.malformedInput(format: "CUBE", detail: String(localized: "invalid line “\(line.prefix(40))”"))
                }
                guard size > 0 else { throw LumeraError.malformedInput(format: "CUBE", detail: String(localized: "data before LUT_3D_SIZE")) }
                values.append(contentsOf: [r, g, b, 1])
                if values.count > size * size * size * 4 { throw LumeraError.malformedInput(format: "CUBE", detail: String(localized: "too many entries")) }
            }
        }
        guard size > 0, values.count == size * size * size * 4 else {
            throw LumeraError.malformedInput(format: "CUBE", detail: String(localized: "expected \(size * size * size) entries"))
        }
        // Normalize values into 0…1 relative to the domain.
        let span = dmax - dmin
        if dmin != .zero || dmax != .one {
            for i in stride(from: 0, to: values.count, by: 4) {
                for c in 0..<3 { values[i + c] = (values[i + c] - dmin[c]) / max(span[c], 1e-6) }
            }
        }
        return CubeLUT(title: title, size: size, data: values, domainMin: dmin, domainMax: dmax)
    }

    /// Identity LUT (useful for tests and as a starting point).
    public static func identity(size: Int = 17) -> CubeLUT {
        var d: [Float] = []
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            d.append(contentsOf: [Float(r) / Float(size - 1), Float(g) / Float(size - 1), Float(b) / Float(size - 1), 1])
        } } }
        return CubeLUT(title: "Identity", size: size, data: d)
    }

    public func serialized() -> String {
        var s = "TITLE \"\(title)\"\nLUT_3D_SIZE \(size)\n"
        for i in stride(from: 0, to: data.count, by: 4) { s += String(format: "%.6f %.6f %.6f\n", data[i], data[i + 1], data[i + 2]) }
        return s
    }

    /// Applies the LUT in sRGB-encoded space.
    public func apply(to image: CIImage) -> CIImage {
        let bytes = data.withUnsafeBufferPointer { Data(buffer: $0) }
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": size,
            "inputCubeData": bytes,
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB) as Any,
            "inputExtrapolate": true,
        ])
    }
}
