import Foundation
import Testing
import SharedCore
@testable import OOChatMac

@MainActor
struct LiveProgressTests {
    @Test func activityUpdatesWithoutAddingPartialChatMessages() async throws {
        let model = AgentConnectionModel()
        model.receiveProgress(try AgentFrame(fields: ["type": .string("CONNECTED"), "status": .string("running")]))
        model.receiveProgress(try AgentFrame(fields: ["type": .string("llm_call")]))
        #expect(model.progress.phase == "Model is responding…")
        model.receiveProgress(try AgentFrame(fields: ["type": .string("tool_call"), "tool_id": .string("tool-1"), "name": .string("search")]))
        #expect(model.progress.actions.first?.title == "search")
        #expect(model.progress.actions.first?.status == .running)
        model.receiveProgress(try AgentFrame(fields: ["type": .string("chunk"), "text": .string("Partial reply")]))
        #expect(model.messages.isEmpty)
        model.receiveProgress(try AgentFrame(fields: ["type": .string("tool_result"), "tool_id": .string("tool-1"), "status": .string("completed"), "result": .string("Found")]))
        #expect(model.progress.actions.first?.status == .completed)
        await model.disconnectAndForget()
    }

    @Test func disconnectStopsUnfinishedToolIndicators() async throws {
        let model = AgentConnectionModel()
        model.receiveProgress(try AgentFrame(fields: ["type": .string("CONNECTED"), "status": .string("running")]))
        model.receiveProgress(try AgentFrame(fields: ["type": .string("tool_call"), "tool_id": .string("tool-1"), "name": .string("search")]))
        await model.disconnect()
        #expect(!model.progress.isActive)
        #expect(model.progress.actions.first?.status == .interrupted)
        await model.disconnectAndForget()
    }
}
