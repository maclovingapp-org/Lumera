import SwiftUI
import AppKit
import LumeraKit

/// Color adjustments: live histogram, one-click auto corrections, the adjustment catalog,
/// and the editor for the active adjustment layer (or the active layer's own stack).
struct AdjustmentsPanel: View {
    @Bindable var state: EditorState
    @State private var histogram = HistogramModel()
    @State private var target: Target = .newLayer
    enum Target: String { case newLayer, thisLayer }
    var model: DocumentModel { state.model }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HistogramView(model: histogram)
                HStack(spacing: 6) {
                    Button { EditorCommands.autoEnhance(state) } label: { Label("Enhance", systemImage: "wand.and.stars") }
                    Menu("Auto") {
                        Button("White Balance") { EditorCommands.autoCorrect(state, .whiteBalance) }
                        Button("Exposure") { EditorCommands.autoCorrect(state, .exposure) }
                        Button("Levels") { EditorCommands.autoCorrect(state, .levels) }
                        Button("Denoise Active Layer") { EditorCommands.autoCorrect(state, .denoise) }
                        Divider()
                        Button("Match Colors of Two Layers") { EditorCommands.matchColors(state) }
                    }.fixedSize()
                }.controlSize(.small)
                Text("Auto corrections are computed on this Mac and added as editable adjustment layers.").font(.caption2).foregroundStyle(.secondary)
                Divider()
                if let id = model.activeLayerID, let l = model.layer(id), case .adjustment(let stack) = l.content {
                    AdjustmentStackEditor(state: state, layerID: id, stack: stack, isLayerStack: false)
                } else if let id = model.activeLayerID, let l = model.layer(id), !l.adjustments.isEmpty {
                    AdjustmentStackEditor(state: state, layerID: id, stack: l.adjustments, isLayerStack: true)
                }
                PanelSectionHeader(String(localized: "Add Adjustment"), systemImage: "plus.circle")
                Picker("Apply To", selection: $target) {
                    Text("New Adjustment Layer").tag(Target.newLayer)
                    Text("Active Layer Only").tag(Target.thisLayer)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                ForEach(AdjustmentRegistry.categories, id: \.self) { cat in
                    Text(cat).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 6)], spacing: 6) {
                        ForEach(AdjustmentRegistry.all.filter { $0.category == cat }) { d in
                            Button { add(d.id) } label: {
                                Label(d.name, systemImage: d.symbol).font(.caption).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .help(d.name)
                            .accessibilityIdentifier("adjustment-\(d.id)")
                        }
                    }
                }
            }
            .padding(10)
        }
        .onAppear { histogram.update(model) }
        .onChange(of: model.renderRevision) { _, _ in histogram.update(model) }
    }

    func add(_ kind: String) {
        if target == .thisLayer, let id = model.activeLayerID, let a = AdjustmentRegistry.makeInstance(kind), !(model.layer(id)?.isAdjustmentLayer ?? true) {
            model.perform(String(localized: "Add Adjustment")) { model.updateLayer(id) { $0.adjustments.append(a) } }
        } else if let id = model.activeLayerID, let l = model.layer(id), case .adjustment(var stack) = l.content, target == .thisLayer, let a = AdjustmentRegistry.makeInstance(kind) {
            stack.append(a)
            model.perform(String(localized: "Add Adjustment")) { model.updateLayer(id) { $0.content = .adjustment(stack) } }
        } else {
            EditorCommands.newAdjustmentLayer(state, kind: kind)
        }
    }
}

/// Edits a list of adjustments (an adjustment layer's content or a layer's own stack).
struct AdjustmentStackEditor: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let stack: [AdjustmentInstance]
    let isLayerStack: Bool
    @State private var histogram = HistogramModel()
    @State private var collapsed: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(stack.enumerated()), id: \.element.id) { i, adj in
                if let def = AdjustmentRegistry.definition(adj.kind) {
                    DisclosureGroup(isExpanded: Binding(get: { !collapsed.contains(adj.id) }, set: { if $0 { collapsed.remove(adj.id) } else { collapsed.insert(adj.id) } })) {
                        VStack(alignment: .leading, spacing: 8) {
                            if adj.kind == "curves" {
                                CurvesEditor(params: adj.params, commit: { p, live in update(i, live: live) { $0.params = p } }, endEditing: { state.model.endCoalescing() }, histogram: histogram.luminance)
                            } else if adj.kind == "colorWheels" {
                                ColorWheelsEditor(params: adj.params, commit: { p, live in update(i, live: live) { $0.params = p } }, endEditing: { state.model.endCoalescing() })
                            }
                            ParamEditor(specs: def.params.filter { if case .curve = $0.kind { return false }; if adj.kind == "colorWheels", case .point = $0.kind { return false }; return true },
                                        params: adj.params, commit: { p, live in update(i, live: live) { $0.params = p } }, endEditing: { state.model.endCoalescing() })
                            ParamSlider(title: String(localized: "Amount"), value: Binding(get: { adj.amount }, set: { v in update(i, live: true) { $0.amount = v } }),
                                        range: 0...1, defaultValue: 1, onEditingChanged: { if !$0 { state.model.endCoalescing() } })
                            ConstraintEditor(constraint: adj.constraint) { c in update(i, live: false) { $0.constraint = c } }
                            HStack {
                                Button("Reset") { update(i, live: false) { $0.params = def.defaultParams; $0.amount = 1 } }
                                Menu("Presets") {
                                    ForEach(PresetStore.shared.adjustmentPresets(kind: adj.kind)) { p in Button(p.name) { update(i, live: false) { $0.params = p.params } } }
                                    Divider()
                                    Button("Save Current as Preset…") { PresetStore.shared.promptSaveAdjustment(adj) }
                                }.fixedSize()
                                Spacer()
                                Button(role: .destructive) { remove(i) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel(Text("Remove \(def.name)"))
                            }.controlSize(.small)
                        }
                        .padding(.top, 4)
                    } label: {
                        HStack {
                            Toggle("", isOn: Binding(get: { adj.isEnabled }, set: { v in update(i, live: false) { $0.isEnabled = v } })).labelsHidden().toggleStyle(.checkbox)
                                .accessibilityLabel(Text("Enable \(def.name)"))
                            Label(def.name, systemImage: def.symbol).font(.callout.weight(.medium))
                        }
                    }
                    .accessibilityIdentifier("adjustmentEditor-\(adj.kind)")
                }
            }
        }
        .onAppear { histogram.update(state.model) }
    }

    func update(_ i: Int, live: Bool, _ f: (inout AdjustmentInstance) -> Void) {
        var s = stack
        guard s.indices.contains(i) else { return }
        f(&s[i])
        let name = AdjustmentRegistry.definition(s[i].kind)?.name ?? String(localized: "Adjustment")
        state.model.perform(String(localized: "Adjust \(name)"), coalesce: live ? "adj:\(layerID):\(s[i].id)" : nil) {
            state.model.updateLayer(layerID) { l in if isLayerStack { l.adjustments = s } else { l.content = .adjustment(s) } }
        }
    }

    func remove(_ i: Int) {
        var s = stack; s.remove(at: i)
        state.model.perform(String(localized: "Remove Adjustment")) {
            if !isLayerStack && s.isEmpty { state.model.removeLayers([layerID]) }
            else { state.model.updateLayer(layerID) { l in if isLayerStack { l.adjustments = s } else { l.content = .adjustment(s) } } }
        }
    }
}

/// Luminosity / color-range limits for an adjustment.
struct ConstraintEditor: View {
    let constraint: AdjustmentConstraint?
    let set: (AdjustmentConstraint?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Limit To", selection: Binding(get: { kind }, set: { k in
                switch k {
                case 1: set(.luminosity(low: 0, high: 0.4, feather: 0.1))
                case 2: set(.colorRange(color: LColor(red: 0.9, green: 0.5, blue: 0.3), tolerance: 0.25, feather: 0.1))
                default: set(nil)
                }
            })) { Text("Everything").tag(0); Text("Luminosity Range").tag(1); Text("Color Range").tag(2) }
            .controlSize(.small)
            switch constraint {
            case .luminosity(let lo, let hi, let f)?:
                ParamSlider(title: String(localized: "From"), value: Binding(get: { lo }, set: { set(.luminosity(low: $0, high: hi, feather: f)) }), range: 0...1)
                ParamSlider(title: String(localized: "To"), value: Binding(get: { hi }, set: { set(.luminosity(low: lo, high: $0, feather: f)) }), range: 0...1)
                ParamSlider(title: String(localized: "Softness"), value: Binding(get: { f }, set: { set(.luminosity(low: lo, high: hi, feather: $0)) }), range: 0...0.5)
            case .colorRange(let c, let t, let f)?:
                HStack { Text("Color").font(.callout); Spacer(); ColorSwatchButton(color: c, size: 20) { set(.colorRange(color: $0, tolerance: t, feather: f)) } }
                ParamSlider(title: String(localized: "Tolerance"), value: Binding(get: { t }, set: { set(.colorRange(color: c, tolerance: $0, feather: f)) }), range: 0...1)
                ParamSlider(title: String(localized: "Softness"), value: Binding(get: { f }, set: { set(.colorRange(color: c, tolerance: t, feather: $0)) }), range: 0...0.5)
            case nil: EmptyView()
            }
        }
    }
    var kind: Int { switch constraint { case .luminosity?: return 1; case .colorRange?: return 2; case nil: return 0 } }
}

/// Three color wheels (shadows, midtones, highlights).
struct ColorWheelsEditor: View {
    let params: ParamSet
    let commit: (ParamSet, Bool) -> Void
    let endEditing: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            wheel("shadowsWheel", String(localized: "Shadows"))
            wheel("midsWheel", String(localized: "Midtones"))
            wheel("highsWheel", String(localized: "Highlights"))
        }
    }
    func wheel(_ key: String, _ title: String) -> some View {
        let p = params.point(key)
        return VStack(spacing: 2) {
            ZStack {
                Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)).opacity(0.85)
                Circle().fill(RadialGradient(colors: [.white.opacity(0.9), .clear], center: .center, startRadius: 0, endRadius: 34))
                Circle().stroke(Color.white, lineWidth: 2).frame(width: 9, height: 9).offset(x: p.x * 34, y: -p.y * 34)
            }
            .frame(width: 70, height: 70)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                var v = CGPoint(x: (g.location.x - 35) / 34, y: -(g.location.y - 35) / 34)
                let m = hypot(v.x, v.y); if m > 1 { v = CGPoint(x: v.x / m, y: v.y / m) }
                var np = params; np[key] = .point(v); commit(np, true)
            }.onEnded { _ in endEditing() })
            .onTapGesture(count: 2) { var np = params; np[key] = .point(.zero); commit(np, false) }
            .accessibilityLabel(Text("\(title) color wheel"))
            .accessibilityValue(Text("offset \(Int(hypot(p.x, p.y) * 100)) percent"))
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
