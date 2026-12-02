import XCTest
import UIKit
@testable import AntigravityRemote

final class ConversationCacheTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10000)
    private func scope(_ id: String, account: String = "account", instance: String = "pc") -> ConversationScope {
        .init(account: account, instance: instance, conversation: id)
    }
    private func state(_ count: Int = 4, trajectory: String = "trajectory", size: Int = 10) -> ConversationState {
        var state = ConversationState(); state.trajectoryID = trajectory; state.total = UInt32(count); state.status = 1
        for index in 0..<count { var step = AgentStep(); step.plannerResponse.response = String(repeating: "x", count: size); state.steps[UInt32(index)] = step }
        return state
    }
    func testCacheSeparatesAccountsComputersAndConversations() {
        var cache = ConversationCache()
        cache.insert(state(), scope: scope("a"), scroll: .init(anchor: 1, nearBottom: false), observedAt: now, now: now)
        XCTAssertNotNil(cache.value(for: scope("a"), now: now))
        XCTAssertNil(cache.value(for: scope("b"), now: now))
        XCTAssertNil(cache.value(for: scope("a", account: "other"), now: now))
        XCTAssertNil(cache.value(for: scope("a", instance: "other"), now: now))
    }
    func testLRUHitsRefreshEvictionOrderButDoNotExtendDataLifetime() {
        var cache = ConversationCache(maximumEntries: 2, lifetime: 60)
        cache.insert(state(), scope: scope("a"), scroll: .init(), observedAt: now, now: now)
        cache.insert(state(), scope: scope("b"), scroll: .init(), observedAt: now, now: now)
        _ = cache.value(for: scope("a"), now: now.addingTimeInterval(30))
        cache.insert(state(), scope: scope("c"), scroll: .init(), observedAt: now, now: now.addingTimeInterval(30))
        XCTAssertNil(cache.value(for: scope("b"), now: now.addingTimeInterval(30)))
        XCTAssertNotNil(cache.value(for: scope("a"), now: now.addingTimeInterval(59)))
        XCTAssertNil(cache.value(for: scope("a"), now: now.addingTimeInterval(60)))
        XCTAssertEqual(cache.count, 0)
    }
    func testCountByteAndStepLimitsIncludeArtifactsAndDiffs() {
        var cache = ConversationCache(maximumEntries: 6, maximumBytes: 6000, perEntryBytes: 5000, maximumSteps: 3)
        var value = state(20, size: 100)
        value.artifacts[0] = .with { $0.content = String(repeating: "a", count: 100000) }
        value.diffs[0] = .with { $0.originalContent = String(repeating: "b", count: 100000) }
        for id in ["a", "b", "c"] { cache.insert(value, scope: scope(id), scroll: .init(), observedAt: now, now: now) }
        XCTAssertLessThanOrEqual(cache.byteCount, 6000)
        for entry in cache.entries.values {
            XCTAssertLessThanOrEqual(entry.state.steps.count, 3)
            XCTAssertTrue(entry.state.artifacts.isEmpty); XCTAssertTrue(entry.state.diffs.isEmpty)
        }
        var tooLarge = ConversationCache(perEntryBytes: 100)
        tooLarge.insert(state(1, size: 100000), scope: scope("large"), scroll: .init(), observedAt: now, now: now)
        XCTAssertEqual(tooLarge.count, 0)
    }
    func testReadingAnchorNeighborhoodSurvivesTailTrimming() throws {
        var cache = ConversationCache(maximumSteps: 20)
        cache.insert(state(500), scope: scope("a"), scroll: .init(anchor: 7, nearBottom: false), observedAt: now, now: now)
        let entry = try XCTUnwrap(cache.value(for: scope("a"), now: now))
        XCTAssertNotNil(entry.state.steps[7]); XCTAssertEqual(entry.scroll.anchor, 7); XCTAssertFalse(entry.scroll.nearBottom)
        XCTAssertLessThanOrEqual(entry.state.steps.count, 20)
    }
    func testScrollUpdatesAreScopedAndClearDoesNotPersistContent() {
        var cache = ConversationCache()
        cache.insert(state(), scope: scope("a"), scroll: .init(), observedAt: now, now: now)
        cache.updateScroll(.init(anchor: 2, nearBottom: false), for: scope("a"))
        cache.updateScroll(.init(anchor: 1, nearBottom: false), for: scope("b"))
        XCTAssertEqual(cache.value(for: scope("a"), now: now)?.scroll.anchor, 2)
        cache.removeAll(); XCTAssertEqual(cache.count, 0); XCTAssertEqual(cache.byteCount, 0)
    }
    func testFreshTailKeepsEarlierHistoryButNeverOverwritesFreshRowsOrKeepsTruncation() {
        let previous = state(200)
        var fresh = ConversationState(); fresh.trajectoryID = "trajectory"; fresh.total = 160; fresh.status = 1
        fresh.steps[150] = .with { $0.plannerResponse.response = "fresh" }
        fresh.steps[159] = .with { $0.plannerResponse.response = "last" }
        let result = ConversationCache.retainingEarlierPages(from: previous, in: fresh)
        XCTAssertEqual(result.steps[149]?.plannerResponse.response, previous.steps[149]?.plannerResponse.response)
        XCTAssertEqual(result.steps[150]?.plannerResponse.response, "fresh")
        XCTAssertNil(result.steps[151], "Unmentioned cached tail entries must not revive after a new snapshot")
        XCTAssertNil(result.steps[160]); XCTAssertEqual(result.total, 160)
    }
    func testFreshWaitingStepOutsideTailCannotEraseHistoryOrBeOverwrittenByCache() {
        let previous = state(200)
        var fresh = ConversationState(); fresh.trajectoryID = "trajectory"; fresh.total = 200
        fresh.steps[150] = .with { $0.plannerResponse.response = "tail" }
        fresh.steps[0] = .with { $0.status = 9; $0.plannerResponse.response = "fresh waiting content" }
        let merged = ConversationCache.retainingEarlierPages(from: previous, in: fresh, tailStart: 150)
        XCTAssertNotNil(merged.steps[10]); XCTAssertEqual(merged.steps[0]?.plannerResponse.response, "fresh waiting content")
        XCTAssertEqual(merged.steps[0]?.status, 9)
    }
    func testChangedOrUnknownTrajectoryAndEmptyFreshSnapshotNeverRestoreOldRows() {
        let previous = state()
        for id in ["", "different", "trajectory"] {
            var fresh = ConversationState(); fresh.trajectoryID = id; fresh.total = 0
            XCTAssertTrue(ConversationCache.retainingEarlierPages(from: previous, in: fresh).steps.isEmpty)
        }
        var fresh = state(1, trajectory: "different"); fresh.steps[0]?.plannerResponse.response = "replacement"
        let result = ConversationCache.retainingEarlierPages(from: previous, in: fresh)
        XCTAssertEqual(result.steps.count, 1); XCTAssertEqual(result.steps[0]?.plannerResponse.response, "replacement")
    }
    func testFutureClockAndUnknownTrajectoryCannotProduceReusableEntry() {
        var cache = ConversationCache()
        cache.insert(state(), scope: scope("future"), scroll: .init(), observedAt: now.addingTimeInterval(1), now: now)
        cache.insert(state(1, trajectory: ""), scope: scope("unknown"), scroll: .init(), observedAt: now, now: now)
        XCTAssertEqual(cache.count, 0)
    }
}

@MainActor
final class CachedSessionTests: XCTestCase {
    private var stores: [SessionStore] = []
    private var folders: [URL] = []
    private var suites: [String] = []
    override func tearDown() {
        stores.forEach { $0.setActive(false); $0.closeConversation(); $0.clearConversationCache() }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        super.tearDown()
    }
    private func make() async throws -> (SessionStore, CacheRemote) {
        let id = UUID().uuidString, cookies = TestCookieStorage()
        cookies.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=cache-synthetic-\(id); Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: cookies, vault: TestCredentialStorage())
        try await auth.synchronize(); auth.markVerified()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id); folders.append(folder)
        suites.append(id)
        let client = CacheRemote()
        let store = SessionStore(auth: auth, client: client, drafts: DraftStore(directory: folder), defaults: UserDefaults(suiteName: id)!)
        stores.append(store); store.refresh(); try await until { !store.loading && store.instanceID == "pc" }
        return (store, client)
    }
    private func until(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 { if predicate() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Cache fixture did not settle", file: file, line: line)
    }
    func testSwitchImmediatelyRestoresCachedTranscriptScrollAndDraftBeforeNetwork() async throws {
        let (store, client) = try await make()
        store.open("main"); try await until { store.streamConnected }
        let mainScope = try XCTUnwrap(store.scope)
        store.saveScrollPosition(.init(anchor: 0, nearBottom: false), for: mainScope)
        store.draft.text = "main draft"
        store.switchChat("side"); try await until { store.streamConnected }
        store.draft.text = "side draft"
        client.withhold.insert("main")
        store.switchChat("main")
        XCTAssertEqual(store.path, ["main"])
        XCTAssertEqual(store.state.steps[0]?.plannerResponse.response, "main-0")
        XCTAssertTrue(store.showingCachedState); XCTAssertFalse(store.streamConnected)
        XCTAssertEqual(store.scrollPosition, .init(anchor: 0, nearBottom: false)); XCTAssertEqual(store.draft.text, "main draft")
        try await until { client.subscriptions.filter { $0 == "main" }.count == 2 }
        try client.emit("main")
        XCTAssertFalse(store.showingCachedState); XCTAssertTrue(store.streamConnected)
        XCTAssertEqual(store.scrollPosition.anchor, 0)
        store.switchChat("side")
        XCTAssertEqual(store.draft.text, "side draft"); XCTAssertTrue(store.showingCachedState)
    }
    func testOldCallbackAndLateScrollUpdateCannotCorruptNewScope() async throws {
        let (store, client) = try await make()
        store.open("main"); try await until { store.streamConnected }
        let old = try XCTUnwrap(client.receivers["main"]), scope = try XCTUnwrap(store.scope)
        store.switchChat("side"); try await until { store.streamConnected }
        var stale = client.update("main"); stale.trajectoryID = "stale"
        try old(stale); store.saveScrollPosition(.init(anchor: 0, nearBottom: false), for: scope)
        XCTAssertEqual(store.state.trajectoryID, "trajectory-side"); XCTAssertEqual(store.scrollPosition, .init())
        client.withhold.insert("main"); store.switchChat("main")
        XCTAssertEqual(store.scrollPosition.anchor, 0)
    }
    func testCachedHeaderOnlyUpdateKeepsSyncingUntilFreshStepsArrive() async throws {
        let (store, client) = try await make()
        store.open("main"); try await until { store.streamConnected }
        store.switchChat("side"); try await until { store.streamConnected }
        client.withhold.insert("main"); store.switchChat("main")
        try await until { client.subscriptions.filter { $0 == "main" }.count == 2 }
        var header = AgentUpdate(); header.conversationID = "main"; header.trajectoryID = "trajectory-main"; header.status = 1
        try client.receivers["main"]?(header)
        XCTAssertTrue(store.showingCachedState)
        XCTAssertTrue(store.connecting, "Receiving metadata alone must not end cached transcript synchronization")
        XCTAssertFalse(store.state.steps.isEmpty)
        try client.emit("main")
        XCTAssertFalse(store.showingCachedState); XCTAssertFalse(store.connecting); XCTAssertTrue(store.streamConnected)
    }
    func testCachedWaitingApprovalCannotSubmitUntilThatExactStepIsFresh() async throws {
        let (store, client) = try await make()
        var step = AgentStep(); step.status = 9; step.requestedInteraction.runCommand = .init(); step.runCommand.commandLine = "echo synthetic"
        client.steps["main"] = [0: step, 1: .with { $0.plannerResponse.response = "tail" }]
        store.open("main"); try await until { store.streamConnected }
        store.switchChat("side"); try await until { store.streamConnected }
        client.withhold.insert("main"); store.switchChat("main")
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: step)
        store.approve(ticket, answer: .runCommand(.init())); XCTAssertEqual(client.approvals, 0)
        try await until { client.subscriptions.filter { $0 == "main" }.count == 2 }
        client.tailOnly = true; try client.emit("main")
        XCTAssertFalse(store.showingCachedState); XCTAssertNotNil(store.state.steps[0])
        store.approve(ticket, answer: .runCommand(.init())); XCTAssertEqual(client.approvals, 0)
        client.tailOnly = false; try client.emit("main")
        store.approve(ticket, answer: .runCommand(.init()))
        try await until { !store.mutationBusy }
        XCTAssertEqual(client.approvals, 1)
    }
    func testCacheOnlySendAndStopWaitForLiveSnapshot() async throws {
        let (store, client) = try await make()
        client.status = 2; store.open("main"); try await until { store.streamConnected }
        store.switchChat("side"); try await until { store.streamConnected }
        client.withhold.insert("main"); store.switchChat("main"); store.draft.text = "still draft"
        store.send(); store.stop()
        XCTAssertEqual(client.sends, 0); XCTAssertEqual(client.stops, 0)
        XCTAssertEqual(store.draft.text, "still draft"); XCTAssertNil(store.draft.pendingMessageID)
    }
    func testHistoryCannotMarkDifferingRetainedCachedApprovalFresh() async throws {
        let (store, client) = try await make()
        var original = AgentStep(); original.status = 9; original.requestedInteraction.runCommand = .init()
        original.runCommand.commandLine = "echo original"
        client.totalLength = 3
        client.steps["main"] = [0: original, 2: .with { $0.plannerResponse.response = "tail" }]
        store.open("main"); try await until { store.streamConnected }
        store.switchChat("side"); try await until { store.streamConnected }
        client.withhold.insert("main"); store.switchChat("main")
        try await until { client.subscriptions.filter { $0 == "main" }.count == 2 }
        client.tailOnly = true; try client.emit("main")
        let ticket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: original)
        var changed = original; changed.runCommand.commandLine = "echo changed"
        client.steps["main"]?[0] = changed
        client.steps["main"]?[1] = .with { $0.plannerResponse.response = "historical row" }
        store.loadMore(); try await until { !store.pageLoading }
        XCTAssertEqual(store.state.steps[0], original, "Historical slices retain existing display rows")
        XCTAssertNotNil(store.state.steps[1])
        store.approve(ticket, answer: .runCommand(.init()))
        XCTAssertFalse(store.mutationBusy, "A different historical payload must not authorize cached approval preflight")
        XCTAssertEqual(client.approvals, 0)
        XCTAssertEqual(store.notice, "此请求尚未完成实时核对，请等待同步后再处理。")
    }
    func testFreshDifferentTrajectoryReplacesCachedState() async throws {
        let (store, client) = try await make()
        store.open("main"); try await until { store.streamConnected }
        store.switchChat("side"); try await until { store.streamConnected }
        client.withhold.insert("main"); store.switchChat("main")
        try await until { client.subscriptions.filter { $0 == "main" }.count == 2 }
        var replacement = client.update("main"); replacement.trajectoryID = "new-trajectory"
        replacement.mainTrajectoryUpdate.stepsUpdate.indices = [1]; replacement.mainTrajectoryUpdate.stepsUpdate.steps = [.with { $0.plannerResponse.response = "new row" }]
        try client.receivers["main"]?(replacement)
        XCTAssertNil(store.state.steps[0]); XCTAssertEqual(store.state.steps[1]?.plannerResponse.response, "new row")
        XCTAssertFalse(store.showingCachedState)
    }
    func testMemoryWarningClearsInactiveCacheAndLoginClearsAllCachedHistory() async throws {
        let (store, client) = try await make()
        store.open("main"); try await until { store.streamConnected }
        store.switchChat("side"); try await until { store.streamConnected }
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(store.state.steps.isEmpty, "Memory pressure must not erase the visible transcript")
        client.withhold.insert("main"); store.switchChat("main")
        XCTAssertTrue(store.state.steps.isEmpty); XCTAssertFalse(store.showingCachedState)
        try await until { client.subscriptions.filter { $0 == "main" }.count == 2 }
        client.withhold.remove("main")
        try client.emit("main"); XCTAssertTrue(store.streamConnected)
        store.beginLogin(); XCTAssertNil(store.scope)
        store.showsLogin = false; store.refresh(); try await until { !store.loading }
        client.withhold.insert("main"); store.open("main")
        XCTAssertTrue(store.state.steps.isEmpty); XCTAssertFalse(store.showingCachedState)
    }
}

@MainActor
private final class CacheRemote: RemoteClient {
    var receivers: [String: (AgentUpdate) throws -> Void] = [:]
    var subscriptions: [String] = []
    var withhold: Set<String> = []
    var steps: [String: [UInt32: AgentStep]] = [:]
    var tailOnly = false
    var totalLength: UInt32 = 2
    var status: Int32 = 1
    var sends = 0, stops = 0, approvals = 0
    func listInstances() async throws -> [WireInstance] { [.with { $0.uuid = "pc" }] }
    func listConversations(instance: String) async throws -> [RemoteConversation] {
        var main = RemoteConversation(id: "main", title: "Main", stepCount: 2); main.sideQuestionIDs = ["side"]
        var side = RemoteConversation(id: "side", title: "Side", stepCount: 2); side.trajectoryType = 22; side.parentConversationID = "main"
        return [main, side]
    }
    func update(_ id: String) -> AgentUpdate {
        let content = steps[id] ?? [0: .with { $0.plannerResponse.response = id + "-0" }, 1: .with { $0.plannerResponse.response = id + "-1" }]
        var update = AgentUpdate(); update.conversationID = id; update.trajectoryID = "trajectory-" + id; update.status = status
        let selected = content.filter { !tailOnly || $0.key > 0 }.sorted { $0.key < $1.key }
        update.mainTrajectoryUpdate.stepsUpdate.indices = selected.map(\.key)
        update.mainTrajectoryUpdate.stepsUpdate.steps = selected.map(\.value)
        update.mainTrajectoryUpdate.stepsUpdate.totalLength = totalLength
        return update
    }
    func emit(_ id: String) throws { try receivers[id]?(update(id)) }
    func subscribe(instance: String, conversation: String, receive: @escaping (AgentUpdate) throws -> Void) async throws {
        subscriptions.append(conversation); receivers[conversation] = receive
        if !withhold.contains(conversation) { try receive(update(conversation)) }
        try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse { .init() }
    func firstState(instance: String, conversation: String) async throws -> AgentUpdate { update(conversation) }
    func historySlice(instance: String, conversation: String, range: Range<UInt32>) async throws -> AgentUpdate {
        let saved = tailOnly; tailOnly = false; var value = update(conversation); tailOnly = saved
        let indices = value.mainTrajectoryUpdate.stepsUpdate.indices, values = value.mainTrajectoryUpdate.stepsUpdate.steps
        let selected = zip(indices, values).filter { range.contains($0.0) }
        value.mainTrajectoryUpdate.stepsUpdate.indices = selected.map(\.0); value.mainTrajectoryUpdate.stepsUpdate.steps = selected.map(\.1)
        return value
    }
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws { sends += 1 }
    func stop(instance: String, conversation: String) async throws { stops += 1 }
    func interact(instance: String, conversation: String, interaction: Agremote_Validation_Interaction) async throws { approvals += 1 }
}
