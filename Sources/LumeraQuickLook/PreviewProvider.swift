import Foundation
import QuickLookUI
import ImageIO
import UniformTypeIdentifiers
import LumeraKit

/// Data-based Quick Look preview for `.lumera` packages: uses the stored preview image,
/// or renders the composite when a document has none.
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let image = DocumentPackage.displayImage(at: url, maxSide: 2048, preferPreview: true)
        guard let cg = image else { throw CocoaError(.fileReadCorruptFile) }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        let bytes = data as Data
        return QLPreviewReply(dataOfContentType: .png, contentSize: CGSize(width: cg.width, height: cg.height)) { _ in bytes }
    }
}
