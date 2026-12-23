import SwiftUI
import AppKit
import LumeraKit

/// Color picker with HSB/RGB/hex, harmonies, history, swatches and palettes.
struct ColorPanel: View {
    @Bindable var state: EditorState
    @State private var harmony: ColorHarmony = .complementary
    var hsb: LColor.HSB { state.foreground.hsb }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SaturationBrightnessPad(hsb: hsb) { h in state.setForeground(LColor(hsb: h)) }
                        .frame(height: 150)
                    HueStrip(hue: hsb.hue) { h in var x = hsb; x.hue = h; state.setForeground(LColor(hsb: x)) }
                        .frame(width: 18, height: 150)
                }
                HStack {
                    ColorSwatchButton(color: state.foreground, size: 30) { state.setForeground($0) }.accessibilityLabel(Text("Foreground color"))
                    ColorSwatchButton(color: state.background, size: 22) { state.background = $0 }.accessibilityLabel(Text("Background color"))
                    TextField("Hex", text: Binding(get: { state.foreground.hexString }, set: { if let c = LColor(hex: $0) { state.setForeground(c) } }))
                        .textFieldStyle(.roundedBorder).font(.callout.monospaced()).frame(width: 90)
                        .accessibilityLabel(Text("Hex color")).accessibilityIdentifier("hexField")
                    Button { state.tool = .eyedropper } label: { Image(systemName: "eyedropper") }.help("Pick from Canvas (I)").accessibilityLabel(Text("Pick color from canvas"))
                }
                ParamSlider(title: String(localized: "Red"), value: channel(\.red), range: 0...1)
                ParamSlider(title: String(localized: "Green"), value: channel(\.green), range: 0...1)
                ParamSlider(title: String(localized: "Blue"), value: channel(\.blue), range: 0...1)
                ParamSlider(title: String(localized: "Alpha"), value: channel(\.alpha), range: 0...1)
                PanelSectionHeader(String(localized: "Harmonies"), systemImage: "circle.hexagongrid")
                Picker("Harmony", selection: $harmony) { ForEach(ColorHarmony.allCases) { Text($0.displayName).tag($0) } }.labelsHidden()
                swatchRow(harmony.colors(for: state.foreground))
                if !state.colorHistory.isEmpty {
                    PanelSectionHeader(String(localized: "Recent"), systemImage: "clock")
                    swatchRow(Array(state.colorHistory.prefix(12)))
                }
                PanelSectionHeader(String(localized: "Document Swatches"), systemImage: "square.grid.3x3.fill", trailing: AnyView(
                    Button { state.model.setSwatches(state.model.swatches + [Swatch(name: state.foreground.hexString, color: state.foreground)]) } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless).accessibilityLabel(Text("Add current color to swatches"))))
                if state.model.swatches.isEmpty { Text("Add colors used in this document.").font(.caption).foregroundStyle(.secondary) }
                else { swatchRow(state.model.swatches.map(\.color)) }
                PanelSectionHeader(String(localized: "Palettes"), systemImage: "paintpalette")
                ForEach(PresetStore.shared.palettes) { p in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.name).font(.caption).foregroundStyle(.secondary)
                        swatchRow(p.colors)
                    }
                    .contextMenu {
                        Button("Add to Document Swatches") { state.model.setSwatches(state.model.swatches + p.colors.map { Swatch(name: $0.hexString, color: $0) }) }
                        if !p.isBuiltIn { Button("Delete Palette", role: .destructive) { PresetStore.shared.deletePalette(p) } }
                    }
                }
                Button("Save Document Swatches as Palette…") {
                    if let n = PresetStore.promptName(String(localized: "Save Palette")) { PresetStore.shared.addPalette(Palette(name: n, colors: state.model.swatches.map(\.color))) }
                }.controlSize(.small).disabled(state.model.swatches.isEmpty)
            }
            .padding(10)
        }
    }

    func channel(_ kp: WritableKeyPath<LColor, Double>) -> Binding<Double> {
        Binding(get: { state.foreground[keyPath: kp] }, set: { var c = state.foreground; c[keyPath: kp] = $0; state.foreground = c })
    }

    func swatchRow(_ colors: [LColor]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 22), spacing: 4)], spacing: 4) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, c in
                Button { state.setForeground(c) } label: {
                    RoundedRectangle(cornerRadius: 4).fill(c.swiftUI).frame(width: 22, height: 22)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.25)))
                }
                .buttonStyle(.plain).help(c.hexString).accessibilityLabel(Text("Color \(c.hexString)"))
            }
        }
    }
}

struct SaturationBrightnessPad: View {
    let hsb: LColor.HSB
    let onChange: (LColor.HSB) -> Void
    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: [.white, LColor(hsb: .init(hue: hsb.hue, saturation: 1, brightness: 1, alpha: 1)).swiftUI], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                Circle().stroke(Color.white, lineWidth: 2).frame(width: 12, height: 12).shadow(radius: 1)
                    .position(x: hsb.saturation * g.size.width, y: (1 - hsb.brightness) * g.size.height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                var x = hsb
                x.saturation = min(max(d.location.x / g.size.width, 0), 1); x.brightness = min(max(1 - d.location.y / g.size.height, 0), 1)
                onChange(x)
            })
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Saturation and brightness"))
        .accessibilityValue(Text("saturation \(Int(hsb.saturation * 100)) percent, brightness \(Int(hsb.brightness * 100)) percent"))
        .accessibilityAdjustableAction { d in var x = hsb; x.brightness = min(max(x.brightness + (d == .increment ? 0.05 : -0.05), 0), 1); onChange(x) }
    }
}

struct HueStrip: View {
    let hue: Double
    let onChange: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .top) {
                LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 1 / 6).map { LColor(hsb: .init(hue: $0, saturation: 1, brightness: 1, alpha: 1)).swiftUI }, startPoint: .top, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 2).frame(height: 5).offset(y: hue * g.size.height - 2.5).shadow(radius: 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in onChange(min(max(d.location.y / g.size.height, 0), 0.999)) })
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Hue"))
        .accessibilityValue(Text("\(Int(hue * 360)) degrees"))
        .accessibilityAdjustableAction { d in onChange((hue + (d == .increment ? 1.0 / 36 : -1.0 / 36) + 1).truncatingRemainder(dividingBy: 1)) }
    }
}

/// Brush preset browser: search, favorites, groups, tags, preview, import/export.
struct BrushesPanel: View {
    @Bindable var state: EditorState
    @State private var query = ""
    @State private var favoritesOnly = false
    var store: PresetStore { PresetStore.shared }

    var presets: [BrushPreset] {
        store.brushes.filter { p in
            (query.isEmpty || p.name.localizedCaseInsensitiveContains(query) || p.tags.contains { $0.localizedCaseInsensitiveContains(query) } || p.group.localizedCaseInsensitiveContains(query))
                && (!favoritesOnly || p.isFavorite)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search Brushes", text: $query).textFieldStyle(.roundedBorder).controlSize(.small).accessibilityIdentifier("brushSearch")
                Toggle(isOn: $favoritesOnly) { Image(systemName: favoritesOnly ? "star.fill" : "star") }.toggleStyle(.button).controlSize(.small).help("Favorites Only")
                Menu {
                    Button("Save Current Brush…") { if let n = PresetStore.promptName(String(localized: "Save Brush")) { store.addBrush(name: n, tool: state.tool.brushMode != nil ? state.tool : .brush, settings: state.brush) } }
                    Divider()
                    Button("Import Presets…") { AppActions.importPresets() }
                    Button("Export My Presets…") { store.exportAll() }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.button).fixedSize().accessibilityLabel(Text("Brush options"))
            }
            .padding(8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(Set(presets.map(\.group))).sorted(), id: \.self) { group in
                        Text(group).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8).padding(.horizontal, 10)
                        ForEach(presets.filter { $0.group == group }) { p in
                            Button { apply(p) } label: {
                                HStack {
                                    BrushPreview(settings: p.settings, color: .black).frame(width: 90, height: 26)
                                    VStack(alignment: .leading) {
                                        Text(p.name).font(.callout)
                                        Text(p.tags.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button { store.toggleFavorite(p) } label: { Image(systemName: p.isFavorite ? "star.fill" : "star").foregroundStyle(p.isFavorite ? .yellow : .secondary) }
                                        .buttonStyle(.plain).accessibilityLabel(Text(p.isFavorite ? "Remove from favorites" : "Add to favorites"))
                                }
                                .padding(.horizontal, 10).padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Brush \(p.name)"))
                            .contextMenu {
                                if !p.isBuiltIn {
                                    Button("Rename…") { if let n = PresetStore.promptName(String(localized: "Rename Brush"), initial: p.name) { store.renameBrush(p, to: n) } }
                                    Button("Delete", role: .destructive) { store.deleteBrush(p) }
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            Divider()
            BrushSettingsEditor(state: state).padding(10)
        }
    }

    func apply(_ p: BrushPreset) {
        let tool = ToolKind(rawValue: p.tool) ?? .brush
        state.brushByTool[tool] = p.settings
        state.tool = tool
    }
}

/// Detailed brush dynamics.
struct BrushSettingsEditor: View {
    @Bindable var state: EditorState
    var body: some View {
        DisclosureGroup("Brush Settings") {
            VStack(alignment: .leading, spacing: 6) {
                BrushPreview(settings: state.brush, color: state.foreground).frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                s(String(localized: "Size"), \.size, 1...1000)
                s(String(localized: "Hardness"), \.hardness, 0...1)
                s(String(localized: "Opacity"), \.opacity, 0...1)
                s(String(localized: "Flow"), \.flow, 0.01...1)
                s(String(localized: "Spacing"), \.spacing, 0.01...2)
                s(String(localized: "Scatter"), \.scatter, 0...5)
                s(String(localized: "Angle"), \.angle, -180...180)
                s(String(localized: "Roundness"), \.roundness, 0.05...1)
                s(String(localized: "Size Jitter"), \.sizeJitter, 0...1)
                s(String(localized: "Opacity Jitter"), \.opacityJitter, 0...1)
                s(String(localized: "Wetness"), \.wetness, 0...1)
                s(String(localized: "Smoothing"), \.smoothing, 0...0.95)
                Picker("Texture", selection: Binding(get: { state.brush.texture }, set: { var b = state.brush; b.texture = $0; state.brush = b })) { ForEach(BrushTexture.allCases) { Text($0.displayName).tag($0) } }
                s(String(localized: "Texture Depth"), \.textureDepth, 0...1)
                t(String(localized: "Build Up (Airbrush)"), \.buildup)
                t(String(localized: "Pressure Controls Size"), \.pressureSize)
                t(String(localized: "Pressure Controls Opacity"), \.pressureOpacity)
                t(String(localized: "Pressure Controls Flow"), \.pressureFlow)
                t(String(localized: "Tilt Controls Angle"), \.tiltAngle)
                t(String(localized: "Anti-aliased"), \.antiAlias)
                t(String(localized: "Pixel-Perfect Lines"), \.pixelPerfect)
            }
        }
        .font(.callout)
    }
    func s(_ title: String, _ kp: WritableKeyPath<BrushSettings, Double>, _ r: ClosedRange<Double>) -> some View {
        ParamSlider(title: title, value: Binding(get: { state.brush[keyPath: kp] }, set: { var b = state.brush; b[keyPath: kp] = $0; state.brush = b }), range: r, defaultValue: BrushSettings()[keyPath: kp])
    }
    func t(_ title: String, _ kp: WritableKeyPath<BrushSettings, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { state.brush[keyPath: kp] }, set: { var b = state.brush; b[keyPath: kp] = $0; state.brush = b }))
    }
}

/// Live brush stroke preview rendered with the real brush engine.
struct BrushPreview: View {
    let settings: BrushSettings
    let color: LColor
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high) } else { Color.clear }
        }
        .task(id: settings) { image = BrushPreviewRenderer.render(settings, color: color) }
        .accessibilityHidden(true)
    }
}

@MainActor
enum BrushPreviewRenderer {
    static var cache: [BrushSettings: NSImage] = [:]
    static func render(_ s: BrushSettings, color: LColor) -> NSImage? {
        if let c = cache[s] { return c }
        let m = DocumentModel(canvas: CanvasSpec(width: 180, height: 52))
        let id = m.addEmptyRasterLayer()
        var b = s
        b.size = min(max(s.size, 2), 34); b.smoothing = 0
        let mode: BrushMode = b.pixelPerfect ? .pixel : .paint
        guard let stroke = BrushStroke(model: m, layerID: id, mode: mode, settings: b, color: color) else { return nil }
        for i in 0...60 {
            let t = Double(i) / 60
            stroke.add(StrokeSample(point: CGPoint(x: 14 + t * 152, y: 26 + sin(t * .pi * 2) * 12), pressure: 0.3 + 0.7 * sin(t * .pi)))
        }
        stroke.finish()
        guard let rid = m.layer(id)?.content.rasterID, let cg = m.rasters[rid]?.makeCGImage(colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: 90, height: 26))
        if cache.count > 200 { cache.removeAll() }
        cache[s] = img
        return img
    }
}

/// History with named operations; clicking an entry moves the document to that state.
struct HistoryPanel: View {
    @Bindable var state: EditorState
    var body: some View {
        let h = state.model.history
        VStack(spacing: 0) {
            List {
                Button { state.model.revertHistory(to: 0) } label: {
                    Label("Opened", systemImage: "doc").foregroundStyle(h.cursor == 0 ? Color.accentColor : .primary)
                }.buttonStyle(.plain)
                ForEach(Array(h.entries.enumerated()), id: \.element.id) { i, e in
                    Button { state.model.revertHistory(to: i + 1) } label: {
                        HStack {
                            Text(e.name).foregroundStyle(i + 1 > h.cursor ? .secondary : .primary).strikethrough(i + 1 > h.cursor)
                            Spacer()
                            if i + 1 == h.cursor { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityLabel(Text("Current state")) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(e.name)\(i + 1 > h.cursor ? ", undone" : "")"))
                    .accessibilityIdentifier("history-\(i)")
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Text("\(h.entries.count) steps · \(ByteCountFormatter.string(fromByteCount: Int64(h.totalBytes), countStyle: .memory))").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Clear History") { state.model.clearHistory() }.controlSize(.small)
            }.padding(6)
        }
        .accessibilityIdentifier("historyPanel")
    }
}

/// Quick export presets and access to the full export sheet.
struct ExportPanel: View {
    @Bindable var state: EditorState
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Button { state.sheet = .export } label: { Label("Export…", systemImage: "arrow.up.doc").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                PanelSectionHeader(String(localized: "Quick Export"), systemImage: "bolt")
                ForEach(PresetStore.shared.exportPresets) { p in
                    Button { EditorCommands.quickExport(state, preset: p) } label: {
                        HStack { Text(p.name).lineLimit(1); Spacer(); Text(p.options.format.displayName).font(.caption).foregroundStyle(.secondary) }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(!p.options.format.isAvailable)
                }
                PanelSectionHeader(String(localized: "Slices"), systemImage: "square.split.diagonal")
                if state.model.canvas.slices.isEmpty { Text("Use the Slice tool to mark export regions.").font(.caption).foregroundStyle(.secondary) }
                ForEach(state.model.canvas.slices) { s in
                    HStack {
                        Text(s.name); Spacer(); Text("\(Int(s.rect.width))×\(Int(s.rect.height))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button(role: .destructive) { var c = state.model.canvas; c.slices.removeAll { $0.id == s.id }; state.model.perform(String(localized: "Delete Slice")) { state.model.setCanvas(c) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                }
                PanelSectionHeader(String(localized: "Share"), systemImage: "square.and.arrow.up")
                HStack {
                    Button("Save to Photos…") { AppActions.saveToPhotos(state) }
                    Button("Print…") { AppActions.print(state) }
                }.controlSize(.small)
            }
            .padding(10)
        }
    }
}

/// Overview of the whole canvas with the visible area.
struct NavigatorPanel: View {
    @Bindable var state: EditorState
    @State private var thumb: NSImage?
    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { g in
                ZStack {
                    CheckerboardView()
                    if let thumb { Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit) }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .aspectRatio(CGFloat(state.model.canvas.width) / CGFloat(max(state.model.canvas.height, 1)), contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(Text("Navigator preview"))
            Slider(value: Binding(get: { log2(state.zoom) }, set: { state.zoom = pow(2, $0) }), in: -6...6) { Text("Zoom") }
                .accessibilityLabel(Text("Zoom"))
            Text("\(Int(state.zoom * 100))%").font(.caption.monospacedDigit())
            Spacer()
        }
        .padding(10)
        .task(id: state.model.renderRevision) {
            try? await Task.sleep(for: .milliseconds(300))
            let snap = state.model.snapshot()
            let cg = await Task.detached { ThumbnailCache.documentThumbnail(snap, maxSide: 400) }.value
            if let cg { thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
        }
    }
}
