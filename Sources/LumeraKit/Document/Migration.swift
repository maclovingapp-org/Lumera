import Foundation

/// Upgrades manifests written by older schema versions.
///
/// History:
/// - v1: layers used `hidden` (Bool) and `opacityPercent` (0–100); canvas used `profile` (String) and `depth` (Int).
/// - v2: `isVisible`, `opacity` (0–1), `colorProfile` object, `bitDepth`; no artboards, guides or print marks.
/// - v3: current. Adds blending space, guides, grid, print marks, timeline, `minimumReaderVersion`.
public enum DocumentMigration {
    public static func migrate(_ json: [String: Any], from version: Int) throws -> [String: Any] {
        var j = json
        var v = version
        if v == 1 { j = v1to2(j); v = 2 }
        if v == 2 { j = v2to3(j); v = 3 }
        j["schemaVersion"] = v
        return j
    }

    static func v1to2(_ json: [String: Any]) -> [String: Any] {
        var j = json
        if var canvas = j["canvas"] as? [String: Any] {
            let profile = canvas.removeValue(forKey: "profile") as? String ?? "sRGB"
            let known = ["sRGB", "displayP3", "adobeRGB", "proPhotoRGB", "rec2020", "linearSRGB", "genericGray"]
            canvas["colorProfile"] = ["kind": known.contains(profile) ? profile : "sRGB"]
            let depth = canvas.removeValue(forKey: "depth") as? Int ?? 8
            canvas["bitDepth"] = depth >= 16 ? 16 : 8
            j["canvas"] = canvas
        }
        if let layers = j["layers"] as? [[String: Any]] {
            j["layers"] = layers.map { l -> [String: Any] in
                var l = l
                if let hidden = l.removeValue(forKey: "hidden") as? Bool { l["isVisible"] = !hidden }
                if let pct = l.removeValue(forKey: "opacityPercent") as? Double { l["opacity"] = max(0, min(1, pct / 100)) }
                else if let pct = l["opacityPercent"] as? Int { l["opacity"] = max(0, min(1, Double(pct) / 100)); l["opacityPercent"] = nil }
                return l
            }
        }
        return j
    }

    static func v2to3(_ json: [String: Any]) -> [String: Any] {
        var j = json
        if var canvas = j["canvas"] as? [String: Any] {
            if canvas["blendingSpace"] == nil { canvas["blendingSpace"] = "perceptual" }
            if canvas["guides"] == nil { canvas["guides"] = [Any]() }
            if canvas["grid"] == nil { canvas["grid"] = ["spacing": 50, "subdivisions": 4, "color": ["red": 0.3, "green": 0.6, "blue": 1.0, "alpha": 0.35]] }
            if canvas["printMarks"] == nil { canvas["printMarks"] = ["margin": 0, "bleed": 0] }
            if canvas["timelineDuration"] == nil { canvas["timelineDuration"] = 0 }
            if canvas["frameRate"] == nil { canvas["frameRate"] = 30 }
            if canvas["resolution"] == nil { canvas["resolution"] = 72 }
            j["canvas"] = canvas
        }
        for key in ["savedSelections", "swatches", "assets", "rasters", "layers", "rootLayers"] where j[key] == nil { j[key] = [Any]() }
        if j["metadata"] == nil { j["metadata"] = ["keywords": [Any](), "sourceEXIF": [String: Any](), "createdWith": "Lumera", "created": ISO8601DateFormatter().string(from: Date())] }
        if j["writer"] == nil { j["writer"] = "Lumera (migrated)" }
        j["minimumReaderVersion"] = 3
        return j
    }
}

/// Build/version information read from the main bundle's Info.plist.
public struct LumeraVersion: Sendable, Equatable {
    public var marketing: String
    public var build: String
    public var commit: String
    public var schema: Int

    public static var current: LumeraVersion {
        let info = Bundle.main.infoDictionary ?? [:]
        return LumeraVersion(marketing: info["CFBundleShortVersionString"] as? String ?? "1.0.0",
                             build: info["CFBundleVersion"] as? String ?? "1",
                             commit: info["LumeraCommitID"] as? String ?? "local",
                             schema: DocumentPackage.schemaVersion)
    }
}

/// Semantic version parsing and comparison used by release tooling tests and the updater.
public struct SemanticVersion: Comparable, Sendable, CustomStringConvertible {
    public var major: Int, minor: Int, patch: Int
    public var prerelease: String?

    public init?(_ s: String) {
        let parts = s.split(separator: "-", maxSplits: 1)
        let nums = parts[0].split(separator: ".")
        guard nums.count == 3, let a = Int(nums[0]), let b = Int(nums[1]), let c = Int(nums[2]), a >= 0, b >= 0, c >= 0 else { return nil }
        guard nums.allSatisfy({ $0.count == 1 || !$0.hasPrefix("0") }) else { return nil }
        major = a; minor = b; patch = c
        if parts.count > 1 {
            let pre = String(parts[1])
            guard !pre.isEmpty, pre.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." }) else { return nil }
            prerelease = pre
        }
    }

    public var description: String { "\(major).\(minor).\(patch)" + (prerelease.map { "-\($0)" } ?? "") }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        if (a.major, a.minor, a.patch) != (b.major, b.minor, b.patch) { return (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil): return false
        case (nil, _): return false
        case (_, nil): return true
        case (let x?, let y?): return x.compare(y, options: .numeric) == .orderedAscending
        }
    }
}
