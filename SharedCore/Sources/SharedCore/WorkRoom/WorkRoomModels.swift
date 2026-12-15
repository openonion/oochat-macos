import Foundation

public enum WorkRoomProvider: String, Sendable, Equatable {
    case codex
    case claudeCode = "claude_code"
    public var displayName: String { self == .codex ? "Codex" : "Claude Code" }
}

public enum WorkRoomStatus: String, Sendable, Equatable {
    case starting, running, completed, failed, cancelled
    case awaitingApproval = "awaiting_approval"
    public var isTerminal: Bool { self == .completed || self == .failed || self == .cancelled }
}

/// A correlated native provider run. Never infer its outcome from outer OUTPUT.
public struct WorkRoomInvocation: Identifiable, Sendable, Equatable {
    public let id: String
    public let provider: WorkRoomProvider
    public let parentToolCallID: String
    public internal(set) var workroomID: String?
    public internal(set) var continuationOf: String?
    public internal(set) var taskTitle: String?
    public internal(set) var currentSummary: String?
    public internal(set) var resultSummary: String?
    public internal(set) var errorSummary: String?
    public internal(set) var status: WorkRoomStatus
    /// Missing on older Hosts. Such a snapshot is not control authority.
    public internal(set) var stateRevision: Int?
    public internal(set) var activities: [WorkRoomActivity] = []
    public internal(set) var messages: [WorkRoomMessage] = []
    public internal(set) var artifact: WorkRoomArtifact?
    public internal(set) var approval: WorkRoomApproval?
    public internal(set) var control: WorkRoomControlState?

    /// Display a decision only while the Host says the run is waiting for it.
    /// This read-only value does not grant permission to send an approval.
    public var approvalToReview: WorkRoomApproval? { status == .awaitingApproval ? approval : nil }
}

public struct WorkRoomActivity: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable { case command, inspect, search, tool; case fileChange = "file_change" }
    public enum Status: String, Sendable { case running, completed, failed }
    public let id: String
    public let sequence: Int
    public let kind: Kind
    public let status: Status
    public let title: String
    public let summary: String
    /// Base names only; no raw command or absolute path is exposed here.
    public let files: [String]
}

public struct WorkRoomMessage: Identifiable, Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public let id: String
    public let role: Role
    public let text: String
}

/// An inline PNG/JPEG preview bound to an exact provider state revision.
public struct WorkRoomArtifact: Identifiable, Sendable, Equatable {
    public let id: String
    public let stateRevision: Int
    public let thumbnailDataURL: String
    public let alt: String
}

/// Presentation of a Host-correlated native approval, not an authority token.
/// Generic outer-agent approvals do not become Work Room decisions.
public struct WorkRoomApproval: Identifiable, Sendable, Equatable {
    public enum Scope: String, Sendable { case workroom, elevated, unknown }
    public let id: String
    public let action: String
    public let scope: Scope
    public let scopeDescription: String
    public let reason: String
    public let files: [String]
    public let allowOnce: Bool
    public let allowSession: Bool
}

public struct WorkRoomControlState: Sendable, Equatable {
    public enum Owner: String, Sendable { case terminal, browser }
    public enum Phase: String, Sendable {
        case localStarting = "local_starting", localObserving = "local_observing"
        case handoverToRemote = "handover_to_remote", remoteControlling = "remote_controlling"
        case handoverToLocal = "handover_to_local", completed, failed
    }
    public let owner: Owner
    public let phase: Phase
    public let revision: Int
}

/// Continuations can create new invocation IDs while staying in the same room.
public struct WorkRoom: Identifiable, Sendable, Equatable {
    public let id: String
    public let provider: WorkRoomProvider
    public let invocations: [WorkRoomInvocation]
}

public struct WorkRoomReference: Sendable, Equatable {
    public let invocationID: String
    public let parentToolCallID: String
    public let provider: WorkRoomProvider
}

/// Host acceptance confirms delivery to this revision, not task completion.
public struct WorkRoomCommandReceipt: Sendable, Equatable {
    public let invocationID: String
    public let stateRevision: Int
}

public enum WorkRoomApprovalDecision: Sendable {
    case allowOnce, allowSession, reject
}
