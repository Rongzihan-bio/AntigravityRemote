import XCTest
@testable import AntigravityRemote

@MainActor
final class NativeStateTests: XCTestCase {
    func testNativeRoutesPreserveParametersAndRejectAmbiguity() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let settings = AppSettings(defaults: defaults)
        let route = try NativeRoute.parse(URL(string: "agremote://open?instance=win&conversation=c%2F1&reload=1")!, settings: settings)
        XCTAssertEqual(route.instance, "win")
        XCTAssertEqual(route.conversation, "c/1")
        XCTAssertTrue(route.reload)
        XCTAssertNil(route.externalURL)
        XCTAssertEqual(try NativeRoute.parse(URL(string: "agremote://open")!, settings: settings), NativeRoute())
        XCTAssertThrowsError(try NativeRoute.parse(URL(string: "agremote://open?instance=a&instance=b")!, settings: settings))
        XCTAssertEqual(try NativeRoute.parse(URL(string: "agremote://open?url=https%3A%2F%2Fantigravity.google.com%2Fr%2Fwin")!, settings: settings).instance, "win")
        XCTAssertNotNil(try NativeRoute.parse(URL(string: "agremote://open?url=https%3A%2F%2Fexample.com")!, settings: settings).externalURL)
        XCTAssertThrowsError(try NativeRoute.parse(URL(string: "agremote://open?instance=wrong&url=https%3A%2F%2Fantigravity.google.com%2Fr%2Fwin")!, settings: settings))
    }

    func testColdUnauthenticatedRouteSurvivesStoreRecreation() throws {
        let suite = "native-route-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(auth: AuthSessionManager(), client: FakeRemote(), defaults: defaults)
        store.receive(URL(string: "agremote://open?conversation=c&instance=win")!)
        store.receive(URL(string: "agremote://open")!)
        let restored = SessionStore(auth: AuthSessionManager(), client: FakeRemote(), defaults: defaults)
        XCTAssertEqual(restored.pendingRoute?.conversation, "c")
        XCTAssertEqual(restored.pendingRoute?.instance, "win")
        XCTAssertFalse(restored.loading)
    }

    func testLateCancelledRequestCannotReplaceNewSelection() async throws {
        let fake = FakeRemote()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = ConnectionDiagnosticsStore(auth: verifiedAuth(), client: fake, defaults: defaults)
        store.refresh()
        await idle(store)
        XCTAssertEqual(store.instances.count, 2)
        store.selectInstance("slow")
        for _ in 0..<10 { await Task.yield() }
        store.selectInstance("fast")
        await idle(store)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(store.selectedInstance, "fast")
        XCTAssertEqual(store.conversations.map(\.id), ["fast-conversation"])
        XCTAssertNil(store.history)
    }

    func testReadonlyChecksAndCancellation() async throws {
        let fake = FakeRemote()
        let store = ConnectionDiagnosticsStore(auth: verifiedAuth(), client: fake, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        store.refresh(); await idle(store)
        store.selectInstance("fast"); await idle(store)
        store.selectConversation("fast-conversation"); await idle(store)
        XCTAssertTrue(store.checks.allSatisfy { $0.result == .passed })
        XCTAssertEqual(store.history?.trajectory.cascadeID, "fast-conversation")
        store.refresh(); await idle(store)
        XCTAssertEqual(store.history?.trajectory.cascadeID, "fast-conversation")
        XCTAssertTrue(store.checks.allSatisfy { $0.result == .passed })
        store.selectInstance("slow")
        store.cancel()
        try await Task.sleep(nanoseconds: 130_000_000)
        XCTAssertFalse(store.busy)
        XCTAssertFalse(store.checks.contains { $0.result == .running })
        store.credentialsChanged()
        XCTAssertNil(store.history)
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertNil(store.selectedConversation)
    }

    func testKeychainRoundTripAndExplicitDeletion() throws {
        let vault = CredentialVault(service: "com.local.antigravity.remote.tests." + UUID().uuidString)
        defer { try? vault.clear() }
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-test-only; Domain=.google.com; Path=/; Secure; HttpOnly"], for: RemoteService.url)[0]
        XCTAssertTrue(cookie.isHTTPOnly)
        try vault.save([cookie])
        XCTAssertEqual(try vault.load().first?.cookie?.value, cookie.value)
        XCTAssertEqual(try vault.load().first?.cookie?.isSecure, true)
        XCTAssertEqual(try vault.load().first?.cookie?.isHTTPOnly, true)
        try vault.clear()
        XCTAssertTrue(try vault.load().isEmpty)
    }

    private func verifiedAuth() -> AuthSessionManager {
        let auth = AuthSessionManager(cookieStorage: TestCookieStorage(), vault: TestCredentialStorage())
        auth.markVerified(); return auth
    }

    private func idle(_ store: ConnectionDiagnosticsStore) async {
        for _ in 0..<200 {
            if !store.busy { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Store did not become idle")
    }
}

@MainActor
private final class FakeRemote: RemoteClient {
    func listInstances() async throws -> [WireInstance] {
        ["slow", "fast"].map { id in var instance = WireInstance(); instance.uuid = id; return instance }
    }
    func listConversations(instance: String) async throws -> [RemoteConversation] {
        if instance == "slow" {
            // Deliberately ignore cancellation to model a late completion from a transport.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { continuation.resume() }
            }
        }
        return [RemoteConversation(id: instance + "-conversation", title: "Synthetic", stepCount: 1)]
    }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse {
        var response = Agremote_Validation_HistoryResponse()
        response.trajectory.cascadeID = conversation
        return response
    }
    func firstState(instance: String, conversation: String) async throws -> Agremote_Validation_StateUpdate {
        var state = Agremote_Validation_StateUpdate(); state.conversationID = conversation; return state
    }
}
