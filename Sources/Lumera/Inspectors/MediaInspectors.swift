import SwiftUI
import AppKit
import AVFoundation
import LumeraKit

/// Nondestructive RAW development controls (system RAW decoder).
struct RawInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let content: RawContent
    @State private var caps: RawCodec.Capabilities?
    var model: DocumentModel { state.model }

    var body: some View {
        let s = content.settings
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(String(localized: "RAW Development"), systemImage: "camera.aperture")
            Text("Developed nondestructively by the macOS RAW decoder. The original RAW data is kept in the document.").font(.caption2).foregroundStyle(.secondary)
            slider(String(localized: "Exposure"), \.exposure, -5...5, "EV")
            ParamSlider(title: String(localized: "Temperature"), value: Binding(get: { s.temperature ?? 5500 }, set: { v in update(live: true) { $0.temperature = v } }), range: 2000...12000, unit: "K",
                        onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Tint"), value: Binding(get: { s.tint ?? 0 }, set: { v in update(live: true) { $0.tint = v } }), range: -150...150,
                        onEditingChanged: { if !$0 { model.endCoalescing() } })
            Button("As Shot White Balance") { update(live: false) { $0.temperature = nil; $0.tint = nil } }.controlSize(.small)
            if caps?.contrast ?? true { slider(String(localized: "Contrast"), \.contrast, -1...1) }
            slider(String(localized: "Tone Boost"), \.boostAmount, 0...1)
            slider(String(localized: "Shadow Recovery"), \.shadowBoost, -1...1)
            Toggle("Highlight Recovery", isOn: Binding(get: { s.highlightRecovery }, set: { v in update(live: false) { $0.highlightRecovery = v } })).disabled(!(caps?.highlightRecovery ?? true))
            if caps?.localToneMap ?? true { slider(String(localized: "Local Tone Mapping"), \.localToneMap, -1...1) }
            if caps?.luminanceNR ?? true { slider(String(localized: "Luminance Noise Reduction"), \.luminanceNoiseReduction, -1...1) }
            if caps?.colorNR ?? true { slider(String(localized: "Color Noise Reduction"), \.colorNoiseReduction, -1...1) }
            if caps?.sharpness ?? true { slider(String(localized: "Sharpening"), \.sharpness, -1...1) }
            if caps?.detail ?? true { slider(String(localized: "Detail"), \.detail, -1...1) }
            if caps?.moire ?? true { slider(String(localized: "Moiré Reduction"), \.moireReduction, -1...1) }
            Toggle("Lens Correction", isOn: Binding(get: { s.lensCorrection }, set: { v in update(live: false) { $0.lensCorrection = v } }))
                .disabled(!(caps?.lensCorrection ?? true))
                .help(caps?.lensCorrection == false ? "The system RAW decoder has no lens profile for this camera/lens." : "Lens distortion, vignetting and chromatic aberration correction from the system lens profile")
            PanelSectionHeader(String(localized: "Camera"), systemImage: "camera")
            let m = content.metadata
            if let v = m.make { LabeledContent("Make", value: v) }
            if let v = m.model { LabeledContent("Model", value: v) }
            if let v = m.lens { LabeledContent("Lens", value: v) }
            if let v = m.iso { LabeledContent("ISO", value: "\(Int(v))") }
            if let v = m.exposureTime { LabeledContent("Shutter", value: v < 1 ? "1/\(Int((1 / v).rounded()))s" : "\(v)s") }
            if let v = m.fNumber { LabeledContent("Aperture", value: String(format: "ƒ/%.1f", v)) }
            if let v = m.focalLength { LabeledContent("Focal Length", value: "\(Int(v)) mm") }
            LabeledContent("Pixels", value: "\(Int(content.naturalSize.width)) × \(Int(content.naturalSize.height))")
            LabeledContent("Supported Cameras (this Mac)", value: "\(RawCodec.supportedCameraCount)")
        }
        .font(.callout)
        .task {
            guard let rec = model.assets[content.asset], let url = try? model.assetStore.fileURL(for: rec) else { return }
            caps = await Task.detached { RawCodec.capabilities(url: url) }.value
        }
    }

    func slider(_ title: String, _ kp: WritableKeyPath<RawSettings, Double>, _ range: ClosedRange<Double>, _ unit: String? = nil) -> some View {
        ParamSlider(title: title, value: Binding(get: { content.settings[keyPath: kp] }, set: { v in update(live: true) { $0[keyPath: kp] = v } }), range: range, unit: unit,
                    defaultValue: RawSettings()[keyPath: kp], onEditingChanged: { if !$0 { model.endCoalescing() } })
    }

    func update(live: Bool, _ f: (inout RawSettings) -> Void) {
        var c = content; f(&c.settings)
        model.perform(String(localized: "Develop RAW"), coalesce: live ? "raw:\(layerID)" : nil) { model.updateLayer(layerID) { $0.content = .raw(c) } }
    }
}

/// Video layer properties: trim, poster frame, speed, loop, audio.
struct VideoInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let content: VideoContent
    var model: DocumentModel { state.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(String(localized: "Video"), systemImage: "film")
            LabeledContent("Duration", value: timeString(content.duration))
            ParamSlider(title: String(localized: "In Point"), value: Binding(get: { content.inPoint }, set: { v in update(live: true) { $0.inPoint = min(v, $0.outPoint - 0.05) } }), range: 0...max(content.duration, 0.1), unit: "s",
                        onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Out Point"), value: Binding(get: { content.outPoint }, set: { v in update(live: true) { $0.outPoint = max(v, $0.inPoint + 0.05) } }), range: 0...max(content.duration, 0.1), unit: "s",
                        onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Poster Frame"), value: Binding(get: { content.currentTime }, set: { v in update(live: true) { $0.currentTime = v } }), range: 0...max(content.duration, 0.1), unit: "s",
                        onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Start on Timeline"), value: Binding(get: { content.timelineStart }, set: { v in update(live: true) { $0.timelineStart = v } }), range: 0...max(model.canvas.timelineDuration, content.duration), unit: "s",
                        onEditingChanged: { if !$0 { model.endCoalescing() } })
            Picker("Speed", selection: Binding(get: { content.playbackRate }, set: { v in update(live: false) { $0.playbackRate = v } })) {
                Text("0.25×").tag(0.25); Text("0.5×").tag(0.5); Text("1×").tag(1.0); Text("1.5×").tag(1.5); Text("2×").tag(2.0)
            }
            Toggle("Loop", isOn: Binding(get: { content.loops }, set: { v in update(live: false) { $0.loops = v } }))
            Toggle("Mute", isOn: Binding(get: { content.isMuted }, set: { v in update(live: false) { $0.isMuted = v } }))
            ParamSlider(title: String(localized: "Volume"), value: Binding(get: { content.volume }, set: { v in update(live: true) { $0.volume = v } }), range: 0...1, defaultValue: 1)
            if content.playbackRate != 1 { Text("Audio is exported only at 1× speed.").font(.caption).foregroundStyle(.secondary) }
            if let rec = model.assets[content.asset], rec.isLinked, model.assetStore.linkStatus(rec) == .missing {
                Label("The video file is missing.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                Button("Relink…") { AppActions.relink(state, assetID: content.asset) }.controlSize(.small)
            }
        }
        .font(.callout)
    }

    func update(live: Bool, _ f: (inout VideoContent) -> Void) {
        var c = content; f(&c)
        model.perform(String(localized: "Edit Video Layer"), coalesce: live ? "video:\(layerID)" : nil) { model.updateLayer(layerID) { $0.content = .video(c) } }
    }
}

func timeString(_ t: Double) -> String {
    guard t.isFinite else { return "0:00" }
    let m = Int(t) / 60, s = Int(t) % 60, f = Int((t - floor(t)) * 30)
    return String(format: "%d:%02d.%02d", m, s, f)
}

/// Timeline transport for documents with video layers: play/pause, scrub, loop, frame steps.
struct TimelineBar: View {
    @Bindable var state: EditorState
    @State private var timer: Timer?
    @State private var player: AVPlayer?
    var duration: Double {
        var d = state.model.canvas.timelineDuration
        for l in state.model.layers.values { if case .video(let v) = l.content { d = max(d, v.timelineStart + v.trimmedDuration) } }
        return max(d, 0.1)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { step(-1) } label: { Image(systemName: "backward.frame") }.accessibilityLabel(Text("Previous frame"))
            Button { toggle() } label: { Image(systemName: state.isPlaying ? "pause.fill" : "play.fill") }
                .keyboardShortcut(.space, modifiers: [.option]).accessibilityLabel(Text(state.isPlaying ? "Pause" : "Play")).accessibilityIdentifier("playButton")
            Button { step(1) } label: { Image(systemName: "forward.frame") }.accessibilityLabel(Text("Next frame"))
            Text(timeString(state.timelineTime)).font(.caption.monospacedDigit()).frame(width: 62)
            Slider(value: $state.timelineTime, in: 0...duration).frame(minWidth: 200)
                .accessibilityLabel(Text("Timeline position")).accessibilityIdentifier("timelineSlider")
            Text(timeString(duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .lumeraGlass(in: Capsule())
        .onDisappear { stop() }
    }

    func step(_ d: Int) { state.timelineTime = min(max(0, state.timelineTime + Double(d) / max(state.model.canvas.frameRate, 1)), duration) }

    func toggle() { state.isPlaying ? stop() : play() }

    func play() {
        state.isPlaying = true
        let fps = min(max(state.model.canvas.frameRate, 1), 30)
        let start = Date(), t0 = state.timelineTime
        startAudio(at: t0)
        timer = Timer.scheduledTimer(withTimeInterval: 1 / fps, repeats: true) { _ in
            MainActor.assumeIsolated {
                // Closing the window ends playback without this view disappearing first.
                guard state.isPlaying else { stop(); return }
                var t = t0 + Date().timeIntervalSince(start)
                if t > duration { t = t.truncatingRemainder(dividingBy: duration) }
                state.timelineTime = t
            }
        }
    }

    func stop() {
        state.isPlaying = false
        timer?.invalidate(); timer = nil
        player?.pause(); player = nil
    }

    /// Plays the audio of the top-most unmuted video layer alongside the preview.
    func startAudio(at t: Double) {
        for l in state.model.snapshot().allLayersRenderOrder.reversed() where l.isVisible {
            guard case .video(let v) = l.content, !v.isMuted, let rec = state.model.assets[v.asset], let url = try? state.model.assetStore.fileURL(for: rec),
                  let st = v.sourceTime(forTimeline: t) else { continue }
            let p = AVPlayer(url: url)
            p.volume = Float(v.volume)
            p.seek(to: CMTime(seconds: st, preferredTimescale: 600))
            p.rate = Float(v.playbackRate)
            player = p
            return
        }
    }
}
