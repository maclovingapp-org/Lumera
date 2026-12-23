import Foundation
import QuickLookThumbnailing
import CoreGraphics
import LumeraKit

/// Finder/Quick Look thumbnails for `.lumera` packages: the stored thumbnail image, or the
/// rendered composite for packages saved without one.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void) {
        guard let cg = DocumentPackage.displayImage(at: request.fileURL, maxSide: Double(max(request.maximumSize.width, request.maximumSize.height) * request.scale)) else { handler(nil, CocoaError(.fileReadCorruptFile)); return }
        let max = request.maximumSize
        let scale = min(max.width / CGFloat(cg.width), max.height / CGFloat(cg.height))
        let size = CGSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
        handler(QLThumbnailReply(contextSize: size, currentContextDrawing: {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(origin: .zero, size: size))
            return true
        }), nil)
    }
}

import AppKit
