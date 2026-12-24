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
        let gen = exactGenerator(url: url)
        if let maxSize { gen.maximumSize = maxSize }
        let (img, _) = try await gen.image(at: CMTime(seconds: max(0, time), preferredTimescale: 90_000))
        return img
    }

    static func exactGenerator(url: URL) -> AVAssetImageGenerator {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return gen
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

    /// The part of a sound track that goes into an exported movie.
    public struct AudioSource: Sendable {
        public var url: URL
        /// Where to start in the source (seconds).
        public var start: Double
        /// Where that point falls on the document's timeline (seconds).
        public var timelineStart: Double
        /// How much of the source to use; nil uses everything up to the end of the movie.
        public var duration: Double?
        public var volume: Double
        public init(url: URL, start: Double, timelineStart: Double = 0, duration: Double? = nil, volume: Double = 1) {
            self.url = url; self.start = start; self.timelineStart = timelineStart; self.duration = duration; self.volume = volume
        }
    }

    /// Writes frames produced by `renderFrame` (CGImage at time t) to a movie file, with
    /// optional audio taken from `audioSource` (trimmed and placed on the timeline).
    public static func export(to url: URL, size: CGSize, settings: ExportSettings, audioSource: AudioSource?,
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
        var readerOutput: AVAssetReaderOutput?
        var audioShift = CMTime.zero
        if settings.includeAudio, let src = audioSource {
            let asset = AVURLAsset(url: src.url)
            if let track = try await asset.loadTracks(withMediaType: .audio).first, let r = try? AVAssetReader(asset: asset) {
                // A clip that starts before the timeline does loses that part.
                let skip = max(0, -src.timelineStart), begin = max(0, src.timelineStart)
                let length = min(settings.duration - begin, (src.duration ?? .greatestFiniteMagnitude) - skip)
                let from = CMTime(seconds: src.start + skip, preferredTimescale: 44100)
                audioShift = CMTime(seconds: begin, preferredTimescale: 44100) - from
                let out = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
                if src.volume != 1 {
                    let params = AVMutableAudioMixInputParameters(track: track), mix = AVMutableAudioMix()
                    params.setVolume(Float(min(max(src.volume, 0), 1)), at: .zero)
                    mix.inputParameters = [params]; out.audioMix = mix
                }
                if length > 0, r.canAdd(out) {
                    r.timeRange = CMTimeRange(start: from, duration: CMTime(seconds: length, preferredTimescale: 44100))
                    r.add(out); reader = r; readerOutput = out
                }
                let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 44100, AVEncoderBitRateKey: 192_000])
                ai.expectsMediaDataInRealTime = false
                if readerOutput != nil, writer.canAdd(ai) { writer.add(ai); audioInput = ai }
            }
        }
        guard writer.startWriting() else { throw LumeraError.encodeFailed(format: "Movie", detail: writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)
        reader?.startReading()
        do {
            try await writeSamples()
            await writer.finishWriting()
            if writer.status != .completed { throw failure() }
        } catch {
            reader?.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
        progress(1)

        func failure() -> any Error { writer.error ?? LumeraError.encodeFailed(format: "Movie", detail: "") }

        func writeSamples() async throws {
            var nextAudio: CMSampleBuffer?
            /// Hands over sound for as long as the writer takes it. The writer interleaves the tracks
            /// and stops taking pictures when the sound lags behind, so both must advance together.
            func feedAudio() {
                guard let ai = audioInput, let out = readerOutput else { return }
                while ai.isReadyForMoreMediaData {
                    guard let s = nextAudio ?? out.copyNextSampleBuffer().flatMap({ retime($0, by: audioShift) }) else {
                        ai.markAsFinished(); audioInput = nil
                        return
                    }
                    nextAudio = nil
                    if !ai.append(s) { return }
                }
            }
            func waitUntilReady(_ i: AVAssetWriterInput) async throws {
                while !i.isReadyForMoreMediaData {
                    // A writer that failed (a full disk, for example) never becomes ready again.
                    guard writer.status == .writing else { throw failure() }
                    feedAudio()
                    try await Task.sleep(for: .milliseconds(2))
                }
            }
            let frames = max(1, Int((settings.duration * settings.frameRate).rounded()))
            // Exact for rates such as 23.976 and 29.97, which a whole-number timescale would drift from.
            let timescale = CMTimeScale((settings.frameRate * 1000).rounded())
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            for i in 0..<frames {
                try Task.checkCancellation()
                let img = try await renderFrame(Double(i) / settings.frameRate)
                try await waitUntilReady(input)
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
                guard adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i) * 1000, timescale: timescale)) else { throw failure() }
                feedAudio()
                progress(Double(i + 1) / Double(frames) * (readerOutput == nil ? 1 : 0.95))
            }
            input.markAsFinished()
            while let ai = audioInput {
                try Task.checkCancellation()
                guard writer.status == .writing else { throw failure() }
                feedAudio()
                if audioInput != nil, !ai.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            }
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames) * 1000, timescale: timescale))
        }
    }

    static func retime(_ s: CMSampleBuffer, by shift: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(s, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var info = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(s, entryCount: count, arrayToFill: &info, entriesNeededOut: &count)
        for i in 0..<info.count { info[i].presentationTimeStamp = info[i].presentationTimeStamp + shift; info[i].decodeTimeStamp = .invalid }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: s, sampleTimingEntryCount: count, sampleTimingArray: &info, sampleBufferOut: &out)
        return out
    }
}

/// Exact frames for export. Keeps one image generator per file, so consecutive frames don't
/// reopen the movie each time.
final class VideoFrameSource: Sendable {
    private struct Generator: @unchecked Sendable { let value: AVAssetImageGenerator } // configured once, then only asked for images
    private let generators = Mutex<[URL: Generator]>([:])

    func frame(url: URL, time: Double) async throws -> CGImage {
        let gen = generators.withLock { g -> Generator in
            if let x = g[url] { return x }
            let x = Generator(value: VideoCodec.exactGenerator(url: url))
            g[url] = x
            return x
        }
        return try await gen.value.image(at: CMTime(seconds: max(0, time), preferredTimescale: 90_000)).image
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
    /// Drops the frames of a closed document's videos.
    func remove(_ id: AssetID) {
        state.withLock { s in
            s.order.removeAll { $0.hasPrefix("\(id):") }
            for k in s.frames.keys where k.hasPrefix("\(id):") { s.frames[k] = nil }
            s.failed.remove(id)
        }
    }
    public func removeAll() { state.withLock { $0 = State() } }
}
