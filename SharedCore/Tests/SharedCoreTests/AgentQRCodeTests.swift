import CoreImage
import Foundation
import Testing
@testable import SharedCore

private let validAddress = "0x" + String(repeating: "ab", count: 32)

@Test func qrTextWithBareAddressIsAccepted() {
    #expect(AgentQRCode.address(from: validAddress) == validAddress)
    #expect(AgentQRCode.address(from: "  \(validAddress)\n") == validAddress)
}

@Test func qrTextWithAddressInsideALinkIsAccepted() {
    #expect(AgentQRCode.address(from: "https://oo.openonion.ai/agent/\(validAddress)") == validAddress)
}

@Test func qrTextWithoutValidAddressIsRejected() {
    let invalid = [
        "",
        "hello",
        "0x1234",                                                  // too short
        validAddress + "ff",                                       // too long
        "oo-identity:" + String(repeating: "a", count: 64),        // an exported identity, not an agent
    ]
    for text in invalid { #expect(AgentQRCode.address(from: text) == nil) }
}

private func qrImage(_ text: String) throws -> CGImage {
    let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
    filter.setValue(Data(text.utf8), forKey: "inputMessage")
    let output = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    return try #require(CIContext().createCGImage(output, from: output.extent))
}

@Test func addressIsReadFromAQRImage() throws {
    #expect(AgentQRCode.address(in: try qrImage(validAddress)) == .success(validAddress))
}

@Test func qrImageWithOtherTextIsRejected() throws {
    #expect(AgentQRCode.address(in: try qrImage("hello")) == .failure(.notAnAgentAddress))
}

@Test func generatedQRCodeScansBackToTheSameAddress() throws {
    let image = try #require(AgentQRCode.image(for: validAddress))
    #expect(AgentQRCode.address(in: image) == .success(validAddress))
}
