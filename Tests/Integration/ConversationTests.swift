import XCTest
@testable import AntigravityRemote

final class ConversationTests: XCTestCase {
    func testUserTextUsesOneRepresentationWithoutRemovingIntentionalRepetition() {
        var input = Agremote_Validation_UserInput()
        input.query = "你好"; input.userResponse = "你好"
        var item = Agremote_Validation_TextItem(); item.text = "你好"; input.items = [item]
        XCTAssertEqual(input.displayText, "你好")
        input.items = [item, item]
        XCTAssertEqual(input.displayText, "你好你好")
        input.items = []; input.query = "legacy"; input.userResponse = "answer"
        XCTAssertEqual(input.displayText, "answer")
        input.userResponse = ""; XCTAssertEqual(input.displayText, "legacy")
        input.query = ""; XCTAssertEqual(input.displayText, "")
    }
    func testTextSendMatchesOfficialWireFieldNumbers() throws {
        // TextOrScopeItem.text = 1, NOT the descriptor's scalar type value 9.
        var item = Agremote_Validation_TextItem(); item.text = "hi"
        XCTAssertEqual(try item.serializedData(), Data([0x0a, 0x02, 0x68, 0x69]))
        var request = Agremote_Validation_SendRequest(); request.cascadeID = "c"; request.items = [item]
        XCTAssertEqual(try request.serializedData(), Data([0x0a, 0x01, 0x63, 0x12, 0x04, 0x0a, 0x02, 0x68, 0x69]))
    }

    func testDiffPreservesVersionsAndBoundsLargeInputs() {
        let rows = LineDiff.rows(before: "a\nb\nc", after: "a\nx\nc")!
        XCTAssertEqual(rows.filter { $0.kind != .added }.map(\.text).joined(separator: "\n"), "a\nb\nc")
        XCTAssertEqual(rows.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n"), "a\nx\nc")
        XCTAssertEqual(rows.filter { $0.kind == .added }.map(\.text), ["x"])
        XCTAssertNil(LineDiff.rows(before: String(repeating: "a\n", count: 2000), after: String(repeating: "b\n", count: 2000)))
    }
    func testSnapshotDeltaDuplicatesTruncationAndPageRace() throws {
        var snapshot = Agremote_Validation_HistoryResponse()
        snapshot.trajectory.trajectoryID = "trajectory"; snapshot.numTotalSteps = 4
        var first = AgentStep(); first.plannerResponse.response = "initial"
        snapshot.trajectory.steps = [first]
        var state = ConversationState(); state.snapshot(snapshot)
        var update = AgentUpdate(); update.conversationID = "conversation"; update.trajectoryID = "trajectory"
        var latest = AgentStep(); latest.plannerResponse.response = "streamed"
        update.mainTrajectoryUpdate.stepsUpdate.indices = [0, 3]
        update.mainTrajectoryUpdate.stepsUpdate.steps = [latest, first]
        update.mainTrajectoryUpdate.stepsUpdate.totalLength = 4
        try state.merge(update); try state.merge(update)
        XCTAssertEqual(state.steps.count, 2)
        XCTAssertEqual(state.nextMissing, 1)
        state.insertPage([first, first, first], offset: 0)
        XCTAssertEqual(state.steps[0]?.plannerResponse.response, "streamed")
        XCTAssertEqual(state.steps.count, 4)
        update.mainTrajectoryUpdate.stepsUpdate.indices = []
        update.mainTrajectoryUpdate.stepsUpdate.steps = []
        update.mainTrajectoryUpdate.stepsUpdate.totalLength = 1
        try state.merge(update)
        XCTAssertEqual(state.steps.count, 1)
        XCTAssertNil(state.nextMissing)
    }
    func testHistoricalSliceKeepsLiveStatusAndWalksBackwards() throws {
        var state = ConversationState(); state.trajectoryID = "t"; state.total = 180; state.status = 2
        var latest = AgentStep(); latest.plannerResponse.response = "live"
        state.steps[130] = latest; state.steps[179] = latest
        XCTAssertEqual(state.previousPageRange, 129..<179)
        var page = AgentUpdate(); page.trajectoryID = "t"; page.status = 1
        page.mainTrajectoryUpdate.stepsUpdate.indices = [129, 130]
        page.mainTrajectoryUpdate.stepsUpdate.steps = [AgentStep(), AgentStep()]
        try state.insertSlice(page, range: 129..<179)
        XCTAssertEqual(state.status, 2); XCTAssertEqual(state.total, 180)
        XCTAssertEqual(state.steps[130], latest)
        page.trajectoryID = "other"
        XCTAssertThrowsError(try state.insertSlice(page, range: 129..<179))
        page.trajectoryID = "t"; page.mainTrajectoryUpdate.stepsUpdate.indices = [0, 130]
        XCTAssertThrowsError(try state.insertSlice(page, range: 129..<179))
    }
    func testBadDeltaDoesNotSilentlyZipMismatchedIndices() {
        var state = ConversationState()
        var update = AgentUpdate()
        update.mainTrajectoryUpdate.stepsUpdate.indices = [0]
        update.mainTrajectoryUpdate.stepsUpdate.totalLength = 1
        XCTAssertThrowsError(try state.merge(update))
        update.mainTrajectoryUpdate.stepsUpdate.steps = [AgentStep()]
        update.mainTrajectoryUpdate.stepsUpdate.indices = [1]
        XCTAssertThrowsError(try state.merge(update))
    }
    func testNewTrajectoryDropsOldIndicesAndArtifacts() throws {
        var state = ConversationState(); state.trajectoryID = "old"; state.steps[0] = AgentStep(); state.artifacts[0] = .init()
        var update = AgentUpdate(); update.trajectoryID = "new"
        try state.merge(update)
        XCTAssertTrue(state.steps.isEmpty); XCTAssertTrue(state.artifacts.isEmpty)
        XCTAssertEqual(state.trajectoryID, "new")
    }
    func testApprovalBindsAccountHostConversationTrajectoryAndDisplayedContent() {
        let scope = ConversationScope(account: "account", instance: "host", conversation: "conversation")
        var step = AgentStep(); step.status = 9; step.requestedInteraction.runCommand = .init(); step.runCommand.commandLine = "echo hello"
        var state = ConversationState(); state.trajectoryID = "trajectory"; state.steps[4] = step
        let ticket = ApprovalTicket(scope: scope, trajectory: "trajectory", index: 4, step: step)
        XCTAssertTrue(ticket.matches(scope: scope, state: state))
        for wrong in [ConversationScope(account: "other", instance: "host", conversation: "conversation"),
                      ConversationScope(account: "account", instance: "other", conversation: "conversation"),
                      ConversationScope(account: "account", instance: "host", conversation: "other")] {
            XCTAssertFalse(ticket.matches(scope: wrong, state: state))
        }
        state.steps[4]?.runCommand.commandLine = "different command"
        XCTAssertFalse(ticket.matches(scope: scope, state: state))
        state.steps[4] = step; state.steps[4]?.status = 3
        XCTAssertFalse(ticket.matches(scope: scope, state: state))
        state.steps[4] = step; state.trajectoryID = "replacement"
        XCTAssertFalse(ticket.matches(scope: scope, state: state))
    }
    func testApprovalFingerprintBindsSourceIdentityAndUnknownFields() throws {
        let scope = ConversationScope(account: "account", instance: "host", conversation: "display")
        var step = AgentStep(); step.status = 9; step.requestedInteraction.askQuestion = .init()
        step.metadata.sourceTrajectoryStepInfo.cascadeID = "source"
        step.metadata.sourceTrajectoryStepInfo.trajectoryID = "source-trajectory"
        step.metadata.sourceTrajectoryStepInfo.stepIndex = 17
        step = try AgentStep(serializedBytes: step.serializedData() + Data([0xA0, 0x06, 0x2A]))
        let ticket = ApprovalTicket(scope: scope, trajectory: "display-trajectory", index: 4, step: step)
        XCTAssertEqual(ticket.target?.conversation, "source")
        XCTAssertEqual(ticket.target?.trajectory, "source-trajectory"); XCTAssertEqual(ticket.target?.index, 17)
        var state = ConversationState(); state.trajectoryID = ticket.trajectory; state.steps[4] = step
        XCTAssertTrue(ticket.matches(scope: scope, state: state))
        state.steps[4]!.metadata.sourceTrajectoryStepInfo.cascadeID = "changed-source"
        XCTAssertFalse(ticket.matches(scope: scope, state: state))
        state.steps[4] = step
        state.steps[4]!.unknownFields = .init()
        XCTAssertFalse(ticket.matches(scope: scope, state: state), "Keep the full SHA-256 fingerprint, including unknown protocol data")
    }
    func testDraftIsolationPersistenceAndPendingMessage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DraftStore(directory: directory)
        defer { try? store.clear() }
        let a = ConversationScope(account: "a", instance: "host", conversation: "same")
        let b = ConversationScope(account: "b", instance: "host", conversation: "same")
        let c = ConversationScope(account: "a", instance: "other-host", conversation: "same")
        var draft = ConversationDraft(); draft.text = "keep my draft"; draft.pendingMessageID = "message-1"
        draft.images = [DraftImage(data: Data([1, 2, 3]), name: "test")]
        try store.write(draft, scope: a)
        for _ in 0..<20 { XCTAssertEqual(a.storageKey, a.storageKey) }
        XCTAssertEqual(DraftStore(directory: directory).read(a), draft)
        XCTAssertTrue(store.read(b).text.isEmpty); XCTAssertTrue(store.read(c).text.isEmpty)
        var state = ConversationState(); var step = AgentStep(); step.userInput.clientMessageID = "message-1"; state.steps[0] = step
        XCTAssertTrue(state.containsMessage("message-1")); XCTAssertFalse(state.containsMessage("another"))
        try store.clear(); XCTAssertTrue(store.read(a).text.isEmpty)
    }
    func testUnknownInteractionCannotBecomeKnownApproval() throws {
        // field 20 (elicitation) is intentionally unsupported; retain it as unknown data.
        let unknown = try Agremote_Validation_RequestedInteraction(serializedBytes: Data([0xa2, 0x01, 0x00]))
        XCTAssertNil(unknown.kind)
        XCTAssertEqual(try unknown.serializedData(), Data([0xa2, 0x01, 0x00]))
    }
    func testGenericStepProjectionPreservesWrapperAndApprovalIdentity() throws {
        var inner = AgentStep(); inner.runCommand.commandLine = "echo test"; inner.requestedInteraction.runCommand = .init()
        var outer = AgentStep(); outer.status = 9
        outer.generic.result.payload.typeURL = "type.googleapis.com/gemini_coder.Step"
        outer.generic.result.payload.value = try inner.serializedData()
        let projected = outer.displayProjection()
        XCTAssertEqual(projected.runCommand.commandLine, "echo test")
        XCTAssertEqual(projected.status, 9)
        XCTAssertTrue(projected.hasRequestedInteraction)
        XCTAssertEqual(projected.generic, outer.generic)
        outer.generic.result.payload.typeURL = "type.googleapis.com/untrusted.Other"
        XCTAssertFalse(outer.displayProjection().hasRunCommand)
    }
    func testImageCompressionProducesBoundedJPEG() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1800))
        let image = renderer.image { context in UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1800)) }
        let compressed = try ImageCompressor.jpeg(XCTUnwrap(image.pngData()))
        XCTAssertLessThanOrEqual(compressed.count, 1_500_000)
        let restored = try XCTUnwrap(UIImage(data: compressed))
        XCTAssertLessThanOrEqual(max(restored.size.width, restored.size.height), 1600)
        XCTAssertThrowsError(try ImageCompressor.jpeg(Data("not an image".utf8)))
    }
}
