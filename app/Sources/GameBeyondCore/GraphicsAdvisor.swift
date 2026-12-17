import Foundation

/// What one game has measured, kept between sessions.
public struct GraphicsHistory: Codable, Equatable, Sendable {
    /// Last average fps per choice id.
    public var fps: [String: Double]
    /// The choice the player left on our suggestion, until a session on the
    /// new one has been measured.
    public var switchedFrom: String?

    public init(fps: [String: Double] = [:], switchedFrom: String? = nil) {
        self.fps = fps
        self.switchedFrom = switchedFrom
    }
}

public enum GraphicsAdvice: Equatable, Sendable {
    /// Slow and held back by the graphics card. `knownFPS` is set when the
    /// suggestion was measured before.
    case tryOther(String, fps: Double, knownFPS: Double?)
    /// The choice we suggested ran slower than the one before it.
    case goBack(String, fps: Double, previousFPS: Double)
    /// The choice we suggested drew next to nothing: it may not start at all.
    case stoppedEarly(String)
}

/// Decides, after a session, whether another graphics choice is worth a try.
public enum GraphicsAdvisor {
    public static let minimumSeconds: Double = 120
    /// Less than this after a switch reads as "did not get going".
    public static let earlySeconds: Double = 20
    public static let slowFPS: Double = 40
    /// Suggestion order. "auto" is never suggested.
    public static let order = ["dxvk", "dxmt", "d3dmetal", "builtin"]

    /// - Parameters:
    ///   - used: the choice that drew the session, never "auto".
    ///   - available: the choices this game offers.
    ///   - checked: its profile was made by trying them on a Mac, so nothing
    ///     else is suggested: what is left over may crash it, or the Mac.
    /// - Returns: the advice, if any, and the history with this session in it.
    public static func review(
        _ report: PerformanceReport, used: String, available: [String],
        checked: Bool = false, history: GraphicsHistory
    ) -> (advice: GraphicsAdvice?, history: GraphicsHistory) {
        if let previous = history.switchedFrom, previous != used,
           report.seconds < earlySeconds {
            var failed = history
            failed.fps[used] = 0
            failed.switchedFrom = nil
            return (.stoppedEarly(previous), failed)
        }
        guard report.seconds >= minimumSeconds, let fps = report.fps else {
            return (nil, history)
        }
        var updated = history
        updated.fps[used] = fps
        updated.switchedFrom = nil

        if let previous = history.switchedFrom, previous != used,
           let previousFPS = history.fps[previous] {
            let advice = fps < previousFPS
                ? GraphicsAdvice.goBack(previous, fps: fps, previousFPS: previousFPS) : nil
            return (advice, updated)
        }
        guard !checked, fps < slowFPS, report.limit == "gpu" else { return (nil, updated) }

        let candidates = order.filter { available.contains($0) }
        if let untried = candidates.first(where: { $0 != used && updated.fps[$0] == nil }) {
            return (.tryOther(untried, fps: fps, knownFPS: nil), updated)
        }
        let best = candidates.compactMap { id in updated.fps[id].map { (id, $0) } }
            .max { $0.1 < $1.1 }
        guard let best, best.0 != used else { return (nil, updated) }
        return (.tryOther(best.0, fps: fps, knownFPS: best.1), updated)
    }
}
