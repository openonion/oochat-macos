import Foundation

/// Bounded reader rules aligned with connectonion-react 3290462 / Core e9bc54d.
/// Only the provider's approved semantic copy is exposed as activity labels.
enum WorkRoomReader {
    static let taskTitles: Set<String> = [
        "Complete the requested task",
        "Build and verify the requested C program",
        "Implement and verify the requested change",
        "Review and test the requested change",
        "Inspect the requested workspace",
    ]
    static let summaries: Set<String> = [
        "Working in the selected workspace",
        "Waiting for your decision",
        "The provider completed its run",
        "The provider reported an error",
        "The provider stopped",
        "Completed the provider run after the recorded compilation and test checks",
        "Completed the provider run after the recorded test checks",
        "Completed the provider run after the recorded compilation check",
        "Completed the provider run after the recorded program check",
    ]
    static let activityCopy: Set<String> = [
        "Update workspace files\u{0}Preparing workspace file changes",
        "Update workspace files\u{0}Workspace files updated",
        "Update workspace files\u{0}Workspace file change failed",
        "Inspect the workspace\u{0}Inspecting workspace context",
        "Inspect the workspace\u{0}Workspace inspection completed",
        "Inspect the workspace\u{0}Workspace inspection failed",
        "Search for context\u{0}Searching for relevant context",
        "Search for context\u{0}Context search completed",
        "Search for context\u{0}Context search failed",
        "Use a provider tool\u{0}Using a provider tool",
        "Use a provider tool\u{0}Provider tool completed",
        "Use a provider tool\u{0}Provider tool failed",
        "Compile the requested C11 program\u{0}Compiling the requested C11 program",
        "Compile the requested C11 program\u{0}Compiled the requested C11 program",
        "Compile the requested C11 program\u{0}Could not compile the requested C11 program",
        "Compile the requested C program\u{0}Compiling the requested C program",
        "Compile the requested C program\u{0}Compiled the requested C program",
        "Compile the requested C program\u{0}Could not compile the requested C program",
        "Compile and run the requested tests\u{0}Compiling and running the requested tests",
        "Compile and run the requested tests\u{0}Completed the requested compilation and tests",
        "Compile and run the requested tests\u{0}The requested compilation or tests failed",
        "Run the requested tests\u{0}Running the requested tests",
        "Run the requested tests\u{0}Completed the requested tests",
        "Run the requested tests\u{0}The requested tests failed",
        "Run the requested program\u{0}Running the requested program",
        "Run the requested program\u{0}Completed the requested program run",
        "Run the requested program\u{0}The requested program run failed",
        "Run a workspace command\u{0}Running a workspace command",
        "Run a workspace command\u{0}Completed a workspace command",
        "Run a workspace command\u{0}A workspace command failed",
    ]
    static let approvalActions: Set<String> = [
        "Run a workspace command",
        "Compile the requested C11 program",
        "Compile the requested C program",
        "Compile and run the requested tests",
        "Run the requested tests",
        "Run the requested program",
        "Inspect the workspace",
        "Make workspace file changes",
        "Expand provider permissions",
        "Perform a provider action",
    ]
    static let approvalReasons: Set<String> = [
        "Codex requested approval to continue",
        "Claude Code requested approval to continue",
        "Compile the requested workspace files before continuing",
        "Verify the requested workspace changes before continuing",
        "Verify the requested program before continuing",
        "Check the requested workspace result before continuing",
        "Apply the requested workspace file changes",
        "Review the requested permission expansion",
    ]

    static func id(_ value: JSONValue?, maximum: Int = 512) -> String? {
        guard let text = value?.stringValue, !text.isEmpty, text.utf8.count <= maximum,
              text.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 58, 95].contains($0) }) else { return nil }
        return text
    }
    static func positiveInteger(_ value: JSONValue?) -> Int? {
        guard case .number(let number) = value, number.isFinite,
              number >= 1, number <= 9_007_199_254_740_991, number.rounded() == number else { return nil }
        return Int(number)
    }
    static func allowed(_ value: JSONValue?, in values: Set<String>) -> String? {
        guard let text = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), values.contains(text) else { return nil }
        return text
    }
    static func files(_ value: JSONValue?) -> [String] {
        guard case .array(let array) = value else { return [] }
        var seen = Set<String>()
        return Array(array.prefix(256).compactMap { value -> String? in
            guard let path = value.stringValue, path.utf8.count <= 8192,
                  let name = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last else { return nil }
            let bounded = String(name.prefix(128))
            guard !bounded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), seen.insert(bounded).inserted else { return nil }
            return bounded
        }.prefix(8))
    }
    static func reference(_ fields: [String: JSONValue]) -> WorkRoomReference? {
        guard let invocationID = id(fields["invocationId"]), let parentID = id(fields["parentToolCallId"]),
              let provider = fields["provider"]?.stringValue.flatMap(WorkRoomProvider.init(rawValue:)) else { return nil }
        return WorkRoomReference(invocationID: invocationID, parentToolCallID: parentID, provider: provider)
    }
    static func invocation(_ fields: [String: JSONValue]) -> WorkRoomInvocation? {
        if let revision = fields["stateRevision"], positiveInteger(revision) == nil { return nil }
        guard let ref = reference(fields), let status = fields["status"]?.stringValue.flatMap(WorkRoomStatus.init(rawValue:)) else { return nil }
        return WorkRoomInvocation(id: ref.invocationID, provider: ref.provider, parentToolCallID: ref.parentToolCallID,
                                  workroomID: id(fields["workroomId"]), continuationOf: id(fields["continuationOf"]),
                                  taskTitle: allowed(fields["taskTitle"], in: taskTitles),
                                  currentSummary: status.isTerminal ? nil : allowed(fields["currentSummary"], in: summaries),
                                  resultSummary: allowed(fields["resultSummary"], in: summaries),
                                  errorSummary: allowed(fields["errorSummary"], in: summaries), status: status,
                                  stateRevision: positiveInteger(fields["stateRevision"]))
    }
    static func activity(_ fields: [String: JSONValue], snapshot: Bool = false) -> WorkRoomActivity? {
        guard let id = id(fields[snapshot ? "id" : "activityId"]), let sequence = positiveInteger(fields["sequence"]),
              let kind = fields["kind"]?.stringValue.flatMap(WorkRoomActivity.Kind.init(rawValue:)),
              let rawStatus = fields["status"]?.stringValue,
              let title = fields["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              let summary = fields["summary"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              activityCopy.contains(title + "\u{0}" + summary) else { return nil }
        let normalized = snapshot ? ["done": "completed", "error": "failed"][rawStatus] ?? rawStatus : rawStatus
        guard let status = WorkRoomActivity.Status(rawValue: normalized) else { return nil }
        return WorkRoomActivity(id: id, sequence: sequence, kind: kind, status: status, title: title, summary: summary, files: files(fields["files"]))
    }
    static func message(_ fields: [String: JSONValue], snapshot: Bool = false) -> WorkRoomMessage? {
        guard let id = id(fields[snapshot ? "id" : "messageId"]), let role = fields["role"]?.stringValue.flatMap(WorkRoomMessage.Role.init(rawValue:)),
              let text = fields["text"]?.stringValue, text.utf16.count <= 16000 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return WorkRoomMessage(id: id, role: role, text: trimmed)
    }
    static func artifact(_ fields: [String: JSONValue], snapshot: Bool = false) -> WorkRoomArtifact? {
        guard let id = id(fields[snapshot ? "id" : "artifactId"], maximum: 128), fields["kind"] == .string("screenshot"),
              let revision = positiveInteger(fields["stateRevision"]), let url = fields["thumbnailDataUrl"]?.stringValue, url.utf8.count <= 262144,
              let alt = fields["alt"]?.stringValue, ["Latest provider workspace view", "Latest provider browser view"].contains(alt),
              url.range(of: #"^data:image/(png|jpeg);base64,[A-Za-z0-9+/]+={0,2}$"#, options: .regularExpression) != nil,
              let comma = url.firstIndex(of: ","), let data = Data(base64Encoded: String(url[url.index(after: comma)...])), !data.isEmpty else { return nil }
        return WorkRoomArtifact(id: id, stateRevision: revision, thumbnailDataURL: url, alt: alt)
    }
    static func approval(_ fields: [String: JSONValue]) -> WorkRoomApproval? {
        guard let id = id(fields["id"]), let value = fields["providerApproval"]?.objectValue,
              let scope = value["scopeClassification"]?.stringValue.flatMap(WorkRoomApproval.Scope.init(rawValue:)),
              let action = allowed(value["action"], in: approvalActions), let reason = allowed(value["reason"], in: approvalReasons),
              case .bool = value["allowOnce"], case .bool = value["allowSession"] else { return nil }
        let description: String = switch scope {
        case .workroom: "This Work Room only"
        case .elevated: "Outside this Work Room"
        case .unknown: "Boundary could not be verified"
        }
        guard value["scope"] == .string(description) else { return nil }
        return WorkRoomApproval(id: id, action: action, scope: scope, scopeDescription: description, reason: reason, files: files(value["files"]),
                                allowOnce: scope == .workroom && value["allowOnce"] == .bool(true),
                                allowSession: scope == .workroom && value["allowSession"] == .bool(true))
    }
    static func control(_ fields: [String: JSONValue]) -> WorkRoomControlState? {
        guard let owner = fields["owner"]?.stringValue.flatMap(WorkRoomControlState.Owner.init(rawValue:)),
              let phase = fields["phase"]?.stringValue.flatMap(WorkRoomControlState.Phase.init(rawValue:)),
              let revision = positiveInteger(fields["stateRevision"]) else { return nil }
        return WorkRoomControlState(owner: owner, phase: phase, revision: revision)
    }
}
