import Testing
import Foundation
import CoreGraphics
import CoreImage
@testable import LumeraKit

/// Large and repeated input: speed is recorded, and results and limits are checked.
@MainActor
struct LargeFileTests {
    /// Noise with flat areas, so compression has realistic work to do.
    static func picture(_ w: Int, _ h: Int, seed: UInt32) -> PixelBuffer {
        var b = PixelBuffer(width: w, height: h, layout: .rgba8)
        b.withMutableBytes { p in
            let u = p.assumingMemoryBound(to: UInt32.self)
            var s = seed
            for i in 0..<(w * h) {
                if (i / 64) % 3 == 0 { s ^= s << 13; s ^= s >> 17; s ^= s << 5 }
                u[i] = 0xFF00_0000 | (s & 0x00FF_FFFF)
            }
        }
        return b
    }

    @Test func largePhotoshopFileRoundTrips() throws {
        let w = 3000, h = 2000
        let layers = (0..<3).map { i in
            PSDCodec.WriteLayer(name: "L\(i)", rect: IntRect(x: 0, y: 0, width: w, height: h), pixels: Self.picture(w, h, seed: UInt32(i + 1)), opacity: 1, blendMode: .normal, isVisible: true, isClipping: false)
        }
        let clock = ContinuousClock()
        var data = Data()
        let write = clock.measure { data = PSDCodec.write(width: w, height: h, depth16: false, layers: layers, composite: Self.picture(w, h, seed: 9), icc: nil, resolution: 72) }
        var doc: PSDCodec.Document?
        let read = try clock.measure { doc = try PSDCodec.read(data) }
        PerformanceTests.record("PSD write, 6 MP, 3 layers", PerformanceTests.ms(write), budget: 60_000)
        PerformanceTests.record("PSD read, 6 MP, 3 layers", PerformanceTests.ms(read), budget: 60_000)
        let px = try #require(doc?.layers[1].pixels)
        let source = try #require(layers[1].pixels)
        for (x, y) in [(0, 0), (1500, 777), (2999, 1999)] {
            let d = (px.pixel(x: x, y: y) - source.pixel(x: x, y: y)) * 255
            #expect(abs(d.x) < 1 && abs(d.y) < 1 && abs(d.z) < 1)
        }
    }

    @Test func longVectorPathParsesQuickly() throws {
        var d = "M0 0"
        for i in 0..<100_000 { d += " L\(i % 997).25,-\(i % 463)e-1" }
        let clock = ContinuousClock()
        var path: CGPath?
        let t = try clock.measure { path = try SVGCodec.parsePathData(d) }
        PerformanceTests.record("SVG path, 100,000 segments", PerformanceTests.ms(t), budget: 20_000)
        #expect(path?.boundingBoxOfPath.minY == -46.2)
    }

    @Test func randomDamageNeverCrashesReaders() throws {
        let layer = PSDCodec.WriteLayer(name: "L", rect: IntRect(x: 0, y: 0, width: 40, height: 40), pixels: Self.picture(40, 40, seed: 3), opacity: 1, blendMode: .normal, isVisible: true, isClipping: false)
        let psd = PSDCodec.write(width: 40, height: 40, depth16: false, layers: [layer, layer], composite: Self.picture(40, 40, seed: 4), icc: nil, resolution: 72)
        let raster = TestSupport.tempDir().appendingPathComponent("a.lrt")
        try RasterFile.write(RasterImage(buffer: Self.picture(600, 300, seed: 5)), to: raster)
        let lrt = try Data(contentsOf: raster)
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 50 50\"><g transform=\"rotate(5 1 2)\"><path d=\"M1 1C2 2 3 3 4 4A5 5 0 0 1 9 9Z\" stroke=\"red\"/></g><rect width=\"5\" height=\"6\" rx=\"1\"/></svg>".utf8)
        var g = SystemRandomNumberGenerator()
        for round in 0..<600 {
            func damaged(_ d: Data) -> Data {
                var d = d
                for _ in 0..<Int.random(in: 1...6, using: &g) { d[Int.random(in: 0..<min(d.count, round % 2 == 0 ? 400 : d.count), using: &g)] = [0, 0xFF, 0x7F, 0x80, UInt8.random(in: 0...255, using: &g)].randomElement(using: &g)! }
                return Bool.random(using: &g) ? d : d.prefix(Int.random(in: 1...d.count, using: &g))
            }
            _ = try? PSDCodec.read(damaged(psd))
            _ = try? SVGCodec.parse(damaged(svg))
            try damaged(lrt).write(to: raster)
            _ = try? RasterFile.read(from: raster, expectedWidth: 600, expectedHeight: 300, layout: .rgba8, defaultValue: 0)
        }
    }
}
