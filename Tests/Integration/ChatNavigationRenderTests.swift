import XCTest
import SwiftUI
import Vision
@testable import AntigravityRemote

/// Production navigation and cached transcript UI. All accounts, replies and writes
/// are synthetic; these images do not claim a real device gesture was performed.
@MainActor
final class ChatNavigationRenderTests: XCTestCase {
    private var stores: [SessionStore] = []
    private var folders: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        stores.forEach { $0.setActive(false); $0.beginLogin(); $0.quota.reset() }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        super.tearDown()
    }
    private func make(messageCount: Int = 1) async throws -> (SessionStore, NavigationRenderRemote) {
        let id = UUID().uuidString, storage = TestCookieStorage()
        storage.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=navigation-render-\(id); Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: storage, vault: TestCredentialStorage())
        try await auth.synchronize(); auth.markVerified()
        let suite = "navigation-render-" + id, folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        folders.append(folder); suites.append(suite)
        let remote = NavigationRenderRemote()
        remote.messageCount = messageCount
        let store = SessionStore(auth: auth, client: remote, drafts: DraftStore(directory: folder), defaults: UserDefaults(suiteName: suite)!)
        stores.append(store); store.refresh()
        try await until { !store.loading && store.instanceID == "windows" && !store.availableModels.models.isEmpty }
        store.open("main"); try await until { store.streamConnected }
        return (store, remote)
    }
    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Navigation render fixture did not settle", file: file, line: line)
    }
    private func settle(_ controller: UIViewController) async throws {
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 320_000_000)
        controller.view.layoutIfNeeded()
    }
    private func snapshot(_ controller: UIViewController, name: String) throws {
        let image = screenshot(controller)
        XCTAssertGreaterThan(try XCTUnwrap(image.pngData()).count, 4000)
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func screenshot(_ controller: UIViewController) -> UIImage {
        UIGraphicsImageRenderer(size: controller.view.bounds.size).image { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
    }
    /// Check the rendered pixels, not just SessionStore's saved scroll metadata.
    private func visibleAnchor(_ controller: UIViewController, number: Int, file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.recognitionLanguages = ["en-US"]; request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: XCTUnwrap(screenshot(controller).cgImage), options: [:]).perform([request])
        let expected = String(format: "HISTORY%03d", number)
        let match = request.results?.first { observation in
            observation.topCandidates(1).first?.string.uppercased().filter { $0.isLetter || $0.isNumber }.contains(expected) == true
        }
        return try XCTUnwrap(match, "Saved message \(expected) must be physically visible in the transcript", file: file, line: line).boundingBox
    }
    private func rightEdges(_ window: UIWindow) -> [UIScreenEdgePanGestureRecognizer] {
        (window.gestureRecognizers ?? []).compactMap { $0 as? UIScreenEdgePanGestureRecognizer }.filter { $0.edges == .right }
    }

    func testProductionMainSideAndImmediateCachedReturnRenderWithScopedGesture() async throws {
        for dark in [false, true] {
            let (store, remote) = try await make()
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
            let controller = UIHostingController(rootView: NavigationRenderHost(store: store, dark: dark))
            window.overrideUserInterfaceStyle = dark ? .dark : .light
            window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.frame = window.bounds
            defer { window.endEditing(true); window.rootViewController = nil; window.isHidden = true }
            let appearance = dark ? "dark" : "light"
            try await settle(controller)
            XCTAssertEqual(rightEdges(window).count, 1)
            XCTAssertTrue(try XCTUnwrap(rightEdges(window).first).isEnabled)
            try snapshot(controller, name: "navigation-main-\(appearance)")

            store.draft.text = "主会话草稿"; store.flushDraft()
            withAnimation(.easeInOut(duration: 0.2)) { store.switchChat("side") }
            try await until { store.streamConnected && store.scope?.conversation == "side" }
            try await settle(controller)
            XCTAssertEqual(store.path, ["main"], "Main/side switching must retain the navigation host")
            XCTAssertEqual(rightEdges(window).count, 1)
            XCTAssertFalse(try XCTUnwrap(rightEdges(window).first).isEnabled)
            try snapshot(controller, name: "navigation-side-\(appearance)")

            store.draft.text = "侧边聊天草稿"; store.flushDraft()
            remote.holdSnapshots = ["main", "side"]
            withAnimation(.easeInOut(duration: 0.2)) { store.switchChat("main") }
            XCTAssertTrue(store.showingCachedState)
            XCTAssertFalse(store.state.steps.isEmpty, "Cached transcript must exist synchronously before the stream responds")
            XCTAssertEqual(store.draft.text, "主会话草稿")
            try await settle(controller)
            XCTAssertTrue(store.showingCachedState); XCTAssertTrue(store.connecting)
            XCTAssertTrue(try XCTUnwrap(rightEdges(window).first).isEnabled)
            try snapshot(controller, name: "navigation-main-cached-syncing-\(appearance)")

            withAnimation(.easeInOut(duration: 0.2)) { store.switchChat("side") }
            XCTAssertTrue(store.showingCachedState); XCTAssertFalse(store.state.steps.isEmpty)
            XCTAssertEqual(store.draft.text, "侧边聊天草稿")
            try await settle(controller)
            XCTAssertFalse(try XCTUnwrap(rightEdges(window).first).isEnabled)
            try snapshot(controller, name: "navigation-side-cached-syncing-\(appearance)")
            remote.holdSnapshots = []
            try await until { store.streamConnected && !store.showingCachedState }
        }
    }

    func testProductionEdgeRecognizerDisablesDuringWriteWithoutCreatingExtraRecognizers() async throws {
        let (store, remote) = try await make()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let controller = UIHostingController(rootView: NavigationRenderHost(store: store, dark: true))
        window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.frame = window.bounds
        defer { remote.holdSend = false; window.rootViewController = nil; window.isHidden = true }
        try await settle(controller)
        XCTAssertEqual(rightEdges(window).count, 1); XCTAssertTrue(try XCTUnwrap(rightEdges(window).first).isEnabled)
        remote.holdSend = true; store.draft.text = "synthetic write"; store.send()
        try await until { store.mutationBusy && remote.sendCount == 1 }
        try await settle(controller)
        XCTAssertEqual(rightEdges(window).count, 1); XCTAssertFalse(try XCTUnwrap(rightEdges(window).first).isEnabled)
        remote.holdSend = false; try await until { !store.mutationBusy }
        try await settle(controller)
        XCTAssertEqual(rightEdges(window).count, 1); XCTAssertTrue(try XCTUnwrap(rightEdges(window).first).isEnabled)
        window.rootViewController = nil
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(rightEdges(window).isEmpty, "Dismantled chat must not leave a window-wide gesture behind")
    }

    func testProductionTranscriptRestoresVisibleHistoryAnchorAndKeepsItWhenFreshTailArrives() async throws {
        let (store, remote) = try await make(messageCount: 30)
        let main = try XCTUnwrap(store.scope)
        store.saveScrollPosition(ChatScrollPosition(anchor: 12, nearBottom: false), for: main)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let controller = UIHostingController(rootView: NavigationRenderHost(store: store, dark: true))
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.frame = window.bounds
        defer { remote.holdSnapshots = []; window.rootViewController = nil; window.isHidden = true }
        try await settle(controller)
        _ = try visibleAnchor(controller, number: 12)
        XCTAssertFalse(store.scrollPosition.nearBottom)
        try snapshot(controller, name: "navigation-history-before-side")

        store.switchChat("side")
        try await until { store.streamConnected && store.scope?.conversation == "side" }
        try await settle(controller)
        remote.holdSnapshots = ["main"]
        store.switchChat("main")
        XCTAssertTrue(store.showingCachedState)
        try await settle(controller)
        let cachedPosition = try visibleAnchor(controller, number: 12)
        XCTAssertTrue(store.showingCachedState)
        XCTAssertFalse(store.scrollPosition.nearBottom)
        try snapshot(controller, name: "navigation-history-restored-cache")

        remote.messageCount = 31; remote.holdSnapshots = []
        try await until { store.streamConnected && !store.showingCachedState && store.state.steps.count == 31 }
        try await settle(controller)
        let refreshedPosition = try visibleAnchor(controller, number: 12)
        XCTAssertEqual(refreshedPosition.midY, cachedPosition.midY, accuracy: 0.04, "A fresh tail must not move the reader to the bottom")
        XCTAssertFalse(store.scrollPosition.nearBottom)
        try snapshot(controller, name: "navigation-history-preserved-after-fresh-tail")
    }
}

private struct NavigationRenderHost: View {
    @ObservedObject var store: SessionStore
    let dark: Bool
    var body: some View {
        NavigationStack(path: $store.path) {
            Text("会话列表").navigationDestination(for: String.self) { _ in NativeChatView(store: store) }
        }.environment(\.colorScheme, dark ? .dark : .light)
    }
}

@MainActor
private final class NavigationRenderRemote: RemoteClient {
    var holdSnapshots: Set<String> = []
    var holdSend = false
    var sendCount = 0
    var messageCount = 1
    func listInstances() async throws -> [WireInstance] { [.with { $0.uuid = "windows"; $0.metadata.name = "DESKTOP-STUDIO" }] }
    func listConversations(instance: String) async throws -> [RemoteConversation] {
        var main = RemoteConversation(id: "main", title: "主会话：修复阅读与导航", stepCount: UInt32(messageCount), status: 1)
        main.sideQuestionIDs = ["side"]; main.sideQuestionTitles = ["side": "侧边聊天：缓存策略"]
        var side = RemoteConversation(id: "side", title: "侧边聊天：缓存策略", stepCount: 1, status: 1)
        side.parentConversationID = "main"; side.trajectoryType = 22
        return [main, side]
    }
    func subscribeConversations(instance: String, receive: @escaping ([RemoteConversation]) throws -> Void) async throws {
        try receive(try await listConversations(instance: instance)); try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    func projects(instance: String) async throws -> [RemoteProject] { [] }
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels {
        .with { $0.defaultAgentModelID = "gemini"; $0.models = ["gemini": .with { $0.displayName = "Gemini 3 Pro" }] }
    }
    func quotaSummary(instance: String, forceRefresh: Bool) async throws -> Agremote_Validation_QuotaSummary {
        .with { $0.groups = [.with { $0.displayName = "Gemini"; $0.buckets = [.with { $0.window = "5h"; $0.remainingFraction = 0.8 }, .with { $0.window = "weekly"; $0.remainingFraction = 0.6 }] }] }
    }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse { .init() }
    func firstState(instance: String, conversation: String) async throws -> AgentUpdate {
        .with { update in
            update.conversationID = conversation; update.trajectoryID = "trajectory-" + conversation; update.status = 1
            if conversation == "main", messageCount > 1 {
                update.mainTrajectoryUpdate.stepsUpdate.steps = (0..<messageCount).map { number in
                    .with {
                        $0.plannerResponse.response = String(format: "## HISTORY %03d\n", number) +
                            "This is a preserved conversation message.\n\nThe reader is checking earlier implementation notes while fresh replies arrive at the end."
                    }
                }
                update.mainTrajectoryUpdate.stepsUpdate.indices = (0..<messageCount).map(UInt32.init)
                update.mainTrajectoryUpdate.stepsUpdate.totalLength = UInt32(messageCount)
                return
            }
            update.mainTrajectoryUpdate.stepsUpdate.steps = [.with {
                $0.plannerResponse.response = conversation == "main"
                    ? "## 主会话\n已保留之前的阅读内容。\n\n从屏幕右边缘向内滑动，可以进入已有侧边聊天。"
                    : "## 缓存策略\n返回主会话时，先显示已加载内容，再核对最新状态。\n\n顶部保留切换入口，左上角返回主会话。"
            }]
            update.mainTrajectoryUpdate.stepsUpdate.indices = [0]; update.mainTrajectoryUpdate.stepsUpdate.totalLength = 1
        }
    }
    func subscribe(instance: String, conversation: String, receive: @escaping (AgentUpdate) throws -> Void) async throws {
        while holdSnapshots.contains(conversation) { try await Task.sleep(nanoseconds: 10_000_000) }
        try receive(try await firstState(instance: instance, conversation: conversation)); try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws {
        sendCount += 1
        while holdSend { try await Task.sleep(nanoseconds: 10_000_000) }
    }
}
