import Foundation
import CoreImage
import CoreGraphics
@testable import LumeraKit

/// Shared helpers for engine tests.
enum TestSupport {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Renders a CIImage region to 8-bit sRGB premultiplied RGBA bytes (top row first).
    static func pixels(_ image: CIImage, rect: CGRect) -> PixelBuffer {
        // Lumera renders in y-down space; flip to CI's y-up for bitmap output.
        let flipped = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY))
        return PixelBuffer.render(flipped, rect: rect, layout: .rgba8, colorSpace: sRGB)
    }

    static func rgba(_ b: PixelBuffer, _ x: Int, _ y: Int) -> SIMD4<Int> {
        let p = b.pixel(x: x, y: y)
        return SIMD4(Int((p.x * 255).rounded()), Int((p.y * 255).rounded()), Int((p.z * 255).rounded()), Int((p.w * 255).rounded()))
    }

    static func solidRaster(_ w: Int, _ h: Int, _ c: SIMD4<Float>, layout: PixelLayout = .rgba8) -> RasterImage {
        var buf = PixelBuffer(width: w, height: h, layout: layout)
        for y in 0..<h { for x in 0..<w { buf.setPixel(x: x, y: y, c) } }
        return RasterImage(buffer: buf)
    }

    static func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("LumeraTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func fixture(_ name: String) -> URL? {
        let b = Bundle(for: BundleToken.self)
        return b.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") ?? b.url(forResource: name, withExtension: nil)
    }

    final class BundleToken {}

    /// Makes a model with a single raster layer filled with `color`.
    @MainActor
    static func model(width: Int = 64, height: Int = 64, fill: SIMD4<Float>? = nil) -> (DocumentModel, LayerID) {
        let m = DocumentModel(canvas: CanvasSpec(width: width, height: height))
        let id = m.addEmptyRasterLayer(name: "Base")
        if let fill, let rid = m.layer(id)?.content.rasterID {
            m.perform("Fill") { m.setRaster(rid, solidRaster(width, height, fill)) }
        }
        m.clearHistory()
        return (m, id)
    }
}
