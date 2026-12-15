import Foundation

/// Only the public, correlated OIP provider events used by Work Room.
public enum WorkRoomEvent: Sendable, Equatable {
    case invocation(WorkRoomInvocation)
    case activity(WorkRoomReference, WorkRoomActivity)
    case message(WorkRoomReference, WorkRoomMessage)
    case artifact(WorkRoomReference, WorkRoomArtifact)
    case approval(WorkRoomReference, WorkRoomApproval)
    case control(WorkRoomReference, WorkRoomControlState)

    public init?(frame: AgentFrame) {
        let fields = frame.fields
        if frame.type == "provider_invocation" {
            guard let invocation = WorkRoomReader.invocation(fields) else { return nil }
            self = .invocation(invocation)
            return
        }
        guard let reference = WorkRoomReader.reference(fields) else { return nil }
        switch frame.type {
        case "provider_activity":
            guard let activity = WorkRoomReader.activity(fields) else { return nil }
            self = .activity(reference, activity)
        case "provider_message":
            guard let message = WorkRoomReader.message(fields) else { return nil }
            self = .message(reference, message)
        case "provider_artifact":
            guard let artifact = WorkRoomReader.artifact(fields) else { return nil }
            self = .artifact(reference, artifact)
        case "approval_needed":
            guard let approval = WorkRoomReader.approval(fields) else { return nil }
            self = .approval(reference, approval)
        case "provider_session":
            guard let control = WorkRoomReader.control(fields) else { return nil }
            self = .control(reference, control)
        default: return nil
        }
    }
}
