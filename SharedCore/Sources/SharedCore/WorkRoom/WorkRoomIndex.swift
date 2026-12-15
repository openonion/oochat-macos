import Foundation

/// In-memory, read-only Work Room projection for one AgentSession.
/// Unknown/mismatched children are ignored until their invocation is known.
/// Snapshots are bounded to 128 runs and 256 activities/messages per run.
public struct WorkRoomIndex: Sendable, Equatable {
    public private(set) var invocations: [WorkRoomInvocation] = []
    /// Connectivity only; it does not prove a provider is still running.
    public private(set) var isConnected = false
    public init() {}

    public func invocation(id: String) -> WorkRoomInvocation? { invocations.first { $0.id == id } }

    public var rooms: [WorkRoom] {
        var order: [String] = []
        var groups: [String: [WorkRoomInvocation]] = [:]
        for invocation in invocations {
            let ancestor = invocation.continuationOf.flatMap { id in self.invocation(id: id) }
            let group = invocation.workroomID ?? (ancestor?.provider == invocation.provider ? ancestor?.workroomID : nil) ?? invocation.continuationOf ?? invocation.id
            let id = invocation.provider.rawValue + ":" + group
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(invocation)
        }
        return order.compactMap { id in
            guard let runs = groups[id], let provider = runs.first?.provider else { return nil }
            return WorkRoom(id: id, provider: provider, invocations: runs)
        }
    }

    public mutating func markDisconnected() { isConnected = false }

    /// Apply a live event, or merge validated provider items from a Host snapshot.
    /// Generic tool events and outer OUTPUT never fabricate provider outcomes.
    public mutating func apply(_ frame: AgentFrame) {
        if frame.type == "CONNECTED" { isConnected = true }
        if let event = WorkRoomEvent(frame: frame) { apply(event) }
        if ["CONNECTED", "OUTPUT"].contains(frame.type), case .array(let items) = frame.fields["chat_items"] {
            for item in items.prefix(2048) {
                guard let fields = item.objectValue, fields["type"] == .string("provider_invocation") else { continue }
                mergeSnapshot(fields)
            }
        }
    }

    public mutating func apply(_ event: WorkRoomEvent) {
        if case .invocation(let value) = event { mergeInvocation(value); return }
        let reference: WorkRoomReference
        switch event {
        case .invocation: return
        case .activity(let ref, _), .message(let ref, _), .artifact(let ref, _), .approval(let ref, _), .control(let ref, _): reference = ref
        }
        guard let index = invocations.firstIndex(where: { $0.id == reference.invocationID }),
              invocations[index].provider == reference.provider,
              invocations[index].parentToolCallID == reference.parentToolCallID else { return }
        switch event {
        case .activity(_, let activity):
            mergeActivity(activity, at: index)
        case .message(_, let message):
            mergeMessage(message, at: index)
        case .artifact(_, let artifact):
            if artifact.stateRevision == invocations[index].stateRevision { invocations[index].artifact = artifact }
        case .approval(_, let approval):
            if !invocations[index].status.isTerminal { invocations[index].approval = approval }
        case .control(_, let control):
            if control.revision > (invocations[index].control?.revision ?? 0) { invocations[index].control = control }
        case .invocation: break
        }
    }

    @discardableResult
    private mutating func mergeInvocation(_ value: WorkRoomInvocation) -> Int? {
        guard let index = invocations.firstIndex(where: { $0.id == value.id }) else {
            guard invocations.count < 128 else { return nil }
            invocations.append(value)
            return invocations.count - 1
        }
        let old = invocations[index]
        guard old.provider == value.provider, old.parentToolCallID == value.parentToolCallID else { return nil }
        if let revision = old.stateRevision {
            guard let next = value.stateRevision, next > revision else { return nil }
        } else if old.status.isTerminal && !value.status.isTerminal && value.stateRevision == nil { return nil }
        if let room = old.workroomID, let next = value.workroomID, room != next { return nil }
        if let root = old.continuationOf, let next = value.continuationOf, root != next { return nil }
        var updated = value
        updated.workroomID = value.workroomID ?? old.workroomID
        updated.continuationOf = value.continuationOf ?? old.continuationOf
        updated.taskTitle = value.taskTitle ?? old.taskTitle
        updated.activities = old.activities
        updated.messages = old.messages
        updated.control = old.control
        // A new lifecycle revision invalidates its old preview and decision.
        updated.artifact = nil
        updated.approval = nil
        invocations[index] = updated
        return index
    }

    private mutating func mergeActivity(_ activity: WorkRoomActivity, at index: Int) {
        if invocations[index].status.isTerminal && activity.status == .running { return }
        if let existing = invocations[index].activities.firstIndex(where: { $0.id == activity.id }) {
            guard activity.sequence > invocations[index].activities[existing].sequence else { return }
            invocations[index].activities[existing] = activity
        } else {
            guard invocations[index].activities.count < 256 else { return }
            invocations[index].activities.append(activity)
        }
        invocations[index].activities.sort { $0.sequence == $1.sequence ? $0.id < $1.id : $0.sequence < $1.sequence }
    }

    private mutating func mergeMessage(_ message: WorkRoomMessage, at index: Int) {
        // Provider messages are complete attributed messages, not token deltas.
        // A replay cannot duplicate a message or change its author.
        guard !invocations[index].messages.contains(where: { $0.id == message.id }),
              invocations[index].messages.count < 256 else { return }
        invocations[index].messages.append(message)
    }

    private mutating func mergeSnapshot(_ fields: [String: JSONValue]) {
        var liveFields = fields
        liveFields["invocationId"] = fields["id"]
        guard let value = WorkRoomReader.invocation(liveFields) else { return }
        let index: Int
        if let existing = invocations.firstIndex(where: { $0.id == value.id }),
           let revision = value.stateRevision, revision == invocations[existing].stateRevision {
            guard value.provider == invocations[existing].provider,
                  value.parentToolCallID == invocations[existing].parentToolCallID,
                  value.status == invocations[existing].status else { return }
            index = existing
        } else {
            guard let merged = mergeInvocation(value) else { return }
            index = merged
        }
        if case .array(let activities) = fields["activities"] {
            for raw in activities.prefix(256) {
                guard let json = raw.objectValue, let activity = WorkRoomReader.activity(json, snapshot: true) else { continue }
                mergeActivity(activity, at: index)
            }
        }
        if case .array(let messages) = fields["messages"] {
            for raw in messages.prefix(256) {
                guard let json = raw.objectValue, let message = WorkRoomReader.message(json, snapshot: true) else { continue }
                mergeMessage(message, at: index)
            }
        }
        if let json = fields["artifact"]?.objectValue, let artifact = WorkRoomReader.artifact(json, snapshot: true),
           artifact.stateRevision == invocations[index].stateRevision { invocations[index].artifact = artifact }
        let controlFields: [String: JSONValue] = ["owner": fields["controlOwner"] ?? .null, "phase": fields["controlPhase"] ?? .null,
                                                  "stateRevision": fields["controlRevision"] ?? .null]
        if let control = WorkRoomReader.control(controlFields), control.revision > (invocations[index].control?.revision ?? 0) {
            invocations[index].control = control
        }
    }
}
