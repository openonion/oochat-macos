#if DEBUG
import Foundation
import SharedCore

/// Deterministic Xcode preview/test data. Never loaded by the running app.
enum WorkRoomPreviewData {
    static func index(status: WorkRoomStatus = .running) -> WorkRoomIndex {
        var index = WorkRoomIndex()
        func apply(_ type: String, _ values: [String: JSONValue] = [:]) {
            var fields: [String: JSONValue] = ["type": .string(type), "provider": .string("codex"),
                                               "invocationId": .string("preview-run"), "parentToolCallId": .string("preview-tool")]
            fields.merge(values) { _, value in value }
            if let frame = try? AgentFrame(fields: fields) { index.apply(frame) }
        }
        apply("CONNECTED")
        apply("provider_invocation", ["status": .string(status.rawValue), "stateRevision": .number(1),
                                      "taskTitle": .string("Review and test the requested change"),
                                      "currentSummary": .string(status == .awaitingApproval ? "Waiting for your decision" : "Working in the selected workspace"),
                                      "resultSummary": .string("The provider completed its run")])
        apply("provider_message", ["messageId": .string("preview-user"), "role": .string("user"), "text": .string("Review the login change and run the relevant tests.")])
        apply("provider_message", ["messageId": .string("preview-assistant"), "role": .string("assistant"), "text": .string("I checked the changed files.\n\n- **Review:** the login change is scoped to the expected files.\n- **Next:** run the relevant tests.")])
        apply("provider_activity", ["activityId": .string("preview-inspect"), "sequence": .number(1), "kind": .string("inspect"),
                                    "status": .string("completed"), "title": .string("Inspect the workspace"), "summary": .string("Workspace inspection completed")])
        apply("provider_activity", ["activityId": .string("preview-tests"), "sequence": .number(2), "kind": .string("command"),
                                    "status": .string(status.isTerminal ? "completed" : "running"), "title": .string("Run the requested tests"),
                                    "summary": .string(status.isTerminal ? "Completed the requested tests" : "Running the requested tests")])
        if status == .awaitingApproval {
            apply("approval_needed", ["id": .string("preview-approval"), "providerApproval": .object([
                "action": .string("Run the requested tests"), "scopeClassification": .string("workroom"),
                "scope": .string("This Work Room only"), "reason": .string("Codex requested approval to continue"),
                "allowOnce": .bool(true), "allowSession": .bool(false), "files": .array([.string("LoginTests.swift")])])])
        }
        return index
    }
}
#endif
