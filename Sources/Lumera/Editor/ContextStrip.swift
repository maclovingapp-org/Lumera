import SwiftUI
import AppKit
import LumeraKit

/// Concise, contextual tool options floating near the bottom of the canvas (glass chrome).
struct ContextStrip: View {
    @Bindable var state: EditorState
    @Namespace private var ns

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Label(state.tool.name, systemImage: state.tool.symbol)
                    .labelStyle(.iconOnly)
                    .font(.system(size: 14))
                    .frame(width: 30, height: 30)
                    .lumeraGlass(in: Circle())
                    .glassEffectID("tool", in: ns)
                    .help(state.tool.helpText)
                    .accessibilityLabel(Text("Current tool: \(state.tool.name)"))
                ScrollView(.horizontal, showsIndicators: false) {
                    options.controlSize(.small).padding(.horizontal, 12).padding(.vertical, 6)
                }
                .frame(minHeight: 34).fixedSize(horizontal: false, vertical: true)
                    .lumeraGlass(in: RoundedRectangle(cornerRadius: LM.Radius.strip))
                    .glassEffectID("options", in: ns)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .lumeraAnimation(value: state.tool)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("contextStrip")
    }

    @ViewBuilder var options: some View {
        switch state.tool {
        case .brush, .pencil, .pixel, .eraser, .smudge, .clone, .heal, .dodge, .burn, .sponge, .sharpenBrush, .softenBrush, .colorReplace:
            BrushOptions(state: state)
        case .remove:
            HStack {
                CompactSlider(title: "Size", value: brushBinding(\.size, tool: .remove), range: 2...500, format: "%.0f px")
                Text("Paint over the object to remove it.").font(.caption).foregroundStyle(.secondary)
            }
        case .quickSelect:
            HStack {
                CompactSlider(title: "Size", value: brushBinding(\.size, tool: .quickSelect), range: 2...500, format: "%.0f px")
                Toggle("Sample All Layers", isOn: $state.sampleAllLayers)
                Button("Select Subject") { EditorCommands.selectSubject(state, background: false) }
                Button("Select and Mask…") { EditorCommands.beginSelectAndMask(state) }
            }
        case .marqueeRect, .marqueeEllipse, .lasso, .polygonLasso, .magneticLasso, .marqueeRow, .marqueeColumn:
            HStack {
                SelectionOpPicker(op: $state.selectionOp)
                CompactSlider(title: "Feather", value: $state.selectionFeather, range: 0...100, format: "%.0f px")
                Toggle("Antialias", isOn: $state.antialias)
                if state.model.selection != nil { Button("Select and Mask…") { EditorCommands.beginSelectAndMask(state) } }
            }
        case .magicWand, .colorSelect:
            HStack {
                SelectionOpPicker(op: $state.selectionOp)
                CompactSlider(title: "Tolerance", value: $state.wandTolerance, range: 0...1, format: "%.2f")
                if state.tool == .magicWand { Toggle("Contiguous", isOn: $state.wandContiguous) }
                Toggle("All Layers", isOn: $state.sampleAllLayers)
            }
        case .crop:
            CropOptions(state: state)
        case .fill:
            HStack {
                CompactSlider(title: "Tolerance", value: $state.fillTolerance, range: 0...1, format: "%.2f")
                Toggle("Contiguous", isOn: $state.wandContiguous)
                Toggle("All Layers", isOn: $state.sampleAllLayers)
            }
        case .gradient:
            HStack {
                Picker("Type", selection: $state.gradientType) { ForEach(GradientType.allCases) { Text($0.displayName).tag($0) } }.fixedSize()
                GradientStopsEditor(spec: $state.gradientSpec).frame(width: 180, height: 22)
                Button("Use Colors") { state.gradientSpec = .twoColor(state.foreground, state.background) }
            }
        case .shape:
            ShapePicker(state: state)
        case .pen, .freeformPen:
            HStack {
                Toggle("Fill Closed Paths", isOn: $state.penShapeFill)
                if state.tool == .pen { Button("Finish Path") { NotificationCenter.default.post(name: .lumeraFinishPen, object: nil) }.keyboardShortcut(.return, modifiers: []) }
            }
        case .nodeEdit:
            NodeOptions(state: state)
        case .text:
            HStack {
                Text(state.textDefaults.fontFamily).font(.callout)
                CompactSlider(title: "Size", value: Binding(get: { state.textDefaults.size }, set: { state.textDefaults.size = $0 }), range: 4...500, format: "%.0f pt")
                Text("Click to type, drag for a text box.").font(.caption).foregroundStyle(.secondary)
            }
        case .liquify:
            HStack {
                Picker("Mode", selection: $state.liquifyBrush) { ForEach(Liquify.Brush.allCases) { Label($0.displayName, systemImage: $0.symbol).tag($0) } }.fixedSize()
                CompactSlider(title: "Size", value: brushBinding(\.size, tool: .liquify), range: 5...1000, format: "%.0f px")
                CompactSlider(title: "Strength", value: brushBinding(\.strength, tool: .liquify), range: 0.01...1, format: "%.2f")
                Button("Reset") { if let id = state.model.activeLayerID { state.model.perform(String(localized: "Reset Liquify")) { state.model.updateLayer(id) { $0.liquify = nil } } } }
            }
        case .warp:
            HStack {
                Text("Drag the mesh points to warp the layer.").font(.caption).foregroundStyle(.secondary)
                Button("Reset Warp") { if let id = state.model.activeLayerID { state.model.perform(String(localized: "Reset Warp")) { state.model.updateLayer(id) { $0.warp = nil } } } }
            }
        case .move:
            HStack {
                Toggle("Auto-Select Layer", isOn: $state.autoSelectLayer)
                Toggle("Transform Handles", isOn: $state.transformHandles)
                Toggle("Snapping", isOn: $state.snapping)
                AlignButtons(state: state)
            }
        case .eyedropper:
            HStack {
                Toggle("All Layers", isOn: $state.sampleAllLayers)
                Text("⌘-click a neutral area to balance colors.").font(.caption).foregroundStyle(.secondary)
            }
        case .redEye:
            Text("Click on a red pupil to correct it.").font(.caption).foregroundStyle(.secondary)
        case .artboard:
            Text("Drag to draw an artboard.").font(.caption).foregroundStyle(.secondary)
        case .slice:
            HStack {
                Text("Drag to define an export slice.").font(.caption).foregroundStyle(.secondary)
                Text("\(state.model.canvas.slices.count) slices").font(.caption.monospacedDigit())
            }
        case .hand, .zoom:
            HStack {
                Button("Fit") { state.zoomToFitHandler() }
                Button("100%") { state.zoom = 1; state.pan = .zero }
                Toggle("Mirror", isOn: $state.mirrored)
                CompactSlider(title: "Rotate", value: $state.viewRotation, range: -180...180, format: "%.0f°")
            }
        }
    }

    func brushBinding(_ kp: WritableKeyPath<BrushSettings, Double>, tool: ToolKind) -> Binding<Double> {
        Binding(get: { state.brushByTool[tool]?[keyPath: kp] ?? BrushSettings()[keyPath: kp] },
                set: { var b = state.brushByTool[tool] ?? BrushSettings(); b[keyPath: kp] = $0; state.brushByTool[tool] = b })
    }
}

extension Notification.Name { static let lumeraFinishPen = Notification.Name("LumeraFinishPen") }

/// A compact labeled slider for the context strip.
struct CompactSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format: String = "%.0f"
    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Slider(value: $value, in: range).frame(width: 90)
            Text(String(format: format, value)).font(.caption.monospacedDigit()).frame(minWidth: 40, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(String(format: format, value)))
        .accessibilityAdjustableAction { d in
            let step = (range.upperBound - range.lowerBound) / 50
            value = min(max(value + (d == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }
}

struct SelectionOpPicker: View {
    @Binding var op: SelectionOp
    var body: some View {
        Picker("Mode", selection: $op) {
            Image(systemName: "square").tag(SelectionOp.replace).help(SelectionOp.replace.displayName)
            Image(systemName: "plus.square").tag(SelectionOp.add).help(SelectionOp.add.displayName)
            Image(systemName: "minus.square").tag(SelectionOp.subtract).help(SelectionOp.subtract.displayName)
            Image(systemName: "square.on.square.intersection.dashed").tag(SelectionOp.intersect).help(SelectionOp.intersect.displayName)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .accessibilityLabel(Text("Selection mode"))
    }
}

struct BrushOptions: View {
    @Bindable var state: EditorState
    var body: some View {
        HStack(spacing: 10) {
            Button { state.reveal(.brushes) } label: { BrushPreview(settings: state.brush, color: state.foreground).frame(width: 46, height: 20) }
                .buttonStyle(.plain).help("Brush Presets").accessibilityLabel(Text("Brush presets"))
            CompactSlider(title: "Size", value: b(\.size), range: 1...1000, format: "%.0f px")
            if state.tool.brushMode?.isColorPaint ?? false || state.tool == .clone || state.tool == .heal {
                CompactSlider(title: "Opacity", value: b(\.opacity), range: 0...1, format: "%.2f")
                CompactSlider(title: "Hardness", value: b(\.hardness), range: 0...1, format: "%.2f")
            } else {
                CompactSlider(title: "Strength", value: b(\.strength), range: 0...1, format: "%.2f")
            }
            if state.tool == .dodge || state.tool == .burn {
                Picker("Range", selection: Binding(get: { state.brush.toneRange }, set: { var x = state.brush; x.toneRange = $0; state.brush = x })) {
                    Text("Shadows").tag(ToneRange.shadows); Text("Midtones").tag(ToneRange.midtones); Text("Highlights").tag(ToneRange.highlights)
                }.fixedSize()
            }
            if state.tool == .sponge {
                Picker("Mode", selection: $state.spongeDesaturate) { Text("Saturate").tag(false); Text("Desaturate").tag(true) }.fixedSize()
            }
            if [.clone, .heal, .smudge].contains(state.tool) {
                Toggle("All Layers", isOn: Binding(get: { state.brush.sampleAllLayers }, set: { var x = state.brush; x.sampleAllLayers = $0; state.brush = x }))
            }
            if state.model.activeLayer?.mask?.bitmap != nil {
                Toggle("Paint Mask", isOn: $state.paintOnMask).help("Paint into the layer mask (black hides, white reveals)")
            }
            Menu {
                Picker("Symmetry", selection: $state.symmetry.kind) {
                    Text("None").tag(SymmetrySettings.Kind.none); Text("Vertical").tag(SymmetrySettings.Kind.vertical)
                    Text("Horizontal").tag(SymmetrySettings.Kind.horizontal); Text("Both").tag(SymmetrySettings.Kind.both); Text("Radial").tag(SymmetrySettings.Kind.radial)
                }
                Stepper("Radial Segments: \(state.symmetry.radialCount)", value: $state.symmetry.radialCount, in: 2...32)
            } label: { Image(systemName: "circle.lefthalf.filled.righthalf.striped.horizontal") }
                .menuStyle(.button).fixedSize().help("Symmetry").accessibilityLabel(Text("Symmetry"))
        }
    }

    func b(_ kp: WritableKeyPath<BrushSettings, Double>) -> Binding<Double> {
        Binding(get: { state.brush[keyPath: kp] }, set: { var x = state.brush; x[keyPath: kp] = $0; state.brush = x })
    }
}

struct CropOptions: View {
    @Bindable var state: EditorState
    static let ratios: [(String, Double?)] = [("Freeform", nil), ("Original", -1), ("1:1", 1), ("4:5", 0.8), ("3:2", 1.5), ("4:3", 4.0 / 3), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16), ("2:1", 2)]
    var body: some View {
        HStack {
            Picker("Aspect", selection: Binding(get: { state.cropState?.aspect ?? 0 }, set: { v in
                guard var cs = state.cropState else { return }
                cs.aspect = v == 0 ? nil : (v < 0 ? Double(state.model.canvas.width) / Double(state.model.canvas.height) : v)
                if let a = cs.aspect { cs.rect.size.height = cs.rect.width / CGFloat(a) }
                state.cropState = cs
            })) {
                ForEach(Self.ratios, id: \.0) { r in Text(r.0).tag(r.1 ?? 0) }
            }.fixedSize()
            CompactSlider(title: "Straighten", value: Binding(get: { state.cropState?.angle ?? 0 }, set: { state.cropState?.angle = $0 }), range: -45...45, format: "%.1f°")
            Toggle("Delete Cropped Pixels", isOn: Binding(get: { state.cropState?.deletePixels ?? false }, set: { state.cropState?.deletePixels = $0 }))
            Button("Suggest") { EditorCommands.autoCrop(state) }.help("Intelligent crop suggestion (on-device)")
            Button("Auto Straighten") { EditorCommands.autoStraighten(state) }
            Button("Cancel") { state.tool = .move }
            Button("Crop") { NotificationCenter.default.post(name: .lumeraApplyCrop, object: nil) }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [])
        }
    }
}

extension Notification.Name { static let lumeraApplyCrop = Notification.Name("LumeraApplyCrop") }

struct ShapePicker: View {
    @Bindable var state: EditorState
    var body: some View {
        HStack {
            ForEach(Array(ShapeLibrary.basic.enumerated()), id: \.offset) { _, item in
                Button { state.shapeKind = item.kind } label: {
                    ShapeIcon(kind: item.kind).frame(width: 18, height: 18)
                        .padding(3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(state.shapeKind == item.kind ? Color.accentColor.opacity(0.25) : .clear))
                }
                .buttonStyle(.plain).help(item.name).accessibilityLabel(Text(item.name))
            }
            Menu("More") {
                ForEach(SmartShape.allCases) { s in Button(s.displayName) { state.shapeKind = .smart(s) } }
            }.fixedSize()
            Button { state.sheet = .generateShape } label: { Label("Generate…", systemImage: "sparkles") }
                .help("Generate a shape from a description with the on-device model")
        }
    }
}

enum ShapeLibrary {
    static let basic: [(name: String, kind: ShapeKind)] = [
        (String(localized: "Rectangle"), .rectangle(cornerRadius: 0)), (String(localized: "Rounded Rectangle"), .rectangle(cornerRadius: 24)),
        (String(localized: "Ellipse"), .ellipse), (String(localized: "Polygon"), .polygon(sides: 6)), (String(localized: "Star"), .star(points: 5, innerRatio: 0.45)),
        (String(localized: "Line"), .line), (String(localized: "Arrow"), .arrow(headLength: 40, shaftWidth: 0.35)), (String(localized: "Speech Bubble"), .speechBubble(cornerRadius: 20, tailPosition: 0.3)),
    ]
}

struct ShapeIcon: View {
    let kind: ShapeKind
    var body: some View {
        Canvas { ctx, size in
            let p = kind.makePath(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)).cgPath
            if kind.isOpen { ctx.stroke(Path(p), with: .color(.primary), lineWidth: 1.5) } else { ctx.fill(Path(p), with: .color(.primary)) }
        }
    }
}

struct NodeOptions: View {
    @Bindable var state: EditorState
    var body: some View {
        HStack {
            Menu("Combine") {
                ForEach(VectorPath.BooleanOp.allCases, id: \.self) { op in Button(op.displayName) { state.model.combineShapes(state.model.orderedSelection, op: op) } }
            }.fixedSize()
            Button("Convert to Path") { if let id = state.model.activeLayerID { state.model.convertToVector(id) } }
            Button("Outline Stroke") { if let id = state.model.activeLayerID { state.model.outlineStroke(id) } }
            Button("Close Paths") { editPath { p in for i in p.subpaths.indices { p.close(sub: i) } } }
            Button("Reverse") { editPath { p in for i in p.subpaths.indices { p.reverse(sub: i) } } }
            Text("⌥-click segment to add a point").font(.caption).foregroundStyle(.secondary)
        }
    }
    func editPath(_ f: (inout VectorPath) -> Void) {
        guard let id = state.model.activeLayerID, case .vector(var v)? = state.model.layer(id)?.content else { return }
        v.convertToPath(); var p = v.customPath; f(&p); v.customPath = p
        state.model.perform(String(localized: "Edit Path")) { state.model.updateLayer(id) { $0.content = .vector(v) } }
    }
}

struct AlignButtons: View {
    @Bindable var state: EditorState
    var body: some View {
        HStack(spacing: 2) {
            let items: [(DocumentModel.Alignment, String, String)] = [(.left, "align.horizontal.left", "Align Left"), (.hCenter, "align.horizontal.center", "Align Centers"),
                                                                     (.right, "align.horizontal.right", "Align Right"), (.top, "align.vertical.top", "Align Top"),
                                                                     (.vCenter, "align.vertical.center", "Align Middles"), (.bottom, "align.vertical.bottom", "Align Bottom")]
            ForEach(items, id: \.1) { item in
                Button { state.model.align(state.model.orderedSelection, item.0) } label: { Image(systemName: item.1) }
                    .buttonStyle(.borderless).help(item.2).accessibilityLabel(Text(item.2))
            }
            Menu {
                Button("Distribute Horizontally") { state.model.distribute(state.model.orderedSelection, .horizontalCenters) }
                Button("Distribute Vertically") { state.model.distribute(state.model.orderedSelection, .verticalCenters) }
                Button("Space Evenly Horizontally") { state.model.distribute(state.model.orderedSelection, .horizontalSpacing) }
                Button("Space Evenly Vertically") { state.model.distribute(state.model.orderedSelection, .verticalSpacing) }
            } label: { Image(systemName: "distribute.horizontal.center") }.menuStyle(.button).fixedSize().help("Distribute")
        }
    }
}

/// Select and Mask workspace controls, shown as a solid side card over the canvas edge.
struct SelectMaskStrip: View {
    @Bindable var state: EditorState
    var body: some View {
        if let sm = state.selectMask {
            @Bindable var sm = sm
            VStack(alignment: .leading, spacing: 10) {
                Text("Select and Mask").font(.headline)
                Picker("View", selection: $sm.viewMode) { ForEach(SelectMaskState.ViewMode.allCases) { Text($0.title).tag($0) } }
                Picker("Brush", selection: $sm.brush) { ForEach(SelectMaskState.Brush.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                ParamSlider(title: String(localized: "Brush Size"), value: $sm.brushSize, range: 2...400, unit: "px")
                ParamSlider(title: String(localized: "Edge Radius"), value: $sm.radius, range: 1...60, unit: "px")
                HStack {
                    Button("Refine Whole Edge") { refineAll(sm) }
                    Button("Select Subject") { EditorCommands.selectSubject(state, background: false) }
                }.controlSize(.small)
                Divider()
                ParamSlider(title: String(localized: "Smooth"), value: $sm.smooth, range: 0...20)
                ParamSlider(title: String(localized: "Feather"), value: $sm.feather, range: 0...50, unit: "px")
                ParamSlider(title: String(localized: "Contrast"), value: $sm.contrast, range: 0...1)
                ParamSlider(title: String(localized: "Shift Edge"), value: $sm.shiftEdge, range: -20...20, unit: "px")
                Toggle("Decontaminate Colors", isOn: $sm.decontaminate)
                if sm.decontaminate { ParamSlider(title: String(localized: "Amount"), value: $sm.decontaminateAmount, range: 0...1) }
                Picker("Output To", selection: $sm.output) { ForEach(SelectMaskState.Output.allCases) { Text($0.title).tag($0) } }
                HStack {
                    Spacer()
                    Button("Cancel") { state.selectMask = nil }.keyboardShortcut(.cancelAction)
                    Button("OK") { EditorCommands.applySelectAndMask(state) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.small)
            .padding(14)
            .frame(width: 290)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("selectMaskStrip")
        }
    }

    func refineAll(_ sm: SelectMaskState) {
        guard let work = sm.working else { return }
        let guide = state.model.sampleBuffer()
        sm.working = SelectionEngine.refine(work, guide: guide, radius: Int(sm.radius), epsilon: 1e-3, contrast: Float(sm.contrast))
        state.requestRedraw()
    }
}
