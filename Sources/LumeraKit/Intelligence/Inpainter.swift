import Foundation
import simd

/// Content-aware fill using multi-scale PatchMatch (Barnes et al. 2009) with patch voting,
/// the classic exemplar-based approach used for object removal. Runs on the CPU off the
/// main actor, bounded to the region around the hole, cancelable, with progress.
public enum Inpainter {
    public struct Options: Sendable {
        public var patchRadius = 3          // 7×7 patches
        public var iterations = 5
        public var maxWorkingSide = 1024     // the region is processed at most at this size
        public var contextMargin = 2.5       // search area = hole bounds × margin
        public init() {}
    }

    /// Fills pixels where `mask` > 0.5. `image` and `mask` share dimensions (canvas space).
    /// Returns the filled image region and its rectangle.
    public static func fill(image: PixelBuffer, mask: PixelBuffer, options o: Options = Options(), progress: (Double) -> Void = { _ in }) throws -> (PixelBuffer, IntRect) {
        let signpost = LumeraTrace.signposter.beginInterval("Inpaint")
        defer { LumeraTrace.signposter.endInterval("Inpaint", signpost) }
        // Hole bounds.
        var hb = IntRect.zero
        for y in 0..<mask.height { for x in 0..<mask.width where mask.pixel(x: x, y: y).x > 0.5 { hb = hb.union(IntRect(x: x, y: y, width: 1, height: 1)) } }
        guard !hb.isEmpty else { throw LumeraError.nothingToOperateOn(detail: String(localized: "Select or paint over the area to remove first.")) }
        let mx = Int(Double(hb.width) * (o.contextMargin - 1) / 2) + 16, my = Int(Double(hb.height) * (o.contextMargin - 1) / 2) + 16
        let roi = IntRect(x: hb.x - mx, y: hb.y - my, width: hb.width + 2 * mx, height: hb.height + 2 * my).intersection(IntRect(x: 0, y: 0, width: image.width, height: image.height))
        // Working copies as float arrays.
        var img = [SIMD4<Float>](repeating: .zero, count: roi.area)
        var hole = [Bool](repeating: false, count: roi.area)
        for y in 0..<roi.height { for x in 0..<roi.width {
            img[y * roi.width + x] = image.pixel(x: roi.x + x, y: roi.y + y)
            hole[y * roi.width + x] = mask.pixel(x: roi.x + x, y: roi.y + y).x > 0.5
        } }
        guard hole.contains(false) else { throw LumeraError.nothingToOperateOn(detail: String(localized: "There is no surrounding content to sample from.")) }
        // Large regions are solved at reduced resolution; the result is upsampled into the hole.
        let k = max(1, Int(ceil(Double(max(roi.width, roi.height)) / Double(o.maxWorkingSide))))
        var ww = roi.width, wh = roi.height
        var workImg = img, workHole = hole
        if k > 1 {
            ww = (roi.width + k - 1) / k; wh = (roi.height + k - 1) / k
            workImg = [SIMD4<Float>](repeating: .zero, count: ww * wh); workHole = [Bool](repeating: false, count: ww * wh)
            for y in 0..<wh { for x in 0..<ww {
                var acc = SIMD4<Float>.zero, c: Float = 0, anyHole = false
                for dy in 0..<k { for dx in 0..<k {
                    let sx = x * k + dx, sy = y * k + dy
                    guard sx < roi.width, sy < roi.height else { continue }
                    let i = sy * roi.width + sx
                    if hole[i] { anyHole = true } else { acc += img[i]; c += 1 }
                } }
                workHole[y * ww + x] = anyHole; workImg[y * ww + x] = c > 0 ? acc / c : .zero
            } }
        }
        // Build pyramid.
        var levels: [(img: [SIMD4<Float>], hole: [Bool], w: Int, h: Int)] = [(workImg, workHole, ww, wh)]
        while max(levels[levels.count - 1].w, levels[levels.count - 1].h) > max(24, o.patchRadius * 8) {
            let l = levels[levels.count - 1]
            let w = (l.w + 1) / 2, h = (l.h + 1) / 2
            var ni = [SIMD4<Float>](repeating: .zero, count: w * h), nh = [Bool](repeating: false, count: w * h)
            for y in 0..<h { for x in 0..<w {
                var acc = SIMD4<Float>.zero, cnt: Float = 0, anyHole = false
                for dy in 0...1 { for dx in 0...1 {
                    let sx = min(l.w - 1, 2 * x + dx), sy = min(l.h - 1, 2 * y + dy)
                    let i = sy * l.w + sx
                    if l.hole[i] { anyHole = true } else { acc += l.img[i]; cnt += 1 }
                } }
                nh[y * w + x] = anyHole
                ni[y * w + x] = cnt > 0 ? acc / cnt : .zero
            } }
            levels.append((ni, nh, w, h))
        }
        // Downscale the working resolution when the finest level is too large (processed at
        // reduced size, then detail is transferred back).
        let totalSteps = Double(levels.count * o.iterations)
        var step = 0.0
        var nnf: [SIMD2<Int32>] = []
        var current = levels[levels.count - 1].img
        for li in stride(from: levels.count - 1, through: 0, by: -1) {
            try Task.checkCancellation()
            let L = levels[li]
            let w = L.w, h = L.h
            if li == levels.count - 1 {
                // Coarsest: diffuse known colors into the hole as initialization.
                current = L.img
                for _ in 0..<40 {
                    var next = current
                    for y in 0..<h { for x in 0..<w where L.hole[y * w + x] {
                        var acc = SIMD4<Float>.zero, c: Float = 0
                        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                            let nx = x + dx, ny = y + dy
                            if nx >= 0, ny >= 0, nx < w, ny < h { acc += current[ny * w + nx]; c += 1 }
                        }
                        if c > 0 { next[y * w + x] = acc / c }
                    } }
                    current = next
                }
            } else {
                // Upsample previous solution into the holes.
                let prevW = levels[li + 1].w
                var up = L.img
                for y in 0..<h { for x in 0..<w where L.hole[y * w + x] { up[y * w + x] = current[min(levels[li + 1].h - 1, y / 2) * prevW + min(prevW - 1, x / 2)] } }
                current = up
                // Upsample the NNF.
                var newNNF = [SIMD2<Int32>](repeating: .zero, count: w * h)
                for y in 0..<h { for x in 0..<w {
                    let o2 = nnf[min(levels[li + 1].h - 1, y / 2) * prevW + min(prevW - 1, x / 2)]
                    newNNF[y * w + x] = SIMD2(Int32(min(w - 1, Int(o2.x) * 2 + x % 2)), Int32(min(h - 1, Int(o2.y) * 2 + y % 2)))
                } }
                nnf = newNNF
            }
            // Valid source centers: patches fully outside the hole.
            let r = min(o.patchRadius, max(1, min(w, h) / 6))
            var valid = [SIMD2<Int32>]()
            var validMask = [Bool](repeating: false, count: w * h)
            for y in r..<max(r, h - r) { for x in r..<max(r, w - r) {
                var ok = true
                outer: for dy in -r...r { for dx in -r...r where L.hole[(y + dy) * w + x + dx] { ok = false; break outer } }
                if ok { valid.append(SIMD2(Int32(x), Int32(y))); validMask[y * w + x] = true }
            } }
            guard !valid.isEmpty else { continue }
            var rng = SystemRandomNumberGenerator()
            if nnf.count != w * h { nnf = (0..<(w * h)).map { _ in valid[Int.random(in: 0..<valid.count, using: &rng)] } }
            for i in 0..<(w * h) where !validMask[Int(nnf[i].y) * w + Int(nnf[i].x)] { nnf[i] = valid[Int.random(in: 0..<valid.count, using: &rng)] }

            func dist(_ ax: Int, _ ay: Int, _ bx: Int, _ by: Int, _ limit: Float) -> Float {
                var d: Float = 0, n: Float = 0
                for dy in -r...r {
                    let py = ay + dy, qy = by + dy
                    if py < 0 || py >= h { continue }
                    for dx in -r...r {
                        let px = ax + dx, qx = bx + dx
                        if px < 0 || px >= w { continue }
                        let diff = current[py * w + px] - current[qy * w + qx]
                        d += simd_length_squared(diff); n += 1
                        if d > limit * max(n, 1) { return .infinity }
                    }
                }
                return n > 0 ? d / n : .infinity
            }
            let holeIdx = (0..<(w * h)).filter { i in
                let x = i % w, y = i / w
                // Pixels whose patch touches the hole.
                for dy in -r...r { for dx in -r...r {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, ny >= 0, nx < w, ny < h, L.hole[ny * w + nx] { return true }
                } }
                return false
            }
            var cost = [Float](repeating: .infinity, count: w * h)
            for i in holeIdx { cost[i] = dist(i % w, i / w, Int(nnf[i].x), Int(nnf[i].y), .infinity) }
            for it in 0..<o.iterations {
                try Task.checkCancellation()
                let forward = it % 2 == 0
                let order = forward ? holeIdx : holeIdx.reversed()
                let d = forward ? -1 : 1
                for i in order {
                    let x = i % w, y = i / w
                    // Propagation.
                    for (nx, ny) in [(x + d, y), (x, y + d)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                        let cand = nnf[ny * w + nx] &- SIMD2(Int32(nx - x), Int32(ny - y))
                        let cx = Int(cand.x), cy = Int(cand.y)
                        if cx >= 0, cy >= 0, cx < w, cy < h, validMask[cy * w + cx] {
                            let c = dist(x, y, cx, cy, cost[i])
                            if c < cost[i] { cost[i] = c; nnf[i] = SIMD2(Int32(cx), Int32(cy)) }
                        }
                    }
                    // Random search.
                    var radius = max(w, h)
                    while radius >= 1 {
                        let cx = Int(nnf[i].x) + Int.random(in: -radius...radius, using: &rng), cy = Int(nnf[i].y) + Int.random(in: -radius...radius, using: &rng)
                        if cx >= 0, cy >= 0, cx < w, cy < h, validMask[cy * w + cx] {
                            let c = dist(x, y, cx, cy, cost[i])
                            if c < cost[i] { cost[i] = c; nnf[i] = SIMD2(Int32(cx), Int32(cy)) }
                        }
                        radius /= 2
                    }
                }
                // Voting: each hole pixel averages the colors proposed by overlapping patches.
                var next = current
                for y in 0..<h { for x in 0..<w where L.hole[y * w + x] {
                    var acc = SIMD4<Float>.zero, wsum: Float = 0
                    for dy in -r...r { for dx in -r...r {
                        let qx = x + dx, qy = y + dy
                        guard qx >= 0, qy >= 0, qx < w, qy < h else { continue }
                        let m = nnf[qy * w + qx]
                        let sx = Int(m.x) - dx, sy = Int(m.y) - dy
                        guard sx >= 0, sy >= 0, sx < w, sy < h else { continue }
                        let wt = exp(-cost[qy * w + qx] * 20)
                        acc += current[sy * w + sx] * wt; wsum += wt
                    } }
                    if wsum > 0 { next[y * w + x] = acc / wsum }
                } }
                current = next
                step += 1; progress(step / totalSteps)
            }
        }
        var out = PixelBuffer(width: roi.width, height: roi.height, layout: image.layout)
        for y in 0..<roi.height { for x in 0..<roi.width {
            let orig = image.pixel(x: roi.x + x, y: roi.y + y)
            let mv = mask.pixel(x: roi.x + x, y: roi.y + y).x
            let filled: SIMD4<Float>
            if k == 1 { filled = current[y * roi.width + x] }
            else {
                // Bilinear upsample of the working-resolution solution.
                let fx = min(Float(ww - 1), max(0, (Float(x) + 0.5) / Float(k) - 0.5)), fy = min(Float(wh - 1), max(0, (Float(y) + 0.5) / Float(k) - 0.5))
                let x0 = Int(fx), y0 = Int(fy), x1 = min(ww - 1, x0 + 1), y1 = min(wh - 1, y0 + 1)
                let tx = fx - Float(x0), ty = fy - Float(y0)
                let top = simd_mix(current[y0 * ww + x0], current[y0 * ww + x1], SIMD4(repeating: tx))
                let bot = simd_mix(current[y1 * ww + x0], current[y1 * ww + x1], SIMD4(repeating: tx))
                filled = simd_mix(top, bot, SIMD4(repeating: ty))
            }
            out.setPixel(x: x, y: y, simd_mix(orig, filled, SIMD4(repeating: mv)))
        } }
        return (out, roi)
    }
}
