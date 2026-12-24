import Foundation
import AppKit
import UniformTypeIdentifiers
import Observation
import LumeraKit

struct AdjustmentPreset: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var kind: String; var params: ParamSet; var isBuiltIn = false }
struct EffectPreset: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var effectID: String; var params: ParamSet; var isBuiltIn = false }
struct BrushPreset: Codable, Identifiable, Hashable {
    var id = UUID(); var name: String; var group: String; var tags: [String]; var tool: String; var settings: BrushSettings
    var isFavorite = false; var isBuiltIn = false
}
struct TextStylePreset: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var attributes: TextAttributes; var paragraph: ParagraphAttributes; var isBuiltIn = false }
struct Palette: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var colors: [LColor]; var isBuiltIn = false }

/// User and built-in presets (brushes, adjustments, effects, text styles, palettes, exports).
/// User presets persist as JSON in Application Support; built-ins are original Lumera content.
@MainActor
@Observable
final class PresetStore {
    static let shared = PresetStore()

    struct UserData: Codable {
        var adjustments: [AdjustmentPreset] = []
        var effects: [EffectPreset] = []
        var brushes: [BrushPreset] = []
        var textStyles: [TextStylePreset] = []
        var palettes: [Palette] = []
        var exports: [ExportPreset] = []
        var favoriteBrushIDs: [UUID] = []
    }

    private(set) var user = UserData()
    var lastError: String?

    private init() { load() }

    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Lumera", isDirectory: true)
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Presets.json")
    }

    func load() {
        guard let d = try? Data(contentsOf: Self.fileURL) else { return }
        do { user = try JSONDecoder().decode(UserData.self, from: d) } catch {
            lastError = error.localizedDescription
            // The next save would replace the file, so keep what couldn't be read.
            let stamp = Int(Date().timeIntervalSince1970)
            try? FileManager.default.moveItem(at: Self.fileURL, to: Self.fileURL.deletingLastPathComponent().appendingPathComponent("Presets-unreadable-\(stamp).json"))
        }
    }

    func save() {
        do {
            let d = try JSONEncoder().encode(user)
            try d.write(to: Self.fileURL, options: .atomic)
        } catch { lastError = error.localizedDescription }
    }

    // MARK: Brushes

    var brushes: [BrushPreset] {
        (BuiltInContent.brushes + user.brushes).map { var b = $0; b.isFavorite = user.favoriteBrushIDs.contains(b.id); return b }
    }

    func toggleFavorite(_ b: BrushPreset) {
        if let i = user.favoriteBrushIDs.firstIndex(of: b.id) { user.favoriteBrushIDs.remove(at: i) } else { user.favoriteBrushIDs.append(b.id) }
        save()
    }

    func addBrush(name: String, tool: ToolKind, settings: BrushSettings, group: String = String(localized: "My Brushes")) {
        user.brushes.append(BrushPreset(name: name, group: group, tags: [], tool: tool.rawValue, settings: settings))
        save()
    }

    func renameBrush(_ b: BrushPreset, to name: String) {
        guard let i = user.brushes.firstIndex(where: { $0.id == b.id }) else { return }
        user.brushes[i].name = name; save()
    }

    func deleteBrush(_ b: BrushPreset) { user.brushes.removeAll { $0.id == b.id }; save() }

    // MARK: Adjustments & effects

    func adjustmentPresets(kind: String) -> [AdjustmentPreset] { (BuiltInContent.adjustmentPresets + user.adjustments).filter { $0.kind == kind } }
    func effectPresets(id: String) -> [EffectPreset] { (BuiltInContent.effectPresets + user.effects).filter { $0.effectID == id } }

    func promptSaveAdjustment(_ a: AdjustmentInstance) {
        guard let name = Self.promptName(String(localized: "Save Adjustment Preset")) else { return }
        user.adjustments.append(AdjustmentPreset(name: name, kind: a.kind, params: a.params)); save()
    }

    func promptSaveEffect(_ e: EffectInstance) {
        guard let name = Self.promptName(String(localized: "Save Effect Preset")) else { return }
        user.effects.append(EffectPreset(name: name, effectID: e.effectID, params: e.params)); save()
    }

    func deleteAdjustmentPreset(_ p: AdjustmentPreset) { user.adjustments.removeAll { $0.id == p.id }; save() }
    func deleteEffectPreset(_ p: EffectPreset) { user.effects.removeAll { $0.id == p.id }; save() }

    // MARK: Text styles & palettes

    var textStyles: [TextStylePreset] { BuiltInContent.textStyles + user.textStyles }
    var palettes: [Palette] { BuiltInContent.palettes + user.palettes }

    func addTextStyle(name: String, attributes: TextAttributes, paragraph: ParagraphAttributes) {
        user.textStyles.append(TextStylePreset(name: name, attributes: attributes, paragraph: paragraph)); save()
    }
    func addPalette(_ p: Palette) { user.palettes.append(p); save() }
    func deletePalette(_ p: Palette) { user.palettes.removeAll { $0.id == p.id }; save() }

    // MARK: Exports

    var exportPresets: [ExportPreset] { ExportPreset.builtIn + user.exports }
    func addExportPreset(_ p: ExportPreset) { user.exports.append(p); save() }
    func deleteExportPreset(_ p: ExportPreset) { user.exports.removeAll { $0.id == p.id }; save() }

    // MARK: Import / export (.lumerapresets JSON)

    func exportAll() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType("com.macloving.lumera.presets") ?? .json]
        panel.nameFieldStringValue = "My Lumera Presets.lumerapresets"
        guard panel.runModal() == .OK, let url = panel.url, let d = try? JSONEncoder().encode(user) else { return }
        do { try d.write(to: url, options: .atomic) } catch { lastError = error.localizedDescription }
    }

    /// Imports presets, assigning fresh IDs; malformed files are rejected without changes.
    @discardableResult
    func importPresets(from url: URL) -> Int {
        guard let d = try? Data(contentsOf: url), d.count < 20 << 20, let incoming = try? JSONDecoder().decode(UserData.self, from: d) else {
            lastError = String(localized: "The presets file couldn’t be read."); return 0
        }
        func fresh<T: Identifiable>(_ xs: [T], _ reid: (T) -> T) -> [T] { xs.map(reid) }
        user.adjustments += fresh(incoming.adjustments) { var x = $0; x.id = UUID(); x.isBuiltIn = false; return x }
        user.effects += fresh(incoming.effects) { var x = $0; x.id = UUID(); x.isBuiltIn = false; return x }
        user.brushes += fresh(incoming.brushes) { var x = $0; x.id = UUID(); x.isBuiltIn = false; return x }
        user.textStyles += fresh(incoming.textStyles) { var x = $0; x.id = UUID(); x.isBuiltIn = false; return x }
        user.palettes += fresh(incoming.palettes) { var x = $0; x.id = UUID(); x.isBuiltIn = false; return x }
        user.exports += fresh(incoming.exports) { var x = $0; x.id = UUID(); return x }
        save()
        return incoming.adjustments.count + incoming.effects.count + incoming.brushes.count + incoming.textStyles.count + incoming.palettes.count + incoming.exports.count
    }

    static func promptName(_ title: String, initial: String = "") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        field.placeholderString = String(localized: "Name")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let n = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? nil : String(n.prefix(80))
    }
}

/// Original bundled content, created for Lumera.
enum BuiltInContent {
    static func brush(_ name: String, _ group: String, _ tags: [String], tool: ToolKind = .brush, _ f: (inout BrushSettings) -> Void) -> BrushPreset {
        var s = BrushSettings(); f(&s)
        // Stable IDs derived from the name so favorites persist across launches.
        return BrushPreset(id: UUID.stable("brush." + name), name: name, group: group, tags: tags, tool: tool.rawValue, settings: s, isBuiltIn: true)
    }

    static let brushes: [BrushPreset] = [
        brush(String(localized: "Soft Round"), String(localized: "Basics"), ["soft", "airbrush"]) { $0.hardness = 0.1; $0.size = 60; $0.flow = 0.6 },
        brush(String(localized: "Hard Round"), String(localized: "Basics"), ["hard"]) { $0.hardness = 0.95; $0.size = 24 },
        brush(String(localized: "Inking Pen"), String(localized: "Inking"), ["ink", "line"]) { $0.hardness = 0.9; $0.size = 8; $0.smoothing = 0.6; $0.pressureSize = true },
        brush(String(localized: "Brush Pen"), String(localized: "Inking"), ["ink", "calligraphy"]) { $0.hardness = 0.8; $0.size = 18; $0.roundness = 0.35; $0.angle = 35; $0.smoothing = 0.5 },
        brush(String(localized: "Technical Pencil"), String(localized: "Sketching"), ["pencil", "sketch"], tool: .pencil) { $0.hardness = 1; $0.size = 3; $0.antiAlias = true; $0.texture = .grain; $0.textureDepth = 0.35 },
        brush(String(localized: "Graphite"), String(localized: "Sketching"), ["pencil", "texture"]) { $0.hardness = 0.6; $0.size = 10; $0.texture = .grain; $0.textureDepth = 0.7; $0.opacity = 0.8 },
        brush(String(localized: "Charcoal Stick"), String(localized: "Sketching"), ["charcoal", "texture"]) { $0.hardness = 0.5; $0.size = 40; $0.texture = .chalk; $0.textureDepth = 0.8; $0.scatter = 0.05 },
        brush(String(localized: "Pastel Chalk"), String(localized: "Dry Media"), ["chalk", "pastel"]) { $0.hardness = 0.4; $0.size = 50; $0.texture = .chalk; $0.textureDepth = 0.9; $0.flow = 0.7 },
        brush(String(localized: "Oil Flat"), String(localized: "Paint"), ["oil", "wet"]) { $0.hardness = 0.7; $0.size = 70; $0.roundness = 0.3; $0.wetness = 0.5; $0.texture = .canvas; $0.textureDepth = 0.4 },
        brush(String(localized: "Gouache"), String(localized: "Paint"), ["gouache", "matte"]) { $0.hardness = 0.75; $0.size = 45; $0.wetness = 0.25; $0.flow = 0.85 },
        brush(String(localized: "Watercolor Wash"), String(localized: "Paint"), ["watercolor", "wet"]) { $0.hardness = 0.05; $0.size = 120; $0.flow = 0.25; $0.opacity = 0.7; $0.wetness = 0.7; $0.texture = .sponge; $0.textureDepth = 0.3 },
        brush(String(localized: "Sponge Dab"), String(localized: "Texture"), ["sponge", "stipple"]) { $0.hardness = 0.3; $0.size = 80; $0.texture = .sponge; $0.textureDepth = 1; $0.spacing = 0.5; $0.scatter = 0.2 },
        brush(String(localized: "Spatter"), String(localized: "Texture"), ["spray", "splatter"]) { $0.hardness = 0.9; $0.size = 12; $0.scatter = 3; $0.spacing = 0.6; $0.sizeJitter = 0.8 },
        brush(String(localized: "Airbrush Glow"), String(localized: "Basics"), ["airbrush", "glow"]) { $0.hardness = 0; $0.size = 160; $0.flow = 0.08; $0.buildup = true },
        brush(String(localized: "Pixel 1 px"), String(localized: "Pixel Art"), ["pixel"], tool: .pixel) { $0 = .pixel },
        brush(String(localized: "Pixel 3 px"), String(localized: "Pixel Art"), ["pixel"], tool: .pixel) { $0 = .pixel; $0.size = 3; $0.pixelPerfect = false },
        brush(String(localized: "Soft Eraser"), String(localized: "Erasers"), ["eraser"], tool: .eraser) { $0.hardness = 0.15; $0.size = 80 },
        brush(String(localized: "Hard Eraser"), String(localized: "Erasers"), ["eraser"], tool: .eraser) { $0.hardness = 1; $0.size = 20 },
        brush(String(localized: "Blender"), String(localized: "Blending"), ["smudge", "blend"], tool: .smudge) { $0.hardness = 0.3; $0.size = 60; $0.strength = 0.5 },
        brush(String(localized: "Finger Smear"), String(localized: "Blending"), ["smudge"], tool: .smudge) { $0.hardness = 0.6; $0.size = 30; $0.strength = 0.8 },
    ]

    static let adjustmentPresets: [AdjustmentPreset] = [
        AdjustmentPreset(id: UUID.stable("adj.curves.scontrast"), name: String(localized: "Gentle S-Curve"), kind: "curves", params: ParamSet(["rgb": .curve([CurvePoint(0, 0), CurvePoint(0.25, 0.21), CurvePoint(0.75, 0.8), CurvePoint(1, 1)])]), isBuiltIn: true),
        AdjustmentPreset(id: UUID.stable("adj.curves.matte"), name: String(localized: "Soft Matte"), kind: "curves", params: ParamSet(["rgb": .curve([CurvePoint(0, 0.08), CurvePoint(0.5, 0.52), CurvePoint(1, 0.95)])]), isBuiltIn: true),
        AdjustmentPreset(id: UUID.stable("adj.curves.cross"), name: String(localized: "Teal & Amber"), kind: "curves", params: ParamSet(["blue": .curve([CurvePoint(0, 0.1), CurvePoint(1, 0.88)]), "red": .curve([CurvePoint(0, 0), CurvePoint(0.6, 0.66), CurvePoint(1, 1)])]), isBuiltIn: true),
        AdjustmentPreset(id: UUID.stable("adj.mono.silver"), name: String(localized: "Silver Print"), kind: "monochrome", params: ParamSet(["red": .number(0.5), "green": .number(0.35), "blue": .number(0.15)]), isBuiltIn: true),
        AdjustmentPreset(id: UUID.stable("adj.mono.infra"), name: String(localized: "Infrared Look"), kind: "monochrome", params: ParamSet(["red": .number(-0.4), "green": .number(1.5), "blue": .number(-0.1)]), isBuiltIn: true),
        AdjustmentPreset(id: UUID.stable("adj.wb.warm"), name: String(localized: "Golden Hour"), kind: "whiteBalance", params: ParamSet(["temperature": .number(7800), "tint": .number(8)]), isBuiltIn: true),
        AdjustmentPreset(id: UUID.stable("adj.wb.cool"), name: String(localized: "Blue Hour"), kind: "whiteBalance", params: ParamSet(["temperature": .number(5200), "tint": .number(-5)]), isBuiltIn: true),
        AdjustmentPreset(id: UUID.stable("adj.vig.strong"), name: String(localized: "Deep Vignette"), kind: "vignette", params: ParamSet(["intensity": .number(0.9), "radius": .number(0.65), "falloff": .number(0.6)]), isBuiltIn: true),
    ]

    static let effectPresets: [EffectPreset] = [
        EffectPreset(id: UUID.stable("fx.shadow.soft"), name: String(localized: "Soft Lift"), effectID: "dropShadow", params: ParamSet(["blur": .number(30), "distance": .number(12), "color": .color(LColor(white: 0, alpha: 0.35))]), isBuiltIn: true),
        EffectPreset(id: UUID.stable("fx.shadow.hard"), name: String(localized: "Hard Offset"), effectID: "dropShadow", params: ParamSet(["blur": .number(0), "distance": .number(8), "angle": .number(45), "color": .color(LColor(white: 0, alpha: 0.9))]), isBuiltIn: true),
        EffectPreset(id: UUID.stable("fx.glow.neon"), name: String(localized: "Neon"), effectID: "outerGlow", params: ParamSet(["radius": .number(28), "spread": .number(3), "color": .color(LColor(red: 0.2, green: 1, blue: 0.9, alpha: 0.9))]), isBuiltIn: true),
        EffectPreset(id: UUID.stable("fx.blur.dreamy"), name: String(localized: "Dreamy"), effectID: "bloom", params: ParamSet(["radius": .number(30), "intensity": .number(1.2)]), isBuiltIn: true),
        EffectPreset(id: UUID.stable("fx.halftone.pop"), name: String(localized: "Pop Print"), effectID: "cmykHalftone", params: ParamSet(["width": .number(10), "angle": .number(15)]), isBuiltIn: true),
    ]

    static let textStyles: [TextStylePreset] = [
        TextStylePreset(id: UUID.stable("ts.display"), name: String(localized: "Display"), attributes: TextAttributes(fontName: "HelveticaNeue-Bold", fontFamily: "Helvetica Neue", size: 120, tracking: -20), paragraph: ParagraphAttributes(lineHeightMultiple: 0.95), isBuiltIn: true),
        TextStylePreset(id: UUID.stable("ts.headline"), name: String(localized: "Headline"), attributes: TextAttributes(fontName: "HelveticaNeue-Medium", fontFamily: "Helvetica Neue", size: 64, tracking: -10), paragraph: ParagraphAttributes(), isBuiltIn: true),
        TextStylePreset(id: UUID.stable("ts.body"), name: String(localized: "Body"), attributes: TextAttributes(fontName: "Georgia", fontFamily: "Georgia", size: 24), paragraph: ParagraphAttributes(lineHeightMultiple: 1.35, paragraphSpacing: 12), isBuiltIn: true),
        TextStylePreset(id: UUID.stable("ts.caption"), name: String(localized: "Caption"), attributes: TextAttributes(fontName: "HelveticaNeue", fontFamily: "Helvetica Neue", size: 16, tracking: 40, capitalization: .allCaps), paragraph: ParagraphAttributes(), isBuiltIn: true),
        TextStylePreset(id: UUID.stable("ts.mono"), name: String(localized: "Code"), attributes: TextAttributes(fontName: "Menlo-Regular", fontFamily: "Menlo", size: 20), paragraph: ParagraphAttributes(lineHeightMultiple: 1.25), isBuiltIn: true),
        TextStylePreset(id: UUID.stable("ts.serif"), name: String(localized: "Editorial Serif"), attributes: TextAttributes(fontName: "Didot", fontFamily: "Didot", size: 96, tracking: 0, ligatures: 2), paragraph: ParagraphAttributes(alignment: .center), isBuiltIn: true),
    ]

    static let palettes: [Palette] = [
        Palette(id: UUID.stable("pal.lumera"), name: "Lumera", colors: ["#16181D", "#2ED6F5", "#6A8CFF", "#8C5CFA", "#F4F1FF"].compactMap(LColor.init(hex:)), isBuiltIn: true),
        Palette(id: UUID.stable("pal.dune"), name: String(localized: "Dune"), colors: ["#3B2A20", "#8A5A3B", "#C99466", "#EBD2B0", "#F7EFE3"].compactMap(LColor.init(hex:)), isBuiltIn: true),
        Palette(id: UUID.stable("pal.lagoon"), name: String(localized: "Lagoon"), colors: ["#032B3A", "#0B6E7F", "#16A3A1", "#8FD9C4", "#EFF9F2"].compactMap(LColor.init(hex:)), isBuiltIn: true),
        Palette(id: UUID.stable("pal.bloom"), name: String(localized: "Bloom"), colors: ["#2E0F2F", "#8E2C62", "#E2586F", "#FFA987", "#FFE3CC"].compactMap(LColor.init(hex:)), isBuiltIn: true),
        Palette(id: UUID.stable("pal.grays"), name: String(localized: "Neutral Grays"), colors: [0.1, 0.25, 0.45, 0.65, 0.85, 0.96].map { LColor(white: $0) }, isBuiltIn: true),
        Palette(id: UUID.stable("pal.primary"), name: String(localized: "Primaries"), colors: ["#E63946", "#F1A208", "#FFE66D", "#2A9D8F", "#1D4ED8", "#6D28D9"].compactMap(LColor.init(hex:)), isBuiltIn: true),
    ]
}

extension UUID {
    /// Deterministic UUID from a string (for built-in content identity).
    static func stable(_ s: String) -> UUID {
        var h1: UInt64 = 0xcbf2_9ce4_8422_2325, h2: UInt64 = 0x8422_2325_cbf2_9ce4
        for b in s.utf8 { h1 = (h1 ^ UInt64(b)) &* 0x100_0000_01b3; h2 = (h2 ^ UInt64(b)) &* 0x100_0000_01b3 &+ 7 }
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { bytes[i] = UInt8((h1 >> (UInt64(i) * 8)) & 0xFF); bytes[8 + i] = UInt8((h2 >> (UInt64(i) * 8)) & 0xFF) }
        bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
