import Foundation
import CoreGraphics
import Compression

/// Photoshop document reader/writer implemented from Adobe's publicly documented PSD file
/// format specification. Compatibility level ("layered raster"):
///
/// - Read: RGB and grayscale (and CMYK converted to RGB), 8/16/32-bit; pixel layers with
///   names (Unicode), opacity, visibility, blend modes, clipping, groups (section dividers),
///   user layer masks, RLE/ZIP/raw channel data, ICC profile, resolution, merged composite.
///   Text, shape, adjustment, smart-object and style data are **not interpreted**: their
///   stored pixels are imported and a warning names each affected layer.
/// - Write: 8- or 16-bit RGB with pixel layers, groups, masks, opacity, visibility, blend
///   modes, clipping, Unicode names, ICC profile, resolution and an RLE merged composite.
///   Non-pixel layers are rasterized (with a warning) because Lumera does not write
///   proprietary text/shape/effect descriptors.
public enum PSDCodec {
    public struct Layer {
        public var name: String
        public var rect: IntRect
        public var opacity: Double
        public var blendMode: BlendMode
        public var isVisible: Bool
        public var isClipping: Bool
        public var pixels: PixelBuffer?
        public var mask: (buffer: PixelBuffer, rect: IntRect, defaultValue: UInt8)?
        /// In bottom-to-top record order a group is: `groupDivider` (lsct 3, below the children),
        /// the children, then `groupFolder` (lsct 1/2, carrying the group's name and attributes).
        public enum Kind { case pixel, groupFolder(open: Bool), groupDivider }
        public var kind: Kind
        public var unsupportedFeatures: [String]
    }

    public struct Document {
        public var width: Int
        public var height: Int
        public var depth: Int
        public var colorMode: Int
        public var layers: [Layer]          // bottom-to-top as stored
        public var composite: PixelBuffer?
        public var iccProfile: Data?
        public var resolution: Double
        public var warnings: [String]
    }

    static let blendKeys: [String: BlendMode] = [
        "pass": .passThrough, "norm": .normal, "diss": .dissolve, "dark": .darken, "mul ": .multiply, "idiv": .colorBurn, "lbrn": .linearBurn,
        "dkCl": .darkerColor, "lite": .lighten, "scrn": .screen, "div ": .colorDodge, "lddg": .linearDodge, "lgCl": .lighterColor, "over": .overlay,
        "sLit": .softLight, "hLit": .hardLight, "vLit": .vividLight, "lLit": .linearLight, "pLit": .pinLight, "hMix": .hardMix, "diff": .difference,
        "smud": .exclusion, "fsub": .subtract, "fdiv": .divide, "hue ": .hue, "sat ": .saturation, "colr": .color, "lum ": .luminosity,
    ]
    static func key(for m: BlendMode) -> String { blendKeys.first { $0.value == m }?.key ?? "norm" }

    // MARK: Reading

    struct Reader {
        let d: Data
        var p = 0
        let limit: Int
        init(_ d: Data) { self.d = d; limit = d.count }
        mutating func need(_ n: Int) throws { guard n >= 0, p + n <= limit else { throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "unexpected end of file")) } }
        mutating func u8() throws -> UInt8 { try need(1); defer { p += 1 }; return d[d.startIndex + p] }
        mutating func u16() throws -> Int { try need(2); return Int(d.readBE(UInt16.self, at: &p)) }
        mutating func i16() throws -> Int { try need(2); return Int(Int16(bitPattern: d.readBE(UInt16.self, at: &p))) }
        mutating func u32() throws -> Int { try need(4); return Int(d.readBE(UInt32.self, at: &p)) }
        mutating func i32() throws -> Int { try need(4); return Int(Int32(bitPattern: d.readBE(UInt32.self, at: &p))) }
        mutating func u64() throws -> Int { try need(8); let v = d.readBE(UInt64.self, at: &p); guard v < UInt64(Int.max) else { throw LumeraError.malformedInput(format: "PSD", detail: "length") }; return Int(v) }
        mutating func bytes(_ n: Int) throws -> Data { try need(n); defer { p += n }; return d.subdata(in: (d.startIndex + p)..<(d.startIndex + p + n)) }
        mutating func skip(_ n: Int) throws { try need(n); p += n }
        mutating func sig() throws -> String { String(decoding: try bytes(4), as: UTF8.self) }
        mutating func pascal(pad: Int) throws -> String {
            let n = Int(try u8())
            let s = String(decoding: try bytes(n), as: UTF8.self)
            let total = n + 1
            let rem = total % pad
            if rem != 0 { try skip(pad - rem) }
            return s
        }
    }

    public static func read(_ data: Data) throws -> Document {
        var r = Reader(data)
        guard try r.sig() == "8BPS" else { throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "missing 8BPS signature")) }
        let version = try r.u16()
        guard version == 1 || version == 2 else { throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "unsupported version \(version)")) }
        let isPSB = version == 2
        try r.skip(6)
        let channels = try r.u16()
        let height = try r.u32(), width = try r.u32()
        let depth = try r.u16(), mode = try r.u16()
        guard channels >= 1, channels <= 56, width >= 1, height >= 1, width <= 300_000, height <= 300_000 else {
            throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "invalid header"))
        }
        guard width <= RenderDevice.shared.maxCanvasDimension, height <= RenderDevice.shared.maxCanvasDimension else {
            throw LumeraError.dimensionsTooLarge(width: width, height: height, limit: RenderDevice.shared.maxCanvasDimension)
        }
        guard [1, 8, 16, 32].contains(depth) else { throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "unsupported bit depth \(depth)")) }
        guard [1, 3, 4].contains(mode) else {
            throw LumeraError.featureUnavailable(feature: "PSD", reason: String(localized: "Only RGB, grayscale and CMYK Photoshop documents can be opened (this file uses color mode \(mode))."))
        }
        var warnings: [String] = []
        if mode == 4 { warnings.append(String(localized: "CMYK document converted to RGB.")) }
        // Color mode data.
        try r.skip(try r.u32())
        // Image resources.
        let resLen = try r.u32()
        let resEnd = r.p + resLen
        var icc: Data?; var dpi = 72.0
        while r.p + 12 <= resEnd {
            guard try r.sig() == "8BIM" else { break }
            let id = try r.u16()
            _ = try r.pascal(pad: 2)
            let size = try r.u32()
            let start = r.p
            if id == 1039 { icc = try r.bytes(size) }
            else if id == 1005, size >= 4 { dpi = Double(try r.u32()) / 65536.0 }
            r.p = start + size + (size % 2)
            if r.p > resEnd { break }
        }
        r.p = resEnd
        // Layer and mask information.
        let lmLen = isPSB ? try r.u64() : try r.u32()
        let lmEnd = r.p + lmLen
        var layers: [Layer] = []
        if lmLen > 0 {
            let liLen = isPSB ? try r.u64() : try r.u32()
            let liEnd = r.p + liLen
            if liLen > 0 {
                var count = try r.i16()
                count = abs(count)
                guard count <= 20_000 else { throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "too many layers")) }
                struct Rec { var layer: Layer; var channels: [(id: Int, len: Int)]; var maskRect: IntRect?; var maskDefault: UInt8 }
                var recs: [Rec] = []
                for _ in 0..<count {
                    let top = try r.i32(), left = try r.i32(), bottom = try r.i32(), right = try r.i32()
                    let nch = try r.u16()
                    guard nch <= 56 else { throw LumeraError.malformedInput(format: "PSD", detail: "channels") }
                    var chans: [(Int, Int)] = []
                    for _ in 0..<nch { let id = try r.i16(); let len = isPSB ? try r.u64() : try r.u32(); chans.append((id, len)) }
                    guard try r.sig() == "8BIM" else { throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "bad layer record")) }
                    let bk = try r.sig()
                    let opacity = Double(try r.u8()) / 255
                    let clipping = try r.u8()
                    let flags = try r.u8()
                    try r.skip(1)
                    let extraLen = try r.u32()
                    let extraEnd = r.p + extraLen
                    // Layer mask data.
                    let maskLen = try r.u32()
                    var maskRect: IntRect?
                    var maskDefault: UInt8 = 0
                    if maskLen >= 20 {
                        let mt = try r.i32(), ml = try r.i32(), mb = try r.i32(), mr = try r.i32()
                        maskDefault = try r.u8()
                        let mflags = try r.u8()
                        maskRect = IntRect(x: ml, y: mt, width: max(0, mr - ml), height: max(0, mb - mt))
                        _ = mflags // Bit 1 (mask disabled) is not tracked; the mask imports enabled.
                        try r.skip(maskLen - 18)
                    } else { try r.skip(maskLen) }
                    // Blending ranges.
                    try r.skip(try r.u32())
                    var name = try r.pascal(pad: 4)
                    var kind: Layer.Kind = .pixel
                    var unsupported: [String] = []
                    while r.p + 12 <= extraEnd {
                        let s = try r.sig()
                        guard s == "8BIM" || s == "8B64" else { break }
                        let k = try r.sig()
                        let len = try r.u32()
                        let start = r.p
                        switch k {
                        case "luni":
                            let n = try r.u32()
                            if n < 10_000 {
                                let bytes = try r.bytes(n * 2)
                                name = String(decoding: stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[bytes.startIndex + $0]) << 8 | UInt16(bytes[bytes.startIndex + $0 + 1]) }, as: UTF16.self)
                            }
                        case "lsct", "lsdk":
                            let t = try r.u32()
                            if t == 1 || t == 2 { kind = .groupFolder(open: t == 1) } else if t == 3 { kind = .groupDivider }
                        case "TySh", "tySh": unsupported.append(String(localized: "text"))
                        case "vmsk", "vsms", "vogk", "vscg", "SoCo", "GdFl", "PtFl": unsupported.append(String(localized: "vector/fill"))
                        case "SoLd", "PlLd", "SoLE": unsupported.append(String(localized: "smart object"))
                        case "lfx2", "lrFX", "lfxs": unsupported.append(String(localized: "layer effects"))
                        case "levl", "curv", "brit", "blnc", "hue2", "selc", "mixr", "grdm", "phfl", "expA", "vibA", "nvrt", "post", "thrs", "blwh", "clrL":
                            unsupported.append(String(localized: "adjustment"))
                        default: break
                        }
                        r.p = start + len
                        if r.p > extraEnd { break }
                    }
                    r.p = extraEnd
                    let layer = Layer(name: name, rect: IntRect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top)), opacity: opacity,
                                      blendMode: blendKeys[bk] ?? .normal, isVisible: flags & 2 == 0, isClipping: clipping != 0,
                                      pixels: nil, mask: nil, kind: kind, unsupportedFeatures: unsupported)
                    recs.append(Rec(layer: layer, channels: chans, maskRect: maskRect, maskDefault: maskDefault))
                }
                // Channel image data.
                for i in recs.indices {
                    let rect = recs[i].layer.rect
                    var planes: [Int: [Float]] = [:]
                    for (cid, len) in recs[i].channels {
                        let chEnd = r.p + len
                        let isMask = cid == -2
                        let cr = isMask ? (recs[i].maskRect ?? .zero) : rect
                        if len >= 2, cr.width > 0, cr.height > 0 {
                            if let plane = try? decodeChannel(&r, width: cr.width, height: cr.height, depth: depth, length: len - 2, psb: isPSB) { planes[cid] = plane }
                        }
                        r.p = chEnd
                    }
                    if rect.width > 0, rect.height > 0 {
                        recs[i].layer.pixels = assemble(planes: planes, width: rect.width, height: rect.height, mode: mode, alphaID: -1)
                    }
                    if let mr = recs[i].maskRect, mr.width > 0, mr.height > 0, let mp = planes[-2] {
                        var mb = PixelBuffer(width: mr.width, height: mr.height, layout: .gray8)
                        mb.withMutableBytes { p in let b = p.assumingMemoryBound(to: UInt8.self); for j in 0..<mp.count { b[j] = UInt8(min(max(mp[j], 0), 1) * 255) } }
                        recs[i].layer.mask = (mb, mr, recs[i].maskDefault)
                    }
                    if !recs[i].layer.unsupportedFeatures.isEmpty {
                        warnings.append(String(localized: "“\(recs[i].layer.name)” contains \(Set(recs[i].layer.unsupportedFeatures).sorted().joined(separator: ", ")) data that Lumera imported as pixels."))
                    }
                }
                layers = recs.map(\.layer)
            }
            r.p = min(max(r.p, liEnd), lmEnd)
            r.p = lmEnd
        }
        // Merged image data.
        var composite: PixelBuffer?
        if r.p + 2 <= data.count {
            let compression = try r.u16()
            composite = try? decodeMerged(&r, width: width, height: height, channels: channels, depth: depth, compression: compression, mode: mode, psb: isPSB)
        }
        return Document(width: width, height: height, depth: depth, colorMode: mode, layers: layers, composite: composite, iccProfile: icc, resolution: dpi, warnings: warnings)
    }

    static func decodeChannel(_ r: inout Reader, width: Int, height: Int, depth: Int, length: Int, psb: Bool) throws -> [Float] {
        let compression = try r.u16()
        return try decodePlane(&r, width: width, height: height, depth: depth, compression: compression, byteCounts: nil, length: length, psb: psb)
    }

    static func decodePlane(_ r: inout Reader, width: Int, height: Int, depth: Int, compression: Int, byteCounts: [Int]?, length: Int, psb: Bool) throws -> [Float] {
        let bpc = depth == 1 ? 1 : depth / 8
        let rowBytes = depth == 1 ? (width + 7) / 8 : width * bpc
        var raw = Data(count: rowBytes * height)
        switch compression {
        case 0:
            raw = try r.bytes(rowBytes * height)
        case 1:
            var counts = byteCounts ?? []
            if byteCounts == nil { for _ in 0..<height { counts.append(psb ? try r.u32() : try r.u16()) } }
            var out = Data(capacity: rowBytes * height)
            for c in counts {
                let packed = try r.bytes(c)
                out.append(try unpackBits(packed, expected: rowBytes))
            }
            raw = out
        case 2, 3:
            let z = try r.bytes(length)
            guard let inflated = inflate(z, expected: rowBytes * height) else { throw LumeraError.malformedInput(format: "PSD", detail: "zip") }
            raw = inflated
            if compression == 3 { unpredict(&raw, width: width, height: height, bpc: bpc) }
        default:
            throw LumeraError.malformedInput(format: "PSD", detail: String(localized: "unknown compression \(compression)"))
        }
        guard raw.count >= rowBytes * height else { throw LumeraError.malformedInput(format: "PSD", detail: "channel size") }
        var out = [Float](repeating: 0, count: width * height)
        raw.withUnsafeBytes { buf in
            let b = buf.bindMemory(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    switch depth {
                    case 1: out[i] = (b[y * rowBytes + x / 8] >> (7 - UInt8(x % 8))) & 1 == 0 ? 1 : 0
                    case 8: out[i] = Float(b[y * rowBytes + x]) / 255
                    case 16:
                        let o = y * rowBytes + x * 2
                        out[i] = Float(UInt16(b[o]) << 8 | UInt16(b[o + 1])) / 65535
                    default:
                        let o = y * rowBytes + x * 4
                        let bits = UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
                        let f = Float(bitPattern: bits)
                        out[i] = f.isFinite ? ColorMath.linearToSRGB(max(0, f)) : 0
                    }
                }
            }
        }
        return out
    }

    static func decodeMerged(_ r: inout Reader, width: Int, height: Int, channels: Int, depth: Int, compression: Int, mode: Int, psb: Bool) throws -> PixelBuffer {
        var planes: [Int: [Float]] = [:]
        let n = min(channels, mode == 4 ? 5 : (mode == 1 ? 2 : 4))
        if compression == 1 {
            var counts: [[Int]] = []
            for _ in 0..<channels { var c: [Int] = []; for _ in 0..<height { c.append(psb ? try r.u32() : try r.u16()) }; counts.append(c) }
            for ch in 0..<n { planes[ch] = try decodePlane(&r, width: width, height: height, depth: depth, compression: 1, byteCounts: counts[ch], length: 0, psb: psb) }
        } else {
            for ch in 0..<n { planes[ch] = try decodePlane(&r, width: width, height: height, depth: depth, compression: compression, byteCounts: nil, length: 0, psb: psb) }
        }
        // Merged image alpha is channel 3 (RGB) / 1 (gray) / 4 (CMYK) if present.
        var byID: [Int: [Float]] = [:]
        if mode == 1 { byID[0] = planes[0]; if let a = planes[1] { byID[-1] = a } }
        else if mode == 4 { for i in 0..<4 { byID[i] = planes[i] }; if let a = planes[4] { byID[-1] = a } }
        else { for i in 0..<3 { byID[i] = planes[i] }; if let a = planes[3] { byID[-1] = a } }
        return assemble(planes: byID, width: width, height: height, mode: mode, alphaID: -1, premultiplyMergedWhite: true)
    }

    /// Builds premultiplied RGBA from channel planes (0..2 color, -1 alpha).
    static func assemble(planes: [Int: [Float]], width: Int, height: Int, mode: Int, alphaID: Int, premultiplyMergedWhite: Bool = false) -> PixelBuffer {
        var buf = PixelBuffer(width: width, height: height, layout: .rgba16f)
        let n = width * height
        buf.withMutableBytes { p in
            for i in 0..<n {
                var r: Float, g: Float, b: Float
                switch mode {
                case 1: let v = planes[0]?[i] ?? 0; r = v; g = v; b = v
                case 4:
                    // Photoshop stores CMYK inverted (0 = full ink). Naive conversion to RGB.
                    let c = 1 - (planes[0]?[i] ?? 1), m = 1 - (planes[1]?[i] ?? 1), y = 1 - (planes[2]?[i] ?? 1), k = 1 - (planes[3]?[i] ?? 1)
                    r = (1 - c) * (1 - k); g = (1 - m) * (1 - k); b = (1 - y) * (1 - k)
                default: r = planes[0]?[i] ?? 0; g = planes[1]?[i] ?? 0; b = planes[2]?[i] ?? 0
                }
                var a = planes[alphaID]?[i] ?? 1
                if premultiplyMergedWhite && planes[alphaID] != nil && a > 0 {
                    // Merged composites are matted against white; remove the matte.
                    r = max(0, (r - (1 - a)) / a); g = max(0, (g - (1 - a)) / a); b = max(0, (b - (1 - a)) / a)
                }
                a = min(max(a, 0), 1)
                PixelIO.write(p, index: i, layout: .rgba16f, SIMD4(r * a, g * a, b * a, a))
            }
        }
        return buf
    }

    /// PackBits decoder with bounds checks.
    static func unpackBits(_ d: Data, expected: Int) throws -> Data {
        var out = Data(capacity: expected)
        var i = d.startIndex
        while i < d.endIndex && out.count < expected {
            let n = Int(Int8(bitPattern: d[i])); i += 1
            if n >= 0 {
                let cnt = n + 1
                guard i + cnt <= d.endIndex else { throw LumeraError.malformedInput(format: "PSD", detail: "RLE") }
                out.append(d[i..<(i + cnt)]); i += cnt
            } else if n > -128 {
                guard i < d.endIndex else { throw LumeraError.malformedInput(format: "PSD", detail: "RLE") }
                out.append(contentsOf: repeatElement(d[i], count: 1 - n)); i += 1
            }
        }
        if out.count < expected { out.append(Data(count: expected - out.count)) }
        return out.prefix(expected)
    }

    /// PackBits encoder (Apple/TIFF variant used by PSD).
    static func packBits(_ row: UnsafeBufferPointer<UInt8>) -> Data {
        var out = Data()
        var i = 0
        let n = row.count
        while i < n {
            var run = 1
            while i + run < n && run < 128 && row[i + run] == row[i] { run += 1 }
            if run >= 2 {
                out.append(UInt8(bitPattern: Int8(1 - run))); out.append(row[i]); i += run
            } else {
                var lit = 1
                while i + lit < n && lit < 128 && !(i + lit + 1 < n && row[i + lit] == row[i + lit + 1]) { lit += 1 }
                out.append(UInt8(lit - 1))
                for k in 0..<lit { out.append(row[i + k]) }
                i += lit
            }
        }
        return out
    }

    static func inflate(_ z: Data, expected: Int) -> Data? {
        guard z.count > 2 else { return nil }
        let body = z.dropFirst(2) // zlib header
        var out = Data(count: expected)
        let written = out.withUnsafeMutableBytes { dst -> Int in
            body.withUnsafeBytes { src -> Int in
                guard let dp = dst.bindMemory(to: UInt8.self).baseAddress, let sp = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dp, expected, sp, body.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == expected ? out : nil
    }

    static func unpredict(_ d: inout Data, width: Int, height: Int, bpc: Int) {
        d.withUnsafeMutableBytes { buf in
            let b = buf.bindMemory(to: UInt8.self)
            if bpc == 1 {
                for y in 0..<height { for x in 1..<width { b[y * width + x] &+= b[y * width + x - 1] } }
            } else if bpc == 2 {
                for y in 0..<height {
                    var prev: UInt16 = 0
                    for x in 0..<width {
                        let o = (y * width + x) * 2
                        let v = (UInt16(b[o]) << 8 | UInt16(b[o + 1])) &+ (x == 0 ? 0 : prev)
                        b[o] = UInt8(v >> 8); b[o + 1] = UInt8(v & 0xFF); prev = v
                    }
                }
            } else {
                // 32-bit: byte-wise delta across planes of the row (Photoshop layout).
                let row = width * 4
                var tmp = [UInt8](repeating: 0, count: row)
                for y in 0..<height {
                    let base = y * row
                    for x in 1..<row { b[base + x] &+= b[base + x - 1] }
                    for x in 0..<width { for k in 0..<4 { tmp[x * 4 + k] = b[base + k * width + x] } }
                    for x in 0..<row { b[base + x] = tmp[x] }
                }
            }
        }
    }

    // MARK: Writing

    public struct WriteLayer {
        public var name: String
        public var rect: IntRect
        public var pixels: PixelBuffer?         // rgba (premultiplied) matching rect
        public var mask: (buffer: PixelBuffer, rect: IntRect, defaultValue: UInt8)?
        public var opacity: Double
        public var blendMode: BlendMode
        public var isVisible: Bool
        public var isClipping: Bool
        public var kind: Layer.Kind
        public init(name: String, rect: IntRect, pixels: PixelBuffer?, mask: (PixelBuffer, IntRect, UInt8)? = nil, opacity: Double, blendMode: BlendMode, isVisible: Bool, isClipping: Bool, kind: Layer.Kind = .pixel) {
            self.name = name; self.rect = rect; self.pixels = pixels; self.mask = mask.map { (buffer: $0.0, rect: $0.1, defaultValue: $0.2) }
            self.opacity = opacity; self.blendMode = blendMode; self.isVisible = isVisible; self.isClipping = isClipping; self.kind = kind
        }
    }

    /// Writes an RGB PSD. `layers` are bottom-to-top including group start/end markers.
    public static func write(width: Int, height: Int, depth16: Bool, layers: [WriteLayer], composite: PixelBuffer, icc: Data?, resolution: Double) -> Data {
        var d = Data()
        func u8(_ v: Int) { d.append(UInt8(truncatingIfNeeded: v)) }
        func u16(_ v: Int) { d.appendBE(UInt16(truncatingIfNeeded: v)) }
        func u32(_ v: Int) { d.appendBE(UInt32(truncatingIfNeeded: v)) }
        func sig(_ s: String) { d.append(contentsOf: Array(s.utf8.prefix(4))) }
        let depth = depth16 ? 16 : 8
        sig("8BPS"); u16(1); d.append(Data(count: 6)); u16(4); u32(height); u32(width); u16(depth); u16(3)
        u32(0) // color mode data
        // Image resources.
        var res = Data()
        func resBlock(_ id: Int, _ payload: Data) {
            res.append(contentsOf: Array("8BIM".utf8)); res.appendBE(UInt16(id)); res.append(contentsOf: [0, 0])
            res.appendBE(UInt32(payload.count)); res.append(payload); if payload.count % 2 == 1 { res.append(0) }
        }
        var resInfo = Data()
        let fixed = UInt32(resolution * 65536)
        resInfo.appendBE(fixed); resInfo.appendBE(UInt16(1)); resInfo.appendBE(UInt16(1)); resInfo.appendBE(fixed); resInfo.appendBE(UInt16(1)); resInfo.appendBE(UInt16(1))
        resBlock(1005, resInfo)
        if let icc { resBlock(1039, icc) }
        u32(res.count); d.append(res)

        // Layer info.
        var records = Data(), channelData = Data()
        for l in layers {
            let rect = l.pixels == nil ? IntRect.zero : l.rect
            var chans: [(Int, Data)] = []
            if let px = l.pixels, rect.width > 0, rect.height > 0 {
                for (cid, comp) in [(-1, 3), (0, 0), (1, 1), (2, 2)] {
                    chans.append((cid, encodeChannel(px, component: comp, unpremultiply: comp != 3, depth16: depth16)))
                }
            } else {
                for cid in [-1, 0, 1, 2] { chans.append((cid, Data([0, 0]))) }
            }
            if let m = l.mask, m.rect.width > 0 { chans.append((-2, encodeChannel(m.buffer, component: 0, unpremultiply: false, depth16: depth16))) }
            records.appendBE(Int32(rect.y)); records.appendBE(Int32(rect.x)); records.appendBE(Int32(rect.maxY)); records.appendBE(Int32(rect.maxX))
            records.appendBE(UInt16(chans.count))
            for (cid, cd) in chans { records.appendBE(Int16(cid)); records.appendBE(UInt32(cd.count)) }
            records.append(contentsOf: Array("8BIM".utf8))
            var bk = key(for: l.blendMode)
            if case .groupDivider = l.kind { bk = "norm" }
            records.append(contentsOf: Array(bk.utf8))
            records.append(UInt8(min(max(l.opacity, 0), 1) * 255 + 0.5))
            records.append(l.isClipping ? 1 : 0)
            var flags: UInt8 = l.isVisible ? 0 : 2
            if case .pixel = l.kind {} else { flags |= 0x18 }
            records.append(flags)
            records.append(0)
            var extra = Data()
            if let m = l.mask, m.rect.width > 0 {
                extra.appendBE(UInt32(20))
                extra.appendBE(Int32(m.rect.y)); extra.appendBE(Int32(m.rect.x)); extra.appendBE(Int32(m.rect.maxY)); extra.appendBE(Int32(m.rect.maxX))
                extra.append(m.defaultValue); extra.append(0); extra.append(contentsOf: [0, 0])
            } else { extra.appendBE(UInt32(0)) }
            extra.appendBE(UInt32(0)) // blending ranges
            let nameBytes = Array(l.name.utf8.prefix(255))
            var pas = Data([UInt8(nameBytes.count)]); pas.append(contentsOf: nameBytes)
            while pas.count % 4 != 0 { pas.append(0) }
            extra.append(pas)
            // Unicode name.
            var luni = Data(); let utf16 = Array(l.name.utf16)
            luni.appendBE(UInt32(utf16.count)); for u in utf16 { luni.appendBE(u) }
            if luni.count % 2 != 0 { luni.append(0) }
            extra.append(contentsOf: Array("8BIMluni".utf8)); extra.appendBE(UInt32(luni.count)); extra.append(luni)
            switch l.kind {
            case .groupFolder(let open):
                var lsct = Data(); lsct.appendBE(UInt32(open ? 1 : 2)); lsct.append(contentsOf: Array("8BIM".utf8)); lsct.append(contentsOf: Array(key(for: l.blendMode).utf8))
                extra.append(contentsOf: Array("8BIMlsct".utf8)); extra.appendBE(UInt32(lsct.count)); extra.append(lsct)
            case .groupDivider:
                var lsct = Data(); lsct.appendBE(UInt32(3))
                extra.append(contentsOf: Array("8BIMlsct".utf8)); extra.appendBE(UInt32(lsct.count)); extra.append(lsct)
            case .pixel: break
            }
            records.appendBE(UInt32(extra.count)); records.append(extra)
            for (_, cd) in chans { channelData.append(cd) }
        }
        var layerInfo = Data()
        layerInfo.appendBE(Int16(-layers.count)) // negative: first alpha channel is merged transparency
        layerInfo.append(records); layerInfo.append(channelData)
        if layerInfo.count % 2 != 0 { layerInfo.append(0) }
        var lm = Data()
        lm.appendBE(UInt32(layerInfo.count)); lm.append(layerInfo)
        lm.appendBE(UInt32(0)) // global mask info
        u32(lm.count); d.append(lm)

        // Merged composite (RLE), matted against white as Photoshop expects.
        u16(1)
        var counts = Data(), body = Data()
        let w = composite.width, h = composite.height
        let bpc = depth16 ? 2 : 1
        var rowBuf = [UInt8](repeating: 0, count: w * bpc)
        for comp in 0..<4 {
            for y in 0..<h {
                for x in 0..<w {
                    let p = composite.pixel(x: x, y: y)
                    var v: Float
                    if comp == 3 { v = p.w } else { v = p[comp] + (1 - p.w) } // over white
                    v = min(max(v, 0), 1)
                    if depth16 { let q = UInt16(v * 65535 + 0.5); rowBuf[x * 2] = UInt8(q >> 8); rowBuf[x * 2 + 1] = UInt8(q & 0xFF) }
                    else { rowBuf[x] = UInt8(v * 255 + 0.5) }
                }
                let packed = rowBuf.withUnsafeBufferPointer { packBits($0) }
                counts.appendBE(UInt16(packed.count)); body.append(packed)
            }
        }
        d.append(counts); d.append(body)
        return d
    }

    static func encodeChannel(_ px: PixelBuffer, component: Int, unpremultiply: Bool, depth16: Bool) -> Data {
        var d = Data()
        d.appendBE(UInt16(1)) // RLE
        let w = px.width, h = px.height
        let bpc = depth16 ? 2 : 1
        var counts = Data(), body = Data()
        var row = [UInt8](repeating: 0, count: w * bpc)
        for y in 0..<h {
            for x in 0..<w {
                let p = px.pixel(x: x, y: y)
                var v: Float
                if px.layout == .gray8 { v = p.x }
                else if component == 3 { v = p.w }
                else { v = unpremultiply && p.w > 0 ? p[component] / p.w : p[component] }
                v = min(max(v, 0), 1)
                if depth16 { let q = UInt16(v * 65535 + 0.5); row[x * 2] = UInt8(q >> 8); row[x * 2 + 1] = UInt8(q & 0xFF) }
                else { row[x] = UInt8(v * 255 + 0.5) }
            }
            let packed = row.withUnsafeBufferPointer { packBits($0) }
            counts.appendBE(UInt16(packed.count)); body.append(packed)
        }
        d.append(counts); d.append(body)
        return d
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ v: T) {
        var be = v.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}
