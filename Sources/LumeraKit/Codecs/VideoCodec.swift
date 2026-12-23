import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import Synchronization

/// Video layer support through AVFoundation: probing, background frame decoding with a
/// bounded frame cache (proxy-sized for interaction), and export via AVAssetWriter.
public enum VideoCodec {
    public struct Info: Sendable {
        public var naturalSize: CGSize
        public var duration: Double
        public var frameRate: Double
        public var hasAudio: Bool
        public var codec: String
    }

    /// Loads track information, failing with a clear error for unsupported codecs.
    public static func probe(url: URL) async throws -> Info {
        let asset = AVURLAsset(url: url)
        let playable: Bool
        do { playable = try await asset.load(.isPlayable) } catch { throw LumeraError.videoCodecUnsupported(detail: error.localizedDescription) }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw LumeraError.videoCodecUnsupported(detail: String(localized: "The file has no video track.")) }
        guard playable else { throw LumeraError.videoCodecUnsupported(detail: String(localized: "The video format can’t be decoded on this Mac.")) }
        let (size, transform, rate, descs) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
        let s = size.applying(transform)
        let duration = try await asset.load(.duration).seconds
        let audio = try await asset.loadTracks(withMediaType: .audio)
        var codec = "unknown"
        if let d = descs.first {
            let fcc = CMFormatDescriptionGetMediaSubType(d)
            codec = String(bytes: [UInt8((fcc >> 24) & 0xFF), UInt8((fcc >> 16) & 0xFF), UInt8((fcc >> 8) & 0xFF), UInt8(fcc & 0xFF)], encoding: .ascii) ?? "unknown"
        }
        return Info(naturalSize: CGSize(width: abs(s.width), height: abs(s.height)), duration: duration.isFinite ? duration : 0,
                    frameRate: Double(rate > 0 ? rate : 30), hasAudio: !audio.isEmpty, codec: codec)
    }

    /// Decodes one frame at an exact time (used by export and the poster frame).
    public static func frame(url: URL, time: Double, maxSize: CGSize? = nil) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        if let maxSize { gen.maximumSize = maxSize }
        let (img, _) = try await gen.image(at: CMTime(seconds: max(0, time), preferredTimescale: 600))
        return img
    }

    // MARK: Export

    public enum Codec: String, CaseIterable, Sendable, Identifiable {
        case h264, hevc, proRes422
        public var id: String { rawValue }
        public var displayName: String { switch self { case .h264: return "H.264"; case .hevc: return "HEVC (H.265)"; case .proRes422: return "Apple ProRes 422" } }
        var avCodec: AVVideoCodecType { switch self { case .h264: return .h264; case .hevc: return .hevc; case .proRes422: return .proRes422 } }
    }

    public struct ExportSettings: Sendable {
        public var codec: Codec = .h264
        public var fileType: AVFileType = .mp4
        public var frameRate: Double = 30
        public var duration: Double
        public var includeAudio: Bool = true
        public var bitrate: Int? = nil
        public init(duration: Double) { self.duration = duration }
    }

    /// Writes frames produced by `renderFrame` (CGImage at time t) to a movie file, with
    /// optional audio taken from `audioSource` (trimmed to `audioRange`).
    public static func export(to url: URL, size: CGSize, settings: ExportSettings, audioSource: (url: URL, start: Double)?,
                              progress: @Sendable (Double) -> Void, renderFrame: @Sendable (Double) async throws -> CGImage) async throws {
        let w = Int(size.width) / 2 * 2, h = Int(size.height) / 2 * 2
        guard w >= 2, h >= 2 else { throw LumeraError.invalidDimensions(width: w, height: h) }
        try? FileManager.default.removeItem(at: url)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: settings.fileType) } catch { throw LumeraError.encodeFailed(format: "Movie", detail: error.localizedDescription) }
        var videoSettings: [String: Any] = [AVVideoCodecKey: settings.codec.avCodec, AVVideoWidthKey: w, AVVideoHeightKey: h]
        if settings.codec != .proRes422 {
            videoSettings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: settings.bitrate ?? max(2_000_000, w * h * 6)]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        guard writer.canAdd(input) else { throw LumeraError.encodeFailed(format: "Movie", detail: String(localized: "The video settings are not supported.")) }
        writer.add(input)

        var audioInput: AVAssetWriterInput?
        var reader: AVAssetReader?
        var readerOutput: AVAssetReaderTrackOutput?
        if settings.includeAudio, let src = audioSource {
            let asset = AVURLAsset(url: src.url)
            if let track = try await asset.loadTracks(withMediaType: .audio).first, let r = try? AVAssetReader(asset: asset) {
                r.timeRange = CMTimeRange(start: CMTime(seconds: src.start, preferredTimescale: 600), duration: CMTime(seconds: settings.duration, preferredTimescale: 600))
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
                if r.canAdd(out) { r.add(out); reader = r; readerOutput = out }
                let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 44100, AVEncoderBitRateKey: 192_000])
                ai.expectsMediaDataInRealTime = false
                if writer.canAdd(ai) { writer.add(ai); audioInput = ai }
            }
        }
        guard writer.startWriting() else { throw LumeraError.encodeFailed(format: "Movie", detail: writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)
        reader?.startReading()

        let frames = max(1, Int((settings.duration * settings.frameRate).rounded()))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for i in 0..<frames {
            try Task.checkCancellation()
            let t = Double(i) / settings.frameRate
            let img = try await renderFrame(t)
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { throw LumeraError.encodeFailed(format: "Movie", detail: String(localized: "No pixel buffer pool.")) }
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
            guard let pb = pbOut else { throw LumeraError.encodeFailed(format: "Movie", detail: "pixel buffer") }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb),
               let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(settings.frameRate.rounded())))
            progress(Double(i + 1) / Double(frames) * (audioInput == nil ? 1 : 0.9))
        }
        input.markAsFinished()
        if let ai = audioInput, let out = readerOutput {
            while let sample = out.copyNextSampleBuffer() {
                while !ai.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                // Re-time audio relative to the trimmed start.
                if let retimed = retime(sample, offset: reader?.timeRange.start ?? .zero) { ai.append(retimed) }
            }
            ai.markAsFinished()
        }
        await writer.finishWriting()
        if writer.status != .completed { throw LumeraError.encodeFailed(format: "Movie", detail: writer.error?.localizedDescription ?? "") }
        progress(1)
    }

    static func retime(_ s: CMSampleBuffer, offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(s, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var info = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(s, entryCount: count, arrayToFill: &info, entriesNeededOut: &count)
        for i in 0..<info.count { info[i].presentationTimeStamp = info[i].presentationTimeStamp - offset; info[i].decodeTimeStamp = .invalid }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: s, sampleTimingEntryCount: count, sampleTimingArray: &info, sampleBufferOut: &out)
        return out
    }
}

/// Background-decoded video frames for interactive display. Frames are keyed by asset and
/// quantized time; missing frames are decoded asynchronously and announced with
/// `VideoFrameCache.frameReady` so the canvas can refresh.
public final class VideoFrameCache: Sendable {
    public static let shared = VideoFrameCache()
    public static let frameReady = Notification.Name("LumeraVideoFrameReady")

    private struct State { var frames: [String: CGImage] = [:]; var order: [String] = []; var pending: Set<String> = []; var failed: Set<AssetID> = [] }
    private let state = Mutex(State())
    private let maxFrames = 120

    static func key(_ id: AssetID, _ t: Double) -> String { "\(id):\(Int((t * 30).rounded()))" }

    /// Returns the cached frame nearest to `t`, scheduling a decode when missing.
    public func frame(asset id: AssetID, url: URL, time t: Double, proxySize: CGSize?) -> CGImage? {
        let k = Self.key(id, t)
        let (hit, fallback, shouldStart) = state.withLock { s -> (CGImage?, CGImage?, Bool) in
            if let f = s.frames[k] { return (f, nil, false) }
            let fb = s.order.last { $0.hasPrefix("\(id):") }.flatMap { s.frames[$0] }
            if s.pending.contains(k) || s.failed.contains(id) { return (nil, fb, false) }
            s.pending.insert(k)
            return (nil, fb, true)
        }
        if let hit { return hit }
        if shouldStart {
            Task.detached(priority: .userInitiated) { [self] in
                // Ownership: the task only writes into this cache and posts a notification.
                do {
                    let img = try await VideoCodec.frame(url: url, time: t, maxSize: proxySize)
                    self.store(k, img)
                    await MainActor.run { NotificationCenter.default.post(name: Self.frameReady, object: nil, userInfo: ["asset": id]) }
                } catch {
                    self.state.withLock { s in s.pending.remove(k); s.failed.insert(id) }
                    LumeraTrace.codec.error("Video frame decode failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        return fallback
    }

    private func store(_ k: String, _ img: CGImage) {
        state.withLock { s in
            s.pending.remove(k)
            s.frames[k] = img
            s.order.append(k)
            while s.order.count > maxFrames { let old = s.order.removeFirst(); s.frames[old] = nil }
        }
    }

    public func clearFailures() { state.withLock { $0.failed.removeAll() } }
    public func removeAll() { state.withLock { $0 = State() } }
}
