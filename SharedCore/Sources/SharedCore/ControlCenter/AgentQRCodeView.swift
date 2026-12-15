import SwiftUI

/// Shows an agent's address as a QR code so the iPhone app can scan it to add the agent.
public struct AgentQRCodeView: View {
    let name: String
    let address: String
    @Environment(\.dismiss) private var dismiss

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }

    public var body: some View {
        VStack(spacing: 12) {
            Text("Add \(name) on another device").font(.headline)
            if let image = AgentQRCode.image(for: address) {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 220, height: 220)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("QR code for \(name)'s address")
            } else {
                Text("Couldn't make a QR code for this address.").foregroundStyle(.secondary)
            }
            Text("In oochat on another device, tap Add agent, then Scan QR code.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(address)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 300)
    }
}
