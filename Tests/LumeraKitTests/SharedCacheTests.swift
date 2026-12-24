import Testing
import Foundation
import CoreGraphics
import CoreImage
import AVFoundation
@testable import LumeraKit

/// Memory held by shared caches, temporary copies of assets, and export planning.
@MainActor
struct SharedCacheTests {
    @Test func editingDoesNotPileUpOldVersionsOfALayer() throws {
        let (m, id) = TestSupport.model(width: 64, height: 64, fill: SIMD4(1, 0, 0, 1))
        let rid = try #require(m.layer(id)?.content.rasterID)
        weak var old: TileBuffer?
        autoreleasepool {
            old = m.rasters[rid]?.tiles.values.first
            #expect(old != nil)
            _ = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 64, height: 64))
            m.setRaster(rid, TestSupport.solidRaster(64, 64, SIMD4(0, 1, 0, 1)))
            m.clearHistory()
            _ = TestSupport.pixels(Compositor.shared.render(m.snapshot()), rect: CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        RenderDevice.shared.purgeCaches()
        #expect(old == nil, "The replaced pixels must be freed")
    }

    @Test func closedDocumentsAreReleased() throws {
        weak var tile: TileBuffer?
        try autoreleasepool {
            let (m, id) = TestSupport.model(width: 64, height: 64, fill: SIMD4(1, 0, 0, 1))
            tile = m.rasters[try #require(m.layer(id)?.content.rasterID)]?.tiles.values.first
            for s in [1.0, 0.25] { _ = TestSupport.pixels(Compositor.shared.render(m.snapshot(), RenderRequest(scale: s)), rect: CGRect(x: 0, y: 0, width: 64 * s, height: 64 * s)) }
            RenderCache.release(m.snapshot())
        }
        RenderDevice.shared.purgeCaches()
        #expect(tile == nil)
    }

    @Test func leftoverAssetCopiesAreRemovedButRunningOnesStay() throws {
        let root = TestSupport.tempDir(), fm = FileManager.default
        let running = root.appendingPathComponent("\(getpid())-\(UUID().uuidString)"), ended = root.appendingPathComponent("999999-\(UUID().uuidString)")
        for d in [running, ended] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data([1]).write(to: root.appendingPathComponent("\(UUID().uuidString)-old.png"))
        AssetStaging.removeLeftovers(in: root)
        #expect(try fm.contentsOfDirectory(atPath: root.path) == [running.lastPathComponent])
    }

    @Test func plannedNamesMatchWhatIsWritten() async throws {
        let m = DocumentModel(canvas: CanvasSpec(width: 40, height: 40))
        var c = m.canvas
        c.slices = ["A", "a", "B/C"].map { ExportSlice(name: $0, rect: CGRect(x: 0, y: 0, width: 10, height: 10)) }
        m.perform("s") { m.setCanvas(c) }
        let snap = m.snapshot(freeze: true), dir = TestSupport.tempDir()
        var o = ExportOptions(); o.scope = .slices; o.scales = [1, 2, 2]
        let names = Exporter.plannedFileNames(snap, options: o, baseName: "doc")
        let r = try await Exporter.export(snap, options: o, baseName: "doc", directory: dir)
        #expect(names.count == 6)
        #expect(r.files.map(\.lastPathComponent) == names)
        #expect(try fm(dir) == Set(names))
        func fm(_ d: URL) throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: d.path)) }
    }

    @Test(.timeLimit(.minutes(1))) func soundStartsWhereItsClipDoes() async throws {
        let dir = TestSupport.tempDir()
        let wav = dir.appendingPathComponent("tone.wav"), out = dir.appendingPathComponent("out.mov")
        try UntrustedInputTests.tone(seconds: 4, to: wav)
        var s = VideoCodec.ExportSettings(duration: 4); s.fileType = .mov
        let img = CodecTests.testImage(alpha: false)
        try await VideoCodec.export(to: out, size: CGSize(width: 64, height: 48), settings: s, audioSource: .init(url: wav, start: 1, timelineStart: 2, duration: 1.5), progress: { _ in }) { _ in img }
        let asset = AVURLAsset(url: out)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(o); reader.startReading()
        var loud: [Double] = []
        while let b = o.copyNextSampleBuffer() {
            let t = b.presentationTimeStamp.seconds
            guard let d = b.dataBuffer else { continue }
            var f = [Float](repeating: 0, count: d.dataLength / 4)
            _ = f.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: d.dataLength / 4 * 4, destination: $0.baseAddress!) }
            for (i, v) in f.enumerated() where abs(v) > 0.2 { loud.append(t + Double(i / 2) / 44100) }
        }
        let first = try #require(loud.first), last = try #require(loud.last)
        #expect(abs(first - 2) < 0.1, "sound starts at \(first)")
        #expect(abs(last - 3.5) < 0.1, "sound ends at \(last)")
    }
}
