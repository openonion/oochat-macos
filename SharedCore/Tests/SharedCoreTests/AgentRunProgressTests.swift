import Testing
@testable import SharedCore

private func event(_ type: String, _ fields: [String: JSONValue] = [:]) throws -> AgentFrame {
    try AgentFrame(fields: fields.merging(["type": .string(type)]) { _, value in value })
}

@Test func statusArrivesBeforeOutputAndReplayIsIgnored() throws {
    var progress = AgentRunProgress(); progress.begin()
    try progress.consume(event("llm_call", ["id": .string("call-1")]))
    #expect(progress.phase == "Model is responding…")
    try progress.consume(event("llm_result", ["id": .string("call-1"), "status": .string("success")]))
    try progress.consume(event("llm_call", ["id": .string("call-1")]))
    #expect(progress.phase == "Model response received")
    #expect(progress.isActive)
    try progress.consume(event("OUTPUT"))
    #expect(!progress.isActive)
}

@Test func parallelToolResultsMatchIDsAndExposeErrors() throws {
    var progress = AgentRunProgress(); progress.begin()
    for id in ["a", "b"] {
        try progress.consume(event("tool_call", ["tool_id": .string(id), "name": .string("read_file"), "args": .object(["path": .string(id)])]))
    }
    try progress.consume(event("tool_result", ["tool_id": .string("b"), "name": .string("read_file"), "status": .string("failed"), "result": .string("Missing file")]))
    #expect(progress.actions.count == 2)
    #expect(progress.actions[0].status == .running)
    #expect(progress.actions[1].status == .failed)
    #expect(progress.actions[1].result == "Missing file")
    progress.finish()
    #expect(progress.actions[0].status == .interrupted)
    #expect(progress.actions[1].status == .failed)
}

@Test func oldTraceStatusesAndProviderUpdatesAreSupported() throws {
    var progress = AgentRunProgress(); progress.begin()
    try progress.consume(event("llm_call"))
    #expect(progress.phase == "Model is responding…")
    try progress.consume(event("tool_call", ["tool_id": .string("a"), "name": .string("search")]))
    try progress.consume(event("tool_result", ["tool_id": .string("a"), "status": .string("success"), "result": .string("Found")]))
    #expect(progress.actions[0].status == .completed)
    try progress.consume(event("provider_activity", ["activityId": .string("p"), "sequence": .number(2), "status": .string("completed"), "title": .string("Search completed")]))
    try progress.consume(event("provider_activity", ["activityId": .string("p"), "sequence": .number(1), "status": .string("in_progress")]))
    #expect(progress.actions.last?.status == .completed)
    progress.begin()
    #expect(progress.actions.isEmpty)
}

@Test func textFramesDoNotChangeActivityAndLateEventsAreIgnored() throws {
    var progress = AgentRunProgress(); progress.begin()
    try progress.consume(event("chunk", ["text": .string("Partial")]))
    #expect(progress.phase == "Waiting for agent…")
    progress.finish(interrupted: true)
    try progress.consume(event("llm_call"))
    #expect(progress.phase == "Response interrupted")
}
