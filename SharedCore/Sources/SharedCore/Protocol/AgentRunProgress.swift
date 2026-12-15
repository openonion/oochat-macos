import Foundation

/// Live, public execution events for one turn. This is not model-private reasoning.
public struct AgentRunProgress: Sendable, Equatable {
    public struct Action: Identifiable, Sendable, Equatable {
        public enum Status: String, Sendable { case running, completed, failed, interrupted }
        public let id: String
        public var title: String
        public var status: Status
        public var arguments: String
        public var result: String
    }
    public private(set) var phase = "Waiting for agent…"
    public private(set) var actions: [Action] = []
    public private(set) var isActive = false
    private var seen = Set<String>()
    private var providerSequences: [String: Double] = [:]

    public init() {}
    public mutating func begin() { self = Self(); isActive = true }

    public mutating func consume(_ frame: AgentFrame) {
        guard isActive else { return }
        let f = frame.fields
        // One event id is replayed unchanged after reconnect. Different trace
        // types legitimately share an id (e.g. llm_call / llm_result).
        if let id = f["id"]?.stringValue, !seen.insert("\(frame.type):\(id)").inserted { return }
        switch frame.type {
        case "thinking", "llm_call": phase = "Model is responding…"
        case "llm_result":
            phase = ["error", "failed", "interrupted", "truncated"].contains(f["status"]?.stringValue ?? "")
                ? "Model call interrupted" : "Model response received"
        case "approval_needed": phase = "Waiting for your approval"
        case "ask_user": phase = "Waiting for your input"
        case "tool_call", "tool_result":
            let name = f["name"]?.stringValue ?? f["tool"]?.stringValue ?? "Tool"
            let callID = f["tool_id"]?.stringValue ?? f["tool_call_id"]?.stringValue ?? f["call_id"]?.stringValue
            let matching = callID.flatMap { id in actions.firstIndex { $0.id == "tool:\(id)" } }
            let status = f["status"]?.stringValue ?? ""
            let failed = ["failed", "error", "not_found", "interrupted"].contains(status)
            let finished = frame.type == "tool_result"
            let args = Self.display(f["args"] ?? f["arguments"])
            let result = Self.display(f["result"] ?? f["error"])
            let action = Action(id: callID.map { "tool:\($0)" } ?? "event:\(f["id"]?.stringValue ?? UUID().uuidString)",
                                title: name, status: finished ? (failed ? .failed : .completed) : .running,
                                arguments: args, result: result)
            if let index = matching {
                // A replayed start must not turn a finished tool back to running.
                if actions[index].status == .running || finished {
                    actions[index].status = action.status
                    if !args.isEmpty { actions[index].arguments = args }
                    if !result.isEmpty { actions[index].result = result }
                }
            } else { actions.append(action) }
            phase = finished ? (failed ? "Tool failed: \(name)" : "Tool completed: \(name)") : "Running \(name)…"
        case "provider_activity":
            guard let id = f["activityId"]?.stringValue else { return }
            if case .number(let sequence) = f["sequence"] {
                guard sequence > (providerSequences[id] ?? -1) else { return }
                providerSequences[id] = sequence
            }
            let status = f["status"]?.stringValue ?? "in_progress"
            let action = Action(id: "provider:\(id)", title: f["title"]?.stringValue ?? "Provider activity",
                                status: status == "completed" ? .completed : status == "failed" ? .failed : .running,
                                arguments: "", result: Self.display(f["summary"]))
            if let index = actions.firstIndex(where: { $0.id == action.id }) { actions[index] = action }
            else { actions.append(action) }
            phase = action.title
        case "OUTPUT": finish()
        case "ERROR": finish(interrupted: true)
        default: break
        }
    }

    public mutating func finish(interrupted: Bool = false) {
        isActive = false
        phase = interrupted ? "Response interrupted" : "Response completed"
        // OUTPUT does not prove that a tool without a result succeeded.
        for index in actions.indices where actions[index].status == .running { actions[index].status = .interrupted }
    }

    private static func display(_ value: JSONValue?) -> String {
        guard let value, value != .null else { return "" }
        let string: String
        if let text = value.stringValue { string = text }
        else {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            string = (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? ""
        }
        return string.count > 4000 ? String(string.prefix(4000)) + "\n… (truncated)" : string
    }
}
