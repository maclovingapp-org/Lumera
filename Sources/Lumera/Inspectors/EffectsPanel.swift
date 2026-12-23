import SwiftUI
import AppKit
import CoreImage
import LumeraKit

/// Browsable, searchable effect library with live previews rendered from the active layer,
/// plus the applied-effects stack (reorder, enable, duplicate, reset, presets, remove).
struct EffectsPanel: View {
    @Bindable var state: EditorState
    @State private var query = ""
    @State private var category: EffectCategory? = nil
    @State private var previews = EffectPreviewCache()
    var model: DocumentModel { state.model }

    var results: [EffectDefinition] {
        EffectRegistry.search(query).filter { category == nil || $0.category == category }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let id = model.activeLayerID, let l = model.layer(id), !l.effects.isEmpty {
                AppliedEffectsList(state: state, layerID: id, effects: l.effects)
                    .frame(maxHeight: 360)
                Divider()
            }
            VStack(spacing: 6) {
                TextField("Search Effects", text: $query).textFieldStyle(.roundedBorder).controlSize(.small).accessibilityIdentifier("effectSearch")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        chip(nil, String(localized: "All"))
                        ForEach(EffectCategory.allCases) { c in chip(c, c.displayName) }
                    }
                }
            }
            .padding(8)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 10) {
                    ForEach(results) { d in
                        Button { EditorCommands.addEffect(state, id: d.id) } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    CheckerboardView()
                                    if let img = previews.images[d.id] { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                                    else { Image(systemName: d.symbol).font(.title3).foregroundStyle(.secondary) }
                                }
                                .frame(width: 84, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                                Text(d.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center).frame(height: 26, alignment: .top)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("\(d.category.displayName) — \(d.name)")
                        .accessibilityLabel(Text("Add \(d.name) effect"))
                        .accessibilityIdentifier("effect-\(d.id)")
                        .onAppear { previews.request(d, model: model) }
                    }
                }
                .padding(8)
                if results.isEmpty { Text("No effects match “\(query)”.").font(.callout).foregroundStyle(.secondary).padding() }
            }
        }
        .onChange(of: model.activeLayerID) { _, _ in previews.reset() }
    }

    func chip(_ c: EffectCategory?, _ title: String) -> some View {
        Button(title) { category = c }
            .buttonStyle(.bordered).controlSize(.mini)
            .tint(category == c ? .accentColor : nil)
            .accessibilityAddTraits(category == c ? .isSelected : [])
    }
}

/// Renders small effect previews from the active layer (or a built-in sample).
@MainActor
@Observable
final class EffectPreviewCache {
    var images: [String: NSImage] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var sample: CIImage?

    func reset() { images = [:]; inFlight = []; sample = nil }

    func request(_ d: EffectDefinition, model: DocumentModel) {
        guard images[d.id] == nil, !inFlight.contains(d.id) else { return }
        inFlight.insert(d.id)
        let source = sampleImage(model)
        let id = d.id
        Task { [weak self] in
            let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                // Ownership: renders a preview from immutable inputs and returns it.
                guard let def = EffectRegistry.definition(id) else { return nil }
                let rect = CGRect(x: 0, y: 0, width: 168, height: 120)
                let ctx = FilterContext(scale: 0.35, canvasRect: rect, layerBounds: rect, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
                let out = def.render(source, def.defaultParams, ctx).cropped(to: rect)
                return RasterRender.cgImage(from: out, rect: rect, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            }.value
            guard let self else { return }
            if let cg { self.images[id] = NSImage(cgImage: cg, size: NSSize(width: 84, height: 60)) }
        }
    }

    /// The active layer scaled into a 168×120 preview frame, or a colorful built-in sample.
    func sampleImage(_ model: DocumentModel) -> CIImage {
        if let s = sample { return s }
        let rect = CGRect(x: 0, y: 0, width: 168, height: 120)
        var img: CIImage
        if let id = model.activeLayerID, let l = model.layer(id), !l.isAdjustmentLayer {
            let snap = model.snapshot()
            let b = model.layerBounds(id)
            let full = Compositor.shared.renderLayer(id, snap: snap, RenderRequest(scale: 1, interactive: true))
            if !b.isNull, b.width > 1, b.height > 1 {
                // Fit the layer's content inside the frame so wide or tall layers stay recognizable.
                let s = min(rect.width / b.width, rect.height / b.height) * 0.9
                let dx = (rect.width - b.width * s) / 2, dy = (rect.height - b.height * s) / 2
                img = full.transformed(by: CGAffineTransform(translationX: -b.minX, y: -b.minY)
                    .concatenating(CGAffineTransform(scaleX: s, y: s))
                    .concatenating(CGAffineTransform(translationX: dx, y: dy)))
                if ThumbnailCache.isMostlyLight(img, rect: rect, threshold: 0.5) {
                    img = img.composited(over: CIImage(color: CIColor(red: 0.22, green: 0.22, blue: 0.25)).cropped(to: rect))
                }
            } else { img = Self.builtInSample }
        } else { img = Self.builtInSample }
        img = img.cropped(to: rect).insertingIntermediate(cache: true)
        sample = img
        return img
    }

    static let builtInSample: CIImage = {
        let rect = CGRect(x: 0, y: 0, width: 168, height: 120)
        let g = EffectRegistry.gradientImage(GradientSpec(type: .linear, stops: [GradientStop(location: 0, color: .lumeraCyan), GradientStop(location: 0.5, color: LColor(red: 0.98, green: 0.72, blue: 0.3)), GradientStop(location: 1, color: .lumeraViolet)]), in: rect)
        let circle = CIImage(color: .white).cropped(to: CGRect(x: 60, y: 30, width: 50, height: 50))
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 1])
        return circle.composited(over: g).cropped(to: rect)
    }()
}

struct AppliedEffectsList: View {
    @Bindable var state: EditorState
    let layerID: LayerID
    let effects: [EffectInstance]
    @State private var collapsed: Set<UUID> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                PanelSectionHeader(String(localized: "Applied Effects"), systemImage: "sparkles")
                ForEach(Array(effects.enumerated()), id: \.element.id) { i, e in
                    if let def = EffectRegistry.definition(e.effectID) {
                        DisclosureGroup(isExpanded: Binding(get: { !collapsed.contains(e.id) }, set: { if $0 { collapsed.remove(e.id) } else { collapsed.insert(e.id) } })) {
                            VStack(alignment: .leading, spacing: 8) {
                                ParamEditor(specs: def.params, params: e.params, commit: { p, live in update(i, live: live) { $0.params = p } }, endEditing: { state.model.endCoalescing() })
                                ParamSlider(title: String(localized: "Opacity"), value: Binding(get: { e.opacity }, set: { v in update(i, live: true) { $0.opacity = v } }), range: 0...1, defaultValue: 1,
                                            onEditingChanged: { if !$0 { state.model.endCoalescing() } })
                                Picker("Blend", selection: Binding(get: { e.blendMode }, set: { v in update(i, live: false) { $0.blendMode = v } })) {
                                    ForEach(BlendMode.layerModes) { Text($0.displayName).tag($0) }
                                }.controlSize(.small)
                                Toggle("Limit to Layer Mask", isOn: Binding(get: { e.respectsMask }, set: { v in update(i, live: false) { $0.respectsMask = v } }))
                                HStack {
                                    Button("Reset") { update(i, live: false) { $0.params = def.defaultParams; $0.opacity = 1 } }
                                    Menu("Presets") {
                                        ForEach(PresetStore.shared.effectPresets(id: e.effectID)) { p in Button(p.name) { update(i, live: false) { $0.params = p.params } } }
                                        Divider()
                                        Button("Save Current as Preset…") { PresetStore.shared.promptSaveEffect(e) }
                                    }.fixedSize()
                                    Spacer()
                                    Button { move(i, -1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0).accessibilityLabel(Text("Move up"))
                                    Button { move(i, 1) } label: { Image(systemName: "chevron.down") }.disabled(i == effects.count - 1).accessibilityLabel(Text("Move down"))
                                    Button { duplicate(i) } label: { Image(systemName: "plus.square.on.square") }.accessibilityLabel(Text("Duplicate effect"))
                                    Button(role: .destructive) { remove(i) } label: { Image(systemName: "trash") }.accessibilityLabel(Text("Remove \(def.name)"))
                                }
                                .buttonStyle(.borderless).controlSize(.small)
                            }
                            .padding(.top, 4)
                        } label: {
                            HStack {
                                Toggle("", isOn: Binding(get: { e.isEnabled }, set: { v in update(i, live: false) { $0.isEnabled = v } })).labelsHidden().toggleStyle(.checkbox)
                                    .accessibilityLabel(Text("Enable \(def.name)"))
                                Label(def.name, systemImage: def.symbol).font(.callout.weight(.medium))
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    func setEffects(_ list: [EffectInstance], name: String, coalesce: String? = nil) {
        state.model.perform(name, coalesce: coalesce) { state.model.updateLayer(layerID) { $0.effects = list } }
    }
    func update(_ i: Int, live: Bool, _ f: (inout EffectInstance) -> Void) {
        var list = effects; guard list.indices.contains(i) else { return }
        f(&list[i])
        setEffects(list, name: String(localized: "Edit Effect"), coalesce: live ? "fx:\(layerID):\(list[i].id)" : nil)
    }
    func move(_ i: Int, _ d: Int) {
        var list = effects; let j = i + d; guard list.indices.contains(j) else { return }
        list.swapAt(i, j); setEffects(list, name: String(localized: "Reorder Effects"))
    }
    func duplicate(_ i: Int) {
        var list = effects; var copy = list[i]; copy.id = UUID(); list.insert(copy, at: i + 1)
        setEffects(list, name: String(localized: "Duplicate Effect"))
    }
    func remove(_ i: Int) { var list = effects; list.remove(at: i); setEffects(list, name: String(localized: "Remove Effect")) }
}
