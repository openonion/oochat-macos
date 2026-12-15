import Foundation

/// Retry established sessions after transport loss; initial connect errors are
/// returned to the caller. Every retry sends CONNECT, never INPUT.
public struct AgentReconnectPolicy: Sendable, Equatable {
    public let maximumAttempts: Int
    public let initialDelay: Duration
    public let maximumDelay: Duration

    public static let `default` = AgentReconnectPolicy(maximumAttempts: 5, initialDelay: .seconds(1), maximumDelay: .seconds(30))
    public static let disabled = AgentReconnectPolicy(maximumAttempts: 0, initialDelay: .zero, maximumDelay: .zero)

    public init(maximumAttempts: Int, initialDelay: Duration, maximumDelay: Duration) {
        self.maximumAttempts = max(0, maximumAttempts)
        self.initialDelay = max(.zero, initialDelay)
        self.maximumDelay = max(self.initialDelay, maximumDelay)
    }

    func delay(for attempt: Int) -> Duration {
        var delay = initialDelay
        guard attempt > 1 else { return delay }
        for _ in 1..<attempt {
            if delay >= maximumDelay / 2 { return maximumDelay }
            delay *= 2
        }
        return delay
    }
}
