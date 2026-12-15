import Foundation
import Testing
import SharedCore
@testable import OOChatMac

@MainActor
struct WorkRoomPresentationTests {
    @Test func nativeTaskSnapshotsStaySeparateFromOuterChat() async {
        let model = AgentConnectionModel()
        model.draft = "Keep this chat draft"
        model.updateWorkRooms(WorkRoomPreviewData.index())
        #expect(model.workRooms.rooms.count == 1)
        #expect(model.workRooms.rooms[0].provider == .codex)
        #expect(model.workRooms.rooms[0].invocations[0].messages.count == 2)
        #expect(model.messages.isEmpty)
        #expect(model.draft == "Keep this chat draft")
        await model.disconnectAndForget()
    }

    @Test func disconnectKeepsLastKnownRoomAndDoesNotInventCancellation() async {
        let model = AgentConnectionModel()
        model.updateWorkRooms(WorkRoomPreviewData.index())
        await model.disconnect()
        #expect(!model.workRooms.isConnected)
        #expect(model.workRooms.invocations[0].status == .running)
        #expect(model.workRooms.invocations[0].messages.count == 2)
        await model.disconnectAndForget()
    }

    @Test func nativeApprovalCannotUseGenericOuterAgentDecisionButtons() async throws {
        let model = AgentConnectionModel()
        model.updateWorkRooms(WorkRoomPreviewData.index(status: .awaitingApproval))
        model.handle(.frame(try AgentFrame(fields: ["type": .string("approval_needed"), "tool": .string("codex"),
                                                    "provider": .string("codex"), "invocationId": .string("preview-run"),
                                                    "id": .string("provider-request")])) )
        #expect(model.pendingApproval == nil)
        #expect(model.workRooms.invocations[0].approvalToReview?.action == "Run the requested tests")
        model.handle(.frame(try AgentFrame(fields: ["type": .string("approval_needed"), "tool": .string("read_file"),
                                                    "tool_call_id": .string("outer-request")])))
        #expect(model.pendingApproval?.tool == "read_file")
        await model.disconnectAndForget()
    }

    @Test func nativeActivitiesAreNotDuplicatedInOuterProgress() async throws {
        let model = AgentConnectionModel()
        model.receiveProgress(try AgentFrame(fields: ["type": .string("CONNECTED"), "status": .string("running")]))
        model.receiveProgress(try AgentFrame(fields: ["type": .string("provider_activity"), "provider": .string("codex"),
                                                      "invocationId": .string("preview-run"), "activityId": .string("native"),
                                                      "title": .string("Run the requested tests"), "sequence": .number(1)]))
        #expect(model.progress.actions.isEmpty)
        await model.disconnectAndForget()
    }
    @Test func disconnectedControlsKeepTaskDraftSeparateFromChat() async throws {
        let model = AgentConnectionModel()
        model.updateWorkRooms(WorkRoomPreviewData.index())
        let run = try #require(model.workRooms.invocations.first)
        model.draft = "Outer chat"
        model.workRoomDrafts[run.id] = "Task instruction"
        #expect(!model.canControlWorkRoom(run))
        await model.sendWorkRoomMessage(run)
        await model.stopWorkRoom(run)
        #expect(model.workRoomDrafts[run.id] == "Task instruction")
        #expect(model.draft == "Outer chat")
        #expect(model.workRoomPending.isEmpty)
        #expect(model.workRooms.invocations.first?.status == .running)
        await model.disconnectAndForget()
    }

    @Test func controlsRequireConnectedVersionedTask() async throws {
        let model = AgentConnectionModel()
        let snapshot = WorkRoomPreviewData.index()
        let run = try #require(snapshot.invocations.first)
        model.updateWorkRooms(snapshot)
        model.handle(.stateChanged(.working))
        #expect(model.canControlWorkRoom(run))
        var oldHost = WorkRoomIndex()
        oldHost.apply(try AgentFrame(fields: ["type": .string("CONNECTED")]))
        oldHost.apply(try AgentFrame(fields: ["type": .string("provider_invocation"),
            "invocationId": .string("legacy"), "parentToolCallId": .string("tool"),
            "provider": .string("codex"), "status": .string("running")]))
        let legacy = try #require(oldHost.invocations.first)
        model.updateWorkRooms(oldHost)
        #expect(!model.canControlWorkRoom(legacy))
        await model.disconnectAndForget()
    }

    @Test func correlatedApprovalErrorAppearsInsideWorkRoom() async throws {
        let model = AgentConnectionModel()
        model.updateWorkRooms(WorkRoomPreviewData.index(status: .awaitingApproval))
        let run = try #require(model.workRooms.invocations.first)
        let approval = try #require(run.approvalToReview)
        model.handle(.frame(try AgentFrame(fields: ["type": .string("ERROR"),
            "request_id": .string(approval.id), "code": .string("STALE_ANSWER"),
            "message": .string("That request is no longer waiting.")])))
        #expect(model.workRoomErrors[run.id] == "That request is no longer waiting.")
        #expect(model.workRooms.invocations.first?.status == .awaitingApproval)
        await model.disconnectAndForget()
    }

}
