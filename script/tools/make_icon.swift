// Generates Lumera's original app icon at all macOS sizes.
// Usage: swift script/tools/make_icon.swift <output appiconset dir>
import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let cs = CGColorSpace(name: CGColorSpace.displayP3)!

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }

func draw(size px: Int, dark: Bool) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)
    // macOS icon grid: 824 pt body centered, continuous-corner radius ~185.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    // Drop shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0, 0, 0.35))
    ctx.addPath(squircle); ctx.setFillColor(color(0.1, 0.1, 0.12)); ctx.fillPath()
    ctx.restoreGState()
    // Graphite base.
    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    let base = CGGradient(colorsSpace: cs, colors: (dark ? [color(0.13, 0.14, 0.17), color(0.04, 0.045, 0.06)] : [color(0.24, 0.255, 0.30), color(0.09, 0.095, 0.12)]) as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(base, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Aperture ring (subtle).
    ctx.setStrokeColor(color(1, 1, 1, dark ? 0.05 : 0.07)); ctx.setLineWidth(18)
    ctx.strokeEllipse(in: CGRect(x: 232, y: 232, width: 560, height: 560))
    // Folded luminous "L": vertical plane + horizontal plane meeting at a fold.
    let spectrum = CGGradient(colorsSpace: cs, colors: [color(0.18, 0.86, 0.98), color(0.40, 0.55, 1.0), color(0.62, 0.38, 0.99)] as CFArray, locations: [0, 0.5, 1])!
    // Vertical stroke of the L (y-up coordinates).
    let vert = CGMutablePath()
    vert.move(to: CGPoint(x: 330, y: 780)); vert.addLine(to: CGPoint(x: 470, y: 820)); vert.addLine(to: CGPoint(x: 470, y: 380)); vert.addLine(to: CGPoint(x: 330, y: 300)); vert.closeSubpath()
    ctx.saveGState(); ctx.addPath(vert); ctx.clip()
    ctx.drawLinearGradient(spectrum, start: CGPoint(x: 330, y: 820), end: CGPoint(x: 470, y: 300), options: [])
    ctx.restoreGState()
    // Horizontal foot, folded forward (brighter plane).
    let foot = CGMutablePath()
    foot.move(to: CGPoint(x: 330, y: 300)); foot.addLine(to: CGPoint(x: 470, y: 380)); foot.addLine(to: CGPoint(x: 720, y: 380)); foot.addLine(to: CGPoint(x: 700, y: 250)); foot.closeSubpath()
    ctx.saveGState(); ctx.addPath(foot); ctx.clip()
    ctx.drawLinearGradient(spectrum, start: CGPoint(x: 330, y: 300), end: CGPoint(x: 720, y: 380), options: [])
    ctx.setFillColor(color(1, 1, 1, 0.18)); ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    ctx.restoreGState()
    // Fold crease shadow.
    ctx.setStrokeColor(color(0.03, 0.03, 0.06, 0.55)); ctx.setLineWidth(6)
    ctx.move(to: CGPoint(x: 330, y: 300)); ctx.addLine(to: CGPoint(x: 470, y: 380)); ctx.strokePath()
    // Specular glint.
    ctx.setFillColor(color(1, 1, 1, 0.9))
    ctx.fillEllipse(in: CGRect(x: 690, y: 690, width: 44, height: 44))
    ctx.setFillColor(color(0.55, 0.85, 1, 0.35))
    ctx.fillEllipse(in: CGRect(x: 666, y: 666, width: 92, height: 92))
    // Top edge light.
    let rim = CGGradient(colorsSpace: cs, colors: [color(1, 1, 1, dark ? 0.10 : 0.16), color(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(rim, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 760), options: [])
    ctx.restoreGState()
    // Hairline border.
    ctx.addPath(squircle); ctx.setStrokeColor(color(1, 1, 1, 0.12)); ctx.setLineWidth(2); ctx.strokePath()
    return ctx.makeImage()!
}

func write(_ img: CGImage, _ name: String) {
    let d = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}

var images: [String] = []
for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for sc in scales {
        for dark in [false] { // macOS app icon sets have no dark appearance slot
            let name = "icon_\(pt)x\(pt)\(sc == 2 ? "@2x" : "")\(dark ? "_dark" : "").png"
            write(draw(size: pt * sc, dark: dark), name)
            let appearance = dark ? ", \"appearances\" : [ { \"appearance\" : \"luminosity\", \"value\" : \"dark\" } ]" : ""
            images.append("{ \"filename\" : \"\(name)\", \"idiom\" : \"mac\", \"scale\" : \"\(sc)x\", \"size\" : \"\(pt)x\(pt)\"\(appearance) }")
        }
    }
}
let json = "{\n  \"images\" : [\n    " + images.joined(separator: ",\n    ") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try! json.write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
write(draw(size: 1024, dark: false), "../../../../../Docs/icon-preview.png")
print("ok")
