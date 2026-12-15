import Foundation
import Testing
@testable import SharedCore

private func roomFrame(_ type: String, _ extra: [String: JSONValue] = [:]) throws -> AgentFrame {
    var fields: [String: JSONValue] = ["type": .string(type), "provider": .string("codex"),
                                       "invocationId": .string("run-1"), "parentToolCallId": .string("tool-1")]
    fields.merge(extra) { _, new in new }
    return try AgentFrame(fields: fields)
}
private func run(_ revision: Double = 1, status: String = "running", _ extra: [String: JSONValue] = [:]) throws -> AgentFrame {
    try roomFrame("provider_invocation", ["status": .string(status), "stateRevision": .number(revision),
                                           "taskTitle": .string("Implement and verify the requested change"),
                                           "currentSummary": .string("Working in the selected workspace")].merging(extra) { _, new in new })
}
private func activity(_ sequence: Double = 1, status: String = "running", _ extra: [String: JSONValue] = [:]) throws -> AgentFrame {
    try roomFrame("provider_activity", ["activityId": .string("action-1"), "sequence": .number(sequence),
                                         "kind": .string("search"), "status": .string(status),
                                         "title": .string("Search for context"),
                                         "summary": .string(status == "completed" ? "Context search completed" : "Searching for relevant context")].merging(extra) { _, new in new })
}
private func message(_ id: String = "message-1", text: String = "I will check the test results.") throws -> AgentFrame {
    try roomFrame("provider_message", ["messageId": .string(id), "role": .string("assistant"), "text": .string(text)])
}
private func artifact(_ revision: Double = 1, url: String = "data:image/png;base64,AQID") throws -> AgentFrame {
    try roomFrame("provider_artifact", ["artifactId": .string("preview-1"), "kind": .string("screenshot"),
                                         "stateRevision": .number(revision), "thumbnailDataUrl": .string(url),
                                         "alt": .string("Latest provider workspace view")])
}

@Test func workRoomGroupsNativeEventsAndKeepsConversationSeparate() throws {
    var index = WorkRoomIndex()
    try index.apply(run())
    try index.apply(activity())
    try index.apply(message())
    #expect(index.invocations.count == 1)
    let room = try #require(index.invocation(id: "run-1"))
    #expect(room.provider == .codex)
    #expect(room.provider.displayName == "Codex")
    #expect(room.parentToolCallID == "tool-1")
    #expect(room.activities.first?.status == .running)
    #expect(room.messages.first?.role == .assistant)
    #expect(index.rooms.count == 1)
    // Ordinary chat and generic outer tools do not become coding tasks.
    try index.apply(roomFrame("tool_call", ["name": .string("search")]))
    #expect(WorkRoomEvent(frame: try roomFrame("assistant", ["content": .string("Hello")])) == nil)
    #expect(index.invocations.count == 1)
}

@Test func workRoomLifecycleCannotRegressOnReconnectReplay() throws {
    var index = WorkRoomIndex()
    try index.apply(run())
    try index.apply(run(3, status: "completed", ["resultSummary": .string("The provider completed its run")]))
    try index.apply(run(2))
    try index.apply(run(3))
    var legacy = try run().fields; legacy["stateRevision"] = nil
    try index.apply(AgentFrame(fields: legacy))
    let item = try #require(index.invocations.first)
    #expect(item.status == .completed)
    #expect(item.stateRevision == 3)
    #expect(item.currentSummary == nil)
    #expect(item.resultSummary == "The provider completed its run")
    // Outer completion must not fabricate a provider's terminal state.
    var running = WorkRoomIndex(); try running.apply(run())
    try running.apply(roomFrame("OUTPUT"))
    #expect(running.invocations.first?.status == .running)
}

@Test func workRoomRejectsCrossRunAndCrossProviderChildren() throws {
    var index = WorkRoomIndex()
    try index.apply(activity()) // No invocation yet: do not guess its owner.
    #expect(index.invocations.isEmpty)
    try index.apply(run())
    try index.apply(activity(1, ["parentToolCallId": .string("wrong")]))
    try index.apply(activity(1, ["provider": .string("claude_code")]))
    try index.apply(activity(1, ["invocationId": .string("other")]))
    #expect(index.invocations[0].activities.isEmpty)
    try index.apply(run(2, ["parentToolCallId": .string("wrong")]))
    #expect(index.invocations[0].stateRevision == 1)
}

@Test func workRoomActivitiesAreOrderedDeduplicatedAndBoundedForDisplay() throws {
    var index = WorkRoomIndex(); try index.apply(run())
    try index.apply(activity(2, status: "completed"))
    try index.apply(activity())
    try index.apply(activity(2, status: "running"))
    try index.apply(activity(1, ["activityId": .string("action-2"), "files": .array([.string("/private/project/a.swift"), .string("C:\\secret\\a.swift"), .string("/x/b.swift")])]))
    #expect(index.invocations[0].activities.count == 2)
    #expect(index.invocations[0].activities[0].id == "action-2")
    #expect(index.invocations[0].activities[0].files == ["a.swift", "b.swift"])
    #expect(index.invocations[0].activities[1].status == .completed)
}

@Test func workRoomDoesNotExposeUnapprovedExecutionCopyOrRawOutput() throws {
    var index = WorkRoomIndex()
    try index.apply(run(1, ["taskTitle": .string("secret command"), "taskSummary": .string("raw prompt"), "result": .string("raw output")]))
    try index.apply(activity(1, ["title": .string("rm -rf secret"), "summary": .string("raw terminal output")]))
    #expect(index.invocations[0].taskTitle == nil)
    #expect(index.invocations[0].activities.isEmpty)
}

@Test func workRoomMessagesHaveStableIdentityAndCannotChangeAuthorOnReplay() throws {
    var index = WorkRoomIndex(); try index.apply(run())
    try index.apply(message())
    try index.apply(message())
    var impostor = try message(text: "Changed").fields; impostor["role"] = .string("user")
    try index.apply(AgentFrame(fields: impostor))
    try index.apply(message("empty", text: "  "))
    try index.apply(message("huge", text: String(repeating: "x", count: 16001)))
    #expect(index.invocations[0].messages.count == 1)
    #expect(index.invocations[0].messages[0].role == .assistant)
}

@Test func workRoomPreviewIsBoundedAndMatchesExactLifecycleRevision() throws {
    var index = WorkRoomIndex(); try index.apply(run())
    try index.apply(artifact())
    #expect(index.invocations[0].artifact?.id == "preview-1")
    try index.apply(run(2))
    #expect(index.invocations[0].artifact == nil)
    try index.apply(artifact())
    #expect(index.invocations[0].artifact == nil)
    try index.apply(artifact(2, url: "https://example.com/secret.png"))
    try index.apply(artifact(2, url: "data:image/svg+xml;base64,AQID"))
    try index.apply(artifact(2, url: "data:image/png;base64,???"))
    try index.apply(artifact(2, url: "data:image/png;base64," + String(repeating: "A", count: 262144)))
    #expect(index.invocations[0].artifact == nil)
    try index.apply(artifact(2, url: "data:image/jpeg;base64,AQID"))
    #expect(index.invocations[0].artifact?.stateRevision == 2)
}

@Test func workRoomContinuationsStayGroupedAndProvidersStaySeparate() throws {
    var index = WorkRoomIndex()
    try index.apply(run(1, ["workroomId": .string("room-1")]))
    try index.apply(run(1, ["invocationId": .string("run-2"), "parentToolCallId": .string("tool-2"), "continuationOf": .string("run-1")]))
    try index.apply(run(1, ["provider": .string("claude_code"), "invocationId": .string("claude-1"), "workroomId": .string("room-1")]))
    #expect(index.rooms.count == 2)
    #expect(index.rooms[0].invocations.map(\.id) == ["run-1", "run-2"])
    #expect(index.rooms[1].provider == .claudeCode)
}

@Test func workRoomRestoresValidatedNestedSnapshotAndIgnoresOlderSnapshot() throws {
    var snapshot = try run().fields
    snapshot["id"] = snapshot.removeValue(forKey: "invocationId")
    var storedActivity = try activity(2, status: "completed").fields
    storedActivity["id"] = storedActivity.removeValue(forKey: "activityId"); storedActivity["status"] = .string("done")
    var storedMessage = try message().fields; storedMessage["id"] = storedMessage.removeValue(forKey: "messageId")
    var storedArtifact = try artifact().fields; storedArtifact["id"] = storedArtifact.removeValue(forKey: "artifactId")
    snapshot["activities"] = .array([.object(storedActivity)])
    snapshot["messages"] = .array([.object(storedMessage)])
    snapshot["artifact"] = .object(storedArtifact)
    var index = WorkRoomIndex()
    try index.apply(AgentFrame(fields: ["type": .string("CONNECTED"), "chat_items": .array([.object(snapshot)])]))
    #expect(index.isConnected)
    #expect(index.invocations[0].activities.first?.status == .completed)
    #expect(index.invocations[0].messages.count == 1)
    #expect(index.invocations[0].artifact != nil)
    try index.apply(run(3, status: "completed"))
    try index.apply(AgentFrame(fields: ["type": .string("OUTPUT"), "chat_items": .array([.object(snapshot)])]))
    #expect(index.invocations[0].stateRevision == 3)
    #expect(index.invocations[0].status == .completed)
    #expect(index.invocations[0].artifact == nil)
    index.markDisconnected()
    #expect(!index.isConnected)
    #expect(index.invocations[0].status == .completed)
}

@Test func workRoomNativeApprovalIsReadOnlyCorrelatedAndClearedOnNewRevision() throws {
    let presentation: JSONValue = .object(["action": .string("Run a workspace command"), "reason": .string("Codex requested approval to continue"),
                                          "scopeClassification": .string("workroom"), "scope": .string("This Work Room only"),
                                          "allowOnce": .bool(true), "allowSession": .bool(false)])
    var index = WorkRoomIndex(); try index.apply(run(1, status: "awaiting_approval"))
    try index.apply(roomFrame("approval_needed", ["id": .string("request-1"), "providerApproval": presentation]))
    #expect(index.invocations[0].approvalToReview?.id == "request-1")
    #expect(index.invocations[0].approvalToReview?.scope == .workroom)
    try index.apply(run(2))
    #expect(index.invocations[0].approvalToReview == nil)
    #expect(index.invocations[0].approval == nil)
    // A generic agent approval has no provider presentation and is not a room event.
    #expect(WorkRoomEvent(frame: try roomFrame("approval_needed", ["id": .string("generic")])) == nil)
}

@Test func workRoomControlRevisionAndMalformedEventsAreHandledConservatively() throws {
    var index = WorkRoomIndex(); try index.apply(run())
    try index.apply(roomFrame("provider_session", ["owner": .string("browser"), "phase": .string("remote_controlling"), "stateRevision": .number(2)]))
    try index.apply(roomFrame("provider_session", ["owner": .string("terminal"), "phase": .string("local_observing"), "stateRevision": .number(1)]))
    #expect(index.invocations[0].control?.owner == .browser)
    for revision in [0.0, -1, 1.5, Double.infinity, 9_007_199_254_740_992] {
        #expect(WorkRoomEvent(frame: try activity(revision)) == nil)
    }
    #expect(WorkRoomEvent(frame: try run(1, ["provider": .string("unknown")])) == nil)
    #expect(WorkRoomEvent(frame: try run(1, ["invocationId": .string("invalid/id")])) == nil)
}

@Test func terminalRoomsDoNotReviveRunningActivityFromLateEvents() throws {
    var index = WorkRoomIndex(); try index.apply(run(2, status: "completed"))
    try index.apply(activity())
    #expect(index.invocations[0].activities.isEmpty)
    try index.apply(activity(2, status: "completed"))
    #expect(index.invocations[0].activities.first?.status == .completed)
    #expect(WorkRoomEvent(frame: try run(0)) == nil)
    #expect(WorkRoomEvent(frame: try run(1.5)) == nil)
}
