import SwiftUI
import AppKit
import LumeraKit

struct SizePreset: Identifiable, Hashable, Codable {
    var id: String { "\(category)-\(name)" }
    var name: String
    var category: String
    var width: Double
    var height: Double
    var unit: String = "px"
    var resolution: Double = 72
}

/// New Document: categories, presets, units, resolution, orientation, color, background,
/// saved presets, clipboard dimensions, memory estimate and validation.
struct NewDocumentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var category = "Photo"
    @State private var width = 3000.0
    @State private var height = 2000.0
    @State private var unit = "px"
    @State private var resolution = 300.0
    @State private var profile: ColorProfile = .displayP3
    @State private var depth: BitDepth = .eight
    @State private var background = "white"
    @State private var bgColor = LColor.white
    @State private var artboard = false
    @State private var name = String(localized: "Untitled")
    @State private var userPresets: [SizePreset] = NewDocumentSheet.loadUserPresets()

    static let categories = ["Photo", "Print", "Screen", "Web", "Social", "Icon", "Video", "Custom"]
    static let presets: [SizePreset] = [
        SizePreset(name: "24 MP (6000 × 4000)", category: "Photo", width: 6000, height: 4000, resolution: 300),
        SizePreset(name: "12 MP (4032 × 3024)", category: "Photo", width: 4032, height: 3024, resolution: 300),
        SizePreset(name: "Square 4000", category: "Photo", width: 4000, height: 4000, resolution: 300),
        SizePreset(name: "A4", category: "Print", width: 210, height: 297, unit: "mm", resolution: 300),
        SizePreset(name: "A3", category: "Print", width: 297, height: 420, unit: "mm", resolution: 300),
        SizePreset(name: "US Letter", category: "Print", width: 8.5, height: 11, unit: "in", resolution: 300),
        SizePreset(name: "Postcard 6 × 4", category: "Print", width: 6, height: 4, unit: "in", resolution: 300),
        SizePreset(name: "Business Card", category: "Print", width: 3.5, height: 2, unit: "in", resolution: 300),
        SizePreset(name: "4K UHD Display", category: "Screen", width: 3840, height: 2160),
        SizePreset(name: "5K Display", category: "Screen", width: 5120, height: 2880),
        SizePreset(name: "Mac Desktop", category: "Screen", width: 2880, height: 1800),
        SizePreset(name: "iPhone Screen", category: "Screen", width: 1206, height: 2622),
        SizePreset(name: "iPad Screen", category: "Screen", width: 2064, height: 2752),
        SizePreset(name: "Web Hero", category: "Web", width: 1920, height: 1080),
        SizePreset(name: "Blog Header", category: "Web", width: 1600, height: 900),
        SizePreset(name: "Open Graph", category: "Web", width: 1200, height: 630),
        SizePreset(name: "Portrait Post", category: "Social", width: 1080, height: 1350),
        SizePreset(name: "Square Post", category: "Social", width: 1080, height: 1080),
        SizePreset(name: "Story / Reel", category: "Social", width: 1080, height: 1920),
        SizePreset(name: "Banner", category: "Social", width: 1500, height: 500),
        SizePreset(name: "App Icon", category: "Icon", width: 1024, height: 1024),
        SizePreset(name: "Favicon", category: "Icon", width: 512, height: 512),
        SizePreset(name: "Toolbar Icon", category: "Icon", width: 64, height: 64),
        SizePreset(name: "HD 1080p", category: "Video", width: 1920, height: 1080),
        SizePreset(name: "4K UHD", category: "Video", width: 3840, height: 2160),
        SizePreset(name: "Vertical 1080 × 1920", category: "Video", width: 1080, height: 1920),
    ]

    var visiblePresets: [SizePreset] { category == "My Presets" ? userPresets : Self.presets.filter { $0.category == category } }

    var pxWidth: Int { Int(toPixels(width).rounded()) }
    var pxHeight: Int { Int(toPixels(height).rounded()) }
    func toPixels(_ v: Double) -> Double { unit == "px" ? v : (unit == "in" ? v * resolution : (unit == "mm" ? v / 25.4 * resolution : v / 2.54 * resolution)) }
    var memory: Int64 { Int64(pxWidth) * Int64(pxHeight) * Int64(depth.bytesPerPixel) }
    var validation: String? {
        do { try CanvasSpec.validate(width: pxWidth, height: pxHeight, depth: depth); return nil }
        catch { return (error as? any LocalizedError)?.errorDescription }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                List(selection: Binding(get: { category }, set: { category = $0 ?? "Custom" })) {
                    ForEach(Self.categories, id: \.self) { Text(LocalizedStringKey($0)).tag($0) }
                    if !userPresets.isEmpty { Text("My Presets").tag("My Presets") }
                }
                .listStyle(.sidebar).frame(width: 150)
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                            if let clip = AppActions.clipboardImageSize {
                                presetButton(SizePreset(name: String(localized: "Clipboard Image"), category: category, width: clip.width, height: clip.height, resolution: 72))
                            }
                            ForEach(visiblePresets) { presetButton($0) }
                        }
                    }
                    // One row when it fits (three columns), two rows with scrolling beyond that.
                    .frame(height: visiblePresets.count + (AppActions.clipboardImageSize == nil ? 0 : 1) <= 3 ? 60 : 128)
                    Form {
                        TextField("Name", text: $name)
                        HStack {
                            TextField("Width", value: $width, format: .number.precision(.fractionLength(0...2))).accessibilityIdentifier("newDocWidth")
                            Button { swap(&width, &height) } label: { Image(systemName: "arrow.left.arrow.right") }.help("Swap Orientation").accessibilityLabel(Text("Swap orientation"))
                            TextField("Height", value: $height, format: .number.precision(.fractionLength(0...2))).accessibilityIdentifier("newDocHeight")
                            Picker("", selection: $unit) { Text("px").tag("px"); Text("in").tag("in"); Text("mm").tag("mm"); Text("cm").tag("cm") }.labelsHidden().frame(width: 70)
                        }
                        Picker("Orientation", selection: Binding(get: { width >= height ? 0 : 1 }, set: { o in if (o == 0) != (width >= height) { swap(&width, &height) } })) {
                            Text("Landscape").tag(0); Text("Portrait").tag(1)
                        }.pickerStyle(.segmented)
                        TextField("Resolution (ppi)", value: $resolution, format: .number)
                        Picker("Color Profile", selection: $profile) { ForEach(ColorProfile.builtIn.filter { !$0.isGrayscale }) { Text($0.displayName).tag($0) } }
                        Picker("Color Depth", selection: $depth) { ForEach(BitDepth.allCases) { Text($0.displayName).tag($0) } }
                        Picker("Background", selection: $background) { Text("White").tag("white"); Text("Black").tag("black"); Text("Transparent").tag("transparent"); Text("Color").tag("color") }
                        if background == "color" { LabeledContent("Color") { ColorSwatchButton(color: bgColor, size: 20) { bgColor = $0 } } }
                        Toggle("Start with an Artboard", isOn: $artboard)
                    }
                    .formStyle(.grouped)
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(pxWidth) × \(pxHeight) px · \(ByteCountFormatter.string(fromByteCount: memory, countStyle: .memory)) per layer").font(.callout.monospacedDigit())
                            if let v = validation { Text(v).font(.caption).foregroundStyle(.red).accessibilityIdentifier("newDocValidation") }
                            else if memory > Int64(ProcessInfo.processInfo.physicalMemory / 10) { Text("Large canvas: editing many full layers will use substantial memory.").font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Button("Save Preset…") {
                            if let n = PresetStore.promptName(String(localized: "Save Size Preset")) {
                                userPresets.append(SizePreset(name: n, category: "My Presets", width: width, height: height, unit: unit, resolution: resolution)); Self.saveUserPresets(userPresets)
                            }
                        }
                    }
                }
                .padding(14)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create() }.keyboardShortcut(.defaultAction).disabled(validation != nil).accessibilityIdentifier("newDocCreate")
            }
            .padding(12)
        }
        .frame(width: 760, height: 620)
        .accessibilityIdentifier("newDocumentSheet")
    }

    func presetButton(_ p: SizePreset) -> some View {
        Button { width = p.width; height = p.height; unit = p.unit; resolution = p.resolution; if p.category == "Icon" { background = "transparent" } } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.callout).lineLimit(1)
                Text("\(format(p.width)) × \(format(p.height)) \(p.unit)").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        }
        .buttonStyle(.plain)
        .contextMenu { if p.category == "My Presets" { Button("Delete Preset", role: .destructive) { userPresets.removeAll { $0 == p }; Self.saveUserPresets(userPresets) } } }
    }

    func format(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    func create() {
        var canvas = CanvasSpec(width: pxWidth, height: pxHeight, resolution: resolution, colorProfile: profile, bitDepth: depth)
        canvas.frameRate = 30
        let m = DocumentModel(canvas: canvas)
        let bg: LColor? = background == "white" ? .white : (background == "black" ? .black : (background == "color" ? bgColor : nil))
        m.perform("New") {
            if artboard {
                m.addLayer(Layer(name: String(localized: "Artboard 1"), content: .artboard(ArtboardContent(frame: canvas.rect, background: bg ?? .white))))
            } else if let bg {
                let id = m.addEmptyRasterLayer(name: String(localized: "Background"))
                if let rid = m.layer(id)?.content.rasterID {
                    let img = CIImageFill.solid(bg, size: canvas.size)
                    m.setRaster(rid, RasterRender.raster(from: img, size: canvas.size, layout: canvas.pixelLayout, colorSpace: canvas.colorProfile.storageColorSpace))
                }
            }
            m.addEmptyRasterLayer(name: String(localized: "Layer 1"))
        }
        m.clearHistory()
        LumeraDocumentController.open(model: m, name: name)
        dismiss()
        AppDelegate.shared?.closeWelcome()
    }

    static func loadUserPresets() -> [SizePreset] {
        (UserDefaults.standard.data(forKey: "LumeraSizePresets").flatMap { try? JSONDecoder().decode([SizePreset].self, from: $0) }) ?? []
    }
    static func saveUserPresets(_ p: [SizePreset]) { if let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: "LumeraSizePresets") } }
}

import CoreImage
enum CIImageFill {
    static func solid(_ c: LColor, size: CGSize) -> CIImage { CIImage(color: c.ciColor).cropped(to: CGRect(origin: .zero, size: size)) }
}
