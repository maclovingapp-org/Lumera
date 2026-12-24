import Foundation
import CoreGraphics

/// A document or export color profile. Named profiles map to system-provided
/// `CGColorSpace` names (so Adobe RGB, ProPhoto, etc. come from macOS ColorSync,
/// not from redistributed ICC files). Custom profiles embed the user's ICC data.
public enum ColorProfile: Codable, Hashable, Sendable, Identifiable {
    case sRGB
    case displayP3
    case adobeRGB
    case proPhotoRGB
    case rec2020
    case linearSRGB
    case genericGray
    case icc(name: String, data: Data)

    public static let builtIn: [ColorProfile] = [.sRGB, .displayP3, .adobeRGB, .proPhotoRGB, .rec2020, .linearSRGB, .genericGray]

    public var id: String {
        switch self {
        case .icc(let name, let data): return "icc:\(name):\(data.count)"
        default: return systemName ?? displayName
        }
    }

    public var displayName: String {
        switch self {
        case .sRGB: return "sRGB IEC61966-2.1"
        case .displayP3: return "Display P3"
        case .adobeRGB: return "Adobe RGB (1998)"
        case .proPhotoRGB: return "ProPhoto RGB (ROMM)"
        case .rec2020: return "Rec. ITU-R BT.2020"
        case .linearSRGB: return "Linear sRGB"
        case .genericGray: return "Generic Gray Gamma 2.2"
        case .icc(let name, _): return name
        }
    }

    var systemName: String? {
        switch self {
        case .sRGB: return CGColorSpace.sRGB as String
        case .displayP3: return CGColorSpace.displayP3 as String
        case .adobeRGB: return CGColorSpace.adobeRGB1998 as String
        case .proPhotoRGB: return CGColorSpace.rommrgb as String
        case .rec2020: return CGColorSpace.itur_2020 as String
        case .linearSRGB: return CGColorSpace.linearSRGB as String
        case .genericGray: return CGColorSpace.genericGrayGamma2_2 as String
        case .icc: return nil
        }
    }

    public var isGrayscale: Bool {
        if case .genericGray = self { return true }
        return cgColorSpace.model == .monochrome
    }

    /// The Core Graphics color space. Falls back to sRGB if a custom ICC profile can't be parsed.
    public var cgColorSpace: CGColorSpace {
        if let n = systemName, let cs = CGColorSpace(name: n as CFString) { return cs }
        if case .icc(_, let data) = self, let cs = CGColorSpace(iccData: data as CFData) { return cs }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// RGB space used for pixel storage (grayscale documents still store RGBA tiles).
    public var storageColorSpace: CGColorSpace {
        let cs = cgColorSpace
        // Input-only profiles (some scanners and cameras) can't be drawn into.
        if cs.model == .rgb && cs.supportsOutput { return cs }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    public var iccData: Data? { cgColorSpace.copyICCData() as Data? }

    /// Resolves a color space read from a file (e.g. an embedded ICC profile).
    public static func from(colorSpace cs: CGColorSpace?) -> ColorProfile {
        guard let cs else { return .sRGB }
        if let name = cs.name as String? {
            for p in builtIn where p.systemName == name { return p }
            if name == (CGColorSpace.extendedSRGB as String) { return .sRGB }
            if name == (CGColorSpace.extendedLinearSRGB as String) { return .linearSRGB }
            if name == (CGColorSpace.genericGrayGamma2_2 as String) || name == (CGColorSpace.linearGray as String) { return .genericGray }
        }
        if let data = cs.copyICCData() as Data? {
            let name = (cs.name as String?) ?? String(localized: "Embedded Profile")
            // Identify common embedded profiles by comparing ICC data with system ones.
            for p in builtIn where p.iccData == data { return p }
            return .icc(name: name, data: data)
        }
        if cs.model == .monochrome { return .genericGray }
        return .sRGB
    }

    // Codable: named profiles store their key; ICC profiles store data.
    private enum CodingKeys: String, CodingKey { case kind, name, data }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .sRGB: try c.encode("sRGB", forKey: .kind)
        case .displayP3: try c.encode("displayP3", forKey: .kind)
        case .adobeRGB: try c.encode("adobeRGB", forKey: .kind)
        case .proPhotoRGB: try c.encode("proPhotoRGB", forKey: .kind)
        case .rec2020: try c.encode("rec2020", forKey: .kind)
        case .linearSRGB: try c.encode("linearSRGB", forKey: .kind)
        case .genericGray: try c.encode("genericGray", forKey: .kind)
        case .icc(let name, let data):
            try c.encode("icc", forKey: .kind); try c.encode(name, forKey: .name); try c.encode(data, forKey: .data)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "sRGB": self = .sRGB
        case "displayP3": self = .displayP3
        case "adobeRGB": self = .adobeRGB
        case "proPhotoRGB": self = .proPhotoRGB
        case "rec2020": self = .rec2020
        case "linearSRGB": self = .linearSRGB
        case "genericGray": self = .genericGray
        case "icc": self = .icc(name: try c.decode(String.self, forKey: .name), data: try c.decode(Data.self, forKey: .data))
        default: self = .sRGB
        }
    }
}

/// Per-channel storage depth for raster data.
public enum BitDepth: Int, Codable, CaseIterable, Sendable, Identifiable {
    case eight = 8
    case sixteen = 16
    public var id: Int { rawValue }
    public var bytesPerPixel: Int { self == .eight ? 4 : 8 }
    public var displayName: String { self == .eight ? String(localized: "8 bits/channel") : String(localized: "16 bits/channel (half float)") }
}

/// Rendering intent used when converting between color profiles and for soft proofing.
public enum RenderingIntent: String, Codable, CaseIterable, Sendable, Identifiable {
    case perceptual, relativeColorimetric, saturation, absoluteColorimetric
    public var id: String { rawValue }
    public var cgIntent: CGColorRenderingIntent {
        switch self {
        case .perceptual: return .perceptual
        case .relativeColorimetric: return .relativeColorimetric
        case .saturation: return .saturation
        case .absoluteColorimetric: return .absoluteColorimetric
        }
    }
    public var displayName: String {
        switch self {
        case .perceptual: return String(localized: "Perceptual")
        case .relativeColorimetric: return String(localized: "Relative Colorimetric")
        case .saturation: return String(localized: "Saturation")
        case .absoluteColorimetric: return String(localized: "Absolute Colorimetric")
        }
    }
}
