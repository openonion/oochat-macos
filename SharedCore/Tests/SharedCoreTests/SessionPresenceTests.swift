import Testing
@testable import SharedCore

private let owner = "0x" + String(repeating: "ab", count: 32)

struct SessionPresenceTests {
    @Test func connectedIsIdle() {
        let presence = SessionPresence(state: .connected, awaitingApproval: false,
                                       route: .direct, ownerAddress: owner)
        #expect(presence.activityLabel == "Idle")
    }

    @Test func workingIsRunning() {
        let presence = SessionPresence(state: .working, awaitingApproval: false,
                                       route: .direct, ownerAddress: owner)
        #expect(presence.activityLabel == "Running")
    }

    @Test func pendingApprovalIsWaitingForYou() {
        let presence = SessionPresence(state: .working, awaitingApproval: true,
                                       route: .relay, ownerAddress: owner)
        #expect(presence.activity == .waitingForYou)
        #expect(presence.activityLabel == "Waiting for you")
    }

    @Test func handshakeStatesAreConnecting() {
        for state in [AgentSession.State.connecting, .reconnecting, .awaitingOnboarding] {
            let presence = SessionPresence(state: state, awaitingApproval: false,
                                           route: nil, ownerAddress: owner)
            #expect(presence.activity == .connecting)
        }
    }

    @Test func routeShowsLocalOrRemote() {
        let local = SessionPresence(state: .connected, awaitingApproval: false,
                                    route: .direct, ownerAddress: nil)
        let remote = SessionPresence(state: .connected, awaitingApproval: false,
                                     route: .relay, ownerAddress: nil)
        #expect(local.routeLabel == "Local · direct connection")
        #expect(remote.routeLabel == "Remote · via relay")
    }

    @Test func offlineHidesRoute() {
        let presence = SessionPresence(state: .disconnected, awaitingApproval: false,
                                       route: .relay, ownerAddress: owner)
        #expect(presence.activityLabel == "Offline")
        #expect(presence.routeLabel == nil)
    }

    @Test func ownerLabelShortensAddress() {
        let presence = SessionPresence(state: .connected, awaitingApproval: false,
                                       route: .direct, ownerAddress: owner)
        #expect(presence.ownerLabel == "Owned by this device · 0xababab…ababab")
    }

    @Test func noOwnerBeforeKeyIsLoaded() {
        let presence = SessionPresence(state: .connecting, awaitingApproval: false,
                                       route: nil, ownerAddress: nil)
        #expect(presence.ownerLabel == nil)
    }
}
