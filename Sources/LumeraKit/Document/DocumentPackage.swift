import Foundation
import Compression
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import zlib

/// The `.lumera` package format.
///
/// ```
/// Name.lumera/
///   manifest.json            versioned manifest (canvas, layer tree, assets, metadata)
///   Rasters/<uuid>.lrt       tiled raster: header + tile index + LZFSE-compressed tiles
///   Assets/<uuid>-<name>     embedded source assets (images, PDF, SVG, RAW, video)
///   QuickLook/Thumbnail.png  512px thumbnail
///   QuickLook/Preview.png    up to 2048px preview
/// ```
public enum DocumentPackage {
    /// Current schema version written by this build.
    public static let schemaVersion = 3
    /// Oldest schema version this build can migrate.
    public static let minimumReadableVersion = 1
    public static let manifestName = "manifest.json"
    public static let fileExtension = "lumera"
    public static let typeIdentifier = "com.macloving.lumera.document"

    // MARK: Manifest

    struct Manifest: Codable {
        var schemaVersion: Int
        var minimumReaderVersion: Int
        var writer: String
        var canvas: CanvasSpec
        var rootLayers: [LayerID]
        var layers: [Layer]
        var rasters: [RasterRecord]
        var assets: [AssetRecord]
        var selection: RasterID?
        var savedSelections: [SavedSelection]
        var swatches: [Swatch]
        var metadata: DocumentMetadata
        var activeLayer: LayerID?
    }

    struct RasterRecord: Codable {
        var id: RasterID
        var width: Int
        var height: Int
        var layout: PixelLayout
        var defaultValue: UInt8
        var file: String
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        e.dataEncodingStrategy = .base64
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        d.dataDecodingStrategy = .base64
        return d
    }

    // MARK: Write

    public struct WriteOptions: Sendable {
        /// Existing package whose unchanged raster/asset files may be cloned instead of re-encoded.
        public var originalURL: URL?
        public var thumbnail: CGImage?
        public var preview: CGImage?
        public init(originalURL: URL? = nil, thumbnail: CGImage? = nil, preview: CGImage? = nil) {
            self.originalURL = originalURL; self.thumbnail = thumbnail; self.preview = preview
        }
    }

    /// Writes a complete package at `url` (which must not exist). Used directly by NSDocument's
    /// safe-save (which provides a temporary URL and swaps atomically) and by `writeAtomically`.
    public static func write(_ snap: DocumentSnapshot, activeLayer: LayerID?, to url: URL, options: WriteOptions = WriteOptions(), progress: Progress? = nil) throws {
        try LumeraTrace.interval("DocumentSave") {
            let fm = FileManager.default
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            let rasterDir = url.appendingPathComponent("Rasters", isDirectory: true)
            let assetDir = url.appendingPathComponent("Assets", isDirectory: true)
            try fm.createDirectory(at: rasterDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: assetDir, withIntermediateDirectories: true)

            // Collect every raster referenced by the document (layers, masks, selections).
            var rasterIDs: [RasterID] = []
            for l in snap.layers.values {
                if let r = l.content.rasterID { rasterIDs.append(r) }
                if let m = l.mask?.bitmap { rasterIDs.append(m) }
            }
            rasterIDs.append(contentsOf: snap.savedSelections.map(\.raster))
            var selectionID: RasterID?
            var rasters = snap.rasters
            if let sel = snap.selection { let sid = UUID(); rasters[sid] = sel; rasterIDs.append(sid); selectionID = sid }
            rasterIDs = Array(Set(rasterIDs)).sorted { $0.uuidString < $1.uuidString }

            let total = Int64(rasterIDs.count + snap.assets.count + 2)
            progress?.totalUnitCount = total

            var records: [RasterRecord] = []
            for rid in rasterIDs {
                try Task.checkCancellation()
                guard let r = rasters[rid] else { continue }
                let file = "\(rid.uuidString).lrt"
                let dest = rasterDir.appendingPathComponent(file)
                try RasterFile.write(r, to: dest)
                records.append(RasterRecord(id: rid, width: r.width, height: r.height, layout: r.layout, defaultValue: r.defaultValue, file: file))
                progress?.completedUnitCount += 1
            }

            var assetRecords: [AssetRecord] = []
            for (_, original) in snap.assets.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                try Task.checkCancellation()
                var rec = original
                if case .embedded(let filename) = rec.storage {
                    let stored = shortFilename(filename)
                    if stored != filename { rec.storage = .embedded(filename: stored) }
                    let dest = assetDir.appendingPathComponent(safeFilename(rec.id, stored))
                    switch snap.assetStore.payload(for: rec.id) {
                    case .data(let d): try d.write(to: dest)
                    case .file(let src):
                        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                        try fm.copyItem(at: src, to: dest) // APFS clone when possible
                    case nil:
                        // Try the original package location before giving up on the asset.
                        if let orig = options.originalURL?.appendingPathComponent("Assets").appendingPathComponent(safeFilename(rec.id, filename)),
                           fm.fileExists(atPath: orig.path) {
                            try fm.copyItem(at: orig, to: dest)
                        } else {
                            LumeraTrace.document.error("Embedded asset missing at save time; record kept for recovery")
                        }
                    }
                }
                assetRecords.append(rec)
                progress?.completedUnitCount += 1
            }

            let manifest = Manifest(schemaVersion: schemaVersion, minimumReaderVersion: 3, writer: "Lumera \(LumeraVersion.current.marketing) (\(LumeraVersion.current.build))",
                                    canvas: snap.canvas, rootLayers: snap.rootLayers,
                                    layers: snap.layers.values.sorted { $0.id.uuidString < $1.id.uuidString },
                                    rasters: records, assets: assetRecords, selection: selectionID, savedSelections: snap.savedSelections,
                                    swatches: snap.swatches, metadata: snap.metadata, activeLayer: activeLayer)
            var data = try encoder.encode(manifest)
            if !snap.unknownManifestFields.isEmpty, var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (k, v) in snap.unknownManifestFields where obj[k] == nil {
                    if let vd = try? JSONEncoder().encode(v), let vo = try? JSONSerialization.jsonObject(with: vd, options: .fragmentsAllowed) { obj[k] = vo }
                }
                data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .prettyPrinted])
            }
            try data.write(to: url.appendingPathComponent(manifestName))
            progress?.completedUnitCount += 1

            let ql = url.appendingPathComponent("QuickLook", isDirectory: true)
            try fm.createDirectory(at: ql, withIntermediateDirectories: true)
            if let t = options.thumbnail { try writePNG(t, to: ql.appendingPathComponent("Thumbnail.png")) }
            if let p = options.preview { try writePNG(p, to: ql.appendingPathComponent("Preview.png")) }
            progress?.completedUnitCount += 1
        }
    }

    /// Writes to a temporary sibling then atomically replaces `url`. An interrupted save
    /// never damages the existing document.
    public static func writeAtomically(_ snap: DocumentSnapshot, activeLayer: LayerID?, to url: URL, options: WriteOptions = WriteOptions()) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        let tmp = parent.appendingPathComponent(".\(url.lastPathComponent).saving-\(UUID().uuidString)")
        do {
            try write(snap, activeLayer: activeLayer, to: tmp, options: options)
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw mapWriteError(error)
        }
    }

    public static func mapWriteError(_ error: any Error) -> any Error {
        if error.isCancellation { return LumeraError.cancelled }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return LumeraError.diskFull }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return LumeraError.diskFull }
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteVolumeReadOnlyError || ns.code == NSFileWriteNoPermissionError) { return LumeraError.readOnlyDestination }
        return error
    }

    static func safeFilename(_ id: AssetID, _ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return "\(id.uuidString)-\(cleaned.prefix(120))"
    }

    /// A name that fits a file system entry (255 UTF-8 bytes) after the asset ID is put in front
    /// of it, and that keeps its extension: RAW and video files are recognized by it.
    static func shortFilename(_ name: String) -> String {
        guard name.count > 120 || name.utf8.count > 200 else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension.utf8.count <= 16 ? ns.pathExtension : ""
        var base = String((ext.isEmpty ? name : ns.deletingPathExtension).prefix(100))
        while base.utf8.count > 180 { base.removeLast() }
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw LumeraError.encodeFailed(format: "PNG", detail: "") }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw LumeraError.encodeFailed(format: "PNG", detail: "") }
    }

    // MARK: Read

    public struct ReadResult: Sendable {
        public var snapshot: DocumentSnapshot
        public var activeLayer: LayerID?
        public var migratedFrom: Int?
        public var warnings: [String]
    }

    /// Reads and validates a package. Recovers every readable layer from damaged packages
    /// and reports what was repaired in `warnings`.
    public static func read(from url: URL, progress: Progress? = nil) throws -> ReadResult {
        try LumeraTrace.interval("DocumentOpen") {
            let manifestURL = url.appendingPathComponent(manifestName)
            let raw: Data
            do { raw = try Data(contentsOf: manifestURL) } catch { throw LumeraError.corruptDocument(detail: String(localized: "The manifest is missing.")) }
            guard var json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
                throw LumeraError.corruptDocument(detail: String(localized: "The manifest is not valid JSON."))
            }
            let version = json["schemaVersion"] as? Int ?? 1
            let minReader = json["minimumReaderVersion"] as? Int ?? version
            if minReader > schemaVersion { throw LumeraError.unsupportedDocumentVersion(found: version, supported: schemaVersion) }
            if version < minimumReadableVersion { throw LumeraError.unsupportedDocumentVersion(found: version, supported: schemaVersion) }
            var migratedFrom: Int?
            if version < schemaVersion {
                json = try DocumentMigration.migrate(json, from: version)
                migratedFrom = version
            }
            let knownKeys: Set<String> = ["schemaVersion", "minimumReaderVersion", "writer", "canvas", "rootLayers", "layers", "rasters", "assets",
                                          "selection", "savedSelections", "swatches", "metadata", "activeLayer"]
            var unknown: [String: JSONValue] = [:]
            for (k, v) in json where !knownKeys.contains(k) {
                if let d = try? JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed), let jv = try? decoder.decode(JSONValue.self, from: d) { unknown[k] = jv }
            }
            let manifest: Manifest
            do {
                let data = try JSONSerialization.data(withJSONObject: json)
                manifest = try decoder.decode(Manifest.self, from: data)
            } catch {
                throw LumeraError.corruptDocument(detail: String(localized: "The layer structure could not be read (\(String(describing: error).prefix(160))).") )
            }
            var warnings: [String] = []
            progress?.totalUnitCount = Int64(manifest.rasters.count + manifest.assets.count)

            // Rasters
            var rasters: [RasterID: RasterImage] = [:]
            for rec in manifest.rasters {
                try Task.checkCancellation()
                let file = url.appendingPathComponent("Rasters").appendingPathComponent(rec.file)
                do {
                    // A record names a file inside this package, never a path.
                    guard !rec.file.contains("/"), rec.file != "..", rec.file != "." else { throw LumeraError.corruptDocument(detail: "raster path") }
                    let (r, damaged) = try RasterFile.read(from: file, expectedWidth: rec.width, expectedHeight: rec.height, layout: rec.layout, defaultValue: rec.defaultValue)
                    rasters[rec.id] = r
                    if damaged > 0 { warnings.append(String(localized: "\(damaged) damaged tiles were replaced with transparency.")) }
                } catch {
                    warnings.append(String(localized: "Pixel data for one layer was missing or unreadable and was replaced with an empty layer."))
                    rasters[rec.id] = RasterImage(width: min(rec.width, 100_000), height: min(rec.height, 100_000), layout: rec.layout, defaultValue: rec.defaultValue)
                }
                progress?.completedUnitCount += 1
            }

            // Assets
            let store = AssetStore()
            var assets: [AssetID: AssetRecord] = [:]
            for rec in manifest.assets {
                assets[rec.id] = rec
                if case .embedded(let filename) = rec.storage {
                    let f = url.appendingPathComponent("Assets").appendingPathComponent(safeFilename(rec.id, filename))
                    if (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                        // Copy to a private temp location so autosave-in-place can't pull the file out from under us.
                        store.set(.file(Self.stageAsset(f, id: rec.id)), for: rec.id)
                    } else {
                        warnings.append(String(localized: "The embedded file “\(rec.displayName)” is missing."))
                    }
                }
                progress?.completedUnitCount += 1
            }

            // Layer tree validation & repair.
            var layers: [LayerID: Layer] = [:]
            for l in manifest.layers { layers[l.id] = l }
            var repaired = 0
            for (id, var l) in layers {
                let before = l.children.count
                l.children = l.children.filter { layers[$0] != nil && $0 != id }
                if let rid = l.content.rasterID, rasters[rid] == nil {
                    rasters[rid] = RasterImage(width: manifest.canvas.width, height: manifest.canvas.height, layout: manifest.canvas.pixelLayout)
                    repaired += 1
                }
                if let m = l.mask?.bitmap, rasters[m] == nil { l.mask?.bitmap = nil; repaired += 1 }
                if l.children.count != before { repaired += 1 }
                if let q = l.liquify, !q.isValid { l.liquify = nil; repaired += 1 }
                if let w = l.warp, !w.isValid { l.warp = nil; repaired += 1 }
                layers[id] = l
            }
            var roots = manifest.rootLayers.filter { layers[$0] != nil }
            // Detect cycles and multiply-parented layers; keep the first parent.
            var seen = Set<LayerID>()
            // Rendering and the layers panel walk the tree recursively, so nesting is limited;
            // anything deeper is recovered at the top like other unreachable layers.
            func claim(_ ids: [LayerID], depth: Int = 0) -> [LayerID] {
                guard depth < maxNesting else { return [] }
                var out: [LayerID] = []
                for id in ids where !seen.contains(id) {
                    seen.insert(id); out.append(id)
                    if var l = layers[id] { l.children = claim(l.children, depth: depth + 1); layers[id] = l }
                }
                return out
            }
            roots = claim(roots)
            // Orphans (present in the manifest but unreachable) are recovered at the top.
            let orphans = layers.keys.filter { !seen.contains($0) }.sorted { $0.uuidString < $1.uuidString }
            if !orphans.isEmpty {
                repaired += orphans.count
                roots.append(contentsOf: claim(orphans))
            }
            if repaired > 0 { warnings.append(String(localized: "Lumera repaired \(repaired) damaged references in the layer structure.")) }

            var selection: RasterImage?
            if let sid = manifest.selection { selection = rasters.removeValue(forKey: sid) }

            let snap = DocumentSnapshot(canvas: manifest.canvas, layers: layers, rootLayers: roots, rasters: rasters, assets: assets,
                                        selection: selection, savedSelections: manifest.savedSelections, swatches: manifest.swatches,
                                        metadata: manifest.metadata, unknownManifestFields: unknown, revision: 0, assetStore: store)
            return ReadResult(snapshot: snap, activeLayer: manifest.activeLayer, migratedFrom: migratedFrom, warnings: warnings)
        }
    }

    /// Deepest group nesting a document may have.
    static let maxNesting = 128

    static func stageAsset(_ url: URL, id: AssetID) -> URL {
        guard let dest = try? AssetStaging.newFile(named: url.lastPathComponent) else { return url }
        do { try FileManager.default.copyItem(at: url, to: dest); return dest } catch { return url }
    }

    /// Reads only the thumbnail (used by Quick Look and the welcome window).
    public static func thumbnail(at url: URL, preferPreview: Bool = false) -> CGImage? {
        let names = preferPreview ? ["Preview.png", "Thumbnail.png"] : ["Thumbnail.png", "Preview.png"]
        for n in names {
            let u = url.appendingPathComponent("QuickLook").appendingPathComponent(n)
            // Lumera stores at most 2048 px; the limit keeps a crafted image from filling memory in Quick Look.
            if let src = CGImageSourceCreateWithURL(u as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w <= 8192, h <= 8192,
               let img = CGImageSourceCreateImageAtIndex(src, 0, nil) { return img }
        }
        return nil
    }

    // MARK: Validation (diagnostics)

    public struct ValidationReport: Sendable {
        public var isValid: Bool { problems.isEmpty }
        public var problems: [String]
        public var layerCount: Int
        public var rasterCount: Int
        public var schemaVersion: Int
    }

    /// Checks a package without loading pixels into memory.
    public static func validate(_ url: URL) -> ValidationReport {
        var problems: [String] = []
        let m = url.appendingPathComponent(manifestName)
        guard let data = try? Data(contentsOf: m), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ValidationReport(problems: [String(localized: "Manifest missing or unreadable")], layerCount: 0, rasterCount: 0, schemaVersion: 0)
        }
        let version = json["schemaVersion"] as? Int ?? 0
        let layers = json["layers"] as? [[String: Any]] ?? []
        let rasters = json["rasters"] as? [[String: Any]] ?? []
        var ids = Set<String>()
        for l in layers { if let id = l["id"] as? String { ids.insert(id) } }
        let roots = json["rootLayers"] as? [String] ?? []
        for r in roots where !ids.contains(r) { problems.append(String(localized: "Root layer \(r.prefix(8)) is missing")) }
        for l in layers { for c in (l["children"] as? [String] ?? []) where !ids.contains(c) { problems.append(String(localized: "Child layer \(c.prefix(8)) is missing")) } }
        for r in rasters {
            guard let f = r["file"] as? String else { problems.append(String(localized: "Raster record without file")); continue }
            let u = url.appendingPathComponent("Rasters").appendingPathComponent(f)
            if !FileManager.default.fileExists(atPath: u.path) { problems.append(String(localized: "Raster file \(f) is missing")) }
            else if !RasterFile.headerIsValid(u) { problems.append(String(localized: "Raster file \(f) is damaged")) }
        }
        return ValidationReport(problems: problems, layerCount: layers.count, rasterCount: rasters.count, schemaVersion: version)
    }
}

/// Binary tiled raster file (`.lrt`):
/// ```
/// magic "LRT1" | u32 width | u32 height | u8 layout | u8 default | u16 tileSize | u32 tileCount
/// tileCount × (i32 tx, i32 ty, u64 offset, u32 length, u32 crc)
/// compressed tile blobs (LZFSE)
/// ```
enum RasterFile {
    static let magic: [UInt8] = Array("LRT1".utf8)

    static func layoutCode(_ l: PixelLayout) -> UInt8 { switch l { case .rgba8: return 1; case .rgba16f: return 2; case .gray8: return 3 } }
    static func layout(_ c: UInt8) -> PixelLayout? { switch c { case 1: return .rgba8; case 2: return .rgba16f; case 3: return .gray8; default: return nil } }

    static func write(_ r: RasterImage, to url: URL) throws {
        let keys = r.tiles.keys.sorted()
        // Compress and checksum tiles in parallel.
        let blobs = UnsafeSendableArray<(data: Data, crc: UInt32)>(count: keys.count)
        let tiles = keys.map { r.tiles[$0] }
        DispatchQueue.concurrentPerform(iterations: keys.count) { i in
            guard let t = tiles[i] else { return }
            let raw = t.data as NSData
            let blob = (try? raw.compressed(using: .lzfse)) as Data? ?? raw as Data
            blobs.set(i, (blob, crc32(blob)))
        }
        var header = Data()
        header.append(contentsOf: magic)
        header.appendLE(UInt32(r.width)); header.appendLE(UInt32(r.height))
        header.append(layoutCode(r.layout)); header.append(r.defaultValue)
        header.appendLE(UInt16(kTileSize)); header.appendLE(UInt32(keys.count))
        let indexSize = keys.count * 24
        var offset = UInt64(header.count + indexSize)
        var index = Data(); index.reserveCapacity(indexSize)
        let written = (0..<keys.count).map { blobs.get($0) ?? (Data(), 0) }
        for (k, blob) in zip(keys, written) {
            index.appendLE(k.x); index.appendLE(k.y); index.appendLE(offset); index.appendLE(UInt32(blob.data.count)); index.appendLE(blob.crc)
            offset += UInt64(blob.data.count)
        }
        var all = header; all.reserveCapacity(Int(offset)); all.append(index)
        for blob in written { all.append(blob.data) }
        try all.write(to: url)
    }

    static func headerIsValid(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url), let d = try? h.read(upToCount: 20) else { return false }
        try? h.close()
        return d.count == 20 && Array(d.prefix(4)) == magic
    }

    /// Reads a raster. Returns the number of damaged tiles that were dropped.
    static func read(from url: URL, expectedWidth: Int, expectedHeight: Int, layout expected: PixelLayout, defaultValue: UInt8) throws -> (RasterImage, Int) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 20, Array(data.prefix(4)) == magic else { throw LumeraError.corruptDocument(detail: "raster header") }
        var p = 4
        let w = Int(data.readLE(UInt32.self, at: &p)), h = Int(data.readLE(UInt32.self, at: &p))
        guard let layout = layout(data[data.startIndex + p]) else { throw LumeraError.corruptDocument(detail: "raster layout") }
        p += 1
        let def = data[data.startIndex + p]; p += 1
        let ts = Int(data.readLE(UInt16.self, at: &p))
        let count = Int(data.readLE(UInt32.self, at: &p))
        guard w == expectedWidth, h == expectedHeight, layout == expected, ts == kTileSize, w > 0, h > 0, w <= 100_000, h <= 100_000 else {
            throw LumeraError.corruptDocument(detail: "raster dimensions")
        }
        let maxTiles = ((w + ts - 1) / ts) * ((h + ts - 1) / ts)
        guard count <= maxTiles, p + count * 24 <= data.count else { throw LumeraError.corruptDocument(detail: "raster index") }
        var r = RasterImage(width: w, height: h, layout: layout, defaultValue: def == defaultValue ? def : defaultValue)
        var damaged = 0
        struct Entry { var key: TileKey; var offset: Int; var length: Int; var crc: UInt32 }
        var parsed: [Entry] = []
        for _ in 0..<count {
            let tx = data.readLE(Int32.self, at: &p), ty = data.readLE(Int32.self, at: &p)
            // An offset that doesn't fit is outside the file; -1 drops the tile below.
            let off = Int(exactly: data.readLE(UInt64.self, at: &p)) ?? -1, len = Int(data.readLE(UInt32.self, at: &p)), crc = data.readLE(UInt32.self, at: &p)
            parsed.append(Entry(key: TileKey(Int(tx), Int(ty)), offset: off, length: len, crc: crc))
        }
        let entries = parsed
        let results = UnsafeSendableArray<TileBuffer>(count: entries.count)
        DispatchQueue.concurrentPerform(iterations: entries.count) { i in
            let e = entries[i]
            guard e.offset >= 0, e.length > 0, e.length <= data.count, e.offset <= data.count - e.length,
                  e.key.x >= 0, e.key.y >= 0, Int(e.key.x) * ts < w, Int(e.key.y) * ts < h else { return }
            let blob = data.subdata(in: (data.startIndex + e.offset)..<(data.startIndex + e.offset + e.length))
            guard crc32(blob) == e.crc else { return }
            let rawData: Data
            if blob.count == layout.tileByteCount { rawData = blob }
            else if let d = inflateTile(blob, size: layout.tileByteCount) { rawData = d } else { return }
            if let t = TileBuffer(layout: layout, data: rawData) { results.set(i, t) }
        }
        for (i, e) in entries.enumerated() {
            if let t = results.get(i) { t.freeze(); r.setTile(e.key, t) } else { damaged += 1 }
        }
        return (r, damaged)
    }

    /// Decompresses one tile into exactly `size` bytes; longer or shorter output is damage.
    static func inflateTile(_ blob: Data, size: Int) -> Data? {
        var out = Data(count: size + 1)
        let n = out.withUnsafeMutableBytes { dst in
            blob.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress, let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, size + 1, s, src.count, nil, COMPRESSION_LZFSE)
            }
        }
        return n == size ? out.prefix(size) : nil
    }
}

/// Private copies of embedded assets for open documents. They live in a folder of this run of
/// Lumera, so a damaged leftover is never reused and later launches can delete them.
public enum AssetStaging {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("LumeraAssets", isDirectory: true) }
    static let session = root.appendingPathComponent("\(getpid())-\(UUID().uuidString)", isDirectory: true)

    /// A new, unused location that keeps the file's extension.
    static func newFile(named name: String) throws -> URL {
        let dir = session.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(DocumentPackage.shortFilename(name.replacingOccurrences(of: "/", with: "_")))
    }

    /// Deletes copies left by runs that have ended. Documents keep their own copy of every asset.
    public static func removeLeftovers() {
        removeLeftovers(in: root)
    }

    static func removeLeftovers(in root: URL) {
        let fm = FileManager.default
        for u in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent != session.lastPathComponent {
            // Session folders start with a process ID; one that is still running keeps its files.
            let parts = u.lastPathComponent.split(separator: "-", maxSplits: 1)
            if parts.count == 2, UUID(uuidString: String(parts[1])) != nil, let pid = pid_t(parts[0]), kill(pid, 0) == 0 || errno == EPERM { continue }
            try? fm.removeItem(at: u)
        }
    }
}

/// Fixed-size array written from `concurrentPerform` workers at distinct indices.
final class UnsafeSendableArray<T>: @unchecked Sendable {
    // @unchecked Sendable: every access to `storage` is serialized by `lock`.
    private var storage: [T?]
    private let lock = NSLock()
    init(count: Int) { storage = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ v: T) { lock.lock(); storage[i] = v; lock.unlock() }
    func get(_ i: Int) -> T? { lock.lock(); defer { lock.unlock() }; return storage[i] }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ v: T) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readLE<T: FixedWidthInteger>(_ type: T.Type, at p: inout Int) -> T {
        let size = MemoryLayout<T>.size
        guard p + size <= count else { p += size; return 0 }
        var v: T = 0
        Swift.withUnsafeMutableBytes(of: &v) { dst in
            self.copyBytes(to: dst.bindMemory(to: UInt8.self), from: (startIndex + p)..<(startIndex + p + size))
        }
        p += size
        return T(littleEndian: v)
    }

    func readBE<T: FixedWidthInteger>(_ type: T.Type, at p: inout Int) -> T {
        let size = MemoryLayout<T>.size
        guard p + size <= count else { p += size; return 0 }
        var v: T = 0
        Swift.withUnsafeMutableBytes(of: &v) { dst in
            self.copyBytes(to: dst.bindMemory(to: UInt8.self), from: (startIndex + p)..<(startIndex + p + size))
        }
        p += size
        return T(bigEndian: v)
    }
}

/// CRC-32 (IEEE) for tile integrity checks.
func crc32(_ data: Data) -> UInt32 {
    data.withUnsafeBytes { buf in UInt32(truncatingIfNeeded: zlib.crc32(0, buf.bindMemory(to: UInt8.self).baseAddress, uInt(buf.count))) }
}
