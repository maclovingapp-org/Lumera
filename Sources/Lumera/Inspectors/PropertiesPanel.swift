import SwiftUI
import AppKit
import LumeraKit

/// Context-sensitive properties for the active layer (or the document when none).
struct PropertiesPanel: View {
    @Bindable var state: EditorState
    var model: DocumentModel { state.model }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let id = model.activeLayerID, let l = model.layer(id) {
                    header(l)
                    if !l.isAdjustmentLayer { TransformSection(state: state, layerID: id) }
                    switch l.content {
                    case .vector(let v): ShapeInspector(state: state, layerID: id, content: v)
                    case .text(let t): TextInspector(state: state, layerID: id, content: t)
                    case .raw(let r): RawInspector(state: state, layerID: id, content: r)
                    case .video(let v): VideoInspector(state: state, layerID: id, content: v)
                    case .placed(let p): PlacedInspector(state: state, layerID: id, content: p)
                    case .fill(let f): FillInspector(state: state, layerID: id, fill: f)
                    case .artboard(let a): ArtboardInspector(state: state, layerID: id, content: a)
                    case .group: Toggle("Pass Through (blend with layers below)", isOn: Binding(get: { l.blendMode == .passThrough }, set: { model.setBlendMode($0 ? .passThrough : .normal, for: [id]) }))
                    case .adjustment(let stack): AdjustmentStackEditor(state: state, layerID: id, stack: stack, isLayerStack: false)
                    case .raster(let rc):
                        if let r = model.rasters[rc.raster] {
                            LabeledContent("Pixels", value: "\(r.width) × \(r.height)")
                            LabeledContent("Memory", value: ByteCountFormatter.string(fromByteCount: Int64(r.allocatedBytes), countStyle: .memory))
                        }
                    }
                    if l.mask != nil { MaskInspector(state: state, layerID: id, mask: l.mask ?? LayerMask()) }
                    if l.liquify != nil || l.warp != nil || l.cornerPin != nil {
                        PanelSectionHeader(String(localized: "Distortions"), systemImage: "grid")
                        HStack {
                            if l.liquify != nil { Button("Reset Liquify") { model.perform(String(localized: "Reset Liquify")) { model.updateLayer(id) { $0.liquify = nil } } } }
                            if l.warp != nil { Button("Reset Warp") { model.perform(String(localized: "Reset Warp")) { model.updateLayer(id) { $0.warp = nil } } } }
                            if l.cornerPin != nil { Button("Reset Perspective") { model.perform(String(localized: "Reset Perspective")) { model.updateLayer(id) { $0.cornerPin = nil } } } }
                        }.controlSize(.small)
                    }
                } else {
                    DocumentInspector(state: state)
                }
            }
            .padding(12)
        }
        .accessibilityIdentifier("propertiesPanel")
    }

    func header(_ l: Layer) -> some View {
        HStack {
            Image(systemName: l.content.symbolName).foregroundStyle(.secondary)
            Text(l.name).font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(l.content.kindName).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Numeric position, size, rotation and flips.
struct TransformSection: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    var model: DocumentModel { state.model }

    var body: some View {
        let b = model.layerBounds(layerID)
        let t = model.layer(layerID)?.transform ?? .identity
        let rotation = atan2(Double(t.b), Double(t.a)) * 180 / .pi
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(String(localized: "Arrange"), systemImage: "arrow.up.and.down.and.arrow.left.and.right")
            if !b.isNull {
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        NumField(label: "X", value: Double(b.minX)) { v in model.translate([layerID], by: CGVector(dx: CGFloat(v) - b.minX, dy: 0)) }
                        NumField(label: "Y", value: Double(b.minY)) { v in model.translate([layerID], by: CGVector(dx: 0, dy: CGFloat(v) - b.minY)) }
                    }
                    GridRow {
                        NumField(label: "W", value: Double(b.width)) { v in scale(sx: CGFloat(v) / max(b.width, 1), sy: 1, b) }
                        NumField(label: "H", value: Double(b.height)) { v in scale(sx: 1, sy: CGFloat(v) / max(b.height, 1), b) }
                    }
                    GridRow {
                        NumField(label: "°", value: rotation.rounded()) { v in rotate(by: v - rotation, b) }
                        HStack(spacing: 4) {
                            Button { model.transformLayers([layerID], CGAffineTransform(scaleX: -1, y: 1), name: String(localized: "Flip Horizontal")) } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                                .help("Flip Horizontal").accessibilityLabel(Text("Flip horizontal"))
                            Button { model.transformLayers([layerID], CGAffineTransform(scaleX: 1, y: -1), name: String(localized: "Flip Vertical")) } label: { Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down") }
                                .help("Flip Vertical").accessibilityLabel(Text("Flip vertical"))
                            Button { model.transformLayers([layerID], CGAffineTransform(rotationAngle: .pi / 2), name: String(localized: "Rotate 90°")) } label: { Image(systemName: "rotate.right") }
                                .help("Rotate 90° Clockwise").accessibilityLabel(Text("Rotate 90 degrees"))
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    NumField(label: String(localized: "Skew X"), value: 0) { v in skew(x: v, y: 0, b) }
                    NumField(label: String(localized: "Skew Y"), value: 0) { v in skew(x: 0, y: v, b) }
                }
                Button("Reset Transform") {
                    model.perform(String(localized: "Reset Transform")) { model.updateLayer(layerID) { l in l.transform = CGAffineTransform(translationX: l.transform.tx, y: l.transform.ty); l.cornerPin = nil } }
                }.controlSize(.small)
            }
        }
    }

    func scale(sx: CGFloat, sy: CGFloat, _ b: CGRect) {
        let t = CGAffineTransform(translationX: -b.minX, y: -b.minY).concatenating(CGAffineTransform(scaleX: sx, y: sy)).concatenating(CGAffineTransform(translationX: b.minX, y: b.minY))
        model.perform(String(localized: "Resize Layer")) { model.updateLayer(layerID) { $0.transform = $0.transform.concatenating(t) } }
    }
    func rotate(by deg: Double, _ b: CGRect) {
        model.transformLayers([layerID], CGAffineTransform(rotationAngle: CGFloat(deg * .pi / 180)), name: String(localized: "Rotate"))
    }
    func skew(x: Double, y: Double, _ b: CGRect) {
        let t = CGAffineTransform(a: 1, b: CGFloat(tan(y * .pi / 180)), c: CGFloat(tan(x * .pi / 180)), d: 1, tx: 0, ty: 0)
        model.transformLayers([layerID], t, name: String(localized: "Skew"))
    }
}

/// Compact numeric field with a leading label; commits on Return.
struct NumField: View {
    let label: String
    let value: Double
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(minWidth: 12)
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder).controlSize(.small).frame(minWidth: 54)
                .focused($focused)
                .onSubmit { if let v = Double(text.replacingOccurrences(of: ",", with: ".")), v.isFinite { commit(v) } }
                .accessibilityLabel(Text(label))
        }
        .onAppear { text = fmt(value) }
        .onChange(of: value) { _, v in if !focused { text = fmt(v) } }
    }
    func fmt(_ v: Double) -> String { abs(v - v.rounded()) < 0.005 ? String(Int(v.rounded())) : String(format: "%.1f", v) }
}

/// Parametric shape options, fills and strokes.
struct ShapeInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let content: VectorContent
    var model: DocumentModel { state.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelSectionHeader(content.shape.displayName, systemImage: "square.on.circle")
            parametric
            PanelSectionHeader(String(localized: "Fill"), systemImage: "drop.fill", trailing: AnyView(Button { var v = content; v.fills.append(FillStyle(paint: .color(state.foreground))); set(v) } label: { Image(systemName: "plus") }.buttonStyle(.borderless).accessibilityLabel(Text("Add fill"))))
            ForEach(Array(content.fills.enumerated()), id: \.element.id) { i, f in
                PaintRow(paint: f.paint, enabled: f.isEnabled, opacity: f.opacity,
                         onChange: { p in var v = content; v.fills[i].paint = p; set(v) },
                         onEnabled: { e in var v = content; v.fills[i].isEnabled = e; set(v) },
                         onOpacity: { o in var v = content; v.fills[i].opacity = o; set(v, live: true) },
                         onRemove: { var v = content; v.fills.remove(at: i); set(v) })
            }
            PanelSectionHeader(String(localized: "Stroke"), systemImage: "pencil.line", trailing: AnyView(Button { var v = content; v.strokes.append(LumeraKit.StrokeStyle(paint: .color(state.foreground), width: 4)); set(v) } label: { Image(systemName: "plus") }.buttonStyle(.borderless).accessibilityLabel(Text("Add stroke"))))
            ForEach(Array(content.strokes.enumerated()), id: \.element.id) { i, s in
                StrokeEditor(stroke: s, isOpen: content.path.subpaths.contains { !$0.isClosed }) { ns, live in var v = content; v.strokes[i] = ns; set(v, live: live) } onRemove: { var v = content; v.strokes.remove(at: i); set(v) }
            }
            HStack {
                Button("Convert to Path") { model.convertToVector(layerID) }
                Button("Outline Stroke") { model.outlineStroke(layerID) }.disabled(content.strokes.isEmpty)
            }.controlSize(.small)
            Menu("Save to Shape Library") {
                Button("Save…") { if let name = PresetStore.promptName(String(localized: "Save Shape")) { ShapeCollection.shared.add(name: name, path: content.path) } }
            }.controlSize(.small).fixedSize()
        }
    }

    func set(_ v: VectorContent, live: Bool = false) {
        model.perform(String(localized: "Edit Shape"), coalesce: live ? "shape:\(layerID)" : nil) { model.updateLayer(layerID) { $0.content = .vector(v) } }
        if !live { model.endCoalescing() }
    }

    @ViewBuilder var parametric: some View {
        switch content.shape {
        case .rectangle(let r):
            ParamSlider(title: String(localized: "Corner Radius"), value: Binding(get: { r }, set: { var v = content; v.shape = .rectangle(cornerRadius: $0); set(v, live: true) }), range: 0...500, unit: "px", onEditingChanged: { if !$0 { model.endCoalescing() } })
        case .polygon(let n):
            Stepper("Sides: \(n)", value: Binding(get: { n }, set: { var v = content; v.shape = .polygon(sides: $0); set(v) }), in: 3...64)
        case .star(let n, let inner):
            Stepper("Points: \(n)", value: Binding(get: { n }, set: { var v = content; v.shape = .star(points: $0, innerRatio: inner); set(v) }), in: 3...64)
            ParamSlider(title: String(localized: "Inner Radius"), value: Binding(get: { inner }, set: { var v = content; v.shape = .star(points: n, innerRatio: $0); set(v, live: true) }), range: 0.05...0.95, onEditingChanged: { if !$0 { model.endCoalescing() } })
        case .arrow(let head, let shaft):
            ParamSlider(title: String(localized: "Head Length"), value: Binding(get: { head }, set: { var v = content; v.shape = .arrow(headLength: $0, shaftWidth: shaft); set(v, live: true) }), range: 1...1000, onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Shaft Width"), value: Binding(get: { shaft }, set: { var v = content; v.shape = .arrow(headLength: head, shaftWidth: $0); set(v, live: true) }), range: 0.05...1, onEditingChanged: { if !$0 { model.endCoalescing() } })
        case .speechBubble(let r, let tail):
            ParamSlider(title: String(localized: "Corner Radius"), value: Binding(get: { r }, set: { var v = content; v.shape = .speechBubble(cornerRadius: $0, tailPosition: tail); set(v, live: true) }), range: 0...300, onEditingChanged: { if !$0 { model.endCoalescing() } })
            ParamSlider(title: String(localized: "Tail Position"), value: Binding(get: { tail }, set: { var v = content; v.shape = .speechBubble(cornerRadius: r, tailPosition: $0); set(v, live: true) }), range: 0.1...0.9, onEditingChanged: { if !$0 { model.endCoalescing() } })
        case .path:
            LabeledContent("Points", value: "\(content.path.nodeCount)")
            Picker("Fill Rule", selection: Binding(get: { content.customPath.fillRule }, set: { var v = content; v.customPath.fillRule = $0; set(v) })) {
                Text("Non-Zero").tag(FillRule.nonZero); Text("Even-Odd").tag(FillRule.evenOdd)
            }.controlSize(.small)
        default: EmptyView()
        }
    }
}

/// Edits a paint (solid color, gradient or image).
struct PaintRow: View {
    let paint: Paint
    let enabled: Bool
    let opacity: Double
    let onChange: (Paint) -> Void
    let onEnabled: @MainActor (Bool) -> Void
    let onOpacity: @MainActor (Double) -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("", isOn: Binding(get: { enabled }, set: onEnabled)).labelsHidden().toggleStyle(.checkbox).accessibilityLabel(Text("Enabled"))
                Picker("", selection: Binding(get: { kind }, set: { k in
                    switch k {
                    case 1: onChange(.gradient(.twoColor(currentColor, .white)))
                    default: onChange(.color(currentColor))
                    }
                })) { Text("Color").tag(0); Text("Gradient").tag(1); if case .image = paint { Text("Image").tag(2) } }
                .labelsHidden().controlSize(.small).fixedSize()
                if case .color(let c) = paint { ColorSwatchButton(color: c, size: 20) { onChange(.color($0)) }; Text(c.hexString).font(.caption.monospaced()).foregroundStyle(.secondary) }
                Spacer()
                Button(role: .destructive, action: onRemove) { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel(Text("Remove"))
            }
            if case .gradient(let g) = paint {
                GradientStopsEditor(spec: Binding(get: { g }, set: { onChange(.gradient($0)) })).frame(height: 22)
                Picker("Type", selection: Binding(get: { g.type }, set: { var n = g; n.type = $0; onChange(.gradient(n)) })) { ForEach(GradientType.allCases) { Text($0.displayName).tag($0) } }.controlSize(.small)
            }
            ParamSlider(title: String(localized: "Opacity"), value: Binding(get: { opacity }, set: onOpacity), range: 0...1, defaultValue: 1)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
    var kind: Int { switch paint { case .color: return 0; case .gradient: return 1; case .image: return 2 } }
    var currentColor: LColor { if case .color(let c) = paint { return c }; if case .gradient(let g) = paint { return g.color(at: 0) }; return .black }
}

struct StrokeEditor: View {
    let stroke: LumeraKit.StrokeStyle
    let isOpen: Bool
    let onChange: (LumeraKit.StrokeStyle, Bool) -> Void
    let onRemove: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PaintRow(paint: stroke.paint, enabled: stroke.isEnabled, opacity: stroke.opacity,
                     onChange: { p in var s = stroke; s.paint = p; onChange(s, false) }, onEnabled: { e in var s = stroke; s.isEnabled = e; onChange(s, false) },
                     onOpacity: { o in var s = stroke; s.opacity = o; onChange(s, true) }, onRemove: onRemove)
            ParamSlider(title: String(localized: "Width"), value: Binding(get: { stroke.width }, set: { var s = stroke; s.width = $0; onChange(s, true) }), range: 0...200, unit: "px", defaultValue: 2)
            HStack {
                Picker("Align", selection: Binding(get: { stroke.alignment }, set: { var s = stroke; s.alignment = $0; onChange(s, false) })) {
                    Text("Center").tag(StrokeAlignment.center); Text("Inside").tag(StrokeAlignment.inside); Text("Outside").tag(StrokeAlignment.outside)
                }
                Picker("Cap", selection: Binding(get: { stroke.cap }, set: { var s = stroke; s.cap = $0; onChange(s, false) })) {
                    Text("Butt").tag(LineCapStyle.butt); Text("Round").tag(LineCapStyle.round); Text("Square").tag(LineCapStyle.square)
                }
            }.controlSize(.small)
            HStack {
                Picker("Join", selection: Binding(get: { stroke.join }, set: { var s = stroke; s.join = $0; onChange(s, false) })) {
                    Text("Miter").tag(LineJoinStyle.miter); Text("Round").tag(LineJoinStyle.round); Text("Bevel").tag(LineJoinStyle.bevel)
                }
                Picker("Dash", selection: Binding(get: { stroke.dash.isEmpty ? 0 : (stroke.dash.first ?? 0) > stroke.width * 2 ? 2 : 1 }, set: { k in
                    var s = stroke
                    s.dash = k == 0 ? [] : (k == 1 ? [s.width, s.width * 1.5] : [s.width * 4, s.width * 2])
                    onChange(s, false)
                })) { Text("Solid").tag(0); Text("Dotted").tag(1); Text("Dashed").tag(2) }
            }.controlSize(.small)
            if isOpen {
                HStack {
                    Picker("Start", selection: Binding(get: { stroke.startArrow }, set: { var s = stroke; s.startArrow = $0; onChange(s, false) })) { ForEach(ArrowHead.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                    Picker("End", selection: Binding(get: { stroke.endArrow }, set: { var s = stroke; s.endArrow = $0; onChange(s, false) })) { ForEach(ArrowHead.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                }.controlSize(.small)
            }
        }
    }
}

/// Reusable user shape collection.
@MainActor
final class ShapeCollection {
    static let shared = ShapeCollection()
    struct Item: Codable, Identifiable { var id = UUID(); var name: String; var path: VectorPath }
    private(set) var items: [Item] = []
    private let key = "LumeraShapeCollection"
    init() { if let d = UserDefaults.standard.data(forKey: key), let i = try? JSONDecoder().decode([Item].self, from: d) { items = i } }
    func add(name: String, path: VectorPath) {
        // Normalize into a unit box so shapes can be dropped at any size.
        let b = path.bounds
        let s = 100 / max(b.width, b.height, 1)
        items.append(Item(name: name, path: path.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY).concatenating(CGAffineTransform(scaleX: s, y: s)))))
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) }
    }
    func remove(_ id: UUID) { items.removeAll { $0.id == id }; if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) } }
}

/// Mask density, feather, invert and link.
struct MaskInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let mask: LayerMask
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(String(localized: "Mask"), systemImage: "circle.lefthalf.filled.inverse")
            Toggle("Enabled", isOn: Binding(get: { mask.isEnabled }, set: { v in update(live: false) { $0.isEnabled = v } }))
            Toggle("Inverted", isOn: Binding(get: { mask.isInverted }, set: { v in update(live: false) { $0.isInverted = v } }))
            Toggle("Linked to Layer", isOn: Binding(get: { mask.isLinked }, set: { v in update(live: false) { $0.isLinked = v } }))
            ParamSlider(title: String(localized: "Density"), value: Binding(get: { mask.density }, set: { v in update(live: true) { $0.density = v } }), range: 0...1, defaultValue: 1, onEditingChanged: { if !$0 { state.model.endCoalescing() } })
            ParamSlider(title: String(localized: "Feather"), value: Binding(get: { mask.feather }, set: { v in update(live: true) { $0.feather = v } }), range: 0...250, unit: "px", defaultValue: 0, onEditingChanged: { if !$0 { state.model.endCoalescing() } })
            HStack {
                Button("Select and Mask…") { state.model.selectFromLayer(layerID, useMask: true); EditorCommands.beginSelectAndMask(state) }
                Button("Apply") { state.model.applyMask(layerID) }
                Button("Delete", role: .destructive) { state.model.deleteMask(layerID) }
            }.controlSize(.small)
            Toggle("Paint on Mask", isOn: $state.paintOnMask).help("Brushes paint into the mask: black hides, white reveals")
        }
    }
    func update(live: Bool, _ f: (inout LayerMask) -> Void) {
        state.model.perform(String(localized: "Edit Mask"), coalesce: live ? "mask:\(layerID)" : nil) { state.model.updateLayer(layerID) { l in if var m = l.mask { f(&m); l.mask = m } } }
    }
}

struct FillInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let fill: FillLayerKind
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(String(localized: "Fill Layer"), systemImage: "drop.fill")
            switch fill {
            case .solid(let c):
                HStack { Text("Color"); Spacer(); ColorSwatchButton(color: c, size: 24) { set(.solid($0)) } }
            case .gradient(let g):
                GradientStopsEditor(spec: Binding(get: { g }, set: { set(.gradient($0)) })).frame(height: 24)
                Picker("Type", selection: Binding(get: { g.type }, set: { var n = g; n.type = $0; set(.gradient(n)) })) { ForEach(GradientType.allCases) { Text($0.displayName).tag($0) } }
                PointPad(title: String(localized: "Start"), point: Binding(get: { g.start }, set: { var n = g; n.start = $0; set(.gradient(n)) }))
                PointPad(title: String(localized: "End"), point: Binding(get: { g.end }, set: { var n = g; n.end = $0; set(.gradient(n)) }))
            case .pattern(let gen, let params):
                if let d = EffectRegistry.definition(gen) {
                    ParamEditor(specs: d.params, params: params, commit: { p, _ in set(.pattern(generator: gen, params: p)) }, endEditing: { state.model.endCoalescing() })
                }
            }
        }
    }
    func set(_ f: FillLayerKind) { state.model.perform(String(localized: "Edit Fill"), coalesce: "fill:\(layerID)") { state.model.updateLayer(layerID) { $0.content = .fill(f) } } }
}

struct ArtboardInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let content: ArtboardContent
    static let presets: [(String, CGSize)] = [("iPhone", CGSize(width: 1206, height: 2622)), ("iPad", CGSize(width: 2064, height: 2752)), ("Mac Desktop", CGSize(width: 2880, height: 1800)),
                                              ("Instagram Post", CGSize(width: 1080, height: 1350)), ("Story", CGSize(width: 1080, height: 1920)), ("App Icon", CGSize(width: 1024, height: 1024)),
                                              ("A4 @300", CGSize(width: 2480, height: 3508)), ("HD Video", CGSize(width: 1920, height: 1080))]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(String(localized: "Artboard"), systemImage: "rectangle.on.rectangle")
            HStack {
                NumField(label: "W", value: Double(content.frame.width)) { v in var c = content; c.frame.size.width = max(1, CGFloat(v)); set(c) }
                NumField(label: "H", value: Double(content.frame.height)) { v in var c = content; c.frame.size.height = max(1, CGFloat(v)); set(c) }
            }
            Menu("Size Presets") { ForEach(Self.presets, id: \.0) { p in Button("\(p.0) — \(Int(p.1.width))×\(Int(p.1.height))") { var c = content; c.frame.size = p.1; c.presetName = p.0; set(c) } } }.fixedSize()
            Toggle("Background", isOn: Binding(get: { content.background != nil }, set: { var c = content; c.background = $0 ? .white : nil; set(c) }))
            if let bg = content.background { HStack { Text("Color"); Spacer(); ColorSwatchButton(color: bg, size: 22) { var c = content; c.background = $0; set(c) } } }
            Toggle("Clip Content", isOn: Binding(get: { content.clipsContent }, set: { var c = content; c.clipsContent = $0; set(c) }))
            Button("Duplicate Artboard") { state.model.duplicateLayers([layerID]) }.controlSize(.small)
        }
    }
    func set(_ c: ArtboardContent) { state.model.perform(String(localized: "Edit Artboard")) { state.model.updateLayer(layerID) { $0.content = .artboard(c) } } }
}

struct PlacedInspector: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let content: PlacedContent
    var body: some View {
        let rec = state.model.assets[content.asset]
        VStack(alignment: .leading, spacing: 6) {
            PanelSectionHeader(String(localized: "Placed Content"), systemImage: "doc.richtext")
            LabeledContent("Source", value: rec?.displayName ?? String(localized: "Missing"))
            LabeledContent("Type", value: content.kind.rawValue.uppercased())
            if let rec {
                let status = state.model.assetStore.linkStatus(rec)
                LabeledContent("Storage", value: rec.isLinked ? (status == .missing ? String(localized: "Linked — file missing") : (status == .modified ? String(localized: "Linked — file changed") : String(localized: "Linked"))) : String(localized: "Embedded"))
                if status == .missing { Label("The linked file can’t be found. Lumera keeps showing a placeholder until you relink it.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            }
            if let slot = content.slotName { LabeledContent("Mockup Slot", value: slot) }
            HStack {
                Button("Replace…") { AppActions.replaceContents(state, layerID: layerID) }
                if rec?.isLinked == true {
                    Button("Relink…") { AppActions.relink(state, assetID: content.asset) }
                    Button("Embed") { try? DocumentImporter.embed(content.asset, in: state.model) }
                }
                Button("Rasterize") { state.model.rasterize(layerID) }
            }.controlSize(.small)
        }
    }
}

struct DocumentInspector: View {
    @Bindable var state: EditorState
    var model: DocumentModel { state.model }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelSectionHeader(String(localized: "Document"), systemImage: "doc")
            LabeledContent("Size", value: "\(model.canvas.width) × \(model.canvas.height) px")
            LabeledContent("Resolution", value: "\(Int(model.canvas.resolution)) ppi")
            LabeledContent("Color Profile", value: model.canvas.colorProfile.displayName)
            LabeledContent("Bit Depth", value: model.canvas.bitDepth.displayName)
            Picker("Blending", selection: Binding(get: { model.canvas.blendingSpace }, set: { var c = model.canvas; c.blendingSpace = $0; model.perform(String(localized: "Blending Space")) { model.setCanvas(c) } })) {
                ForEach(BlendingSpace.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            HStack {
                Button("Image Size…") { state.sheet = .imageSize }
                Button("Canvas Size…") { state.sheet = .canvasSize }
                Button("Profile…") { state.sheet = .assignProfile }
            }.controlSize(.small)
            PanelSectionHeader(String(localized: "Guides & Grid"), systemImage: "grid")
            Toggle("Show Grid", isOn: $state.showGrid)
            ParamSlider(title: String(localized: "Grid Spacing"), value: Binding(get: { model.canvas.grid.spacing }, set: { var c = model.canvas; c.grid.spacing = $0; model.perform(String(localized: "Grid"), coalesce: "grid") { model.setCanvas(c) } }), range: 2...500, unit: "px")
            ParamSlider(title: String(localized: "Margin"), value: Binding(get: { model.canvas.printMarks.margin }, set: { var c = model.canvas; c.printMarks.margin = $0; model.perform(String(localized: "Margins"), coalesce: "margins") { model.setCanvas(c) }; state.showMargins = true }), range: 0...500, unit: "px")
            ParamSlider(title: String(localized: "Bleed"), value: Binding(get: { model.canvas.printMarks.bleed }, set: { var c = model.canvas; c.printMarks.bleed = $0; model.perform(String(localized: "Bleed"), coalesce: "bleed") { model.setCanvas(c) }; state.showMargins = true }), range: 0...200, unit: "px")
            HStack {
                Button("Add Center Guides") { EditorCommands.addGuide(state, axis: .vertical, at: Double(model.canvas.width) / 2); EditorCommands.addGuide(state, axis: .horizontal, at: Double(model.canvas.height) / 2) }
                Button("Clear Guides") { EditorCommands.clearGuides(state) }
            }.controlSize(.small)
            PanelSectionHeader(String(localized: "Metadata"), systemImage: "info.circle")
            TextField("Title", text: Binding(get: { model.metadata.title ?? "" }, set: { var m = model.metadata; m.title = $0.isEmpty ? nil : $0; model.perform(String(localized: "Metadata"), coalesce: "meta") { model.setMetadata(m) } }))
            TextField("Author", text: Binding(get: { model.metadata.author ?? "" }, set: { var m = model.metadata; m.author = $0.isEmpty ? nil : $0; model.perform(String(localized: "Metadata"), coalesce: "meta") { model.setMetadata(m) } }))
            TextField("Copyright", text: Binding(get: { model.metadata.copyright ?? "" }, set: { var m = model.metadata; m.copyright = $0.isEmpty ? nil : $0; model.perform(String(localized: "Metadata"), coalesce: "meta") { model.setMetadata(m) } }))
            if !model.assets.isEmpty {
                PanelSectionHeader(String(localized: "Linked & Embedded Files"), systemImage: "link")
                ForEach(Array(model.assets.values).sorted { $0.displayName < $1.displayName }) { rec in
                    HStack {
                        Image(systemName: rec.isLinked ? "link" : "shippingbox").foregroundStyle(.secondary)
                        Text(rec.displayName).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if rec.isLinked && model.assetStore.linkStatus(rec) == .missing {
                            Button("Relink…") { AppActions.relink(state, assetID: rec.id) }.controlSize(.small)
                        }
                    }.font(.caption)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}
