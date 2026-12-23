import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LumeraKit

/// Builds controls for a list of parameter specs bound to a ParamSet. Changes are applied
/// through `commit(params, live)` so callers can coalesce slider drags into one undo step.
struct ParamEditor: View {
    let specs: [ParamSpec]
    let params: ParamSet
    let commit: (ParamSet, Bool) -> Void
    let endEditing: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(specs) { spec in control(spec) }
        }
    }

    func value(_ spec: ParamSpec) -> ParamValue { spec.validate(params[spec.key]) }

    func set(_ spec: ParamSpec, _ v: ParamValue, live: Bool) {
        var p = params; p[spec.key] = v; commit(p, live)
        if !live { endEditing() }
    }

    @ViewBuilder func control(_ spec: ParamSpec) -> some View {
        switch spec.kind {
        case .slider(let lo, let hi, let step):
            ParamSlider(title: spec.name, value: Binding(get: { value(spec).number ?? 0 }, set: { set(spec, .number($0), live: true) }),
                        range: lo...hi, step: step, unit: spec.unit, defaultValue: spec.defaultValue.number,
                        onEditingChanged: { editing in if !editing { endEditing() } })
        case .angle:
            AngleControl(title: spec.name, value: Binding(get: { value(spec).number ?? 0 }, set: { set(spec, .number($0), live: true) }), onEnd: endEditing)
        case .toggle:
            Toggle(spec.name, isOn: Binding(get: { value(spec).bool ?? false }, set: { set(spec, .bool($0), live: false) }))
        case .color:
            HStack {
                Text(spec.name).font(.callout)
                Spacer()
                ColorSwatchButton(color: value(spec).color ?? .black, size: 22) { set(spec, .color($0), live: true) }
                    .accessibilityLabel(Text("\(spec.name) color"))
            }
        case .point:
            PointPad(title: spec.name, point: Binding(get: { value(spec).point ?? .zero }, set: { set(spec, .point($0), live: true) }), onEnd: endEditing)
        case .choice(let opts):
            Picker(spec.name, selection: Binding(get: { value(spec).string ?? opts.first ?? "" }, set: { set(spec, .string($0), live: false) })) {
                ForEach(opts, id: \.self) { Text(LocalizedStringKey($0)).tag($0) }
            }
        case .curve:
            EmptyView() // Curves are edited by CurvesEditor as a group.
        case .gradient:
            VStack(alignment: .leading, spacing: 4) {
                Text(spec.name).font(.callout)
                GradientStopsEditor(spec: Binding(get: { value(spec).gradient ?? .twoColor(.black, .white) }, set: { set(spec, .gradient($0), live: false) }))
                    .frame(height: 26)
            }
        case .lutData:
            HStack {
                Text((value(spec).data?.isEmpty ?? true) ? String(localized: "No LUT loaded") : String(localized: "LUT loaded (\((value(spec).data?.count ?? 0) / 1024) KB)")).font(.callout)
                Spacer()
                Button("Import .cube…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
                    guard panel.runModal() == .OK, let url = panel.url, let d = try? Data(contentsOf: url) else { return }
                    guard let text = String(data: d, encoding: .utf8), (try? CubeLUT.parse(text)) != nil else {
                        NSSound.beep(); return
                    }
                    set(spec, .data(d), live: false)
                }
            }
        }
    }
}

/// Angle entry with a draggable dial.
struct AngleControl: View {
    let title: String
    @Binding var value: Double
    var onEnd: () -> Void = {}
    var body: some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1)
                Rectangle().fill(Color.accentColor).frame(width: 9, height: 2).offset(x: 5).rotationEffect(.degrees(-value))
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let a = atan2(-(g.location.y - 11), g.location.x - 11) * 180 / .pi
                value = (a * 1).rounded()
            }.onEnded { _ in onEnd() })
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text("\(Int(value)) degrees"))
            .accessibilityAdjustableAction { d in value += d == .increment ? 5 : -5 }
            TextField("", value: $value, format: .number.precision(.fractionLength(0...1))).frame(width: 50).textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit(onEnd)
            Text("°").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Normalized point pad (0…1 in both axes) for effect centers.
struct PointPad: View {
    let title: String
    @Binding var point: CGPoint
    var onEnd: () -> Void = {}
    var body: some View {
        HStack(alignment: .top) {
            Text(title).font(.callout)
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor))
                RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4))
                GeometryReader { g in
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                        .position(x: point.x * g.size.width, y: point.y * g.size.height)
                }
            }
            .frame(width: 70, height: 50)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                point = CGPoint(x: min(max(g.location.x / 70, 0), 1), y: min(max(g.location.y / 50, 0), 1))
            }.onEnded { _ in onEnd() })
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text("x \(Int(point.x * 100)) percent, y \(Int(point.y * 100)) percent"))
        }
    }
}

/// Gradient stops editor: click to add, drag to move, double-click a stop to recolor,
/// drag a stop off the bar to remove.
struct GradientStopsEditor: View {
    @Binding var spec: GradientSpec
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                CheckerboardView().clipShape(RoundedRectangle(cornerRadius: 4))
                LinearGradient(stops: spec.sortedStops.map { Gradient.Stop(color: $0.color.swiftUI, location: $0.location) }, startPoint: .leading, endPoint: .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .onTapGesture(count: 1, coordinateSpace: .local) { loc in
                        let t = min(max(loc.x / g.size.width, 0), 1)
                        spec.stops.append(GradientStop(location: t, color: spec.color(at: t)))
                    }
                ForEach(spec.stops) { stop in
                    Circle().fill(stop.color.swiftUI).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color.white, lineWidth: 2)).shadow(radius: 1)
                        .position(x: stop.location * g.size.width, y: g.size.height / 2)
                        .gesture(DragGesture().onChanged { d in
                            guard let i = spec.stops.firstIndex(where: { $0.id == stop.id }) else { return }
                            if abs(d.location.y - g.size.height / 2) > 30 && spec.stops.count > 2 { spec.stops.remove(at: i); return }
                            spec.stops[i].location = min(max(d.location.x / g.size.width, 0), 1)
                        })
                        .onTapGesture(count: 2) {
                            ColorPanelBridge.shared.open(color: stop.color) { c in
                                if let i = spec.stops.firstIndex(where: { $0.id == stop.id }) { spec.stops[i].color = c }
                            }
                        }
                        .accessibilityLabel(Text("Gradient stop at \(Int(stop.location * 100)) percent"))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Gradient editor"))
    }
}

/// RGB + per-channel curves editor with draggable points (monotone interpolation).
struct CurvesEditor: View {
    let params: ParamSet
    let commit: (ParamSet, Bool) -> Void
    let endEditing: () -> Void
    let histogram: [Int]?
    @State private var channel = "rgb"
    @State private var dragIndex: Int?

    var points: [CurvePoint] { params.curve(channel) }
    var channelColor: Color { channel == "red" ? .red : channel == "green" ? .green : channel == "blue" ? .blue : .primary }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Channel", selection: $channel) {
                Text("RGB").tag("rgb"); Text("Red").tag("red"); Text("Green").tag("green"); Text("Blue").tag("blue")
            }.pickerStyle(.segmented).labelsHidden()
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                ZStack {
                    Rectangle().fill(Color(nsColor: .textBackgroundColor))
                    if let histogram { HistogramShape(bins: histogram).fill(Color.secondary.opacity(0.25)) }
                    Path { p in for i in 1..<4 { let x = w * CGFloat(i) / 4, y = h * CGFloat(i) / 4; p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h)); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y)) } }
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 0.5)
                    Path { p in p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0)) }.stroke(Color.secondary.opacity(0.3), style: SwiftUI.StrokeStyle(lineWidth: 0.5, dash: [3]))
                    Path { p in
                        let c = MonotoneCurve(points: points)
                        for i in 0...100 { let x = Double(i) / 100; let pt = CGPoint(x: CGFloat(x) * w, y: h - CGFloat(min(max(c.value(at: x), 0), 1)) * h); if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) } }
                    }.stroke(channelColor, lineWidth: 1.5)
                    ForEach(Array(points.enumerated()), id: \.offset) { i, pt in
                        Circle().fill(Color(nsColor: .windowBackgroundColor)).frame(width: 9, height: 9).overlay(Circle().stroke(channelColor, lineWidth: 1.5))
                            .position(x: CGFloat(pt.x) * w, y: h - CGFloat(pt.y) * h)
                            .accessibilityLabel(Text("Curve point \(i + 1): input \(Int(pt.x * 255)), output \(Int(pt.y * 255))"))
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    let x = min(max(Double(d.location.x / w), 0), 1), y = min(max(Double(1 - d.location.y / h), 0), 1)
                    var pts = points
                    if dragIndex == nil {
                        if let i = pts.firstIndex(where: { abs($0.x - x) < 0.04 && abs($0.y - y) < 0.08 }) { dragIndex = i }
                        else { pts.append(CurvePoint(x, y)); pts.sort { $0.x < $1.x }; dragIndex = pts.firstIndex { $0.x == x && $0.y == y } }
                    }
                    guard let i = dragIndex, pts.indices.contains(i) else { return }
                    // Dragging far outside removes interior points.
                    if (d.location.y < -30 || d.location.y > h + 30) && i != 0 && i != pts.count - 1 { pts.remove(at: i); dragIndex = nil; update(pts, live: true); return }
                    let lo = i > 0 ? pts[i - 1].x + 0.01 : 0, hi = i < pts.count - 1 ? pts[i + 1].x - 0.01 : 1
                    pts[i] = CurvePoint(i == 0 ? min(x, hi) : (i == pts.count - 1 ? max(x, lo) : min(max(x, lo), hi)), y)
                    update(pts, live: true)
                }.onEnded { _ in dragIndex = nil; endEditing() })
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Curves for \(channel)"))
            HStack {
                Button("Reset Channel") { update(CurvePoint.identity, live: false) }
                Spacer()
                Button("Auto Contrast") { update([CurvePoint(0, 0), CurvePoint(0.25, 0.2), CurvePoint(0.75, 0.82), CurvePoint(1, 1)], live: false) }
            }.controlSize(.small)
        }
    }

    func update(_ pts: [CurvePoint], live: Bool) {
        var p = params; p[channel] = .curve(pts); commit(p, live)
        if !live { endEditing() }
    }
}

struct HistogramShape: Shape {
    let bins: [Int]
    func path(in r: CGRect) -> Path {
        var p = Path()
        guard let mx = bins.max(), mx > 0 else { return p }
        let logMax = log(Double(mx) + 1)
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        for (i, v) in bins.enumerated() {
            let x = r.minX + r.width * CGFloat(i) / CGFloat(max(1, bins.count - 1))
            let y = r.maxY - r.height * CGFloat(log(Double(v) + 1) / logMax)
            p.addLine(to: CGPoint(x: x, y: y))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath()
        return p
    }
}

/// Live histogram (luminance and RGB) computed off the main actor from a downsampled render.
@MainActor
@Observable
final class HistogramModel {
    var luminance: [Int] = []
    var red: [Int] = []
    var green: [Int] = []
    var blue: [Int] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastRevision: UInt64 = .max

    func update(_ model: DocumentModel) {
        guard model.renderRevision != lastRevision else { return }
        lastRevision = model.renderRevision
        task?.cancel()
        let snap = model.snapshot()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180)) // debounce during slider drags
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) { () -> ([Int], [Int], [Int], [Int]) in
                // Ownership: computes from the immutable snapshot and returns values.
                let signpost = LumeraTrace.signposter.beginInterval("Histogram")
                defer { LumeraTrace.signposter.endInterval("Histogram", signpost) }
                let w = CGFloat(snap.canvas.width), h = CGFloat(snap.canvas.height)
                let s = Double(min(1, 512 / max(w, h)))
                let rect = CGRect(x: 0, y: 0, width: max(1, (w * CGFloat(s)).rounded()), height: max(1, (h * CGFloat(s)).rounded()))
                let img = Compositor.shared.render(snap, RenderRequest(scale: s, interactive: true))
                let buf = RasterRender.buffer(from: img, rect: rect, layout: .rgba8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                var l = [Int](repeating: 0, count: 256), r = l, g = l, b = l
                buf.withBytes { p in
                    let px = p.assumingMemoryBound(to: UInt8.self)
                    for i in 0..<(buf.width * buf.height) {
                        let a = Int(px[i * 4 + 3]); guard a > 8 else { continue }
                        let rr = min(255, Int(px[i * 4]) * 255 / a), gg = min(255, Int(px[i * 4 + 1]) * 255 / a), bb = min(255, Int(px[i * 4 + 2]) * 255 / a)
                        r[rr] += 1; g[gg] += 1; b[bb] += 1
                        l[min(255, (rr * 54 + gg * 183 + bb * 19) >> 8)] += 1
                    }
                }
                return (l, r, g, b)
            }.value
            guard let self, !Task.isCancelled else { return }
            (self.luminance, self.red, self.green, self.blue) = result
        }
    }
}

struct HistogramView: View {
    let model: HistogramModel
    @State private var mode = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor))
                if mode == 0 { HistogramShape(bins: model.luminance).fill(Color.primary.opacity(0.55)) }
                else {
                    HistogramShape(bins: model.red).fill(Color.red.opacity(0.45))
                    HistogramShape(bins: model.green).fill(Color.green.opacity(0.45))
                    HistogramShape(bins: model.blue).fill(Color.blue.opacity(0.45))
                }
            }
            .frame(height: 70)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            .accessibilityElement()
            .accessibilityLabel(Text("Histogram"))
            .accessibilityValue(Text(summary))
            Picker("Histogram", selection: $mode) { Text("Luminance").tag(0); Text("RGB").tag(1) }.pickerStyle(.segmented).labelsHidden().controlSize(.mini)
        }
    }

    var summary: String {
        let total = model.luminance.reduce(0, +)
        guard total > 0 else { return String(localized: "No data") }
        let shadows = model.luminance[0..<64].reduce(0, +) * 100 / total, highlights = model.luminance[192..<256].reduce(0, +) * 100 / total
        return String(localized: "\(shadows) percent shadows, \(highlights) percent highlights")
    }
}
