import Foundation
import Synchronization

/// Thread-safe store for asset bytes (placed images, PDFs, SVGs, RAW sources, videos).
/// Small assets are held in memory; large ones (video, RAW) are kept as files so they
/// are never loaded wholesale. Linked assets are resolved via security-scoped bookmarks.
public final class AssetStore: Sendable {
    public enum Payload: Sendable {
        case data(Data)
        case file(URL)
    }

    private let payloads = Mutex<[AssetID: Payload]>([:])
    private let resolvedLinks = Mutex<[AssetID: URL]>([:])

    public init() {}

    public func set(_ payload: Payload?, for id: AssetID) { payloads.withLock { $0[id] = payload } }
    public func payload(for id: AssetID) -> Payload? { payloads.withLock { $0[id] } }
    public var allIDs: [AssetID] { payloads.withLock { Array($0.keys) } }

    /// Returns the asset's bytes, reading from disk or a linked location as needed.
    public func data(for record: AssetRecord) throws -> Data {
        switch record.storage {
        case .embedded:
            switch payload(for: record.id) {
            case .data(let d): return d
            case .file(let url): return try Data(contentsOf: url, options: .mappedIfSafe)
            case nil: throw LumeraError.missingLinkedAsset(name: record.displayName)
            }
        case .linked:
            let url = try resolveLink(record)
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do { return try Data(contentsOf: url, options: .mappedIfSafe) }
            catch { throw LumeraError.missingLinkedAsset(name: record.displayName) }
        }
    }

    /// A file URL for the asset (writing embedded in-memory data to a temporary file if needed).
    /// Callers must balance `startAccessingSecurityScopedResource` for linked assets.
    public func fileURL(for record: AssetRecord) throws -> URL {
        switch record.storage {
        case .embedded(let filename):
            switch payload(for: record.id) {
            case .file(let url): return url
            case .data(let d):
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LumeraAssets", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent("\(record.id.uuidString)-\(filename)")
                if !FileManager.default.fileExists(atPath: url.path) { try d.write(to: url, options: .atomic) }
                set(.file(url), for: record.id)
                return url
            case nil: throw LumeraError.missingLinkedAsset(name: record.displayName)
            }
        case .linked:
            return try resolveLink(record)
        }
    }

    /// Resolves a linked asset's bookmark. Throws when the file is missing or access is stale.
    public func resolveLink(_ record: AssetRecord) throws -> URL {
        if let u = resolvedLinks.withLock({ $0[record.id] }) { return u }
        guard case .linked(let bookmark, let path, _, _) = record.storage else { throw LumeraError.missingLinkedAsset(name: record.displayName) }
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            // Bookmarks created outside the sandbox (tests) may be plain; fall back to the last known path.
            let fallback = URL(fileURLWithPath: path)
            guard FileManager.default.isReadableFile(atPath: fallback.path) else { throw LumeraError.missingLinkedAsset(name: record.displayName) }
            url = fallback
        }
        if stale { LumeraTrace.document.info("Linked asset bookmark is stale; it will be refreshed on next save") }
        guard FileManager.default.fileExists(atPath: url.path) || url.startAccessingSecurityScopedResource() else {
            throw LumeraError.missingLinkedAsset(name: record.displayName)
        }
        resolvedLinks.withLock { $0[record.id] = url }
        return url
    }

    public func forgetResolvedLink(_ id: AssetID) { _ = resolvedLinks.withLock { $0.removeValue(forKey: id) } }

    /// Creates a security-scoped bookmark for a user-selected file.
    public static func makeBookmark(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: [.fileSizeKey, .contentModificationDateKey], relativeTo: nil)
        } catch {
            // Outside the sandbox (unit tests) security scope isn't available; use a regular bookmark.
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }
}

/// Status of a linked asset for the relink UI.
public enum LinkStatus: Sendable, Equatable {
    case ok
    case missing
    case modified
    case embedded
}

extension AssetStore {
    public func linkStatus(_ record: AssetRecord) -> LinkStatus {
        guard case .linked(_, _, let size, let modified) = record.storage else { return .embedded }
        guard let url = try? resolveLink(record) else { return .missing }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return .missing }
        if let s = vals.fileSize, Int64(s) != size { return .modified }
        if let m = modified, let now = vals.contentModificationDate, abs(now.timeIntervalSince(m)) > 1 { return .modified }
        return .ok
    }
}
