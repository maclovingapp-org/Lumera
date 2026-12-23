import AppKit
import SwiftUI
import CoreImage
import LumeraKit
import Observation

/// Asynchronous, debounced layer thumbnails rendered on the background Core Image context.
@MainActor
@Observable
final class ThumbnailCache {
    private(set) var images: [LayerID: NSImage] = [:]
    @ObservationIgnored private var revisions: [LayerID: UInt64] = [:]
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var requested: Set<LayerID> = []
    let size: CGFloat

    init(size: CGFloat = 64) { self.size = size }

    func image(for id: LayerID) -> NSImage? { images[id] }

    /// Schedules thumbnails for `ids` if the document changed since they were rendered.
    func refresh(_ model: DocumentModel, ids: [LayerID]) {
        let rev = model.renderRevision
        requested.formUnion(ids)
        pending?.cancel()
        let snap = model.snapshot()
        let targets = requested.filter { revisions[$0] != rev }
        requested.removeAll()
        guard !targets.isEmpty else { return }
        // Small text/vector/placed layers are framed to their own bounds so they stay legible.
        var focus: [LayerID: CGRect] = [:]
        for id in targets {
            guard let l = model.layer(id) else { continue }
            switch l.content {
            case .text, .vector, .placed:
                let b = model.layerBounds(id).intersection(model.canvas.rect)
                if !b.isNull, b.width * b.height < model.canvas.rect.width * model.canvas.rect.height * 0.3 { focus[id] = b }
            default: break
            }
        }
        let s = size
        let frames = focus
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(model.renderRevision == rev ? 120 : 250))
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .utility) { () -> [LayerID: CGImage] in
                // Ownership: renders from the immutable snapshot and returns results.
                var out: [LayerID: CGImage] = [:]
                for id in targets {
                    if Task.isCancelled { break }
                    if let cg = ThumbnailCache.render(id, snap: snap, size: s, focus: frames[id]) { out[id] = cg }
                }
                return out
            }.value
            guard let self, !Task.isCancelled else { return }
            for (id, cg) in rendered {
                self.images[id] = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
                self.revisions[id] = rev
            }
        }
    }

    nonisolated static func render(_ id: LayerID, snap: DocumentSnapshot, size: CGFloat, focus: CGRect? = nil) -> CGImage? {
        guard let l = snap.layers[id], !l.isAdjustmentLayer else { return nil }
        let signpost = LumeraTrace.signposter.beginInterval("Thumbnail")
        defer { LumeraTrace.signposter.endInterval("Thumbnail", signpost) }
        let frame = focus.map { $0.insetBy(dx: -$0.width * 0.08 - 4, dy: -$0.height * 0.08 - 4) } ?? snap.canvas.rect
        let px = size * 2
        let scale = Double(min(px / frame.width, px / frame.height, 4))
        var img = Compositor.shared.renderLayer(id, snap: snap, RenderRequest(scale: scale, interactive: true))
        let s = CGFloat(scale)
        let rect = CGRect(x: (frame.minX * s).rounded(.down), y: (frame.minY * s).rounded(.down),
                          width: max(1, (frame.width * s).rounded(.up)), height: max(1, (frame.height * s).rounded(.up)))
        img = img.cropped(to: rect)
        // Predominantly light content (white text, stars) is invisible on the light checkerboard,
        // so it gets a dark backdrop instead.
        if isMostlyLight(img, rect: rect) {
            img = img.composited(over: CIImage(color: CIColor(red: 0.22, green: 0.22, blue: 0.25)).cropped(to: rect))
        }
        return RasterRender.cgImage(from: img, rect: rect, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
    }

    /// True when the visible pixels are light on average (unpremultiplied luminance above 0.8).
    nonisolated static func isMostlyLight(_ img: CIImage, rect: CGRect, threshold: Float = 0.8) -> Bool {
        let avg = img.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        var px = [Float](repeating: 0, count: 4)
        RenderDevice.shared.backgroundContext.render(avg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        guard px[3] > 0.001 else { return false }
        let lum = (0.2126 * px[0] + 0.7152 * px[1] + 0.0722 * px[2]) / px[3]
        return lum > threshold
    }

    /// Renders a document thumbnail (for Quick Look / welcome).
    nonisolated static func documentThumbnail(_ snap: DocumentSnapshot, maxSide: CGFloat) -> CGImage? {
        let w = CGFloat(snap.canvas.width), h = CGFloat(snap.canvas.height)
        let scale = Double(min(maxSide / w, maxSide / h, 1))
        let rect = CGRect(x: 0, y: 0, width: max(1, (w * CGFloat(scale)).rounded()), height: max(1, (h * CGFloat(scale)).rounded()))
        let img = Compositor.shared.render(snap, RenderRequest(scale: scale)).cropped(to: rect)
        return RasterRender.cgImage(from: img, rect: rect, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
    }
}

/// Thumbnail view with checkerboard and accessibility label.
struct LayerThumbnail: View {
    let image: NSImage?
    let symbol: String
    let label: String
    var body: some View {
        ZStack {
            CheckerboardView()
            if let image { Image(nsImage: image).resizable().interpolation(.medium).aspectRatio(contentMode: .fit) }
            else { Image(systemName: symbol).foregroundStyle(.secondary).font(.system(size: 13)) }
        }
        .frame(width: LM.Size.thumbnail, height: LM.Size.thumbnail)
        .clipShape(RoundedRectangle(cornerRadius: LM.Radius.thumb))
        .overlay(RoundedRectangle(cornerRadius: LM.Radius.thumb).stroke(Color.primary.opacity(0.18)))
        .accessibilityLabel(Text(label))
    }
}
