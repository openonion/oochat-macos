import AppKit
import SharedCore
import SwiftUI

extension KeychainIdentityStore {
    /// The single place that names this app's identity in Keychain.
    static let macClient = KeychainIdentityStore(service: "ai.openonion.OOChatMac")
}

/// Settings section for F15CCAKE-19: export this Mac's identity and import one from another device.
struct IdentitySettingsView: View {
    /// Called after a new identity is saved, so agents can reconnect with it.
    let onImported: () -> Void

    @State private var address = ""
    @State private var importText = ""
    @State private var confirmingExport = false
    @State private var confirmingImport = false
    @State private var copied = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Your identity", systemImage: "person.badge.key")
                .font(.custom(OOChatStyle.numberFont, size: 15))
            Text("Use the same identity on your iPhone and Mac so agents recognise you on both.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !address.isEmpty {
                Text(address)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle)
            }

            HStack {
                Button("Export identity…") { confirmingExport = true }
                if copied {
                    Label("Copied", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                TextField("Paste an exported identity (oo-identity:…)", text: $importText)
                    .textFieldStyle(.roundedBorder)
                Button("Import…", action: checkImportText)
                    .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let errorMessage { ErrorBanner(message: errorMessage) }
        }
        .onAppear(perform: loadAddress)
        .confirmationDialog("Export your identity?", isPresented: $confirmingExport) {
            Button("Copy to Clipboard") { exportIdentity() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This text works like a password. Anyone who has it can act as you with your agents. Only paste it on your own devices.")
        }
        .confirmationDialog("Replace this Mac's identity?", isPresented: $confirmingImport) {
            Button("Replace Identity", role: .destructive) { importIdentity() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This Mac will use the imported identity from now on and reconnect to your agents.")
        }
    }

    private func loadAddress() {
        do { address = try KeychainIdentityStore.macClient.loadOrCreate().address }
        catch { errorMessage = userFacingMessage(for: error) }
    }

    private func exportIdentity() {
        do {
            let text = try KeychainIdentityStore.macClient.loadOrCreate().exportString()
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            errorMessage = nil
            copied = true
            // Clear the secret from the clipboard after 2 minutes, unless the user copied something else.
            let changeCount = pasteboard.changeCount
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(120))
                if NSPasteboard.general.changeCount == changeCount { NSPasteboard.general.clearContents() }
                copied = false
            }
        } catch {
            errorMessage = userFacingMessage(for: error)
        }
    }

    /// Check the format first, so the user is only asked to confirm a valid identity.
    private func checkImportText() {
        do {
            _ = try AgentIdentity(exportString: importText)
            errorMessage = nil
            confirmingImport = true
        } catch {
            errorMessage = "That doesn't look like an exported identity. It should start with oo-identity:"
        }
    }

    private func importIdentity() {
        do {
            let identity = try AgentIdentity(exportString: importText)
            try KeychainIdentityStore.macClient.replace(with: identity)
            importText = ""
            errorMessage = nil
            address = identity.address
            onImported()
        } catch AgentIdentityError.invalidExportFormat {
            errorMessage = "That doesn't look like an exported identity. It should start with oo-identity:"
        } catch {
            errorMessage = userFacingMessage(for: error)
        }
    }
}
