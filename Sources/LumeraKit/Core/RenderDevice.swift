import Foundation
import Metal
import CoreImage
import os
import Synchronization

/// Owns the single shared Metal device, its command queues and the reusable Core Image
/// contexts. Core Image contexts are immutable and thread-safe; Apple recommends one per
/// rendering view or background task rather than one per render.
public final class RenderDevice: Sendable {
    public static let shared = RenderDevice()

    public let device: (any MTLDevice)?
    /// Queue used by interactive canvas presentation.
    public let displayQueue: (any MTLCommandQueue)?
    /// Queue used by background work (thumbnails, export, ML pre/post-processing).
    public let backgroundQueue: (any MTLCommandQueue)?
    /// Context for interactive display rendering.
    public let displayContext: CIContext
    /// Context for background rendering (export, thumbnails, histograms). Uses a separate queue
    /// so exports never stall interactive frames.
    public let backgroundContext: CIContext
    /// Linear extended-range working space used for compositing.
    public let workingSpace: CGColorSpace

    private init() {
        let dev = MTLCreateSystemDefaultDevice()
        device = dev
        displayQueue = dev?.makeCommandQueue()
        backgroundQueue = dev?.makeCommandQueue()
        displayQueue?.label = "Lumera.display"
        backgroundQueue?.label = "Lumera.background"
        workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let common: [CIContextOption: Any] = [
            .workingColorSpace: workingSpace,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: true,
            .name: "Lumera",
        ]
        if let q = displayQueue {
            var o = common; o[.name] = "Lumera.display"
            displayContext = CIContext(mtlCommandQueue: q, options: o)
        } else {
            displayContext = CIContext(options: common.merging([.useSoftwareRenderer: true]) { $1 })
        }
        if let q = backgroundQueue {
            var o = common; o[.name] = "Lumera.background"; o[.priorityRequestLow] = true
            backgroundContext = CIContext(mtlCommandQueue: q, options: o)
        } else {
            backgroundContext = CIContext(options: common.merging([.useSoftwareRenderer: true]) { $1 })
        }
    }

    /// Maximum texture dimension supported by the GPU (Apple silicon: 16384).
    public var maxTextureDimension: Int {
        guard let device else { return 8192 }
        return device.supportsFamily(.apple3) ? 16384 : 8192
    }

    /// Lumera stores rasters as tiles, so canvases can exceed a single texture. This is the
    /// maximum canvas side length we allow, derived from physical memory.
    public var maxCanvasDimension: Int {
        let mem = ProcessInfo.processInfo.physicalMemory
        return mem >= 16 << 30 ? 30000 : 20000
    }

    /// Drops cached intermediates (called on memory pressure).
    public func purgeCaches() {
        displayContext.clearCaches()
        backgroundContext.clearCaches()
    }
}

/// Watches memory pressure and thermal state and publishes a quality tier that the
/// renderer, caches and ML services use to degrade gracefully.
public final class QualityGovernor: Sendable {
    public static let shared = QualityGovernor()

    public enum Tier: Int, Comparable, Sendable {
        case full = 0, reduced = 1, minimal = 2
        public static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
    }

    private struct State {
        var memoryTier: Tier = .full
        var handlers: [UUID: @Sendable (Tier) -> Void] = [:]
    }
    private let state = Mutex(State())
    private let source: any DispatchSourceMemoryPressure

    private init() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))
        source = src
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            let e = src.data
            let tier: Tier = e.contains(.critical) ? .minimal : (e.contains(.warning) ? .reduced : .full)
            self.update(memory: tier)
        }
        src.resume()
    }

    /// Simulates a memory-pressure event (used by tests and the diagnostics menu).
    public func simulate(memory tier: Tier) { update(memory: tier) }

    private func update(memory tier: Tier) {
        let hs: [@Sendable (Tier) -> Void] = state.withLock {
            $0.memoryTier = tier
            return Array($0.handlers.values)
        }
        if tier > .full { RenderDevice.shared.purgeCaches() }
        let t = currentTier
        for h in hs { h(t) }
    }

    public var currentTier: Tier {
        let m = state.withLock { $0.memoryTier }
        let thermal: Tier
        switch ProcessInfo.processInfo.thermalState {
        case .critical: thermal = .minimal
        case .serious: thermal = .reduced
        default: thermal = .full
        }
        return max(m, thermal)
    }

    @discardableResult
    public func observe(_ handler: @escaping @Sendable (Tier) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.handlers[id] = handler }
        return id
    }

    public func removeObserver(_ id: UUID) { _ = state.withLock { $0.handlers.removeValue(forKey: id) } }

    /// Byte budget for render/thumbnail caches under the current tier.
    public var cacheBudgetBytes: Int {
        let mem = Int(ProcessInfo.processInfo.physicalMemory)
        switch currentTier {
        case .full: return min(mem / 8, 2 << 30)
        case .reduced: return min(mem / 32, 256 << 20)
        case .minimal: return 64 << 20
        }
    }

    /// Maximum concurrent background jobs (thumbnails, histograms).
    public var backgroundConcurrency: Int {
        switch currentTier {
        case .full: return max(2, ProcessInfo.processInfo.activeProcessorCount / 3)
        case .reduced: return 2
        case .minimal: return 1
        }
    }

    /// Scale applied to interactive previews during gestures.
    public var interactivePreviewScale: Double {
        switch currentTier {
        case .full: return 1
        case .reduced: return 0.5
        case .minimal: return 0.25
        }
    }
}
