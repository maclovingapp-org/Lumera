import Foundation
import CoreGraphics
import CoreText
import ImageIO

/// PDF import (as resolution-independent placed layers) and vector PDF export.
/// Adobe Illustrator files are accepted only when they carry a PDF-compatible stream
/// (checked by signature); EPS files are imported only through their embedded TIFF preview,
/// because macOS no longer includes a PostScript interpreter.
public enum PDFCodec {
    public struct PageInfo: Sendable { public var index: Int; public var size: CGSize }

    public static func pages(_ data: Data) throws -> [PageInfo] {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else {
            throw LumeraError.malformedInput(format: "PDF", detail: String(localized: "the document could not be parsed"))
        }
        if doc.isEncrypted && !doc.isUnlocked { throw LumeraError.featureUnavailable(feature: "PDF", reason: String(localized: "The PDF is password-protected.")) }
        guard doc.numberOfPages > 0 else { throw LumeraError.malformedInput(format: "PDF", detail: String(localized: "no pages")) }
        return (1...min(doc.numberOfPages, 2000)).compactMap { i in
            guard let page = doc.page(at: i) else { return nil }
            var box = page.getBoxRect(.cropBox)
            if page.rotationAngle % 180 != 0 { box = CGRect(x: 0, y: 0, width: box.height, height: box.width) }
            // Page boxes can hold any number; keep sizes a canvas can use.
            func side(_ v: CGFloat) -> CGFloat { v.isFinite ? min(max(ceil(v), 1), 200_000) : 1 }
            return PageInfo(index: i - 1, size: CGSize(width: side(box.width), height: side(box.height)))
        }
    }

    /// True when an .ai file contains a PDF-compatible stream.
    public static func isPDFCompatible(_ data: Data) -> Bool {
        let head = data.prefix(1024)
        return head.range(of: Data("%PDF".utf8)) != nil
    }

    /// Extracts the TIFF preview embedded in a DOS-binary EPS (C5 D0 D3 C6 header).
    public static func epsPreview(_ data: Data) -> CGImage? {
        guard data.count > 30, Array(data.prefix(4)) == [0xC5, 0xD0, 0xD3, 0xC6] else { return nil }
        var p = 20
        let tiffOffset = Int(data.readLE(UInt32.self, at: &p))
        let tiffLength = Int(data.readLE(UInt32.self, at: &p))
        guard tiffOffset > 0, tiffLength > 0, tiffOffset + tiffLength <= data.count else { return nil }
        let tiff = data.subdata(in: (data.startIndex + tiffOffset)..<(data.startIndex + tiffOffset + tiffLength))
        return try? ImageCodec.decode(data: tiff).image
    }

    // MARK: Export

    public struct ExportOptions: Sendable {
        public var onePagePerArtboard = true
        public var textAsOutlines = false
        public init() {}
    }

    static func cgBlend(_ m: BlendMode) -> CGBlendMode? {
        switch m {
        case .normal, .passThrough: return .normal
        case .multiply: return .multiply
        case .screen: return .screen
        case .overlay: return .overlay
        case .darken: return .darken
        case .lighten: return .lighten
        case .colorDodge: return .colorDodge
        case .colorBurn: return .colorBurn
        case .softLight: return .softLight
        case .hardLight: return .hardLight
        case .difference: return .difference
        case .exclusion: return .exclusion
        case .hue: return .hue
        case .saturation: return .saturation
        case .color: return .color
        case .luminosity: return .luminosity
        default: return nil
        }
    }

    /// Writes a PDF. Vector shapes and text remain vector; other layers (and any layer with
    /// effects, masks or unsupported blend modes) are embedded as images rendered by Lumera.
    public static func write(_ snap: DocumentSnapshot, options: ExportOptions = ExportOptions(),
                             rasterize: (LayerID) -> (CGImage, CGRect)?, rasterizeAll: (CGRect) -> CGImage?) -> (Data, [String]) {
        var warnings = Set<String>()
        let data = NSMutableData()
        let canvasRect = CGRect(x: 0, y: 0, width: snap.canvas.width, height: snap.canvas.height)
        var pages: [(CGRect, [LayerID])] = []
        let artboards = snap.rootLayers.compactMap { id -> (CGRect, LayerID)? in
            guard let l = snap.layers[id], case .artboard(let ab) = l.content, l.isVisible else { return nil }
            return (ab.frame, id)
        }
        if options.onePagePerArtboard && !artboards.isEmpty {
            pages = artboards.map { ($0.0, [$0.1]) }
        } else {
            pages = [(canvasRect, snap.rootLayers)]
        }
        var mediaBox = pages.first?.0 ?? canvasRect
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, [kCGPDFContextCreator: "Lumera"] as CFDictionary) else { return (Data(), []) }
        func drawNode(_ id: LayerID, parentT: CGAffineTransform) {
            guard let l = snap.layers[id], l.isVisible else { return }
            let t = l.transform.concatenating(parentT)
            let blend = cgBlend(l.blendMode)
            let simple = l.effects.isEmpty && l.mask == nil && l.adjustments.isEmpty && blend != nil && l.cornerPin == nil && l.warp == nil && (l.liquify?.isIdentity ?? true)
            ctx.saveGState()
            ctx.setAlpha(CGFloat(l.opacity))
            if let blend { ctx.setBlendMode(blend) }
            switch l.content {
            case .group, .artboard:
                if case .artboard(let ab) = l.content, let bg = ab.background {
                    ctx.setFillColor(bg.cgColor); ctx.fill(ab.frame.applying(parentT))
                }
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                for c in l.children { drawNode(c, parentT: t) }
                ctx.endTransparencyLayer()
            case .vector(let v) where simple:
                ctx.concatenate(t)
                VectorRenderer.draw(v, in: ctx) { aid in snap.assets[aid].flatMap { AssetImageCache.shared.image(for: $0, store: snap.assetStore) } }
            case .text(let tx) where simple:
                ctx.concatenate(t)
                if options.textAsOutlines {
                    ctx.setFillColor((tx.runs.first?.attributes.color ?? .black).cgColor)
                    ctx.addPath(TextEngine.outlinePath(tx)); ctx.fillPath()
                } else {
                    TextEngine.draw(tx, in: ctx)
                }
            case .adjustment:
                warnings.insert(String(localized: "Adjustment layers are applied only in the flattened preview; they are omitted from vector PDF output."))
            case .fill(.solid(let c)) where simple:
                ctx.setFillColor(c.cgColor); ctx.fill(canvasRect)
            default:
                if let (img, rect) = rasterize(id) {
                    ctx.setAlpha(1)
                    VectorRenderer.drawImageUpright(img, in: rect, ctx: ctx)
                }
                if !simple && (l.content.isVector || l.content.isText) {
                    warnings.insert(String(localized: "Layers with effects, masks or special blend modes were embedded as images."))
                }
            }
            ctx.restoreGState()
        }
        for (box, ids) in pages {
            var b = CGRect(origin: .zero, size: box.size)
            ctx.beginPage(mediaBox: &b)
            // PDF is y-up; flip to Lumera's y-down canvas space and move the page origin.
            ctx.translateBy(x: 0, y: box.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            if options.onePagePerArtboard && !artboards.isEmpty, let id = ids.first, let l = snap.layers[id] {
                // Draw just this artboard's contents.
                if case .artboard(let ab) = l.content, let bg = ab.background { ctx.setFillColor(bg.cgColor); ctx.fill(ab.frame) }
                for c in l.children { drawNode(c, parentT: l.transform) }
            } else {
                for id in ids { drawNode(id, parentT: .identity) }
            }
            ctx.endPage()
        }
        ctx.closePDF()
        return (data as Data, warnings.sorted())
    }
}

extension LayerContent {
    var isVector: Bool { if case .vector = self { return true }; return false }
    var isText: Bool { if case .text = self { return true }; return false }
}
