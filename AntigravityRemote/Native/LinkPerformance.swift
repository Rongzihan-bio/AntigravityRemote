import Foundation
import Combine

/// Fixed keys and elapsed milliseconds only. No persistence, identifiers, URLs, or response data.
@MainActor
final class LinkPerformance: ObservableObject {
    enum Metric: String, CaseIterable {
        case authHeadersMs, listInstancesMs, listConversationsMs, chatFirstFrameMs
    }
    @Published private(set) var milliseconds: [Metric: Double] = [:]
    func record(_ metric: Metric, since start: ContinuousClock.Instant) {
        record(metric, duration: start.duration(to: .now))
    }
    func record(_ metric: Metric, duration: Duration) {
        let parts = duration.components
        milliseconds[metric] = max(0, Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
    }
    func reset(_ metric: Metric) { milliseconds[metric] = nil }
    func clear() { milliseconds = [:] }
}
