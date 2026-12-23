import Foundation
import Vision
import CoreImage
import CoreGraphics
import CoreVideo
import Metal
import MetalFX

/// On-device image analysis using Apple's Vision framework. Nothing leaves the Mac.
public enum VisionServices {
    /// Maximum side used for analysis; masks are upsampled and edge-refined afterwards.
    static let analysisSide = 2048

    static func downscaled(_ img: CGImage) -> CGImage {
        let side = max(img.width, img.height)
        guard side > analysisSide else { return img }
        let s = CGFloat(analysisSide) / CGFloat(side)
        let w = Int(CGFloat(img.width) * s), h = Int(CGFloat(img.height) * s)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
    }

    /// Foreground (subject) mask as a canvas-sized gray8 raster, refined to image edges.
    @concurrent
    public static func subjectMask(for image: CGImage, refineWith guide: PixelBuffer?) async throws -> RasterImage {
        try Task.checkCancellation()
        let signpost = LumeraTrace.signposter.beginInterval("SubjectMask")
        defer { LumeraTrace.signposter.endInterval("SubjectMask", signpost) }
        let small = downscaled(image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: small, options: [:])
        do { try handler.perform([request]) } catch {
            throw LumeraError.featureUnavailable(feature: String(localized: "Subject detection"), reason: error.localizedDescription)
        }
        guard let obs = request.results?.first, !obs.allInstances.isEmpty else {
            throw LumeraError.nothingToOperateOn(detail: String(localized: "No distinct subject was found in this image."))
        }
        try Task.checkCancellation()
        let pb = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
        var mask = try maskRaster(from: pb, width: image.width, height: image.height)
        if let guide {
            mask = SelectionEngine.refine(mask, guide: guide, radius: max(4, image.width / 300), epsilon: 2e-3)
        }
        return mask
    }

    /// Converts a Vision float/byte mask to a gray8 raster at the target size.
    static func maskRaster(from pb: CVPixelBuffer, width: Int, height: Int) throws -> RasterImage {
        let ci = CIImage(cvPixelBuffer: pb)
        let sx = CGFloat(width) / ci.extent.width, sy = CGFloat(height) / ci.extent.height
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        // CIImage from a pixel buffer is y-up with row 0 at top in memory; render directly.
        let buf = PixelBuffer.render(scaled, rect: CGRect(x: 0, y: 0, width: width, height: height), layout: .gray8, colorSpace: nil)
        var r = RasterImage(buffer: buf)
        r.compact()
        return r
    }

    /// Salient region (attention-based) in canvas coordinates.
    @concurrent
    public static func salientRect(for image: CGImage) async throws -> CGRect? {
        let small = downscaled(image)
        let req = VNGenerateAttentionBasedSaliencyImageRequest()
        try VNImageRequestHandler(cgImage: small, options: [:]).perform([req])
        guard let obs = req.results?.first, let objects = obs.salientObjects, !objects.isEmpty else { return nil }
        let box = objects.map(\.boundingBox).reduce(CGRect.null) { $0.union($1) }
        // Vision boxes are normalized with a bottom-left origin.
        return CGRect(x: box.minX * CGFloat(image.width), y: (1 - box.maxY) * CGFloat(image.height), width: box.width * CGFloat(image.width), height: box.height * CGFloat(image.height))
    }

    /// Suggested crop that keeps the salient region on rule-of-thirds lines at an aspect ratio.
    public static func suggestCrop(canvas: CGSize, salient: CGRect?, aspect: Double?) -> CGRect {
        let ar = CGFloat(aspect ?? Double(canvas.width / canvas.height))
        var w = canvas.width, h = w / ar
        if h > canvas.height { h = canvas.height; w = h * ar }
        // Shrink up to 15% for tighter framing around the subject.
        if let s = salient, s.width > 0 {
            let fit = max(s.width / w, s.height / h) * 1.35
            let k = min(1, max(0.85, fit))
            w *= k; h *= k
        }
        let focus = salient.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        // Place focus on the nearest third.
        let tx = focus.x < canvas.width / 2 ? w / 3 : 2 * w / 3
        let ty = focus.y < canvas.height / 2 ? h / 3 : 2 * h / 3
        var x = focus.x - tx, y = focus.y - ty
        x = min(max(0, x), canvas.width - w); y = min(max(0, y), canvas.height - h)
        return CGRect(x: x, y: y, width: w, height: h).integral
    }

    /// Horizon angle in degrees (positive = counter-clockwise tilt), or nil if none detected.
    @concurrent
    public static func horizonAngle(for image: CGImage) async throws -> Double? {
        let req = VNDetectHorizonRequest()
        try VNImageRequestHandler(cgImage: downscaled(image), options: [:]).perform([req])
        guard let obs = req.results?.first else { return nil }
        return Double(obs.angle) * 180 / .pi
    }

    /// Face rectangles (canvas coordinates) for red-eye and portrait features.
    @concurrent
    public static func faces(in image: CGImage) async throws -> [CGRect] {
        let req = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cgImage: downscaled(image), options: [:]).perform([req])
        return (req.results ?? []).map { f in
            let b = f.boundingBox
            return CGRect(x: b.minX * CGFloat(image.width), y: (1 - b.maxY) * CGFloat(image.height), width: b.width * CGFloat(image.width), height: b.height * CGFloat(image.height))
        }
    }
}

/// High-quality upscaling. Uses the MetalFX spatial scaler when the GPU supports it, with a
/// Lanczos + detail-recovery fallback. (MetalFX is a Metal-based upscaler, not a generative model.)
public enum Upscaler {
    public static var isMetalFXAvailable: Bool {
        guard let d = RenderDevice.shared.device else { return false }
        return MTLFXSpatialScalerDescriptor.supportsDevice(d)
    }

    public static func upscale(_ image: CGImage, factor: Double) throws -> CGImage {
        let signpost = LumeraTrace.signposter.beginInterval("Upscale")
        defer { LumeraTrace.signposter.endInterval("Upscale", signpost) }
        let ow = Int(Double(image.width) * factor), oh = Int(Double(image.height) * factor)
        guard ow <= RenderDevice.shared.maxTextureDimension, oh <= RenderDevice.shared.maxTextureDimension else {
            throw LumeraError.dimensionsTooLarge(width: ow, height: oh, limit: RenderDevice.shared.maxTextureDimension)
        }
        if let out = try? metalFX(image, width: ow, height: oh) { return out }
        return try fallback(image, factor: factor)
    }

    static func metalFX(_ image: CGImage, width ow: Int, height oh: Int) throws -> CGImage {
        guard let device = RenderDevice.shared.device, let queue = RenderDevice.shared.backgroundQueue, MTLFXSpatialScalerDescriptor.supportsDevice(device) else {
            throw LumeraError.featureUnavailable(feature: "MetalFX", reason: String(localized: "This GPU doesn’t support the MetalFX spatial scaler."))
        }
        let desc = MTLFXSpatialScalerDescriptor()
        desc.inputWidth = image.width; desc.inputHeight = image.height
        desc.outputWidth = ow; desc.outputHeight = oh
        desc.colorTextureFormat = .rgba16Float; desc.outputTextureFormat = .rgba16Float
        desc.colorProcessingMode = .perceptual
        guard let scaler = desc.makeSpatialScaler(device: device) else { throw LumeraError.renderFailed(detail: "MetalFX") }
        let inDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
        inDesc.usage = [scaler.colorTextureUsage, .shaderWrite, .shaderRead]; inDesc.storageMode = .private
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: ow, height: oh, mipmapped: false)
        outDesc.usage = [scaler.outputTextureUsage, .shaderRead]; outDesc.storageMode = .private
        guard let inTex = device.makeTexture(descriptor: inDesc), let outTex = device.makeTexture(descriptor: outDesc), let cb = queue.makeCommandBuffer() else {
            throw LumeraError.renderFailed(detail: "MetalFX textures")
        }
        let ctx = RenderDevice.shared.backgroundContext
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        // Upload via Core Image (handles color conversion), flip for texture origin.
        let src = CIImage(cgImage: image)
        ctx.render(src, to: inTex, commandBuffer: cb, bounds: src.extent, colorSpace: cs)
        scaler.inputContentWidth = image.width; scaler.inputContentHeight = image.height
        scaler.colorTexture = inTex; scaler.outputTexture = outTex
        scaler.encode(commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed, let outImg = CIImage(mtlTexture: outTex, options: [.colorSpace: cs]) else { throw LumeraError.renderFailed(detail: "MetalFX encode") }
        // Light detail recovery after spatial upscaling.
        let sharpened = outImg.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": 0.25, "inputRadius": 1.2])
        guard let cg = ctx.createCGImage(sharpened, from: CGRect(x: 0, y: 0, width: ow, height: oh), format: .RGBA8, colorSpace: cs) else { throw LumeraError.renderFailed(detail: "readback") }
        return cg
    }

    static func fallback(_ image: CGImage, factor: Double) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        let up = ci.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": factor, "inputAspectRatio": 1])
            .applyingFilter("CIUnsharpMask", parameters: ["inputRadius": 1.5 * factor, "inputIntensity": 0.5])
        let rect = CGRect(x: 0, y: 0, width: Double(image.width) * factor, height: Double(image.height) * factor).integral
        guard let cg = RenderDevice.shared.backgroundContext.createCGImage(up, from: rect) else { throw LumeraError.renderFailed(detail: "upscale") }
        return cg
    }
}
