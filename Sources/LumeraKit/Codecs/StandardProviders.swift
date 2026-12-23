import Foundation
import CoreImage
import CoreGraphics

extension Compositor.Providers {
    /// Default content providers backed by Lumera's codecs.
    public static let standard = Compositor.Providers(
        raw: { content, record, store, draft in
            guard let url = try? store.fileURL(for: record) else { return nil }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            return RawCodec.develop(url: url, assetID: content.asset, settings: content.settings, draftScale: draft)
        },
        videoFrame: { content, record, store, time in
            guard let url = try? store.fileURL(for: record) else { return nil }
            let proxy = CGSize(width: min(content.naturalSize.width, 1920), height: min(content.naturalSize.height, 1920))
            return VideoFrameCache.shared.frame(asset: content.asset, url: url, time: time, proxySize: proxy)
        },
        svgDraw: { data, ctx, size in
            guard let doc = try? SVGCodec.parse(data) else { return false }
            doc.draw(in: ctx, targetSize: size)
            return true
        })
}
