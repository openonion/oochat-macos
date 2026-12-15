import Foundation
import Testing
@testable import SharedCore

@Test func exportedIdentityImportsWithSameAddress() throws {
    let original = AgentIdentity()
    let text = original.exportString()
    #expect(text.hasPrefix(AgentIdentity.exportPrefix))
    let imported = try AgentIdentity(exportString: text)
    #expect(imported.address == original.address)
}

@Test func importIgnoresSurroundingWhitespace() throws {
    let original = AgentIdentity()
    let imported = try AgentIdentity(exportString: "  \(original.exportString())\n")
    #expect(imported.address == original.address)
}

@Test func importRejectsInvalidText() {
    let invalid = [
        "",
        "hello",
        "0x" + String(repeating: "a", count: 64),            // an agent address, not an identity
        AgentIdentity.exportPrefix + "abc",                     // too short
        AgentIdentity.exportPrefix + String(repeating: "z", count: 64), // not hex
    ]
    for text in invalid {
        #expect(throws: AgentIdentityError.invalidExportFormat) { try AgentIdentity(exportString: text) }
    }
}
