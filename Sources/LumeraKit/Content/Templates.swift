import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Original templates and mockups built procedurally from Lumera's own shapes, gradients
/// and type. Mockups contain replaceable placed "slots" (Layer ▸ Replace Contents).
public struct DocumentTemplate: Identifiable, Sendable {
    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case photo, poster, social, print, presentation, device, product, apparel, learning
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .photo: return String(localized: "Photo Layouts")
            case .poster: return String(localized: "Posters")
            case .social: return String(localized: "Social")
            case .print: return String(localized: "Print")
            case .presentation: return String(localized: "Title Cards")
            case .device: return String(localized: "Icons & Devices")
            case .product: return String(localized: "Product Mockups")
            case .apparel: return String(localized: "Apparel Mockups")
            case .learning: return String(localized: "Learning Examples")
            }
        }
    }
    public let id: String
    public let name: String
    public let category: Category
    public let size: CGSize
    public let summary: String
    let build: @MainActor @Sendable (DocumentModel) -> Void

    @MainActor
    public func makeDocument() -> DocumentModel {
        let m = DocumentModel(canvas: CanvasSpec(width: Int(size.width), height: Int(size.height), resolution: category == .print ? 300 : 144, colorProfile: .displayP3))
        m.perform("Template") { build(m) }
        m.clearHistory()
        m.select(Set(m.rootLayers.suffix(1)))
        return m
    }
}

@MainActor
enum T {
    static func fill(_ m: DocumentModel, _ name: String, _ g: GradientSpec) { m.addLayer(Layer(name: name, content: .fill(.gradient(g)))) }
    static func solid(_ m: DocumentModel, _ name: String, _ c: LColor) { m.addLayer(Layer(name: name, content: .fill(.solid(c)))) }

    @discardableResult
    static func shape(_ m: DocumentModel, _ name: String, _ kind: ShapeKind, _ r: CGRect, _ paint: Paint?, stroke: StrokeStyle? = nil, effects: [EffectInstance] = [], opacity: Double = 1, blend: BlendMode = .normal) -> LayerID {
        var l = Layer(name: name, content: .vector(VectorContent(shape: kind, frame: r, fills: paint.map { [FillStyle(paint: $0)] } ?? [], strokes: stroke.map { [$0] } ?? [])))
        l.effects = effects; l.opacity = opacity; l.blendMode = blend
        return m.addLayer(l)
    }

    @discardableResult
    static func path(_ m: DocumentModel, _ name: String, _ p: CGPath, _ paint: Paint, effects: [EffectInstance] = [], blend: BlendMode = .normal, opacity: Double = 1) -> LayerID {
        let vp = VectorPath(cgPath: p)
        var l = Layer(name: name, content: .vector(VectorContent(shape: .path, frame: vp.bounds, customPath: vp, fills: [FillStyle(paint: paint)])))
        l.effects = effects; l.blendMode = blend; l.opacity = opacity
        return m.addLayer(l)
    }

    @discardableResult
    static func text(_ m: DocumentModel, _ s: String, _ o: CGPoint, size: Double, font: String = "HelveticaNeue-Bold", family: String = "Helvetica Neue", color: LColor = .white, tracking: Double = 0, align: TextAlignment = .left, box: CGFloat? = nil, effects: [EffectInstance] = []) -> LayerID {
        var para = ParagraphAttributes(); para.alignment = align
        let mode: TextLayoutMode = box.map { .box(frame: CGRect(x: o.x, y: o.y, width: $0, height: CGFloat(size) * 4)) } ?? .point(origin: o)
        var l = Layer(name: String(s.prefix(28)), content: .text(TextContent(runs: [TextRun(s, TextAttributes(fontName: font, fontFamily: family, size: size, color: color, tracking: tracking))], paragraph: para, mode: mode)))
        l.effects = effects
        return m.addLayer(l)
    }

    /// A replaceable image slot, pre-filled with a generated placeholder image.
    @discardableResult
    static func slot(_ m: DocumentModel, _ name: String, _ r: CGRect, seed: Int, pin: CornerPin? = nil, warp: ((inout WarpMesh) -> Void)? = nil, blend: BlendMode = .normal, opacity: Double = 1, mask: VectorPath? = nil) -> LayerID {
        let size = CGSize(width: max(64, r.width.rounded()), height: max(64, r.height.rounded()))
        let data = Placeholder.png(size: size, seed: seed)
        let aid = UUID()
        m.assetStore.set(.data(data), for: aid)
        m.setAsset(AssetRecord(id: aid, displayName: "\(name).png", typeIdentifier: UTType.png.identifier, storage: .embedded(filename: "\(name).png"), byteCount: Int64(data.count)), id: aid)
        var l = Layer(name: name, content: .placed(PlacedContent(asset: aid, kind: .image, naturalSize: size, slotName: name)))
        l.transform = CGAffineTransform(translationX: r.minX, y: r.minY)
        if let pin { l.cornerPin = pin }
        if let warp { var mesh = WarpMesh(rect: CGRect(origin: .zero, size: size), columns: 4, rows: 4); warp(&mesh); l.warp = mesh }
        l.blendMode = blend; l.opacity = opacity
        if let mask { var mk = LayerMask(); mk.vector = mask.applying(CGAffineTransform(translationX: -r.minX, y: -r.minY)); l.mask = mk }
        return m.addLayer(l)
    }

    static func fx(_ id: String, _ f: (inout ParamSet) -> Void = { _ in }) -> EffectInstance {
        var e = EffectRegistry.makeInstance(id) ?? EffectInstance(effectID: id)
        f(&e.params); return e
    }

    static func g(_ a: String, _ b: String, type: GradientType = .linear, start: CGPoint = CGPoint(x: 0, y: 0), end: CGPoint = CGPoint(x: 1, y: 1)) -> GradientSpec {
        GradientSpec(type: type, stops: [GradientStop(location: 0, color: LColor(hex: a) ?? .black), GradientStop(location: 1, color: LColor(hex: b) ?? .white)], start: start, end: end)
    }

    static func c(_ hex: String) -> LColor { LColor(hex: hex) ?? .black }
}

/// Procedural placeholder images (soft gradients with geometric light) for template slots.
public enum Placeholder {
    public static func png(size: CGSize, seed: Int) -> Data {
        let w = Int(size.width), h = Int(size.height)
        var buf = PixelBuffer(width: w, height: h, layout: .rgba8)
        let palettes: [[String]] = [["#2ED6F5", "#6A8CFF", "#8C5CFA"], ["#F9B384", "#E2586F", "#5B2A86"], ["#8FD9C4", "#16A3A1", "#0B3A4A"], ["#FFE3CC", "#C99466", "#3B2A20"]]
        let pal = palettes[abs(seed) % palettes.count].compactMap(LColor.init(hex:))
        buf.draw(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) { ctx in
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: pal.map(\.cgColor) as CFArray, locations: [0, 0.55, 1])
            if let g { ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: []) }
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.18))
            ctx.fillEllipse(in: CGRect(x: Double(w) * 0.55, y: Double(h) * 0.12, width: Double(w) * 0.35, height: Double(w) * 0.35))
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.12))
            let mtn = CGMutablePath()
            mtn.move(to: CGPoint(x: 0, y: Double(h)))
            mtn.addLine(to: CGPoint(x: Double(w) * 0.3, y: Double(h) * 0.55))
            mtn.addLine(to: CGPoint(x: Double(w) * 0.5, y: Double(h) * 0.72))
            mtn.addLine(to: CGPoint(x: Double(w) * 0.75, y: Double(h) * 0.45))
            mtn.addLine(to: CGPoint(x: Double(w), y: Double(h) * 0.7))
            mtn.addLine(to: CGPoint(x: Double(w), y: Double(h)))
            ctx.addPath(mtn); ctx.fillPath()
        }
        guard let cg = buf.makeCGImage(colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()) else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}

public enum TemplateLibrary {
    public static let all: [DocumentTemplate] = [
        DocumentTemplate(id: "photo.triptych", name: String(localized: "Triptych"), category: .photo, size: CGSize(width: 3000, height: 1200), summary: String(localized: "Three framed photos on a warm paper background.")) { m in
            T.solid(m, "Paper", T.c("#F4EFE7"))
            for i in 0..<3 {
                let r = CGRect(x: 150 + CGFloat(i) * 920, y: 180, width: 780, height: 840)
                T.shape(m, "Frame \(i + 1)", .rectangle(cornerRadius: 0), r.insetBy(dx: -20, dy: -20), .color(.white), effects: [T.fx("dropShadow") { $0.set("blur", 40); $0.set("distance", 14); $0["color"] = .color(LColor(white: 0, alpha: 0.25)) }])
                T.slot(m, "Photo \(i + 1)", r, seed: i)
            }
        },
        DocumentTemplate(id: "photo.polaroids", name: String(localized: "Instant Stack"), category: .photo, size: CGSize(width: 2400, height: 1800), summary: String(localized: "Tilted instant-print frames with captions.")) { m in
            T.fill(m, "Backdrop", T.g("#1E2230", "#3B4260"))
            for (i, a) in [-8.0, 5.0, -2.0].enumerated() {
                let r = CGRect(x: 380 + CGFloat(i) * 560, y: 380, width: 620, height: 740)
                let frame = T.shape(m, "Print \(i + 1)", .rectangle(cornerRadius: 6), r, .color(T.c("#FBFAF6")), effects: [T.fx("dropShadow") { $0.set("blur", 50); $0.set("distance", 20) }])
                let photo = T.slot(m, "Photo \(i + 1)", CGRect(x: r.minX + 40, y: r.minY + 40, width: 540, height: 540), seed: i + 1)
                let cap = T.text(m, ["Summer", "Harbor", "Home"][i], CGPoint(x: r.minX + 40, y: r.maxY - 120), size: 60, font: "Noteworthy-Bold", family: "Noteworthy", color: T.c("#2A2A2A"))
                let rot = CGAffineTransform(translationX: -r.midX, y: -r.midY).concatenating(CGAffineTransform(rotationAngle: CGFloat(a * .pi / 180))).concatenating(CGAffineTransform(translationX: r.midX, y: r.midY))
                for id in [frame, photo, cap] { m.updateLayer(id) { $0.transform = $0.transform.concatenating(rot) } }
            }
        },
        DocumentTemplate(id: "poster.aurora", name: String(localized: "Aurora Poster"), category: .poster, size: CGSize(width: 2400, height: 3600), summary: String(localized: "Bold gradient poster with large type.")) { m in
            T.fill(m, "Night", GradientSpec(type: .linear, stops: [GradientStop(location: 0, color: T.c("#050816")), GradientStop(location: 0.6, color: T.c("#1B1446")), GradientStop(location: 1, color: T.c("#3A1C71"))], start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1)))
            T.shape(m, "Glow", .ellipse, CGRect(x: 300, y: 700, width: 1800, height: 1400), .gradient(T.g("#2ED6F5", "#8C5CFA", type: .radial, start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 1, y: 0.5))), effects: [T.fx("gaussianBlur") { $0.set("radius", 160) }], opacity: 0.8, blend: .screen)
            m.addLayer(Layer(name: "Stars", content: .fill(.pattern(generator: "starField", params: ParamSet(["density": .number(0.05), "seed": .number(3)])))))
            T.text(m, "LUMINOUS", CGPoint(x: 1200, y: 2350), size: 300, tracking: 80, align: .center)
            T.text(m, "AN EVENING OF LIGHT & SOUND", CGPoint(x: 1200, y: 2750), size: 72, font: "HelveticaNeue-Medium", tracking: 300, align: .center)
            T.text(m, "OCT 24 · 8 PM", CGPoint(x: 1200, y: 3200), size: 90, font: "HelveticaNeue-Light", family: "Helvetica Neue", color: T.c("#2ED6F5"), tracking: 200, align: .center)
        },
        DocumentTemplate(id: "poster.swiss", name: String(localized: "Grid Poster"), category: .poster, size: CGSize(width: 2480, height: 3508), summary: String(localized: "Geometric grid composition in primaries.")) { m in
            T.solid(m, "Paper", T.c("#F2EFE9"))
            T.shape(m, "Red Disc", .ellipse, CGRect(x: 1100, y: 400, width: 1100, height: 1100), .color(T.c("#E63946")))
            T.shape(m, "Blue Block", .rectangle(cornerRadius: 0), CGRect(x: 200, y: 1300, width: 1200, height: 900), .color(T.c("#1D4ED8")), blend: .multiply)
            T.shape(m, "Yellow Bar", .rectangle(cornerRadius: 0), CGRect(x: 200, y: 2350, width: 2080, height: 120), .color(T.c("#F1A208")))
            T.text(m, "Form\nfollows\nlight.", CGPoint(x: 200, y: 2550), size: 200, color: T.c("#111111"))
        },
        DocumentTemplate(id: "social.quote", name: String(localized: "Quote Card"), category: .social, size: CGSize(width: 1080, height: 1350), summary: String(localized: "Portrait post with a centered quote.")) { m in
            T.fill(m, "Background", T.g("#FFE3CC", "#E2586F"))
            T.shape(m, "Card", .rectangle(cornerRadius: 48), CGRect(x: 90, y: 180, width: 900, height: 990), .color(LColor(white: 1, alpha: 0.9)), effects: [T.fx("dropShadow") { $0.set("blur", 60); $0.set("distance", 20); $0["color"] = .color(LColor(white: 0, alpha: 0.2)) }])
            T.text(m, "“", CGPoint(x: 540, y: 220), size: 240, font: "Georgia-Bold", family: "Georgia", color: T.c("#E2586F"), align: .center)
            T.text(m, "Make the light do the talking.", CGPoint(x: 170, y: 560), size: 76, font: "Georgia", family: "Georgia", color: T.c("#2E0F2F"), align: .center, box: 740)
            T.text(m, "— YOUR NAME", CGPoint(x: 540, y: 980), size: 32, font: "HelveticaNeue-Medium", color: T.c("#8E2C62"), tracking: 200, align: .center)
        },
        DocumentTemplate(id: "social.story", name: String(localized: "Story Launch"), category: .social, size: CGSize(width: 1080, height: 1920), summary: String(localized: "Vertical story with photo slot and headline.")) { m in
            T.fill(m, "Background", T.g("#032B3A", "#16A3A1", start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1)))
            T.slot(m, "Hero Photo", CGRect(x: 90, y: 260, width: 900, height: 1000), seed: 2, mask: VectorPath(cgPath: CGPath(roundedRect: CGRect(x: 90, y: 260, width: 900, height: 1000), cornerWidth: 60, cornerHeight: 60, transform: nil)))
            T.text(m, "NEW DROP", CGPoint(x: 540, y: 1380), size: 130, tracking: 60, align: .center)
            T.shape(m, "Button", .rectangle(cornerRadius: 50), CGRect(x: 290, y: 1640, width: 500, height: 100), .color(T.c("#8FD9C4")))
            T.text(m, "Swipe up", CGPoint(x: 540, y: 1662), size: 44, font: "HelveticaNeue-Medium", color: T.c("#032B3A"), align: .center)
        },
        DocumentTemplate(id: "print.card", name: String(localized: "Business Card"), category: .print, size: CGSize(width: 1050, height: 600), summary: String(localized: "3.5 × 2 in at 300 ppi with bleed guides.")) { m in
            var c = m.canvas; c.printMarks.margin = 36; c.printMarks.bleed = 38; m.setCanvas(c)
            T.solid(m, "Paper", T.c("#16181D"))
            T.shape(m, "Mark", .smart(.sparkle), CGRect(x: 80, y: 80, width: 120, height: 120), .gradient(T.g("#2ED6F5", "#8C5CFA")))
            T.text(m, "Alex Rivera", CGPoint(x: 80, y: 330), size: 64, color: .white)
            T.text(m, "Photographer · Studio North", CGPoint(x: 80, y: 420), size: 30, font: "HelveticaNeue", color: T.c("#A8B0C2"))
            T.text(m, "hello@example.com", CGPoint(x: 80, y: 480), size: 28, font: "HelveticaNeue", color: T.c("#6A8CFF"))
        },
        DocumentTemplate(id: "print.postcard", name: String(localized: "Postcard"), category: .print, size: CGSize(width: 1800, height: 1200), summary: String(localized: "6 × 4 in postcard with full-bleed photo.")) { m in
            T.slot(m, "Photo", CGRect(x: 0, y: 0, width: 1800, height: 1200), seed: 3)
            T.shape(m, "Shade", .rectangle(cornerRadius: 0), CGRect(x: 0, y: 800, width: 1800, height: 400), .gradient(T.g("#00000000", "#000000AA", start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1))))
            T.text(m, "Greetings from the coast", CGPoint(x: 90, y: 960), size: 110, font: "Didot-Bold", family: "Didot")
        },
        DocumentTemplate(id: "title.keynote", name: String(localized: "Title Card"), category: .presentation, size: CGSize(width: 1920, height: 1080), summary: String(localized: "Widescreen presentation title.")) { m in
            T.fill(m, "Background", T.g("#0F1020", "#262A4F"))
            T.shape(m, "Accent", .rectangle(cornerRadius: 6), CGRect(x: 160, y: 470, width: 120, height: 12), .gradient(T.g("#2ED6F5", "#8C5CFA", start: CGPoint(x: 0, y: 0.5), end: CGPoint(x: 1, y: 0.5))))
            T.text(m, "Designing with Light", CGPoint(x: 160, y: 520), size: 120)
            T.text(m, "Quarterly Review · Studio Lumera", CGPoint(x: 160, y: 690), size: 44, font: "HelveticaNeue", color: T.c("#A8B0C2"))
        },
        DocumentTemplate(id: "title.lower", name: String(localized: "Lower Third"), category: .presentation, size: CGSize(width: 1920, height: 1080), summary: String(localized: "Transparent video lower third.")) { m in
            T.shape(m, "Bar", .rectangle(cornerRadius: 18), CGRect(x: 120, y: 800, width: 900, height: 150), .color(LColor(white: 0.05, alpha: 0.75)))
            T.shape(m, "Accent", .rectangle(cornerRadius: 4), CGRect(x: 120, y: 800, width: 10, height: 150), .color(T.c("#2ED6F5")))
            T.text(m, "Jordan Lee", CGPoint(x: 170, y: 822), size: 56)
            T.text(m, "Director of Photography", CGPoint(x: 170, y: 895), size: 30, font: "HelveticaNeue", color: T.c("#C7CCD8"))
        },
        DocumentTemplate(id: "device.appicon", name: String(localized: "App Icon"), category: .device, size: CGSize(width: 1024, height: 1024), summary: String(localized: "Layered app icon on a squircle.")) { m in
            T.shape(m, "Base", .rectangle(cornerRadius: 230), CGRect(x: 0, y: 0, width: 1024, height: 1024), .gradient(T.g("#23263A", "#0B0C14")))
            T.shape(m, "Glyph", .smart(.sparkle), CGRect(x: 262, y: 262, width: 500, height: 500), .gradient(T.g("#2ED6F5", "#8C5CFA")), effects: [T.fx("outerGlow") { $0.set("radius", 60) }])
        },
        DocumentTemplate(id: "device.phone", name: String(localized: "Phone Screen Mockup"), category: .device, size: CGSize(width: 2000, height: 2000), summary: String(localized: "Original handset frame with a replaceable screen.")) { m in
            T.fill(m, "Backdrop", T.g("#E7ECF5", "#C9D2E3"))
            let body = CGRect(x: 690, y: 240, width: 620, height: 1300)
            T.shape(m, "Shadow", .rectangle(cornerRadius: 110), body.offsetBy(dx: 30, dy: 60), .color(LColor(white: 0, alpha: 0.35)), effects: [T.fx("gaussianBlur") { $0.set("radius", 80) }])
            T.shape(m, "Body", .rectangle(cornerRadius: 110), body, .gradient(T.g("#3A3F4B", "#15171C")))
            T.slot(m, "Screen", body.insetBy(dx: 26, dy: 26), seed: 0, mask: VectorPath(cgPath: CGPath(roundedRect: body.insetBy(dx: 26, dy: 26), cornerWidth: 86, cornerHeight: 86, transform: nil)))
            T.shape(m, "Sensor Bar", .rectangle(cornerRadius: 22), CGRect(x: 910, y: 290, width: 180, height: 44), .color(T.c("#08090C")))
            T.shape(m, "Glare", .rectangle(cornerRadius: 86), body.insetBy(dx: 26, dy: 26), .gradient(T.g("#FFFFFF33", "#FFFFFF00", start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0.6, y: 0.5))), blend: .screen)
        },
        DocumentTemplate(id: "product.mug", name: String(localized: "Mug Mockup"), category: .product, size: CGSize(width: 2000, height: 1600), summary: String(localized: "Ceramic mug with a curved, replaceable print.")) { m in
            T.fill(m, "Table", T.g("#F3EDE4", "#D8CBB8", start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1)))
            let body = CGRect(x: 600, y: 330, width: 700, height: 900)
            T.shape(m, "Shadow", .ellipse, CGRect(x: 560, y: 1150, width: 900, height: 160), .color(LColor(white: 0, alpha: 0.3)), effects: [T.fx("gaussianBlur") { $0.set("radius", 50) }])
            T.shape(m, "Handle", .smart(.ring), CGRect(x: 1180, y: 520, width: 360, height: 440), .color(T.c("#F7F7F5")), effects: [T.fx("innerShadow") { $0.set("blur", 20) }])
            T.shape(m, "Body", .rectangle(cornerRadius: 60), body, .gradient(GradientSpec(type: .linear, stops: [GradientStop(location: 0, color: T.c("#D9D9D6")), GradientStop(location: 0.35, color: T.c("#FFFFFF")), GradientStop(location: 1, color: T.c("#BDBDB8"))], start: CGPoint(x: 0, y: 0.5), end: CGPoint(x: 1, y: 0.5))))
            T.slot(m, "Print", CGRect(x: 700, y: 520, width: 500, height: 500), seed: 1, warp: { mesh in
                // Bend the artwork around the cylinder: squeeze toward the edges.
                for r in 0..<mesh.rows { for c in 0..<mesh.columns {
                    let i = r * mesh.columns + c
                    let u = CGFloat(c) / CGFloat(mesh.columns - 1) - 0.5
                    mesh.points[i].x = mesh.sourceRect.midX + sin(u * .pi * 0.85) / sin(0.5 * .pi * 0.85) * mesh.sourceRect.width / 2
                    mesh.points[i].y += (1 - cos(u * .pi)) * 18
                } }
            }, blend: .multiply)
            T.shape(m, "Highlight", .rectangle(cornerRadius: 40), CGRect(x: 760, y: 360, width: 70, height: 840), .color(LColor(white: 1, alpha: 0.45)), effects: [T.fx("gaussianBlur") { $0.set("radius", 30) }])
        },
        DocumentTemplate(id: "product.frame", name: String(localized: "Framed Print on Wall"), category: .product, size: CGSize(width: 2400, height: 1600), summary: String(localized: "Perspective frame with replaceable artwork.")) { m in
            T.fill(m, "Wall", T.g("#EDE8DF", "#CFC6B6"))
            T.shape(m, "Floor", .rectangle(cornerRadius: 0), CGRect(x: 0, y: 1300, width: 2400, height: 300), .color(T.c("#9A7B5B")))
            let pin = CornerPin(topLeft: CGPoint(x: 0, y: 0), topRight: CGPoint(x: 700, y: 60), bottomRight: CGPoint(x: 700, y: 860), bottomLeft: CGPoint(x: 0, y: 920))
            T.shape(m, "Frame Shadow", .rectangle(cornerRadius: 0), CGRect(x: 820, y: 280, width: 760, height: 980), .color(LColor(white: 0, alpha: 0.28)), effects: [T.fx("gaussianBlur") { $0.set("radius", 40) }])
            let frame = T.path(m, "Frame", { let p = CGMutablePath(); p.addLines(between: [CGPoint(x: 770, y: 230), CGPoint(x: 1530, y: 290), CGPoint(x: 1530, y: 1150), CGPoint(x: 770, y: 1210)]); p.closeSubpath(); return p }(), .color(T.c("#2B2622")))
            _ = frame
            T.slot(m, "Artwork", CGRect(x: 810, y: 290, width: 700, height: 920), seed: 2, pin: pin)
        },
        DocumentTemplate(id: "apparel.tee", name: String(localized: "T-Shirt Mockup"), category: .apparel, size: CGSize(width: 2000, height: 2200), summary: String(localized: "Crew-neck tee with a print area that follows fabric shading.")) { m in
            T.solid(m, "Backdrop", T.c("#E9EDF2"))
            let tee = CGMutablePath()
            tee.move(to: CGPoint(x: 700, y: 300)); tee.addQuadCurve(to: CGPoint(x: 1300, y: 300), control: CGPoint(x: 1000, y: 460))
            tee.addLine(to: CGPoint(x: 1700, y: 480)); tee.addLine(to: CGPoint(x: 1560, y: 860)); tee.addLine(to: CGPoint(x: 1400, y: 800))
            tee.addLine(to: CGPoint(x: 1420, y: 1900)); tee.addQuadCurve(to: CGPoint(x: 580, y: 1900), control: CGPoint(x: 1000, y: 1960))
            tee.addLine(to: CGPoint(x: 600, y: 800)); tee.addLine(to: CGPoint(x: 440, y: 860)); tee.addLine(to: CGPoint(x: 300, y: 480)); tee.closeSubpath()
            T.path(m, "Shirt", tee, .color(T.c("#26324A")), effects: [T.fx("dropShadow") { $0.set("blur", 60); $0.set("distance", 24); $0["color"] = .color(LColor(white: 0, alpha: 0.3)) }])
            T.slot(m, "Print Area", CGRect(x: 760, y: 700, width: 480, height: 600), seed: 1, blend: .screen, opacity: 0.95)
            T.path(m, "Fabric Shading", tee, .gradient(GradientSpec(type: .linear, stops: [GradientStop(location: 0, color: LColor(white: 0, alpha: 0.25)), GradientStop(location: 0.5, color: LColor(white: 1, alpha: 0.08)), GradientStop(location: 1, color: LColor(white: 0, alpha: 0.3))], start: CGPoint(x: 0, y: 0.5), end: CGPoint(x: 1, y: 0.5))), blend: .overlay)
        },
        DocumentTemplate(id: "apparel.tote", name: String(localized: "Tote Bag Mockup"), category: .apparel, size: CGSize(width: 2000, height: 2000), summary: String(localized: "Canvas tote with handles and a replaceable print.")) { m in
            T.solid(m, "Backdrop", T.c("#F4F1EA"))
            T.shape(m, "Handles", .smart(.ring), CGRect(x: 700, y: 180, width: 600, height: 700), .color(T.c("#D8CBA8")))
            T.shape(m, "Bag", .rectangle(cornerRadius: 24), CGRect(x: 500, y: 600, width: 1000, height: 1150), .color(T.c("#E8DDC4")), effects: [T.fx("dropShadow") { $0.set("blur", 50); $0.set("distance", 20) }, T.fx("noise") { $0.set("amount", 0.12) }])
            T.slot(m, "Print", CGRect(x: 700, y: 850, width: 600, height: 650), seed: 3, blend: .multiply)
        },
        DocumentTemplate(id: "learn.layers", name: String(localized: "Learn: Layers & Masks"), category: .learning, size: CGSize(width: 1600, height: 1000), summary: String(localized: "A guided file showing groups, masks and clipping.")) { m in
            T.solid(m, "Background", T.c("#101218"))
            let circle = T.shape(m, "Base Shape", .ellipse, CGRect(x: 200, y: 200, width: 600, height: 600), .color(.white))
            _ = circle
            var clip = Layer(name: "Clipped Gradient (clipping mask)", content: .fill(.gradient(T.g("#2ED6F5", "#8C5CFA"))))
            clip.isClippingMask = true
            m.addLayer(clip)
            T.text(m, "1. The gradient is clipped to the circle below it.\n2. Double-click a layer to rename it.\n3. Try Layer ▸ Mask ▸ Add Mask, then paint black.", CGPoint(x: 900, y: 300), size: 34, font: "HelveticaNeue", color: T.c("#D0D5E0"), box: 620)
        },
        DocumentTemplate(id: "learn.adjust", name: String(localized: "Learn: Nondestructive Color"), category: .learning, size: CGSize(width: 1600, height: 1000), summary: String(localized: "Adjustment layers over a photo slot.")) { m in
            T.slot(m, "Photo", CGRect(x: 0, y: 0, width: 1600, height: 1000), seed: 0)
            if let a = AdjustmentRegistry.makeInstance("curves") { var aa = a; aa.params["rgb"] = .curve([CurvePoint(0, 0), CurvePoint(0.25, 0.2), CurvePoint(0.75, 0.82), CurvePoint(1, 1)]); m.addLayer(Layer(name: "Contrast Curve", content: .adjustment([aa]))) }
            if let v = AdjustmentRegistry.makeInstance("vignette") { m.addLayer(Layer(name: "Vignette", content: .adjustment([v]))) }
            T.text(m, "Toggle the eye icons on the adjustment layers to compare. Nothing here changes the photo’s pixels.", CGPoint(x: 60, y: 860), size: 30, font: "HelveticaNeue-Medium", color: .white, box: 1400)
        },
    ]

    public static func template(_ id: String) -> DocumentTemplate? { all.first { $0.id == id } }
}
