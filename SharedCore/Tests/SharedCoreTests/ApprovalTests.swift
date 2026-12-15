import Foundation
import Testing
@testable import SharedCore

/// Builds a realistic `approval_needed` frame, shaped like the ConnectOnion Host's.
/// Pass `overrides` to change or blank out individual fields.
private func approvalFrame(_ overrides: [String: JSONValue] = [:]) throws -> AgentFrame {
    var fields: [String: JSONValue] = [
        "type": .string("approval_needed"),
        "tool_call_id": .string("call_1"),
        "tool": .string("bash"),
        "arguments": .object(["command": .string("npm install")]),
        "description": .string("Install npm packages"),
    ]
    fields.merge(overrides) { _, new in new }
    return try AgentFrame(fields: fields)
}

struct ApprovalTests {

    // MARK: - Reading approval_needed

    @Test func parsesApprovalNeededFrame() throws {
        let request = try #require(ApprovalRequest(frame: approvalFrame()))
        #expect(request.toolCallID == "call_1")
        #expect(request.tool == "bash")
        #expect(request.arguments["command"] == .string("npm install"))
        #expect(request.description == "Install npm packages")
        #expect(request.batchRemainingCount == 0)
    }

    @Test func countsQueuedTools() throws {
        let queued: JSONValue = .array([
            .object(["tool": .string("write")]),
            .object(["tool": .string("bash")]),
        ])
        let request = try #require(ApprovalRequest(frame: approvalFrame(["batch_remaining": queued])))
        #expect(request.batchRemainingCount == 2)
    }

    @Test func ignoresOtherFrameTypes() throws {
        let output = try AgentFrame(fields: ["type": .string("OUTPUT"), "result": .string("done")])
        #expect(ApprovalRequest(frame: output) == nil)
    }

    @Test func requiresToolName() throws {
        #expect(ApprovalRequest(frame: try approvalFrame(["tool": .null])) == nil)
        #expect(ApprovalRequest(frame: try approvalFrame(["tool": .string("")])) == nil)
    }

    @Test func missingOptionalFieldsUseDefaults() throws {
        let minimal = try AgentFrame(fields: ["type": .string("approval_needed"), "tool": .string("write")])
        let request = try #require(ApprovalRequest(frame: minimal))
        #expect(request.toolCallID == "")
        #expect(request.arguments.isEmpty)
        #expect(request.description == "")
    }

    // MARK: - Building APPROVAL_RESPONSE

    @Test func approveOnce() {
        let frame = ApprovalDecision.approve(.once).makeResponseFrame()
        #expect(frame.fields == [
            "type": .string("APPROVAL_RESPONSE"), "approved": .bool(true), "scope": .string("once"),
        ])
    }

    @Test func approveForSession() {
        let frame = ApprovalDecision.approve(.session).makeResponseFrame()
        #expect(frame.fields == [
            "type": .string("APPROVAL_RESPONSE"), "approved": .bool(true), "scope": .string("session"),
        ])
    }

    @Test(arguments: zip([RejectionMode.soft, .hard, .explain],
                         ["reject_soft", "reject_hard", "reject_explain"]))
    func rejectionSendsExactModeString(mode: RejectionMode, wire: String) {
        let frame = ApprovalDecision.reject(mode).makeResponseFrame()
        #expect(frame.fields == [
            "type": .string("APPROVAL_RESPONSE"), "approved": .bool(false),
            "scope": .string("once"), "mode": .string(wire),
        ])
    }

    @Test func feedbackIsTrimmedAndBlankFeedbackIsOmitted() {
        let withFeedback = ApprovalDecision.reject(.soft, feedback: "  use yarn \n").makeResponseFrame()
        #expect(withFeedback.fields["feedback"] == .string("use yarn"))

        let blank = ApprovalDecision.reject(.soft, feedback: "   ").makeResponseFrame()
        #expect(blank.fields["feedback"] == nil)
    }

    @Test func responseEncodesToProtocolJSON() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(ApprovalDecision.approve(.session).makeResponseFrame())
        #expect(String(decoding: data, as: UTF8.self)
                == #"{"approved":true,"scope":"session","type":"APPROVAL_RESPONSE"}"#)
    }
}

