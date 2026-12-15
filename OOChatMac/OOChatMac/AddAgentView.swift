import SwiftUI
import SharedCore

struct AddAgentView: View {
    @Bindable var model: AgentConnectionModel
    let existingAddresses: [String]
    let onAdded: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var connectionTask: Task<Void, Never>?
    @State private var added = false
    @State private var validationError: String?
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Connect using the agent's public address...", systemImage: "cpu").font(.custom(OOChatStyle.titleFont, size: 18))
            if model.needsInviteCode {
                InviteCodeView(model: model)
            } else {
                TextField("Paste or type the agent address (0x…)", text: $model.agentAddress)
                    .font(.custom(OOChatStyle.numberFont, size: 14))
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.state != .disconnected)
                QRImageButton { address in
                    model.agentAddress = address
                    connect()
                } onError: { message in
                    validationError = message
                }
                .disabled(model.state != .disconnected)
                if model.state != .disconnected {
                    HStack { ProgressView().controlSize(.small); Text(model.statusText) }
                }
                if let error = validationError ?? model.errorMessage {
                    ErrorBanner(message: error)
                }
            }
            HStack {
                Button("Cancel", role: .cancel) {
                    connectionTask?.cancel()
                    Task { await model.disconnect() }
                    dismiss()
                }
                Spacer()
                if !model.needsInviteCode {
                    Button("Connect", action: connect)
                    .buttonStyle(.borderedProminent)
                    .tint(OOChatStyle.green)
                    .disabled(model.state != .disconnected || model.agentAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(28).frame(width: 440)
        .background(appearance == "light" ? OOChatStyle.lightPanels : appearance == "dark" ? OOChatStyle.darkPanels : nil)
        .interactiveDismissDisabled()
        .onChange(of: model.state) { _, state in
            if (state == .connected || state == .working) && !added {
                added = true
                onAdded()
            }
        }
        .onDisappear {
            if !added {
                connectionTask?.cancel()
                Task { await model.disconnect() }
            }
        }
    }

    /// Checks the address and connects. Used by both the Connect button and QR scanning.
    private func connect() {
        let address = model.agentAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !existingAddresses.contains(where: { $0.lowercased() == address }) else {
            validationError = "This agent is already in your sidebar."; return
        }
        guard address.count == 66, address.hasPrefix("0x"), address.dropFirst(2).allSatisfy({ $0.isHexDigit }) else {
            validationError = "Enter a valid 0x address with 64 hexadecimal characters."; return
        }
        validationError = nil
        model.agentAddress = address
        connectionTask = Task { await model.connect() }
    }
}

struct InviteCodeView: View {
    let model: AgentConnectionModel
    @State private var code = ""
    @State private var submitted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Access verification", systemImage: "lock.shield").font(.custom(OOChatStyle.numberFont, size: 14))
            Text("This agent needs an invite code to authorize this Mac. Your client identity will be saved in Keychain.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                SecureField("Paste or type the invite code", text: $code).textFieldStyle(.roundedBorder).disabled(submitted).font(.custom(OOChatStyle.titleFont, size: 12))
                Button(submitted ? "Verifying…" : "Verify") {
                    submitted = true
                    Task { await model.submitInviteCode(code); code = "" }
                }
                .buttonStyle(.borderedProminent).tint(OOChatStyle.green)
                .disabled(submitted || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error = model.errorMessage {
                ErrorBanner(message: error)
            }
        }
        .onChange(of: model.errorMessage) { _, error in if error != nil { submitted = false } }
    }
}
