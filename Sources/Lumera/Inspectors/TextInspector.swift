import SwiftUI
import AppKit
import CoreText
import LumeraKit

/// Typography controls for text layers: font, size, color, spacing, OpenType features,
/// variable axes, layout modes (point, box, path, circle), styles and conversions.
struct TextInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let content: TextContent
    @State private var families: [String] = []
    @State private var showGlyphs = false
    var model: DocumentModel { state.model }
    var attrs: TextAttributes { content.runs.first?.attributes ?? TextAttributes() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelSectionHeader(String(localized: "Typography"), systemImage: "textformat")
            let missing = TextEngine.missingFonts(content)
            if !missing.isEmpty {
                Label("Missing font: \(missing.joined(separator: ", ")). A substitute is shown; choose an installed font to replace it.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .accessibilityIdentifier("missingFontWarning")
            }
            HStack {
                Picker("Font", selection: Binding(get: { attrs.fontFamily }, set: { fam in
                    let face = TextEngine.faces(ofFamily: fam).first { ["regular", "roman", "book", "medium"].contains($0.style.lowercased()) } ?? TextEngine.faces(ofFamily: fam).first
                    apply { $0.fontFamily = fam; $0.fontName = face?.postScript ?? fam }
                })) {
                    ForEach(families.isEmpty ? [attrs.fontFamily] : families, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("fontFamilyPicker")
            }
            Picker("Style", selection: Binding(get: { attrs.fontName }, set: { ps in apply { $0.fontName = ps } })) {
                ForEach(TextEngine.faces(ofFamily: attrs.fontFamily), id: \.postScript) { Text($0.style).tag($0.postScript) }
                if TextEngine.faces(ofFamily: attrs.fontFamily).isEmpty { Text(attrs.fontName).tag(attrs.fontName) }
            }
            HStack {
                NumField(label: String(localized: "Size"), value: attrs.size) { v in apply { $0.size = min(max(v, 1), 5000) } }
                ColorSwatchButton(color: attrs.color, size: 22) { c in apply { $0.color = c } }.accessibilityLabel(Text("Text color"))
            }
            ParamSlider(title: String(localized: "Tracking"), value: bind(\.tracking), range: -200...800, unit: "‰", defaultValue: 0, onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Leading"), value: Binding(get: { content.paragraph.lineHeightMultiple }, set: { v in applyPara { $0.lineHeightMultiple = v } }), range: 0.5...3, defaultValue: 1, onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Baseline Shift"), value: bind(\.baselineShift), range: -200...200, unit: "pt", defaultValue: 0, onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Kerning"), value: Binding(get: { attrs.kerning ?? 0 }, set: { v in apply { $0.kerning = v == 0 ? nil : v } }), range: -50...50, unit: "pt", defaultValue: 0)
            ParamSlider(title: String(localized: "Paragraph Spacing"), value: Binding(get: { content.paragraph.paragraphSpacing }, set: { v in applyPara { $0.paragraphSpacing = v } }), range: 0...200, unit: "pt", defaultValue: 0)
            Picker("Alignment", selection: Binding(get: { content.paragraph.alignment }, set: { a in applyPara { $0.alignment = a } })) {
                Image(systemName: "text.alignleft").tag(LumeraKit.TextAlignment.left).accessibilityLabel(Text("Left"))
                Image(systemName: "text.aligncenter").tag(LumeraKit.TextAlignment.center).accessibilityLabel(Text("Center"))
                Image(systemName: "text.alignright").tag(LumeraKit.TextAlignment.right).accessibilityLabel(Text("Right"))
                Image(systemName: "text.justify").tag(LumeraKit.TextAlignment.justified).accessibilityLabel(Text("Justified"))
            }.pickerStyle(.segmented)
            HStack {
                Toggle("Underline", isOn: Binding(get: { attrs.underline }, set: { v in apply { $0.underline = v } })).toggleStyle(.button)
                Toggle("Strikethrough", isOn: Binding(get: { attrs.strikethrough }, set: { v in apply { $0.strikethrough = v } })).toggleStyle(.button)
            }.controlSize(.small)
            HStack {
                Picker("Case", selection: Binding(get: { attrs.capitalization }, set: { v in apply { $0.capitalization = v } })) {
                    Text("As Typed").tag(TextCapitalization.none); Text("ALL CAPS").tag(TextCapitalization.allCaps); Text("Small Caps").tag(TextCapitalization.smallCaps)
                    Text("lowercase").tag(TextCapitalization.lowercase); Text("Title Case").tag(TextCapitalization.titleCase)
                }
                Picker("Position", selection: Binding(get: { attrs.baselineMode }, set: { v in apply { $0.baselineMode = v } })) {
                    Text("Normal").tag(BaselineMode.normal); Text("Superscript").tag(BaselineMode.superscript); Text("Subscript").tag(BaselineMode.subscript)
                }
            }.controlSize(.small)
            Picker("Ligatures", selection: Binding(get: { attrs.ligatures }, set: { v in apply { $0.ligatures = v } })) {
                Text("None").tag(0); Text("Standard").tag(1); Text("All").tag(2)
            }.controlSize(.small)
            featuresSection
            axesSection
            layoutSection
            PanelSectionHeader(String(localized: "Styles"), systemImage: "textformat.alt")
            Menu("Apply Text Style") {
                ForEach(PresetStore.shared.textStyles) { s in Button(s.name) { applyStyle(s) } }
                Divider()
                Button("Save Current Style…") { if let n = PresetStore.promptName(String(localized: "Save Text Style")) { PresetStore.shared.addTextStyle(name: n, attributes: attrs, paragraph: content.paragraph) } }
            }.fixedSize()
            HStack {
                Button("Glyphs…") { showGlyphs = true }
                Button("Convert to Shape") { model.convertToVector(layerID) }
                Button("Rasterize") { model.rasterize(layerID) }
            }.controlSize(.small)
            .popover(isPresented: $showGlyphs) { GlyphBrowser(fontName: attrs.fontName) { g in insertText(g) } }
        }
        .task { if families.isEmpty { families = await Task.detached { TextEngine.availableFamilies() }.value } }
    }

    @ViewBuilder var featuresSection: some View {
        let supported = TextEngine.openTypeFeatures(attrs.fontName)
        let common: [(String, String)] = [("onum", String(localized: "Oldstyle Figures")), ("lnum", String(localized: "Lining Figures")), ("tnum", String(localized: "Tabular Figures")),
                                          ("frac", String(localized: "Fractions")), ("smcp", String(localized: "Small Capitals")), ("swsh", String(localized: "Swashes")),
                                          ("salt", String(localized: "Stylistic Alternates")), ("ss01", String(localized: "Stylistic Set 1")), ("ss02", String(localized: "Stylistic Set 2")),
                                          ("zero", String(localized: "Slashed Zero")), ("case", String(localized: "Case-Sensitive Forms"))]
        let available = common.filter { supported.contains($0.0) }
        if !available.isEmpty {
            DisclosureGroup("OpenType Features") {
                ForEach(available, id: \.0) { f in
                    Toggle(f.1, isOn: Binding(get: { (attrs.features[f.0] ?? 0) != 0 }, set: { v in apply { $0.features[f.0] = v ? 1 : nil } }))
                }
            }
        }
    }

    @ViewBuilder var axesSection: some View {
        let axes = TextEngine.variationAxes(attrs.fontName)
        if !axes.isEmpty {
            DisclosureGroup("Variable Font Axes") {
                ForEach(axes, id: \.tag) { a in
                    ParamSlider(title: a.name, value: Binding(get: { attrs.variations[a.tag] ?? a.def }, set: { v in apply { $0.variations[a.tag] = v } }), range: a.min...max(a.max, a.min + 0.01), defaultValue: a.def,
                                onEditingChanged: { if !$0 { model.endCoalescing() } })
                }
            }
        }
    }

    @ViewBuilder var layoutSection: some View {
        PanelSectionHeader(String(localized: "Layout"), systemImage: "text.below.photo")
        Picker("Mode", selection: Binding(get: { modeIndex }, set: { setMode($0) })) {
            Text("Point").tag(0); Text("Box").tag(1); Text("Circle").tag(2); Text("On Path").tag(3)
        }.pickerStyle(.segmented)
        switch content.mode {
        case .box(let r):
            HStack {
                NumField(label: "W", value: Double(r.width)) { v in setModeValue(.box(frame: CGRect(x: r.minX, y: r.minY, width: max(10, CGFloat(v)), height: r.height))) }
                NumField(label: "H", value: Double(r.height)) { v in setModeValue(.box(frame: CGRect(x: r.minX, y: r.minY, width: r.width, height: max(10, CGFloat(v))))) }
            }
            Stepper("Columns: \(content.paragraph.columns)", value: Binding(get: { content.paragraph.columns }, set: { v in applyPara { $0.columns = v } }), in: 1...8)
            if TextEngine.layout(content).overflow { Label("Text overflows the box.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
        case .circle(let c, let r, let start, let inside):
            ParamSlider(title: String(localized: "Radius"), value: Binding(get: { r }, set: { v in setModeValue(.circle(center: c, radius: v, startAngle: start, inside: inside)) }), range: 10...3000, unit: "px")
            ParamSlider(title: String(localized: "Start Angle"), value: Binding(get: { start }, set: { v in setModeValue(.circle(center: c, radius: r, startAngle: v, inside: inside)) }), range: -180...180, unit: "°")
            Toggle("Text Inside Circle", isOn: Binding(get: { inside }, set: { v in setModeValue(.circle(center: c, radius: r, startAngle: start, inside: v)) }))
        case .onPath(let p, let off):
            ParamSlider(title: String(localized: "Start Offset"), value: Binding(get: { off }, set: { v in setModeValue(.onPath(path: p, offset: v)) }), range: 0...1)
            Button("Use Shape Below as Path") { useShapeBelowAsPath() }.controlSize(.small)
        case .point: EmptyView()
        }
    }

    var modeIndex: Int { switch content.mode { case .point: return 0; case .box: return 1; case .circle: return 2; case .onPath: return 3 } }

    func setMode(_ i: Int) {
        let b = TextEngine.bounds(content)
        switch i {
        case 1: setModeValue(.box(frame: CGRect(x: b.minX, y: b.minY, width: max(200, b.width), height: max(100, b.height * 1.5))))
        case 2: setModeValue(.circle(center: CGPoint(x: b.midX, y: b.midY + max(b.width, 200) / 2), radius: Double(max(b.width, 200)) / 2, startAngle: -60, inside: false))
        case 3:
            let path = VectorPath(subpaths: [SubPath(nodes: [PathNode(CGPoint(x: b.minX, y: b.maxY), out: CGPoint(x: b.minX + b.width / 3, y: b.minY - 60)),
                                                             PathNode(CGPoint(x: b.maxX + 40, y: b.maxY), in: CGPoint(x: b.minX + b.width * 2 / 3, y: b.minY - 60))], isClosed: false)])
            setModeValue(.onPath(path: path, offset: 0))
        default: setModeValue(.point(origin: b.origin))
        }
    }

    func setModeValue(_ m: TextLayoutMode) {
        var t = content; t.mode = m
        model.perform(String(localized: "Text Layout"), coalesce: "textmode:\(layerID)") { model.updateLayer(layerID) { $0.content = .text(t) } }
    }

    func useShapeBelowAsPath() {
        let sibs = model.siblings(of: layerID)
        guard let i = sibs.firstIndex(of: layerID), i > 0, case .vector(let v)? = model.layer(sibs[i - 1])?.content else {
            state.showToast(String(localized: "Put a shape directly below the text layer to use its outline as the path."), symbol: "info.circle"); return
        }
        let path = v.path.applying(model.canvasTransform(of: sibs[i - 1])).applying(model.canvasTransform(of: layerID).inverted())
        setModeValue(.onPath(path: path, offset: 0))
    }

    func bind(_ kp: WritableKeyPath<TextAttributes, Double>) -> Binding<Double> {
        Binding(get: { attrs[keyPath: kp] }, set: { v in apply(live: true) { $0[keyPath: kp] = v } })
    }

    func apply(live: Bool = false, _ f: (inout TextAttributes) -> Void) {
        var t = content
        t.updateAllRuns(f)
        model.perform(String(localized: "Format Text"), coalesce: live ? "textattr:\(layerID)" : nil) { model.updateLayer(layerID) { $0.content = .text(t) } }
        if !live { model.endCoalescing() }
        state.textDefaults = t.runs.first?.attributes ?? state.textDefaults
    }

    func applyPara(_ f: (inout ParagraphAttributes) -> Void) {
        var t = content; f(&t.paragraph)
        model.perform(String(localized: "Format Paragraph"), coalesce: "textpara:\(layerID)") { model.updateLayer(layerID) { $0.content = .text(t) } }
    }

    func applyStyle(_ s: TextStylePreset) {
        var t = content
        t.updateAllRuns { a in let color = a.color; a = s.attributes; a.color = color }
        t.paragraph = s.paragraph
        model.perform(String(localized: "Apply Text Style")) { model.updateLayer(layerID) { $0.content = .text(t) } }
    }

    func insertText(_ s: String) {
        var t = content
        if t.runs.isEmpty { t.runs = [TextRun(s, attrs)] } else { t.runs[t.runs.count - 1].text += s }
        model.perform(String(localized: "Insert Glyph")) { model.updateLayer(layerID) { $0.content = .text(t) } }
    }
}

/// Browses a font's glyphs and inserts the chosen character.
struct GlyphBrowser: View {
    let fontName: String
    let insert: (String) -> Void
    @State private var chars: [String] = []
    var body: some View {
        VStack(alignment: .leading) {
            Text("Glyphs — \(fontName)").font(.headline)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34)), count: 10), spacing: 4) {
                    ForEach(chars, id: \.self) { c in
                        Button { insert(c) } label: { Text(c).font(.custom(fontName, size: 20)).frame(width: 34, height: 34) }
                            .buttonStyle(.bordered).accessibilityLabel(Text("Insert \(c)"))
                    }
                }
            }
            .frame(width: 400, height: 320)
        }
        .padding()
        .task {
            let name = fontName
            chars = await Task.detached { GlyphBrowser.characters(name) }.value
        }
    }

    nonisolated static func characters(_ fontName: String) -> [String] {
        let font = CTFontCreateWithName(fontName as CFString, 12, nil)
        guard let set = CTFontCopyCharacterSet(font) as CharacterSet? else { return [] }
        var out: [String] = []
        for plane in [0] {
            for v in (plane * 0x10000)..<(plane * 0x10000 + 0x3000) {
                guard let u = Unicode.Scalar(v), set.contains(u), !CharacterSet.controlCharacters.contains(u), !CharacterSet.whitespacesAndNewlines.contains(u) else { continue }
                out.append(String(Character(u)))
                if out.count >= 1200 { return out }
            }
        }
        return out
    }
}
