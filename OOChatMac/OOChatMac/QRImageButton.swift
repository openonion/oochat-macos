import AppKit
import SharedCore
import SwiftUI
import UniformTypeIdentifiers

/// "Scan QR from image" for adding an agent on Mac (F15CCAKE-48).
/// The user picks an image of a QR code, e.g. a screenshot or a photo AirDropped from their iPhone.
struct QRImageButton: View {
    let onAddress: (String) -> Void
    let onError: (String) -> Void

    @State private var importing = false

    var body: some View {
        Button { importing = true } label: {
            Label("Scan QR from image…", systemImage: "qrcode.viewfinder")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): read(url)
            case .failure: onError(AgentQRCode.ScanError.unreadableImage.message)
            }
        }
    }

    private func read(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            onError(AgentQRCode.ScanError.unreadableImage.message); return
        }
        switch AgentQRCode.address(in: image) {
        case .success(let address): onAddress(address)
        case .failure(let error): onError(error.message)
        }
    }
}
