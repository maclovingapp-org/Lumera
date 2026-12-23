import Foundation

/// Typed errors raised by Lumera's engine. Every case explains what happened, what was
/// preserved, and what the user can do next (via `LocalizedError` + `recoverySuggestion`).
public enum LumeraError: Error, Sendable, Equatable {
    case corruptDocument(detail: String)
    case unsupportedDocumentVersion(found: Int, supported: Int)
    case unsupportedFormat(typeIdentifier: String)
    case decodeFailed(detail: String)
    case encodeFailed(format: String, detail: String)
    case dimensionsTooLarge(width: Int, height: Int, limit: Int)
    case invalidDimensions(width: Int, height: Int)
    case missingLinkedAsset(name: String)
    case bookmarkStale(name: String)
    case diskFull
    case readOnlyDestination
    case cancelled
    case metalUnavailable
    case renderFailed(detail: String)
    case malformedInput(format: String, detail: String)
    case featureUnavailable(feature: String, reason: String)
    case videoCodecUnsupported(detail: String)
    case fontMissing(name: String)
    case invalidParameter(name: String, detail: String)
    case nothingToOperateOn(detail: String)
}

extension LumeraError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .corruptDocument(let d): return String(localized: "The document is damaged and could not be fully read. (\(d))")
        case .unsupportedDocumentVersion(let f, let s): return String(localized: "This document was created by a newer version of Lumera (format \(f); this version reads up to \(s)).")
        case .unsupportedFormat(let t): return String(localized: "Lumera can’t open files of this type (\(t)).")
        case .decodeFailed(let d): return String(localized: "The image could not be decoded. \(d)")
        case .encodeFailed(let f, let d): return String(localized: "Exporting as \(f) failed. \(d)")
        case .dimensionsTooLarge(let w, let h, let l): return String(localized: "\(w) × \(h) pixels exceeds this Mac’s limit of \(l) pixels per side.")
        case .invalidDimensions(let w, let h): return String(localized: "\(w) × \(h) is not a valid canvas size.")
        case .missingLinkedAsset(let n): return String(localized: "The linked file “\(n)” can’t be found.")
        case .bookmarkStale(let n): return String(localized: "Lumera no longer has permission to read “\(n)”.")
        case .diskFull: return String(localized: "There isn’t enough free disk space to save.")
        case .readOnlyDestination: return String(localized: "The destination is read-only.")
        case .cancelled: return String(localized: "The operation was cancelled.")
        case .metalUnavailable: return String(localized: "The graphics processor is unavailable.")
        case .renderFailed(let d): return String(localized: "Rendering failed. \(d)")
        case .malformedInput(let f, let d): return String(localized: "The \(f) file is malformed: \(d)")
        case .featureUnavailable(let f, let r): return String(localized: "\(f) is unavailable: \(r)")
        case .videoCodecUnsupported(let d): return String(localized: "This video uses a codec macOS can’t decode. \(d)")
        case .fontMissing(let n): return String(localized: "The font “\(n)” isn’t installed.")
        case .invalidParameter(let n, let d): return String(localized: "Invalid value for \(n): \(d)")
        case .nothingToOperateOn(let d): return d
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .corruptDocument: return String(localized: "Lumera recovered every readable layer. Use File ▸ Revert To ▸ Browse All Versions to restore an earlier version, or save the recovered content under a new name.")
        case .unsupportedDocumentVersion: return String(localized: "Update Lumera to open this document. The file has not been modified.")
        case .unsupportedFormat, .decodeFailed: return String(localized: "Convert the file to PNG, JPEG, TIFF, or HEIC and try again. The original file was not changed.")
        case .encodeFailed: return String(localized: "Your document is unchanged. Try another format or destination.")
        case .dimensionsTooLarge, .invalidDimensions: return String(localized: "Choose a smaller size or a lower resolution.")
        case .missingLinkedAsset, .bookmarkStale: return String(localized: "Choose Relink… to locate the file. Lumera keeps showing the last cached preview until then.")
        case .diskFull: return String(localized: "Free some space, then save again. Your edits are still open in Lumera and nothing was overwritten.")
        case .readOnlyDestination: return String(localized: "Save to a different folder. Your edits are still open in Lumera.")
        case .cancelled: return nil
        case .metalUnavailable, .renderFailed: return String(localized: "Your document is safe. Try closing other graphics-intensive apps, then reopen the document.")
        case .malformedInput: return String(localized: "Lumera imported everything it could read safely. The original file was not changed.")
        case .featureUnavailable: return String(localized: "All other Lumera features remain available.")
        case .videoCodecUnsupported: return String(localized: "Convert the video to H.264, HEVC, or ProRes with a video app and import it again.")
        case .fontMissing: return String(localized: "Lumera is showing a substitute font. Install the font or choose another one to remove this warning.")
        case .invalidParameter: return String(localized: "Enter a value within the allowed range.")
        case .nothingToOperateOn: return nil
        }
    }
}

extension Error {
    /// True when the error represents user or task cancellation.
    public var isCancellation: Bool {
        if self is CancellationError { return true }
        if let e = self as? LumeraError, e == .cancelled { return true }
        let ns = self as NSError
        return ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError
    }
}
