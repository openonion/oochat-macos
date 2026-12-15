import SwiftUI
import AppKit
import SharedCore

struct ControlCenterView: View {
    let model: AgentConnectionModel?
    var revealChat: () -> Void = {}

    @State private var showDetails = false
    @State private var showQRCode = false
    var body: some View {
        ControlCenterPanel(agent: model.map { agent in
            ControlCenterPanel.Agent(
                id: agent.id, name: agent.name, status: agent.statusText, address: agent.agentAddress,
                ownerLabel: agent.presence.ownerLabel, balance: agent.balance, sessions: agent.visibleSessions,
                currentSessionID: agent.currentSessionID, activity: agent.recentActivity, html: agent.controlCenterHTML
            )
        }) { action in
            switch action {
            case .identity: showDetails = true
            case .qrCode: showQRCode = true
            case .openChat(let id):
                if let model {
                    revealChat()
                    Task { await model.openSession(id) }
                }
            }
        }
        .onChange(of: model?.id) {
            showDetails = false
            showQRCode = false
        }
        .sheet(isPresented: $showQRCode) {
            if let model {
                AgentQRCodeView(name: model.name, address: model.agentAddress)
            }
        }
        .sheet(isPresented: $showDetails) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Agent Identity Details")
                    .font(.title2.bold())

                if let model {
                    Text("Agent Address")
                        .font(.headline)

                    Text(model.agentAddress)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    Text("This is the public address of the agent you are connected to.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Public Key (Hex)")
                        .font(.headline)
                    Text(String(model.agentAddress.dropFirst(2)))
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("32-byte public-key address represented in hexadecimal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            model.agentAddress,
                            forType: .string
                        )

                    }label:{
                        Label("Copy Agent Address",systemImage: "doc.on.doc")
                    }
                }

                Button("Close") {
                    showDetails = false
                }
            }
            .padding(24)
            .frame(width: 450)
        }
    }
}

#Preview {
    let agent = AgentConnectionModel()
    agent.agentAddress = "0x"+String(repeating: "a", count: 64)

    return ControlCenterView(model: agent)
        .frame(width: 320, height: 600)
}
