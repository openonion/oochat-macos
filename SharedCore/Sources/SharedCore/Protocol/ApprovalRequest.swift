import Foundation

/// A tool call the agent is blocked on until the user decides.
/// Built from an OIP `approval_needed` frame.
public struct ApprovalRequest: Sendable, Equatable, Identifiable {
    public let toolCallID: String
    public let tool: String
    public let arguments: [String: JSONValue]
    public let description: String
    /// Tools queued after this one in the same batch.
    public let batchRemainingCount: Int

    public var id: String { toolCallID }

    public init?(frame: AgentFrame) {
        guard frame.type == "approval_needed",
              let tool = frame.fields["tool"]?.stringValue, !tool.isEmpty else { return nil }
        self.tool = tool
        toolCallID = frame.fields["tool_call_id"]?.stringValue ?? ""
        arguments = frame.fields["arguments"]?.objectValue ?? [:]
        description = frame.fields["description"]?.stringValue ?? ""
        if case .array(let queued) = frame.fields["batch_remaining"] { batchRemainingCount = queued.count }
        else { batchRemainingCount = 0 }
    }
}

public enum ApprovalScope: String, Sendable {
    case once, session
}

/// The Host treats any unrecognised value as reject_hard, so these strings
/// must match the protocol exactly.
public enum RejectionMode: String, Sendable {
    case soft = "reject_soft"
    case hard = "reject_hard"
    case explain = "reject_explain"
}

public enum ApprovalDecision: Sendable, Equatable {
    case approve(ApprovalScope)
    case reject(RejectionMode, feedback: String? = nil)

    /// The `APPROVAL_RESPONSE` frame to pass to `AgentSession.sendInteraction(_:)`.
    public func makeResponseFrame() -> AgentFrame {
        var fields: [String: JSONValue] = ["type": .string("APPROVAL_RESPONSE")]
        switch self {
        case .approve(let scope):
            fields["approved"] = .bool(true)
            fields["scope"] = .string(scope.rawValue)
        case .reject(let mode, let feedback):
            fields["approved"] = .bool(false)
            fields["scope"] = .string(ApprovalScope.once.rawValue)
            fields["mode"] = .string(mode.rawValue)
            if let feedback = feedback?.trimmingCharacters(in: .whitespacesAndNewlines), !feedback.isEmpty {
                fields["feedback"] = .string(feedback)
            }
        }
        // `type` is always set, which is the only thing AgentFrame.init checks.
        return try! AgentFrame(fields: fields)
    }
}