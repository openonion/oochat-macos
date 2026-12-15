import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Reads agent addresses from QR codes (F15CCAKE-48).
public enum AgentQRCode {
    /// Returns the agent address in a QR code's text, or nil if there isn't a valid one.
    /// Accepts the bare address ("0x" + 64 hex characters) or text that contains it,
    /// such as a link with the address in it.
    public static func address(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if AgentAddress.isValid(trimmed) { return trimmed }
        // Find a whole address inside longer text, not part of a longer hex string.
        let pattern = #"(?<![0-9a-fA-F])0x[0-9a-fA-F]{64}(?![0-9a-fA-F])"#
        guard let range = trimmed.range(of: pattern, options: .regularExpression) else { return nil }
        return String(trimmed[range])
    }

    /// Returns the text of every QR code found in an image.
    /// Uses Vision first. If Vision fails or finds nothing (Vision's barcode detector
    /// can fail in the iOS Simulator), falls back to Core Image's QR detector.
    public static func payloads(in image: CGImage) throws -> [String] {
        var visionError: Error?
        do {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: image).perform([request])
            let texts = (request.results ?? []).compactMap(\.payloadStringValue)
            if !texts.isEmpty { return texts }
        } catch {
            visionError = error
        }
        let texts = coreImagePayloads(in: image)
        if texts.isEmpty, let visionError { throw visionError }
        return texts
    }

    private static func coreImagePayloads(in image: CGImage) -> [String] {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: CIImage(cgImage: image)) ?? []
        return features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    /// Makes a QR code image for an agent address, so another device can scan it.
    /// Each QR module is `scale` pixels wide; draw it without smoothing to keep it sharp.
    public static func image(for address: String, scale: CGFloat = 10) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(address.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }

    /// Why a scan didn't produce an agent address, as a message the user can understand.
    public enum ScanError: Error, Equatable, Sendable {
        case noQRCode
        case notAnAgentAddress
        case unreadableImage
        case cameraDenied
        case cameraUnavailable

        public var message: String {
            switch self {
            case .noQRCode:
                return "No QR code was found in that image. You can still type the address."
            case .notAnAgentAddress:
                return "That QR code isn't a valid agent address. You can still type the address."
            case .unreadableImage:
                return "Couldn't read that image. Try another one, or type the address."
            case .cameraDenied:
                return "Camera access is off. Turn it on in Settings, or type the address."
            case .cameraUnavailable:
                return "The camera isn't available on this device. Choose a QR image from Photos, or type the address."
            }
        }
    }

    /// Reads the first valid agent address from an image.
    public static func address(in image: CGImage) -> Result<String, ScanError> {
        guard let texts = try? payloads(in: image) else { return .failure(.unreadableImage) }
        guard !texts.isEmpty else { return .failure(.noQRCode) }
        guard let address = texts.lazy.compactMap(address(from:)).first else { return .failure(.notAnAgentAddress) }
        return .success(address)
    }
}
