import XCTest
@testable import AntigravityRemote

/// Synthetic account and RemoteClient only. No writes reach a real Windows instance.
@MainActor
final class SideChatSessionTests: XCTestCase {
    private var stores: [SessionStore] = []
    private var remotes: [SideChatRemote] = []
    private var directories: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        stores.forEach { $0.setActive(false); $0.closeConversation() }
        remotes.forEach { $0.receivers.removeAll(); $0.summaryReceivers.removeAll() }
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        super.tearDown()
    }
    private func make(includeChildSummary: Bool = true, stopCheckDelays: [UInt64] = [60_000_000_000]) async throws -> (SessionStore, SideChatRemote) {
        let storage = TestCookieStorage(), id = UUID().uuidString
        storage.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-side-\(id); Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: storage, vault: TestCredentialStorage())
        try await auth.synchronize(); auth.markVerified()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("side-chat-" + id)
        directories.append(directory)
        let suite = "side-chat-test-" + id; suites.append(suite)
        let remote = SideChatRemote()
        var main = RemoteConversation(id: "main", title: "Main conversation", stepCount: 0)
        main.sideQuestionIDs = ["side-known", "side-early"]
        main.sideQuestionTitles = ["side-known": "Existing side chat", "side-early": "Title before summary"]
        var subagent = RemoteConversation(id: "subagent", title: "Background agent", stepCount: 0)
        subagent.parentConversationID = "main"; subagent.trajectoryType = 1
        remote.catalogs["windows"] = [main, subagent]
        if includeChildSummary {
            var child = RemoteConversation(id: "side-known", title: "Child summary", stepCount: 0)
            child.parentConversationID = "main"; child.trajectoryType = 22
            remote.catalogs["windows"]?.append(child)
        }
        let store = SessionStore(auth: auth, client: remote, drafts: DraftStore(directory: directory),
                                 defaults: UserDefaults(suiteName: suite)!, stopCheckDelays: stopCheckDelays)
        stores.append(store); remotes.append(remote)
        store.refresh()
        try await until { !store.loading && store.instanceID == "windows" }
        return (store, remote)
    }
    private func until(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Side chat fixture did not settle", file: file, line: line)
    }
    func testParentAnnotationsExposeChildrenBeforeTheirSummaryWithoutPollutingHome() async throws {
        let (store, _) = try await make(includeChildSummary: false)
        store.open("main"); try await until { store.streamConnected }
        XCTAssertEqual(store.conversations.map(\.id), ["main"])
        XCTAssertEqual(Set(store.allConversations.map(\.id)), ["main", "subagent"])
        XCTAssertEqual(store.chatOptions.map(\.id), ["main", "side-early", "side-known"])
        XCTAssertNil(store.chatOptions.first { $0.id == "side-early" }?.summary)
        XCTAssertEqual(store.chatOptions.first { $0.id == "side-early" }?.title, "Title before summary")
        XCTAssertFalse(store.isSideChat)
        XCTAssertEqual(store.sideChatRootID, "main")
    }
    func testSwitchPreservesParentAndChildDraftsCancelsOldSubscriptionAndRejectsLateFrame() async throws {
        let (store, remote) = try await make()
        store.open("main"); try await until { store.streamConnected }
        store.draft.text = "unsent parent draft"
        store.switchChat("side-early")
        try await until { store.streamConnected && store.scope?.conversation == "side-early" }
        XCTAssertTrue(store.isSideChat); XCTAssertEqual(store.sideChatRootID, "main")
        XCTAssertEqual(store.title, "Title before summary"); XCTAssertEqual(store.path, ["main"])
        XCTAssertEqual(remote.subscriptions.map(\.conversation), ["main", "side-early"])
        XCTAssertTrue(store.draft.text.isEmpty)
        store.draft.text = "unsent child draft"
        var stale = AgentUpdate(); stale.conversationID = "main"; stale.trajectoryID = "old-stream-must-not-overwrite"
        try remote.receivers["main"]?(stale)
        XCTAssertEqual(store.state.trajectoryID, "trajectory-side-early")
        try await until { remote.cancelledConversations.contains("main") }
        store.switchChat("main"); try await until { store.streamConnected }
        XCTAssertFalse(store.isSideChat); XCTAssertEqual(store.draft.text, "unsent parent draft")
        store.switchChat("side-early"); try await until { store.streamConnected }
        XCTAssertEqual(store.draft.text, "unsent child draft")
    }
    func testChildSendUsesChildTargetAndBlocksSwitchUntilWriteCompletes() async throws {
        let (store, remote) = try await make()
        store.open("main"); try await until { store.streamConnected }
        store.switchChat("side-known"); try await until { store.streamConnected }
        var acknowledgement: CheckedContinuation<Void, Never>?
        remote.sendGate = { await withCheckedContinuation { acknowledgement = $0 } }
        store.draft.text = "Continue this side conversation"
        store.send()
        XCTAssertTrue(store.mutationBusy); XCTAssertFalse(store.canSwitchChat)
        store.switchChat("main")
        XCTAssertEqual(store.scope?.conversation, "side-known")
        try await until { acknowledgement != nil }
        let sent = try XCTUnwrap(remote.sent.first)
        XCTAssertEqual(sent.instance, "windows"); XCTAssertEqual(sent.request.cascadeID, "side-known")
        XCTAssertEqual(sent.request.items.first?.text, "Continue this side conversation")
        acknowledgement?.resume(); try await until { !store.mutationBusy }
        XCTAssertTrue(store.canSwitchChat)
        store.switchChat("main"); try await until { store.streamConnected }
        XCTAssertEqual(store.scope?.conversation, "main")
        XCTAssertTrue(store.draft.text.isEmpty)
        XCTAssertEqual(remote.sent.count, 1)
    }
    func testPendingStopBlocksSwitchEvenAfterAcknowledgementUntilServerReportsIdle() async throws {
        let (store, remote) = try await make()
        remote.statuses["side-known"] = 2
        store.open("side-known"); try await until { store.streamConnected }
        var acknowledgement: CheckedContinuation<Void, Never>?
        remote.stopGate = { await withCheckedContinuation { acknowledgement = $0 } }
        store.stop(); store.switchChat("main")
        XCTAssertEqual(store.scope?.conversation, "side-known")
        try await until { acknowledgement != nil }
        acknowledgement?.resume(); try await until { !store.mutationBusy }
        XCTAssertNotNil(store.pendingStop); XCTAssertFalse(store.canSwitchChat)
        store.switchChat("main"); XCTAssertEqual(store.scope?.conversation, "side-known")
        var idle = AgentUpdate(); idle.conversationID = "side-known"; idle.status = 1
        try remote.receivers["side-known"]?(idle)
        XCTAssertNil(store.pendingStop); XCTAssertTrue(store.canSwitchChat)
        store.switchChat("main"); try await until { store.streamConnected }
        XCTAssertEqual(store.scope?.conversation, "main")
        XCTAssertEqual(remote.stops.map(\.conversation), ["side-known"])
    }
    func testUnknownIDAndUnrelatedSubagentCannotBeSelectedAsSideChat() async throws {
        let (store, remote) = try await make()
        store.open("main"); try await until { store.streamConnected }
        let previousSubscriptions = remote.subscriptions.count
        for id in ["unknown", "subagent", "unrelated-root"] {
            store.switchChat(id)
            XCTAssertEqual(store.scope?.conversation, "main")
            XCTAssertEqual(store.noticeTone, .warning)
        }
        XCTAssertEqual(remote.subscriptions.count, previousSubscriptions)
        XCTAssertFalse(store.chatOptions.contains { $0.id == "subagent" })
    }
    func testBarkCanOpenChildListedOnlyInParentAnnotations() async throws {
        let (store, _) = try await make(includeChildSummary: false)
        store.receive(try XCTUnwrap(URL(string: "agremote://open?instance=windows&conversation=side-early")))
        try await until { store.scope?.conversation == "side-early" && store.streamConnected }
        XCTAssertNil(store.pendingRoute); XCTAssertTrue(store.isSideChat)
        XCTAssertEqual(store.sideChatRootID, "main")
        XCTAssertEqual(store.title, "Title before summary")
        store.switchChat("main"); try await until { store.streamConnected }
        XCTAssertEqual(store.scope?.conversation, "main")
    }
    func testComputerSwitchAndSignOutClearSideChatScopeAndCatalog() async throws {
        let (store, remote) = try await make()
        store.open("side-known"); try await until { store.streamConnected }
        remote.instanceIDs.append("other")
        remote.catalogs["other"] = [RemoteConversation(id: "other-main", title: "Other computer", stepCount: 0)]
        store.refresh(force: true); try await until { store.instances.count == 2 && !store.loading }
        store.selectInstance("other")
        XCTAssertNil(store.scope); XCTAssertNil(store.sideChatRootID); XCTAssertTrue(store.chatOptions.isEmpty)
        try await until { store.instanceID == "other" && !store.loading }
        XCTAssertEqual(store.allConversations.map(\.id), ["other-main"])
        store.open("other-main"); try await until { store.streamConnected }
        store.draft.text = "local unsent text"; store.flushDraft()
        await store.signOut()
        XCTAssertNil(store.scope); XCTAssertNil(store.sideChatRootID); XCTAssertNil(store.instanceID)
        XCTAssertTrue(store.chatOptions.isEmpty); XCTAssertTrue(store.allConversations.isEmpty)
        XCTAssertTrue(store.conversations.isEmpty); XCTAssertTrue(store.draft.text.isEmpty)
    }
    func testChildStopUsesExactChildProbeAndMergedIdleStatusRatherThanRootCatalog() async throws {
        let (store, remote) = try await make(stopCheckDelays: [0])
        remote.statuses["side-known"] = 2
        remote.firstStateHandler = { conversation in
            var update = AgentUpdate(); update.conversationID = conversation
            update.mainTrajectoryUpdate.status = 1
            return update
        }
        store.open("side-known"); try await until { store.streamConnected }
        let listCalls = remote.listCalls
        store.stop(); try await until { !store.mutationBusy && store.pendingStop == nil }
        XCTAssertEqual(remote.firstStateCalls.map(\.conversation), ["side-known"])
        XCTAssertEqual(remote.firstStateCalls.first?.instance, "windows")
        XCTAssertEqual(remote.listCalls, listCalls)
        XCTAssertEqual(store.state.status, 1); XCTAssertFalse(store.state.isRunning)
        XCTAssertTrue(store.streamConnected)
        XCTAssertEqual(remote.stops.count, 1)
    }
    func testChildStopProbeDoesNotAcceptWrongConversationUnknownOrInnerRunningStatus() async throws {
        for kind in ["mismatched", "unknown", "inner-running"] {
            let (store, remote) = try await make(stopCheckDelays: [0])
            remote.statuses["side-known"] = 2
            remote.firstStateHandler = { conversation in
                var update = AgentUpdate()
                update.conversationID = kind == "mismatched" ? "different-child" : conversation
                update.status = kind == "unknown" ? 0 : 1
                if kind == "inner-running" { update.mainTrajectoryUpdate.status = 2 }
                return update
            }
            store.open("side-known"); try await until { store.streamConnected }
            store.stop(); try await until { store.pendingStop?.phase == .unconfirmed }
            XCTAssertEqual(store.state.status, 2, kind)
            XCTAssertFalse(store.canSwitchChat, kind)
            XCTAssertEqual(remote.firstStateCalls.count, 1, kind)
            XCTAssertEqual(remote.stops.count, 1, kind)
        }
    }
    func testLateChildStopProbeCannotOverwriteNewerLiveRunningState() async throws {
        let (store, remote) = try await make(stopCheckDelays: [0])
        remote.statuses["side-known"] = 2
        var response: CheckedContinuation<AgentUpdate, Never>?
        remote.firstStateHandler = { _ in await withCheckedContinuation { response = $0 } }
        store.open("side-known"); try await until { store.streamConnected }
        store.stop(); try await until { response != nil }
        var live = AgentUpdate(); live.conversationID = "side-known"; live.status = 2
        try remote.receivers["side-known"]?(live)
        var olderProbe = AgentUpdate(); olderProbe.conversationID = "side-known"; olderProbe.status = 1
        response?.resume(returning: olderProbe)
        try await until { store.pendingStop?.phase == .unconfirmed }
        XCTAssertEqual(store.state.status, 2)
        XCTAssertEqual(remote.firstStateCalls.count, 1)
        XCTAssertTrue(store.streamConnected)
    }
    func testBarkNavigationWaitsForWriteThenResumesWithoutResending() async throws {
        let (store, remote) = try await make()
        store.open("main"); try await until { store.streamConnected }
        var acknowledgement: CheckedContinuation<Void, Never>?
        remote.sendGate = { await withCheckedContinuation { acknowledgement = $0 } }
        store.draft.text = "Finish the current write first"; store.send()
        try await until { acknowledgement != nil }
        store.receive(try XCTUnwrap(URL(string: "agremote://open?instance=windows&conversation=side-early")))
        try await until { !store.loading }
        XCTAssertEqual(store.scope?.conversation, "main")
        XCTAssertEqual(store.pendingRoute?.conversation, "side-early")
        store.resumePendingNavigation(); XCTAssertEqual(store.scope?.conversation, "main")
        acknowledgement?.resume(); try await until { !store.mutationBusy }
        store.resumePendingNavigation()
        try await until { store.scope?.conversation == "side-early" && store.streamConnected }
        XCTAssertNil(store.pendingRoute); XCTAssertTrue(store.isSideChat)
        XCTAssertEqual(remote.sent.count, 1); XCTAssertEqual(remote.sent.first?.request.cascadeID, "main")
    }
    func testBarkNavigationWaitsForConfirmedStopThenResumes() async throws {
        let (store, remote) = try await make()
        remote.statuses["side-known"] = 2
        store.open("side-known"); try await until { store.streamConnected }
        store.stop(); try await until { !store.mutationBusy && store.pendingStop?.phase == .waiting }
        store.receive(try XCTUnwrap(URL(string: "agremote://open?instance=windows&conversation=main")))
        try await until { !store.loading }
        XCTAssertEqual(store.scope?.conversation, "side-known")
        XCTAssertEqual(store.pendingRoute?.conversation, "main")
        store.resumePendingNavigation(); XCTAssertEqual(store.scope?.conversation, "side-known")
        var idle = AgentUpdate(); idle.conversationID = "side-known"; idle.status = 1
        try remote.receivers["side-known"]?(idle)
        XCTAssertNil(store.pendingStop)
        store.resumePendingNavigation()
        try await until { store.scope?.conversation == "main" && store.streamConnected }
        XCTAssertNil(store.pendingRoute); XCTAssertEqual(remote.stops.count, 1)
    }
    func testBarkNeverOpensHiddenRootOrUnrelatedSubagent() async throws {
        let (store, remote) = try await make()
        var hidden = RemoteConversation(id: "hidden", title: "Hidden internal conversation", stepCount: 0)
        hidden.hiddenFromMainList = true; remote.catalogs["windows"]?.append(hidden)
        store.open("main"); try await until { store.streamConnected }
        for id in ["hidden", "subagent"] {
            store.receive(try XCTUnwrap(URL(string: "agremote://open?instance=windows&conversation=" + id)))
            try await until { !store.loading }
            store.resumePendingNavigation()
            XCTAssertEqual(store.scope?.conversation, "main")
            XCTAssertEqual(store.pendingRoute?.conversation, id)
            XCTAssertFalse(remote.subscriptions.contains { $0.conversation == id })
            store.clearRoute()
        }
    }
    func testRemovedParentAssociationCannotBeRevivedByOldChildSummaryOrBark() async throws {
        let (store, remote) = try await make()
        store.open("main"); try await until { store.streamConnected }
        XCTAssertTrue(store.chatOptions.contains { $0.id == "side-known" })
        var catalog = try XCTUnwrap(remote.catalogs["windows"])
        let mainIndex = try XCTUnwrap(catalog.firstIndex { $0.id == "main" })
        catalog[mainIndex].sideQuestionIDs.removeAll { $0 == "side-known" }
        catalog[mainIndex].sideQuestionTitles.removeValue(forKey: "side-known")
        remote.catalogs["windows"] = catalog
        try remote.summaryReceivers["windows"]?(catalog)
        XCTAssertTrue(store.allConversations.contains { $0.id == "side-known" })
        XCTAssertFalse(store.chatOptions.contains { $0.id == "side-known" })
        store.switchChat("side-known"); XCTAssertEqual(store.scope?.conversation, "main")
        store.receive(try XCTUnwrap(URL(string: "agremote://open?instance=windows&conversation=side-known")))
        try await until { !store.loading }
        store.resumePendingNavigation()
        XCTAssertEqual(store.scope?.conversation, "main")
        XCTAssertEqual(store.pendingRoute?.conversation, "side-known")
        XCTAssertFalse(remote.subscriptions.contains { $0.conversation == "side-known" })
    }
    func testCrossComputerBarkWaitsForStopConfirmationBeforeRefreshingAndSwitching() async throws {
        let (store, remote) = try await make()
        remote.instanceIDs.append("other")
        var other = RemoteConversation(id: "other-main", title: "Other parent", stepCount: 0)
        other.sideQuestionIDs = ["other-side"]; other.sideQuestionTitles = ["other-side": "Other side chat"]
        remote.catalogs["other"] = [other]
        store.refresh(force: true); try await until { !store.loading && store.instances.count == 2 }
        remote.statuses["side-known"] = 2
        store.open("side-known"); try await until { store.streamConnected }
        store.stop(); try await until { !store.mutationBusy && store.pendingStop?.phase == .waiting }
        let catalogCount = remote.summarySubscriptions.count
        store.receive(try XCTUnwrap(URL(string: "agremote://open?instance=other&conversation=other-side")))
        XCTAssertFalse(store.loading)
        XCTAssertEqual(remote.summarySubscriptions.count, catalogCount)
        XCTAssertEqual(store.instanceID, "windows"); XCTAssertEqual(store.scope?.conversation, "side-known")
        XCTAssertEqual(store.pendingRoute?.instance, "other")
        // A separate explicit refresh while the route is pending must also respect the stop guard.
        store.refresh(force: true); try await until { !store.loading }
        XCTAssertEqual(store.instanceID, "windows"); XCTAssertNotNil(store.pendingStop)
        XCTAssertEqual(store.scope?.conversation, "side-known")
        store.resumePendingNavigation(); XCTAssertEqual(store.instanceID, "windows")
        var idle = AgentUpdate(); idle.conversationID = "side-known"; idle.status = 1
        try remote.receivers["side-known"]?(idle)
        store.resumePendingNavigation()
        try await until { store.scope?.instance == "other" && store.scope?.conversation == "other-side" && store.streamConnected }
        XCTAssertNil(store.pendingRoute); XCTAssertTrue(store.isSideChat)
        XCTAssertEqual(store.sideChatRootID, "other-main")
        XCTAssertEqual(remote.summarySubscriptions.last, "other")
        XCTAssertEqual(remote.stops.count, 1)
    }
    func testOfflineBarkTargetAndEmptyComputerListCannotClearUnconfirmedStop() async throws {
        let (store, remote) = try await make()
        remote.statuses["side-known"] = 2
        store.open("side-known"); try await until { store.streamConnected }
        store.draft.text = "preserve this while stop is unconfirmed"
        store.stop(); try await until { !store.mutationBusy && store.pendingStop?.phase == .waiting }
        let originalScope = store.scope, originalStop = store.pendingStop, catalogCount = remote.summarySubscriptions.count
        store.receive(try XCTUnwrap(URL(string: "agremote://open?instance=offline-computer&conversation=offline-side")))
        XCTAssertFalse(store.loading)
        // Test both an absent target and a completely empty response after all computers go offline.
        for available in [["windows"], []] {
            remote.instanceIDs = available
            store.refresh(force: true); try await until { !store.loading }
            store.resumePendingNavigation()
            XCTAssertEqual(store.scope, originalScope)
            XCTAssertEqual(store.instanceID, "windows")
            XCTAssertEqual(store.pendingStop, originalStop)
            XCTAssertEqual(store.pendingRoute?.instance, "offline-computer")
            XCTAssertEqual(store.pendingRoute?.conversation, "offline-side")
            XCTAssertEqual(store.draft.text, "preserve this while stop is unconfirmed")
            XCTAssertEqual(store.state.status, 2)
            XCTAssertFalse(store.canSwitchChat)
            XCTAssertEqual(remote.summarySubscriptions.count, catalogCount)
        }
        XCTAssertEqual(remote.stops.count, 1)
    }
    func testForegroundResubscribesCatalogAndFindsNewSideChatWithoutLeavingCurrentConversation() async throws {
        let (store, remote) = try await make()
        store.open("main"); try await until { store.streamConnected }
        store.draft.text = "keep this draft while backgrounded"
        let subscriptions = remote.summarySubscriptions.count
        store.setActive(false)
        var catalog = try XCTUnwrap(remote.catalogs["windows"])
        let parentIndex = try XCTUnwrap(catalog.firstIndex { $0.id == "main" })
        catalog[parentIndex].sideQuestionIDs.append("side-created-on-pc")
        catalog[parentIndex].sideQuestionTitles["side-created-on-pc"] = "Created on PC while phone was away"
        remote.catalogs["windows"] = catalog
        XCTAssertFalse(store.chatOptions.contains { $0.id == "side-created-on-pc" })
        store.setActive(true)
        try await until { store.streamConnected && remote.summarySubscriptions.count > subscriptions && store.chatOptions.contains { $0.id == "side-created-on-pc" } }
        XCTAssertEqual(store.scope?.conversation, "main")
        XCTAssertEqual(store.draft.text, "keep this draft while backgrounded")
        store.switchChat("side-created-on-pc")
        try await until { store.streamConnected && store.scope?.conversation == "side-created-on-pc" }
        XCTAssertEqual(store.title, "Created on PC while phone was away")
    }
    func testRemovedCurrentChildKeepsSideIdentityAndUsesChildStopProbeUntilReturningToParent() async throws {
        let (store, remote) = try await make(stopCheckDelays: [0])
        remote.statuses["side-known"] = 2
        remote.firstStateHandler = { conversation in var update = AgentUpdate(); update.conversationID = conversation; update.status = 1; return update }
        store.open("side-known"); try await until { store.streamConnected }
        store.draft.text = "retain draft in the open side chat"
        var catalog = try XCTUnwrap(remote.catalogs["windows"])
        let parentIndex = try XCTUnwrap(catalog.firstIndex { $0.id == "main" })
        catalog[parentIndex].sideQuestionIDs.removeAll { $0 == "side-known" }
        catalog[parentIndex].sideQuestionTitles.removeValue(forKey: "side-known")
        catalog.removeAll { $0.id == "side-known" }
        remote.catalogs["windows"] = catalog
        try remote.summaryReceivers["windows"]?(catalog)
        XCTAssertEqual(store.scope?.conversation, "side-known")
        XCTAssertEqual(store.sideChatRootID, "main"); XCTAssertTrue(store.isSideChat)
        XCTAssertEqual(store.title, "侧边聊天")
        XCTAssertFalse(store.chatOptions.contains { $0.id == "side-known" })
        XCTAssertTrue(store.chatOptions.contains { $0.id == "main" && $0.isMain })
        XCTAssertEqual(store.draft.text, "retain draft in the open side chat")
        store.stop(); try await until { !store.mutationBusy && store.pendingStop == nil }
        XCTAssertEqual(remote.firstStateCalls.map(\.conversation), ["side-known"])
        XCTAssertEqual(remote.listCalls, 0)
        store.switchChat("main"); try await until { store.streamConnected }
        XCTAssertFalse(store.isSideChat)
        store.switchChat("side-known"); XCTAssertEqual(store.scope?.conversation, "main")
    }
}

@MainActor
private final class SideChatRemote: RemoteClient {
    var instanceIDs = ["windows"]
    var catalogs: [String: [RemoteConversation]] = [:]
    var statuses: [String: Int32] = [:]
    var receivers: [String: (AgentUpdate) throws -> Void] = [:]
    var summaryReceivers: [String: ([RemoteConversation]) throws -> Void] = [:]
    var summarySubscriptions: [String] = []
    var subscriptions: [(instance: String, conversation: String)] = []
    var cancelledConversations: [String] = []
    var sent: [(instance: String, request: Agremote_Validation_SendRequest)] = []
    var stops: [(instance: String, conversation: String)] = []
    var sendGate: (() async -> Void)?
    var stopGate: (() async -> Void)?
    var firstStateHandler: ((String) async -> AgentUpdate)?
    var firstStateCalls: [(instance: String, conversation: String)] = []
    var listCalls = 0
    func listInstances() async throws -> [WireInstance] {
        instanceIDs.map { id in var value = WireInstance(); value.uuid = id; value.metadata.name = "Synthetic " + id; return value }
    }
    func listConversations(instance: String) async throws -> [RemoteConversation] { listCalls += 1; return catalogs[instance] ?? [] }
    func subscribeConversations(instance: String, receive: @escaping ([RemoteConversation]) throws -> Void) async throws {
        summarySubscriptions.append(instance)
        summaryReceivers[instance] = receive
        try receive(catalogs[instance] ?? [])
        try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    func projects(instance: String) async throws -> [RemoteProject] { [] }
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels { .init() }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse {
        var value = Agremote_Validation_HistoryResponse()
        value.trajectory.cascadeID = conversation; value.trajectory.trajectoryID = "trajectory-" + conversation
        value.status = statuses[conversation] ?? 1
        return value
    }
    func firstState(instance: String, conversation: String) async throws -> AgentUpdate {
        firstStateCalls.append((instance, conversation))
        return await firstStateHandler?(conversation) ?? snapshot(conversation)
    }
    func subscribe(instance: String, conversation: String, receive: @escaping (AgentUpdate) throws -> Void) async throws {
        subscriptions.append((instance, conversation)); receivers[conversation] = receive
        try receive(snapshot(conversation))
        do { try await Task.sleep(nanoseconds: 60_000_000_000) }
        catch { cancelledConversations.append(conversation); throw error }
    }
    private func snapshot(_ conversation: String) -> AgentUpdate {
        var value = AgentUpdate(); value.conversationID = conversation; value.trajectoryID = "trajectory-" + conversation
        value.status = statuses[conversation] ?? 1
        value.mainTrajectoryUpdate.stepsUpdate = .init()
        return value
    }
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws {
        sent.append((instance, request)); await sendGate?()
    }
    func stop(instance: String, conversation: String) async throws {
        stops.append((instance, conversation)); await stopGate?()
    }
}
