import Foundation

/// What the chat shows about its state, how the agent is reached, and who owns it.
public struct SessionPresence: Sendable, Equatable {
    public enum Activity: Sendable, Equatable {
        case offline, connecting, idle, running, waitingForYou
    }

    public let activity: Activity
    public let route: AgentEndpoint.Route?
    /// The address of this app's key. Chats belong to the key that started them.
    public let ownerAddress: String?

    public init(state: AgentSession.State, awaitingApproval: Bool,
                route: AgentEndpoint.Route?, ownerAddress: String?) {
        switch state {
        case .disconnected: activity = .offline
        case .connecting, .reconnecting, .awaitingOnboarding: activity = .connecting
        case .connected, .working:
            if awaitingApproval { activity = .waitingForYou }
            else { activity = state == .working ? .running : .idle }
        }
        self.route = state == .disconnected ? nil : route
        self.ownerAddress = ownerAddress
    }

    public var activityLabel: String {
        switch activity {
        case .offline: "Offline"
        case .connecting: "Connecting"
        case .idle: "Idle"
        case .running: "Running"
        case .waitingForYou: "Waiting for you"
        }
    }

    /// Local when the app talks to the agent directly, remote when it goes
    /// through the OpenOnion relay.
    public var routeLabel: String? {
        switch route {
        case .direct: "Local · direct connection"
        case .relay: "Remote · via relay"
        case nil: nil
        }
    }

    /// e.g. "Owned by this device · 0x1a2b3c…7d8e9f"
    public var ownerLabel: String? {
        guard let ownerAddress else { return nil }
        return "Owned by this device · \(Self.shorten(ownerAddress))"
    }

    static func shorten(_ address: String) -> String {
        guard address.count > 16 else { return address }
        return "\(address.prefix(8))…\(address.suffix(6))"
    }
}
