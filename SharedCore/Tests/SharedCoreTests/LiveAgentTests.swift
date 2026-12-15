import Foundation
import Testing
@testable import SharedCore

/// Opt-in integration test. Never sends network traffic during normal test runs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["OOCHAT_LIVE_AGENT_ADDRESS"] != nil,
               "Requires an explicitly configured real Agent"))
func liveAgentHandshakeAndPrompt() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let address = environment["OOCHAT_LIVE_AGENT_ADDRESS"], !address.isEmpty else { return }
    let endpoint: AgentEndpoint?
    if let value = environment["OOCHAT_LIVE_DIRECT_URL"] {
        endpoint = try AgentEndpoint(baseURL: #require(URL(string: value)), route: .direct)
    } else { endpoint = nil }
    let relay = try #require(URL(string: environment["OOCHAT_LIVE_RELAY_URL"] ?? "wss://oo.openonion.ai"))
    let discovery = try AgentEndpointDiscovery(relayURL: relay)
    // Intentionally ephemeral: this test does not alter either app's Keychain.
    let agent = try AgentSession(address: address, endpoint: endpoint, signer: AgentIdentity(),
                                 discovery: discovery, reconnectPolicy: .disabled)
    do {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in agent.events {
                    if Task.isCancelled { return }
                    switch event {
                    case .stateChanged(let state): print("Live Agent state: \(state)")
                    case .frame(let frame):
                        print("Live Agent frame: \(frame.type)")
                        if frame.type == "ONBOARD_REQUIRED" {
                            guard let code = environment["OOCHAT_LIVE_INVITE_CODE"], !code.isEmpty else {
                                throw AgentSessionError.server(message: "Agent requires an invite code", code: "ONBOARD_REQUIRED")
                            }
                            try await agent.submitInviteCode(code)
                        }
                    case .failure(let message): print("Live Agent error: \(message)")
                    }
                }
            }
            group.addTask {
                let handshake = try await agent.connect()
                #expect(handshake.type == "CONNECTED")
                #expect(await agent.sessionID != nil)
                let result = try await agent.sendPrompt("Reply exactly: OOCHAT_LIVE_OK")
                #expect(result.frame.type == "OUTPUT")
                #expect(!result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                print("Live Agent final response: \(result.text)")
            }
            group.addTask {
                try await Task.sleep(for: .seconds(120))
                throw AgentSessionError.timeout
            }
            defer { group.cancelAll() }
            try await group.next()
        }
        await agent.disconnect()
    } catch {
        await agent.disconnect()
        throw error
    }
}
