import XCTest
import WebKit
@testable import AntigravityRemote

@MainActor
final class ClientSessionTests: XCTestCase {
    private var stores: [SessionStore] = []
    private var vaults: [CredentialVault] = []
    private var directories: [URL] = []
    private var suites: [String] = []
    override func tearDown() {
        stores.forEach { $0.setActive(false); $0.closeConversation() }
        vaults.forEach { try? $0.clear() }
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        super.tearDown()
    }
    private func make(stopCheckDelays: [UInt64] = [0], configure: (ActionRemote) -> Void = { _ in }) async throws -> (SessionStore, ActionRemote) {
        let id = UUID().uuidString, dataStore = WKWebsiteDataStore.nonPersistent()
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-" + id + "; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)[0]
        await dataStore.httpCookieStore.setCookie(cookie)
        let vault = CredentialVault(service: "com.local.antigravity.remote.tests." + id); vaults.append(vault)
        let auth = AuthSessionManager(dataStore: dataStore, vault: vault)
        try await auth.synchronize(); auth.markVerified()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id); directories.append(folder)
        let suite = "native-client-test-" + id; suites.append(suite)
        let fake = ActionRemote(); configure(fake)
        let store = SessionStore(auth: auth, client: fake, drafts: DraftStore(directory: folder), defaults: UserDefaults(suiteName: suite)!, stopCheckDelays: stopCheckDelays)
        stores.append(store); store.refresh()
        try await until { !store.loading && store.instanceID == "windows" }
        return (store, fake)
    }
    private func until(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Timed out waiting for state", file: file, line: line)
    }
    func testNoticeToneOnlyShowsConnectionBadgeForErrors() async throws {
        let (store, _) = try await make()
        for tone in [NoticeTone.info, .success, .warning] {
            store.showNotice("synthetic", tone: tone); XCTAssertFalse(store.connectionIssue)
        }
        store.showNotice("synthetic", tone: .error); XCTAssertTrue(store.connectionIssue)
        store.notice = "ordinary compatible notice"; XCTAssertEqual(store.noticeTone, .info); XCTAssertFalse(store.connectionIssue)
        store.notice = nil; XCTAssertFalse(store.connectionIssue)
        store.auth.markExpired(); XCTAssertTrue(store.connectionIssue)
    }
    func testApprovalPhaseTracksPreflightSubmissionAndScopeCleanup() async throws {
        let (store, fake) = try await make()
        var step = AgentStep(); step.status = 9; step.requestedInteraction.askQuestion = .init()
        fake.historySteps = [step]; store.open("one"); try await until { store.streamConnected }
        var readGate: CheckedContinuation<Void, Never>?, writeGate: CheckedContinuation<Void, Never>?
        fake.sliceGate = { await withCheckedContinuation { readGate = $0 } }
        fake.interactionGate = { await withCheckedContinuation { writeGate = $0 } }
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        store.approve(ticket, answer: .askQuestion(.init()))
        XCTAssertEqual(store.approvalPhase?.phase, .verifying)
        try await until { readGate != nil }; XCTAssertEqual(fake.approvals, 0)
        readGate?.resume(); try await until { writeGate != nil }
        XCTAssertEqual(store.approvalPhase?.phase, .submitting); XCTAssertEqual(store.approvalPhase?.ticket.id, ticket.id)
        writeGate?.resume(); try await until { !store.mutationBusy }
        XCTAssertEqual(store.approvalPhase?.phase, .submitted); XCTAssertEqual(fake.approvals, 1)
        store.closeConversation(); XCTAssertNil(store.approvalPhase)
        store.open("two"); try await until { store.streamConnected }; XCTAssertNil(store.approvalPhase)
    }
    func testSwitchCancelsOldStreamAndRestoresScopedDraft() async throws {
        let (store, fake) = try await make()
        store.open("one"); try await until { store.streamConnected }
        store.draft.text = "first draft"; store.flushDraft()
        store.open("two"); try await until { store.streamConnected }
        XCTAssertTrue(store.draft.text.isEmpty)
        store.draft.text = "second draft"
        var stale = AgentUpdate(); stale.conversationID = "one"; stale.trajectoryID = "wrong"
        try fake.receivers["one"]?(stale)
        XCTAssertEqual(store.scope?.conversation, "two")
        XCTAssertNotEqual(store.state.trajectoryID, "wrong")
        store.open("one"); try await until { store.streamConnected }
        XCTAssertEqual(store.draft.text, "first draft")
        XCTAssertGreaterThanOrEqual(fake.cancellations, 1)
    }
    func testStopShowsImmediateFeedbackKeepsStreamAndWaitsForIdle() async throws {
        let (store, fake) = try await make(stopCheckDelays: [5_000_000_000])
        var step = AgentStep(); step.status = 9; step.requestedInteraction.runCommand = .init(); step.runCommand.commandLine = "git status"
        fake.historySteps = [step]
        fake.status = 2; store.open("one"); try await until { store.streamConnected }
        var acknowledgement: CheckedContinuation<Void, Never>?
        fake.onStop = { await withCheckedContinuation { acknowledgement = $0 } }
        let historyRequests = fake.historyRequests
        store.draft.text = "next message"
        store.stop()
        XCTAssertEqual(store.pendingStop?.phase, .requesting)
        XCTAssertTrue(store.state.isRunning)
        store.stop(); store.send()
        try await until { fake.stops == 1 }
        XCTAssertTrue(fake.sent.isEmpty)
        acknowledgement?.resume()
        try await until { !store.mutationBusy }
        XCTAssertEqual(store.pendingStop?.phase, .waiting)
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        var answer = Agremote_Validation_RunCommandAnswer(); answer.confirm = true
        store.approve(ticket, answer: .runCommand(answer))
        XCTAssertFalse(store.mutationBusy)
        XCTAssertEqual(fake.approvals, 0)
        XCTAssertTrue(store.streamConnected)
        XCTAssertEqual(fake.historyRequests, historyRequests)
        XCTAssertEqual(fake.cancellations, 0)
        var terminal = AgentUpdate(); terminal.conversationID = "one"; terminal.status = 1
        try fake.receivers["one"]?(terminal)
        XCTAssertNil(store.pendingStop); XCTAssertFalse(store.state.isRunning)
        XCTAssertEqual(store.draft.text, "next message")
    }
    func testStopSummaryConfirmsWithoutReloadingHistory() async throws {
        let (store, fake) = try await make()
        fake.status = 2; store.open("one"); try await until { store.streamConnected }
        let historyRequests = fake.historyRequests
        fake.onStop = { fake.status = 1 }
        store.stop(); try await until { fake.stops == 1 && store.pendingStop == nil }
        XCTAssertEqual(store.state.status, 1)
        XCTAssertEqual(fake.historyRequests, historyRequests)
        XCTAssertEqual(fake.cancellations, 0)
        XCTAssertTrue(store.streamConnected)
    }
    func testLateStopSummaryCannotOverwriteNewerLiveStatus() async throws {
        let (store, fake) = try await make()
        fake.status = 2; store.open("one"); try await until { store.streamConnected }
        var response: CheckedContinuation<[RemoteConversation], Never>?
        fake.onList = { await withCheckedContinuation { response = $0 } }
        store.stop(); try await until { response != nil }
        var running = AgentUpdate(); running.conversationID = "one"; running.status = 2
        try fake.receivers["one"]?(running)
        response?.resume(returning: [RemoteConversation(id: "one", title: "one", stepCount: 0, status: 1)])
        try await until { store.pendingStop?.phase == .unconfirmed }
        XCTAssertEqual(store.state.status, 2)
        XCTAssertEqual(fake.stops, 1)
    }
    func testUnknownStopResultRequiresReadonlyConfirmationWithoutResending() async throws {
        let (store, fake) = try await make()
        fake.status = 2; store.open("one"); try await until { store.streamConnected }
        fake.failStop = true
        fake.onList = { [RemoteConversation(id: "one", title: "one", stepCount: 0, status: 0)] }
        store.stop(); try await until { store.pendingStop?.phase == .unconfirmed }
        XCTAssertTrue(store.state.isRunning)
        store.stop(); XCTAssertEqual(fake.stops, 1)
        fake.onList = { [RemoteConversation(id: "one", title: "one", stepCount: 0, status: 1)] }
        store.checkStop(); try await until { store.pendingStop == nil }
        XCTAssertEqual(store.state.status, 1)
        XCTAssertEqual(fake.stops, 1)
        XCTAssertNil(store.notice)
    }
    func testStopAcknowledgementCannotChangeAnotherConversation() async throws {
        let (store, fake) = try await make()
        fake.status = 2; store.open("one"); try await until { store.streamConnected }
        var acknowledgement: CheckedContinuation<Void, Never>?
        fake.onStop = { await withCheckedContinuation { acknowledgement = $0 } }
        store.stop(); try await until { fake.stops == 1 }
        store.open("two"); try await until { store.streamConnected }
        acknowledgement?.resume(); try await until { !store.mutationBusy }
        XCTAssertNil(store.pendingStop)
        XCTAssertEqual(store.scope?.conversation, "two")
        XCTAssertEqual(store.state.status, 2)
        XCTAssertEqual(fake.stops, 1)
    }
    func testAmbiguousSendIsNotRetriedAndStreamConfirmsDelivery() async throws {
        let (store, fake) = try await make()
        store.open("one"); try await until { store.streamConnected }
        store.draft.text = "message"; store.draft.images = [DraftImage(data: Data([1, 2, 3]), name: "fixture")]
        fake.failSend = true
        store.send(); try await until { !store.mutationBusy && store.pendingChecked }
        try await until { store.streamConnected }
        XCTAssertEqual(fake.sent.count, 1)
        XCTAssertNotNil(store.draft.pendingMessageID)
        store.send(); XCTAssertEqual(fake.sent.count, 1)
        XCTAssertEqual(fake.sent[0].items[0].text, "message")
        XCTAssertEqual(fake.sent[0].media[0].inlineData, Data([1, 2, 3]))
        XCTAssertEqual(fake.sent[0].media[0].mimeType, "image/jpeg")
        var update = AgentUpdate(); update.conversationID = "one"; update.trajectoryID = "trajectory-one"
        var step = AgentStep(); step.userInput.clientMessageID = fake.sent[0].clientMessageID
        update.mainTrajectoryUpdate.stepsUpdate.indices = [0]; update.mainTrajectoryUpdate.stepsUpdate.steps = [step]; update.mainTrajectoryUpdate.stepsUpdate.totalLength = 1
        try fake.receivers["one"]?(update)
        XCTAssertNil(store.draft.pendingMessageID); XCTAssertTrue(store.draft.text.isEmpty); XCTAssertTrue(store.draft.images.isEmpty)
    }
    func testApprovalPreflightRejectsChangedCommand() async throws {
        let (store, fake) = try await make()
        var step = AgentStep(); step.status = 9; step.requestedInteraction.runCommand = .init(); step.runCommand.commandLine = "git status"
        fake.historySteps = [step]
        store.open("one"); try await until { store.streamConnected }
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        fake.historySteps[0].runCommand.commandLine = "changed command"
        var answer = Agremote_Validation_RunCommandAnswer(); answer.confirm = true
        store.approve(ticket, answer: .runCommand(answer)); try await until { !store.mutationBusy }
        XCTAssertEqual(fake.approvals, 0)
        XCTAssertEqual(fake.cancellations, 0, "A stale approval must not disconnect the chat")
        XCTAssertTrue(store.streamConnected)
        store.reconnect() // Explicit user sync presents the changed command before approving again.
        try await until { store.streamConnected }
        let fresh = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: store.state.steps[0]!)
        store.approve(fresh, answer: .runCommand(answer)); try await until { !store.mutationBusy }
        XCTAssertEqual(fake.approvals, 1)
    }

    func testQuestionUsesFreshDisplayedSliceAndServerSourceWithoutDisconnecting() async throws {
        let (store, fake) = try await make()
        var step = AgentStep(); step.status = 9
        var question = Agremote_Validation_Question(); question.question = "Choose a mode"
        step.requestedInteraction.askQuestion.questions = [question]
        step.metadata.sourceTrajectoryStepInfo.cascadeID = "source-conversation"
        step.metadata.sourceTrajectoryStepInfo.trajectoryID = "source-trajectory"
        step.metadata.sourceTrajectoryStepInfo.stepIndex = 42
        fake.historySteps = [step]; store.open("one"); try await until { store.streamConnected }
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        var answer = Agremote_Validation_QuestionAnswer(); question.writeInResponse = "Use the safe mode"; answer.responses = [question]
        store.approve(ticket, answer: .askQuestion(answer)); try await until { !store.mutationBusy }
        XCTAssertEqual(fake.historyRequests, 0, "Do not compare a different legacy history projection")
        XCTAssertEqual(fake.sliceRequests, [0..<1], "Freshness is checked for the displayed step only")
        let submitted = try XCTUnwrap(fake.interactions.first)
        XCTAssertEqual(submitted.0, "source-conversation")
        XCTAssertEqual(submitted.1.trajectoryID, "source-trajectory"); XCTAssertEqual(submitted.1.stepIndex, 42)
        XCTAssertEqual(submitted.1.askQuestion.responses.first?.writeInResponse, "Use the safe mode")
        XCTAssertEqual(fake.cancellations, 0); XCTAssertTrue(store.streamConnected); XCTAssertFalse(store.connecting)
    }

    func testQuestionFreshnessReadFailureDoesNotClaimSubmissionOrReconnect() async throws {
        let (store, fake) = try await make()
        var step = AgentStep(); step.status = 9; step.requestedInteraction.askQuestion = .init()
        fake.historySteps = [step]; store.open("one"); try await until { store.streamConnected }
        fake.sliceError = URLError(.timedOut)
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        store.approve(ticket, answer: .askQuestion(.init())); try await until { !store.mutationBusy }
        XCTAssertTrue(store.notice?.contains("尚未提交") == true)
        XCTAssertNil(store.approvalPhase)
        XCTAssertEqual(fake.approvals, 0); XCTAssertEqual(fake.cancellations, 0); XCTAssertTrue(store.streamConnected)
    }

    func testFreshFingerprintCannotOverrideNewerLiveApprovalState() async throws {
        let (store, fake) = try await make()
        var step = AgentStep(); step.status = 9; step.requestedInteraction.askQuestion = .init()
        fake.historySteps = [step]; store.open("one"); try await until { store.streamConnected }
        var gate: CheckedContinuation<Void, Never>?
        fake.sliceGate = { await withCheckedContinuation { gate = $0 } }
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        store.approve(ticket, answer: .askQuestion(.init())); try await until { gate != nil }
        var live = AgentUpdate(); live.conversationID = "one"; live.trajectoryID = "trajectory-one"
        step.status = 3; live.mainTrajectoryUpdate.stepsUpdate.indices = [0]
        live.mainTrajectoryUpdate.stepsUpdate.steps = [step]; live.mainTrajectoryUpdate.stepsUpdate.totalLength = 1
        try fake.receivers["one"]?(live)
        gate?.resume(); try await until { !store.mutationBusy }
        XCTAssertEqual(fake.approvals, 0); XCTAssertEqual(store.state.steps[0]?.status, 3)
        XCTAssertEqual(fake.cancellations, 0); XCTAssertTrue(store.streamConnected)
    }

    func testIncompleteSourceAndChangedQuestionCannotBeSubmitted() async throws {
        let (store, fake) = try await make()
        var step = AgentStep(); step.status = 9; step.requestedInteraction.askQuestion = .init()
        step.metadata.sourceTrajectoryStepInfo.trajectoryID = "missing-cascade"
        fake.historySteps = [step]; store.open("one"); try await until { store.streamConnected }
        var ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        store.approve(ticket, answer: .askQuestion(.init()))
        XCTAssertTrue(store.notice?.contains("来源标识") == true); XCTAssertTrue(fake.sliceRequests.isEmpty)
        step.metadata.sourceTrajectoryStepInfo.cascadeID = "source"
        fake.historySteps = [step]; store.reconnect(); try await until { store.streamConnected }
        ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        var changed = Agremote_Validation_Question(); changed.question = "A different question"
        fake.historySteps[0].requestedInteraction.askQuestion.questions = [changed]
        store.approve(ticket, answer: .askQuestion(.init())); try await until { !store.mutationBusy }
        XCTAssertEqual(fake.approvals, 0); XCTAssertTrue(store.notice?.contains("已变化或过期") == true)
    }

    func testAmbiguousInteractionResultDoesNotAutomaticallyRetryOrDisconnect() async throws {
        let (store, fake) = try await make()
        var step = AgentStep(); step.status = 9; step.requestedInteraction.askQuestion = .init()
        fake.historySteps = [step]; store.open("one"); try await until { store.streamConnected }
        fake.interactionError = URLError(.networkConnectionLost)
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        store.approve(ticket, answer: .askQuestion(.init())); try await until { !store.mutationBusy }
        XCTAssertEqual(fake.approvals, 1); XCTAssertTrue(store.notice?.contains("结果待核对") == true)
        XCTAssertEqual(fake.cancellations, 0); XCTAssertTrue(store.streamConnected)
    }
    func testReconnectClearsOnlyItsOwnErrorAfterLiveStateReturns() async throws {
        let (store, fake) = try await make()
        fake.failSubscriptions = 1
        store.open("one")
        try await until { store.notice?.contains("stream-buffer") == true }
        XCTAssertFalse(store.streamConnected)
        store.reconnect(); try await until { store.streamConnected }
        XCTAssertNil(store.notice)
        fake.failSubscriptions = 1; store.reconnect()
        try await until { store.notice?.contains("stream-buffer") == true }
        store.notice = "Keep a separate draft warning"
        store.reconnect(); try await until { store.streamConnected }
        XCTAssertEqual(store.notice, "Keep a separate draft warning")
    }
    func testAccountChangeClearsCatalogAndStopsConversation() async throws {
        let (store, _) = try await make()
        store.open("one"); try await until { store.streamConnected }
        store.draft.text = "private draft"
        store.credentialsChanged("another-account")
        XCTAssertNil(store.scope); XCTAssertNil(store.instanceID)
        XCTAssertTrue(store.instances.isEmpty); XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertTrue(store.draft.text.isEmpty); XCTAssertFalse(store.streamConnected)
    }
    func testPendingRouteResolvesAndOrdinaryWakePreservesDraft() async throws {
        let (store, _) = try await make()
        store.receive(URL(string: "agremote://open?instance=windows&conversation=two")!)
        try await until { store.scope?.conversation == "two" && store.pendingRoute == nil }
        store.draft.text = "keep me"
        store.receive(URL(string: "agremote://open")!)
        XCTAssertEqual(store.draft.text, "keep me")
        store.receive(URL(string: "agremote://reload")!)
        try await until { !store.loading && store.pendingRoute == nil }
        XCTAssertEqual(store.scope?.conversation, "two"); XCTAssertEqual(store.draft.text, "keep me")
    }
    func testOpeningLongConversationOnlyRequestsStreamTailThenAdjacentHistoryPage() async throws {
        let (store, fake) = try await make()
        fake.historySteps = (0..<2000).map { index in var step = AgentStep(); step.plannerResponse.response = "step \(index)"; return step }
        store.open("one"); try await until { store.streamConnected && !store.connecting }
        XCTAssertEqual(fake.historyRequests, 0, "Opening must not fetch the full history")
        XCTAssertEqual(store.state.steps.count, 50)
        XCTAssertEqual(store.state.steps.keys.min(), 1950)
        store.loadMore(); try await until { !store.pageLoading }
        XCTAssertEqual(fake.sliceRequests, [1900..<1950])
        XCTAssertEqual(store.state.steps.count, 100)
        XCTAssertEqual(store.state.steps[1900]?.plannerResponse.response, "step 1900")
        store.reconnect(); try await until { store.streamConnected && !store.connecting }
        XCTAssertEqual(fake.historyRequests, 0)
        XCTAssertEqual(store.state.steps.count, 50, "Reconnect gets a fresh bounded tail")
    }
    func testForegroundDuringLoginDoesNotAutomaticallyVerifyConnection() async throws {
        let (store, fake) = try await make()
        let requests = fake.instanceRequests
        store.beginLogin()
        store.setActive(false); store.setActive(true)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(store.showsLogin)
        XCTAssertFalse(store.loading)
        XCTAssertEqual(fake.instanceRequests, requests)
        // Dismissing via Cancel only dismisses the sheet; the explicit verify callback owns refresh.
        store.showsLogin = false
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(fake.instanceRequests, requests)
        store.refresh(force: true); try await until { !store.loading }
        XCTAssertEqual(fake.instanceRequests, requests + 1)
    }

    func testChatFirstFrameMeasuresOpenOnceAndDoesNotResetOnManualSync() async throws {
        let (store, _) = try await make()
        XCTAssertNil(store.auth.performance.milliseconds[.chatFirstFrameMs])
        store.open("one"); try await until { store.streamConnected && !store.connecting }
        let first = try XCTUnwrap(store.auth.performance.milliseconds[.chatFirstFrameMs])
        XCTAssertGreaterThanOrEqual(first, 0)
        store.reconnect(); try await until { store.streamConnected && !store.connecting }
        XCTAssertEqual(store.auth.performance.milliseconds[.chatFirstFrameMs], first)
        store.open("two")
        XCTAssertNil(store.auth.performance.milliseconds[.chatFirstFrameMs])
        try await until { store.streamConnected && !store.connecting }
        XCTAssertNotNil(store.auth.performance.milliseconds[.chatFirstFrameMs])
    }

    func testSlowCatalogsDoNotBlockConversationListOrOpen() async throws {
        var project: CheckedContinuation<Void, Never>?, model: CheckedContinuation<Void, Never>?
        let (store, fake) = try await make { fake in
            fake.projectGate = { await withCheckedContinuation { project = $0 } }
            fake.modelGate = { await withCheckedContinuation { model = $0 } }
        }
        try await until { project != nil && model != nil }
        defer { project?.resume(); model?.resume() }
        XCTAssertFalse(store.loading)
        XCTAssertEqual(store.conversations.count, 2)
        store.open("one"); try await until { store.streamConnected }
        XCTAssertEqual(fake.historyRequests, 0)
        XCTAssertEqual(fake.projectRequests, 1); XCTAssertEqual(fake.modelRequests, 1)
    }
    func testCatalogCacheAndExplicitRefresh() async throws {
        let (store, fake) = try await make()
        try await until { fake.projectRequests == 1 && fake.modelRequests == 1 }
        store.refresh(); try await until { !store.loading }
        XCTAssertEqual(fake.instanceRequests, 1)
        XCTAssertEqual(fake.projectRequests, 1); XCTAssertEqual(fake.modelRequests, 1)
        store.refresh(force: true); try await until { !store.loading && fake.projectRequests == 2 && fake.modelRequests == 2 }
        XCTAssertEqual(fake.instanceRequests, 2)
    }
    func testListRefreshDoesNotRestartOpenChatSubscription() async throws {
        let (store, fake) = try await make()
        store.open("one"); try await until { store.streamConnected }
        store.refresh(); try await until { !store.loading }
        XCTAssertEqual(fake.cancellations, 0)
        XCTAssertTrue(store.streamConnected)
    }

    func testAllProjectsAndSelectedProjectReceiveLaterCatalogBatches() async throws {
        let first = RemoteConversation(id: "a", title: "A", stepCount: 1, projectID: "project-a")
        let second = RemoteConversation(id: "b", title: "B", stepCount: 1, projectID: "project-b")
        let (store, fake) = try await make {
            $0.onList = { [first] }
            $0.projectValues = ["project-a", "project-b"].map { id in var p = RemoteProject(); p.id = id; return p }
        }
        try await until { store.projects.count == 2 }
        store.projectID = "project-b"
        XCTAssertTrue(store.filteredConversations.isEmpty)
        try fake.summaryReceivers["windows"]?([first, second])
        XCTAssertEqual(store.filteredConversations.map(\.id), ["b"])
        store.projectID = "project-a"
        XCTAssertEqual(store.filteredConversations.map(\.id), ["a"])
        store.projectID = ""
        XCTAssertEqual(store.filteredConversations.map(\.id), ["a", "b"])
        XCTAssertEqual(fake.summarySubscriptions, 1, "Changing a filter must not restart or scope the catalog")
    }

    func testDelayedBarkTargetResolvesFromLaterProjectBatch() async throws {
        let (store, fake) = try await make()
        store.receive(URL(string: "agremote://open?instance=windows&conversation=later")!)
        try await until { !store.loading && fake.summarySubscriptions == 2 }
        XCTAssertNotNil(store.pendingRoute); XCTAssertNil(store.scope)
        try fake.summaryReceivers["windows"]?([RemoteConversation(id: "later", title: "Later", stepCount: 0, projectID: "other-project")])
        XCTAssertEqual(store.scope?.conversation, "later"); XCTAssertNil(store.pendingRoute)
    }

    func testLateCatalogCannotOverwriteAnotherComputerOrSignedOutAccount() async throws {
        let (store, fake) = try await make()
        let stale = try XCTUnwrap(fake.summaryReceivers["windows"])
        fake.instanceIDs = ["windows", "other"]
        store.refresh(force: true); try await until { !store.loading && store.instances.count == 2 }
        store.selectInstance("other"); try await until { !store.loading && fake.summaryReceivers["other"] != nil }
        let current = store.conversations
        try stale([RemoteConversation(id: "wrong-computer", title: "Wrong", stepCount: 0)])
        XCTAssertEqual(store.conversations, current)
        let other = try XCTUnwrap(fake.summaryReceivers["other"])
        store.credentialsChanged("another-account")
        try other(current)
        XCTAssertTrue(store.conversations.isEmpty)
    }

}

@MainActor
private final class ActionRemote: RemoteClient {
    var instanceIDs = ["windows"]
    var projectValues: [RemoteProject] = []
    var summarySubscriptions = 0
    var summaryReceivers: [String: ([RemoteConversation]) throws -> Void] = [:]
    var instanceRequests = 0
    var projectRequests = 0
    var modelRequests = 0
    var sliceRequests: [Range<UInt32>] = []
    var sliceError: Error?
    var sliceGate: (() async -> Void)?
    var interactionError: Error?
    var interactionGate: (() async -> Void)?
    var interactions: [(String, Agremote_Validation_Interaction)] = []
    var projectGate: (() async -> Void)?
    var modelGate: (() async -> Void)?
    var receivers: [String: (AgentUpdate) throws -> Void] = [:]
    var cancellations = 0
    var sent: [Agremote_Validation_SendRequest] = []
    var failSend = false
    var historySteps: [AgentStep] = []
    var approvals = 0
    var failSubscriptions = 0
    var status: Int32 = 1
    var stops = 0
    var historyRequests = 0
    var failStop = false
    var onStop: (() async -> Void)?
    var onList: (() async -> [RemoteConversation])?
    func listInstances() async throws -> [WireInstance] {
        instanceRequests += 1
        return instanceIDs.map { id in var value = WireInstance(); value.uuid = id; return value }
    }
    func subscribeConversations(instance: String, receive: @escaping ([RemoteConversation]) throws -> Void) async throws {
        summarySubscriptions += 1; summaryReceivers[instance] = receive
        try receive(try await listConversations(instance: instance))
        try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    func listConversations(instance: String) async throws -> [RemoteConversation] {
        if let onList { return await onList() }
        return ["one", "two"].map { RemoteConversation(id: $0, title: $0, stepCount: 0, status: status) }
    }
    func projects(instance: String) async throws -> [RemoteProject] { projectRequests += 1; await projectGate?(); return projectValues }
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels { modelRequests += 1; await modelGate?(); return .init() }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse {
        historyRequests += 1
        var value = Agremote_Validation_HistoryResponse(); value.trajectory.trajectoryID = "trajectory-" + conversation
        value.trajectory.cascadeID = conversation; value.trajectory.steps = historySteps; value.numTotalSteps = UInt32(historySteps.count); value.status = status; return value
    }
    func firstState(instance: String, conversation: String) async throws -> AgentUpdate { var value = AgentUpdate(); value.conversationID = conversation; return value }
    func subscribe(instance: String, conversation: String, receive: @escaping (AgentUpdate) throws -> Void) async throws {
        if failSubscriptions > 0 { failSubscriptions -= 1; throw RemoteError.streamBufferLimit }
        receivers[conversation] = receive
        var value = AgentUpdate(); value.conversationID = conversation; value.trajectoryID = "trajectory-" + conversation
        value.status = status
        let start = max(0, historySteps.count - 50)
        value.mainTrajectoryUpdate.stepsUpdate.steps = Array(historySteps.suffix(50))
        value.mainTrajectoryUpdate.stepsUpdate.indices = (start..<historySteps.count).map(UInt32.init)
        value.mainTrajectoryUpdate.stepsUpdate.totalLength = UInt32(historySteps.count)
        try receive(value)
        do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { cancellations += 1; throw error }
    }
    func historySlice(instance: String, conversation: String, range: Range<UInt32>) async throws -> AgentUpdate {
        sliceRequests.append(range)
        await sliceGate?()
        if let sliceError { throw sliceError }
        var result = AgentUpdate(); result.conversationID = conversation; result.trajectoryID = "trajectory-" + conversation
        result.mainTrajectoryUpdate.stepsUpdate.indices = Array(range)
        result.mainTrajectoryUpdate.stepsUpdate.steps = range.map { historySteps[Int($0)] }
        result.mainTrajectoryUpdate.stepsUpdate.totalLength = UInt32(historySteps.count)
        return result
    }
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws {
        sent.append(request)
        if failSend { throw URLError(.timedOut) }
    }
    func stop(instance: String, conversation: String) async throws {
        stops += 1; await onStop?()
        if failStop { throw URLError(.timedOut) }
    }
    func interact(instance: String, conversation: String, interaction: Agremote_Validation_Interaction) async throws {
        approvals += 1; interactions.append((conversation, interaction)); await interactionGate?()
        if let interactionError { throw interactionError }
    }
}
