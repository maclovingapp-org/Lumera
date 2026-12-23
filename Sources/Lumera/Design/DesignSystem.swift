import SwiftUI
import AppKit
import LumeraKit

/// Lumera design tokens. Semantic system colors are used for all standard UI; tokens only
/// add Lumera-specific spacing, radii and the brand spectrum used sparingly.
enum LM {
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 6
        static let m: CGFloat = 8
        static let l: CGFloat = 12
        static let xl: CGFloat = 16
        static let xxl: CGFloat = 24
    }
    enum Radius {
        static let control: CGFloat = 6
        static let panel: CGFloat = 10
        static let strip: CGFloat = 14
        static let thumb: CGFloat = 4
    }
    enum Size {
        static let toolButton: CGFloat = 30
        static let railWidth: CGFloat = 44
        static let panelMin: CGFloat = 240
        static let panelDefault: CGFloat = 288
        static let panelMax: CGFloat = 460
        static let thumbnail: CGFloat = 34
        static let rowHeight: CGFloat = 40
        static let minHitTarget: CGFloat = 22
    }
    /// Brand spectrum (cyan → violet) used for the icon, focus accents and progress.
    static let cyan = Color(red: 0.18, green: 0.84, blue: 0.96)
    static let violet = Color(red: 0.55, green: 0.36, blue: 0.98)
    static let spectrum = LinearGradient(colors: [cyan, violet], startPoint: .leading, endPoint: .trailing)

    /// Neutral canvas pasteboard color (color-judgment safe, no tint).
    static func pasteboard(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> NSColor {
        switch (scheme, contrast) {
        case (.dark, .increased): return NSColor(white: 0.08, alpha: 1)
        case (.dark, _): return NSColor(white: 0.14, alpha: 1)
        case (_, .increased): return NSColor(white: 0.93, alpha: 1)
        default: return NSColor(white: 0.84, alpha: 1)
        }
    }
}

/// Accessibility overrides. Uses the system settings, plus launch-argument overrides used
/// only by the visual-QA harness (`-LumeraQAReduceTransparency YES` etc.), so reduced
/// transparency/contrast states can be inspected without changing system settings.
@MainActor
enum AccessibilityPrefs {
    static var reduceTransparency: Bool {
        UserDefaults.standard.bool(forKey: "LumeraQAReduceTransparency") || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }
    static var increaseContrast: Bool {
        UserDefaults.standard.bool(forKey: "LumeraQAIncreaseContrast") || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
    static var reduceMotion: Bool {
        UserDefaults.standard.bool(forKey: "LumeraQAReduceMotion") || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    static var differentiateWithoutColor: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
    }
}

/// Environment flags mirrored from `AccessibilityPrefs` so views update consistently.
struct LumeraAccessibility: Equatable {
    var reduceTransparency = false
    var increaseContrast = false
    var reduceMotion = false
    var differentiateWithoutColor = false

    @MainActor static var current: LumeraAccessibility {
        LumeraAccessibility(reduceTransparency: AccessibilityPrefs.reduceTransparency, increaseContrast: AccessibilityPrefs.increaseContrast,
                            reduceMotion: AccessibilityPrefs.reduceMotion, differentiateWithoutColor: AccessibilityPrefs.differentiateWithoutColor)
    }
}

private struct LumeraAccessibilityKey: EnvironmentKey { static let defaultValue = LumeraAccessibility() }
extension EnvironmentValues {
    var lumeraA11y: LumeraAccessibility {
        get { self[LumeraAccessibilityKey.self] }
        set { self[LumeraAccessibilityKey.self] = newValue }
    }
}

extension View {
    /// Compact floating chrome: Liquid Glass normally; an opaque, high-contrast material when
    /// Reduce Transparency or Increase Contrast is on.
    func lumeraGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        modifier(GlassChrome(shape: AnyShape(shape), interactive: interactive))
    }

    /// Animation that respects Reduce Motion.
    func lumeraAnimation<V: Equatable>(_ a: Animation = .smooth(duration: 0.28), value: V) -> some View {
        modifier(MotionAware(animation: a, value: value))
    }
}

struct GlassChrome: ViewModifier {
    let shape: AnyShape
    let interactive: Bool
    @Environment(\.lumeraA11y) private var a11y
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if a11y.reduceTransparency || a11y.increaseContrast {
            content
                .background(shape.fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(shape.stroke(Color.primary.opacity(a11y.increaseContrast ? 0.6 : 0.18), lineWidth: a11y.increaseContrast ? 1.5 : 0.5))
        } else {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        }
    }
}

struct MotionAware<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.lumeraA11y) private var a11y
    func body(content: Content) -> some View {
        content.animation(a11y.reduceMotion ? nil : animation, value: value)
    }
}

/// Small section header used in dense inspectors (title case per macOS guidance).
struct PanelSectionHeader: View {
    let title: String
    var systemImage: String?
    var trailing: AnyView?
    init(_ title: String, systemImage: String? = nil, trailing: AnyView? = nil) { self.title = title; self.systemImage = systemImage; self.trailing = trailing }
    var body: some View {
        HStack(spacing: LM.Space.s) {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(.secondary).imageScale(.small) }
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            trailing
        }
        .accessibilityAddTraits(.isHeader)
        .padding(.top, LM.Space.xs)
    }
}

/// A labeled numeric slider with a compact field, used by adjustments/effects/brushes.
struct ParamSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    var unit: String?
    var defaultValue: Double?
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                TextField("", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 58)
                    .focused($fieldFocused)
                    .onSubmit { commitText() }
                    .accessibilityLabel(Text("\(title) value"))
                if let unit { Text(unit).font(.caption).foregroundStyle(.secondary).frame(minWidth: 14, alignment: .leading) }
            }
            Slider(value: Binding(get: { value }, set: { newValue in value = step.map { s in ((newValue / s).rounded() * s) } ?? newValue }), in: range, onEditingChanged: onEditingChanged)
                .controlSize(.small)
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(formatted(value)))
        }
        .contextMenu {
            if let d = defaultValue { Button("Reset to Default") { value = d; onEditingChanged(false) } }
        }
        .onAppear { text = formatted(value) }
        .onChange(of: value) { _, v in if !fieldFocused { text = formatted(v) } }
    }

    func formatted(_ v: Double) -> String {
        let span = range.upperBound - range.lowerBound
        if let step, step >= 1 { return String(Int(v.rounded())) }
        return span > 50 ? String(format: "%.0f", v) : (span > 5 ? String(format: "%.1f", v) : String(format: "%.2f", v))
    }

    func commitText() {
        let cleaned = text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if let v = Double(cleaned), v.isFinite {
            value = min(max(v, range.lowerBound), range.upperBound)
            onEditingChanged(false)
        }
        text = formatted(value)
    }
}

extension LColor {
    var swiftUI: Color { Color(cgColor: cgColor) }
    var nsColor: NSColor { NSColor(cgColor: cgColor) ?? .black }
    init(_ ns: NSColor) {
        let c = ns.usingColorSpace(.extendedSRGB) ?? ns.usingColorSpace(.sRGB) ?? .black
        self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent), alpha: Double(c.alphaComponent))
    }
}
