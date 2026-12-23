import Foundation
import os

/// Central signpost and logging facility. Signposts appear in Instruments under the
/// "com.macloving.lumera" subsystem, category "PointsOfInterest"-style intervals.
public enum LumeraTrace {
    public static let subsystem = "com.macloving.lumera"
    public static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)
    public static let render = Logger(subsystem: subsystem, category: "render")
    public static let document = Logger(subsystem: subsystem, category: "document")
    public static let codec = Logger(subsystem: subsystem, category: "codec")
    public static let intelligence = Logger(subsystem: subsystem, category: "intelligence")
    public static let ui = Logger(subsystem: subsystem, category: "ui")

    /// Measures a synchronous interval with a signpost.
    @inlinable
    public static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return try body()
    }

    /// Measures an asynchronous interval with a signpost.
    @inlinable
    public static func interval<T>(_ name: StaticString, _ body: () async throws -> T) async rethrows -> T {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return try await body()
    }
}

/// Wall-clock stopwatch used by performance tests and diagnostics.
public struct Stopwatch: Sendable {
    private let start: ContinuousClock.Instant
    public init() { start = ContinuousClock.now }
    public var elapsed: Duration { ContinuousClock.now - start }
    public var milliseconds: Double {
        let c = elapsed.components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}
