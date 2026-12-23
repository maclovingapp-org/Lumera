import Foundation
import CoreGraphics
import CoreImage
import simd

/// A color stored as gamma-encoded components in the extended sRGB space.
/// Extended sRGB can represent wide-gamut (Display P3 and larger) colors with
/// components outside 0…1, so no information is lost for P3 swatches.
public struct LColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public init(white: Double, alpha: Double = 1) { self.init(red: white, green: white, blue: white, alpha: alpha) }

    public static let black = LColor(white: 0)
    public static let white = LColor(white: 1)
    public static let clear = LColor(white: 0, alpha: 0)
    public static let lumeraCyan = LColor(red: 0.18, green: 0.84, blue: 0.96)
    public static let lumeraViolet = LColor(red: 0.55, green: 0.36, blue: 0.98)

    /// Creates a color from a CGColor, converting to extended sRGB.
    public init?(cgColor: CGColor) {
        guard let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
              let converted = cgColor.converted(to: space, intent: .relativeColorimetric, options: nil),
              let c = converted.components, c.count >= 4 else { return nil }
        self.init(red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]), alpha: Double(c[3]))
    }

    public var cgColor: CGColor {
        let space = CGColorSpace(name: CGColorSpace.extendedSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let comps: [CGFloat] = [red, green, blue, alpha].map { CGFloat($0) }
        return CGColor(colorSpace: space, components: comps) ?? CGColor(gray: 0, alpha: 1)
    }

    public var ciColor: CIColor {
        let space = CGColorSpace(name: CGColorSpace.extendedSRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIColor(red: red, green: green, blue: blue, alpha: alpha, colorSpace: space) ?? CIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    public func withAlpha(_ a: Double) -> LColor { LColor(red: red, green: green, blue: blue, alpha: a) }

    /// Hex string `#RRGGBB` or `#RRGGBBAA` (clamped to sRGB).
    public var hexString: String {
        func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        if alpha < 0.999 { return String(format: "#%02X%02X%02X%02X", b(red), b(green), b(blue), b(alpha)) }
        return String(format: "#%02X%02X%02X", b(red), b(green), b(blue))
    }

    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
        } else {
            self.init(red: Double((v >> 24) & 0xFF) / 255, green: Double((v >> 16) & 0xFF) / 255, blue: Double((v >> 8) & 0xFF) / 255, alpha: Double(v & 0xFF) / 255)
        }
    }

    // MARK: HSB

    public struct HSB: Hashable, Sendable { public var hue, saturation, brightness, alpha: Double
        public init(hue: Double, saturation: Double, brightness: Double, alpha: Double) { self.hue = hue; self.saturation = saturation; self.brightness = brightness; self.alpha = alpha }
    }

    public var hsb: HSB {
        let r = red, g = green, b = blue
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 1e-9 {
            if mx == r { h = (g - b) / d + (g < b ? 6 : 0) }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h /= 6
        }
        return HSB(hue: h, saturation: mx <= 1e-9 ? 0 : d / mx, brightness: mx, alpha: alpha)
    }

    public init(hsb: HSB) {
        let h = (hsb.hue - floor(hsb.hue)) * 6, s = hsb.saturation, v = hsb.brightness
        let i = Int(h) % 6, f = h - floor(h)
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        let (r, g, b): (Double, Double, Double)
        switch i {
        case 0: (r, g, b) = (v, t, p)
        case 1: (r, g, b) = (q, v, p)
        case 2: (r, g, b) = (p, v, t)
        case 3: (r, g, b) = (p, q, v)
        case 4: (r, g, b) = (t, p, v)
        default: (r, g, b) = (v, p, q)
        }
        self.init(red: r, green: g, blue: b, alpha: hsb.alpha)
    }

    /// Rec. 709 relative luminance computed on linear components.
    public var luminance: Double {
        0.2126 * ColorMath.srgbToLinear(red) + 0.7152 * ColorMath.srgbToLinear(green) + 0.0722 * ColorMath.srgbToLinear(blue)
    }

    public var simd: SIMD4<Float> { SIMD4(Float(red), Float(green), Float(blue), Float(alpha)) }

    /// Linear interpolation in gamma-encoded space.
    public func mix(_ other: LColor, _ t: Double) -> LColor {
        LColor(red: red + (other.red - red) * t, green: green + (other.green - green) * t,
               blue: blue + (other.blue - blue) * t, alpha: alpha + (other.alpha - alpha) * t)
    }
}

/// Transfer-function and color-space math shared by the engine and tests.
public enum ColorMath {
    @inlinable public static func srgbToLinear(_ v: Double) -> Double {
        let a = abs(v)
        let r = a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)
        return v < 0 ? -r : r
    }

    @inlinable public static func linearToSRGB(_ v: Double) -> Double {
        let a = abs(v)
        let r = a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055
        return v < 0 ? -r : r
    }

    @inlinable public static func srgbToLinear(_ v: Float) -> Float { Float(srgbToLinear(Double(v))) }
    @inlinable public static func linearToSRGB(_ v: Float) -> Float { Float(linearToSRGB(Double(v))) }

    /// Converts linear sRGB to CIE XYZ (D65).
    public static func linearSRGBToXYZ(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let m = simd_double3x3(rows: [
            SIMD3(0.4124564, 0.3575761, 0.1804375),
            SIMD3(0.2126729, 0.7151522, 0.0721750),
            SIMD3(0.0193339, 0.1191920, 0.9503041),
        ])
        return m * c
    }

    /// Converts CIE XYZ (D65) to CIE L*a*b*.
    public static func xyzToLab(_ xyz: SIMD3<Double>) -> SIMD3<Double> {
        let white = SIMD3(0.95047, 1.0, 1.08883)
        func f(_ t: Double) -> Double { t > 216.0 / 24389.0 ? cbrt(t) : (24389.0 / 27.0 * t + 16) / 116 }
        let r = xyz / white
        let fx = f(r.x), fy = f(r.y), fz = f(r.z)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    /// CIE76 color difference between two sRGB colors (0 = identical, ~2.3 = just noticeable).
    public static func deltaE(_ a: LColor, _ b: LColor) -> Double {
        func lab(_ c: LColor) -> SIMD3<Double> {
            xyzToLab(linearSRGBToXYZ(SIMD3(srgbToLinear(c.red), srgbToLinear(c.green), srgbToLinear(c.blue))))
        }
        return simd_distance(lab(a), lab(b))
    }

    /// Color temperature (Kelvin) to an approximate sRGB white point, for UI swatches.
    public static func kelvinToRGB(_ k: Double) -> LColor {
        let t = k / 100
        var r, g, b: Double
        if t <= 66 { r = 255; g = 99.4708025861 * log(t) - 161.1195681661 }
        else { r = 329.698727446 * pow(t - 60, -0.1332047592); g = 288.1221695283 * pow(t - 60, -0.0755148492) }
        if t >= 66 { b = 255 } else if t <= 19 { b = 0 } else { b = 138.5177312231 * log(t - 10) - 305.0447927307 }
        func c(_ v: Double) -> Double { min(max(v, 0), 255) / 255 }
        return LColor(red: c(r), green: c(g), blue: c(b))
    }
}

/// Color harmonies used by the color inspector.
public enum ColorHarmony: String, CaseIterable, Codable, Sendable, Identifiable {
    case complementary, analogous, triadic, splitComplementary, tetradic, monochromatic
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .complementary: return String(localized: "Complementary")
        case .analogous: return String(localized: "Analogous")
        case .triadic: return String(localized: "Triadic")
        case .splitComplementary: return String(localized: "Split Complementary")
        case .tetradic: return String(localized: "Tetradic")
        case .monochromatic: return String(localized: "Monochromatic")
        }
    }

    public func colors(for base: LColor) -> [LColor] {
        let h = base.hsb
        func rot(_ d: Double) -> LColor { LColor(hsb: .init(hue: h.hue + d / 360, saturation: h.saturation, brightness: h.brightness, alpha: h.alpha)) }
        switch self {
        case .complementary: return [base, rot(180)]
        case .analogous: return [rot(-30), base, rot(30)]
        case .triadic: return [base, rot(120), rot(240)]
        case .splitComplementary: return [base, rot(150), rot(210)]
        case .tetradic: return [base, rot(90), rot(180), rot(270)]
        case .monochromatic:
            return [0.35, 0.55, 0.75, 1.0].map { LColor(hsb: .init(hue: h.hue, saturation: h.saturation, brightness: $0 * max(h.brightness, 0.2), alpha: h.alpha)) }
        }
    }
}
