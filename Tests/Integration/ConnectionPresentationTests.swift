import XCTest
@testable import AntigravityRemote

@MainActor
final class ConnectionPresentationTests: XCTestCase {
    func testSettingsMapsEveryAuthStateToOneUnambiguousActionGroup() {
        let cases: [(AuthSessionManager.State, String, ConnectionPresentation.Indicator, [ConnectionPresentation.Action])] = [
            (.restoring, "正在恢复登录…", .neutral, []),
            (.needsLogin, "未登录", .neutral, [.login]),
            (.expired, "登录已过期，请重新登录", .error, [.login]),
            (.available, "凭据已保存，待验证连接", .warning, [.sync, .switchLogin, .diagnostics]),
            (.verified, "已连接 Google 会话", .success, [.sync, .switchLogin, .diagnostics])
        ]
        for (state, title, indicator, actions) in cases {
            let presentation = ConnectionPresentation(state: state)
            XCTAssertEqual(presentation.title, title)
            XCTAssertEqual(presentation.indicator, indicator)
            XCTAssertEqual(presentation.actions, actions)
        }
    }
    func testLoginCookieReadinessIsNotMistakenForNativeVerification() {
        for state in [AuthSessionManager.State.restoring, .needsLogin, .expired] {
            let presentation = ConnectionPresentation(state: state)
            XCTAssertFalse(presentation.loginReady)
            XCTAssertEqual(presentation.loginTitle, "我已登录，验证连接")
            XCTAssertEqual(presentation.loginHint, "在上方完成 Google 登录后，点击下方按钮验证连接")
        }
        for state in [AuthSessionManager.State.available, .verified] {
            let presentation = ConnectionPresentation(state: state)
            XCTAssertTrue(presentation.loginReady)
            XCTAssertEqual(presentation.loginTitle, "完成并连接电脑")
            XCTAssertEqual(presentation.loginHint, "已检测到登录凭据")
        }
    }
    func testUnknownConversationStatusIsNotCompletedAndWaitingHasPriority() {
        XCTAssertEqual(ConversationPresentation(status: 0, waiting: false).title, "状态同步中")
        XCTAssertTrue(ConversationPresentation(status: 999, waiting: false).isUnknown)
        XCTAssertEqual(ConversationPresentation(status: 1, waiting: false).title, "已完成")
        for status in [Int32(2), 3, 4] { XCTAssertEqual(ConversationPresentation(status: status, waiting: false).title, "运行中") }
        XCTAssertEqual(ConversationPresentation(status: 0, waiting: true).title, "待处理")
        XCTAssertFalse(ConversationPresentation(status: 0, waiting: true).isUnknown)
    }
    func testDiagnosticsRejectUnauthenticatedChecksWithoutConsumingBarkRoute() async throws {
        let auth = AuthSessionManager(cookieStorage: TestCookieStorage(), vault: TestCredentialStorage())
        await auth.restore()
        let suite = "diagnostics-only-" + UUID().uuidString, remote = DiagnosticSpy()
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let route = try JSONEncoder().encode(NativeRoute(instance: "fixture", conversation: "fixture"))
        defaults.set(route, forKey: "native.pendingRoute")
        let store = ConnectionDiagnosticsStore(auth: auth, client: remote, defaults: defaults)
        store.refresh(); XCTAssertFalse(store.busy); XCTAssertEqual(remote.calls, 0)
        auth.markExpired(); store.refresh(); XCTAssertEqual(remote.calls, 0)
        XCTAssertTrue(ConnectionPresentation(state: auth.state).requiresLogin)
        auth.markVerified(); store.refresh()
        for _ in 0..<200 { if !store.busy { break }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(remote.calls, 1)
        XCTAssertEqual(defaults.data(forKey: "native.pendingRoute"), route, "Readonly diagnostics must never consume the main client's route")
        XCTAssertEqual(auth.state, .verified)
        store.cancel()
    }
}

@MainActor
private final class DiagnosticSpy: RemoteClient {
    var calls = 0
    func listInstances() async throws -> [WireInstance] { calls += 1; return [] }
    func listConversations(instance: String) async throws -> [RemoteConversation] { [] }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse { .init() }
    func firstState(instance: String, conversation: String) async throws -> AgentUpdate { .init() }
}
