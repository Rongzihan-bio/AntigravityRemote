import XCTest
import SwiftUI
@testable import AntigravityRemote

/// Production chat/composer rendering with synthetic account, catalog and quota values.
/// These images do not demonstrate a live user's balance or a real device keyboard.
@MainActor
final class ComposerUIRenderTests: XCTestCase {
    func testProductionChatShowsModelAndQuotaAcrossSmallScreenLayouts() async throws {
        let cookies = TestCookieStorage()
        cookies.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-composer-render; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: cookies, vault: TestCredentialStorage())
        try await auth.synchronize(); auth.markVerified()
        let suite = "composer-render-" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let remote = ComposerRenderRemote()
        let store = SessionStore(auth: auth, client: remote, drafts: DraftStore(directory: folder), defaults: UserDefaults(suiteName: suite)!)
        defer {
            store.setActive(false); store.closeConversation(); store.quota.reset()
            try? FileManager.default.removeItem(at: folder); UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        store.refresh(); try await until { !store.loading && !store.availableModels.models.isEmpty }
        store.open("chat"); try await until { store.streamConnected }
        let context = QuotaContext(account: auth.accountKey!, instance: "windows")
        await store.quota.refresh(context: context)
        store.draft.text = "继续核对输入栏与侧边聊天。"
        for dark in [false, true] {
            try await render(NavigationStack { NativeChatView(store: store) }, "chat-gemini-portrait-\(dark ? "dark" : "light")", dark: dark)
            try await render(NavigationStack { NativeChatView(store: store) }, "chat-gemini-landscape-\(dark ? "dark" : "light")", dark: dark, size: CGSize(width: 667, height: 375))
            try await render(NavigationStack { NativeChatView(store: store) }.environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge), "chat-gemini-ax3-\(dark ? "dark" : "light")", dark: dark)
        }
        store.draft.modelID = "gpt"
        try await render(NavigationStack { NativeChatView(store: store) }, "chat-gpt-uses-claude", dark: true)
        let mapped = ComposerQuotaPresentation(selectedModelID: store.draft.modelID, availableModels: store.availableModels, summary: store.quota.summary)
        XCTAssertEqual(mapped.family, .claude); XCTAssertEqual(mapped.fiveHour.text, "18%"); XCTAssertEqual(mapped.week.text, "35%")
        try await render(ChatSwitcherSheet(store: store, select: { _ in }), "chat-switcher", dark: false)
    }

    func testProductionQuotaButtonLoadingStaleUnknownAndResetStates() async throws {
        let models = ComposerRenderRemote.modelCatalog
        let summary = ComposerRenderRemote.quotaCatalog
        let gemini = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models, summary: summary)
        let unknown = ComposerQuotaPresentation(selectedModelID: "unknown", availableModels: models, summary: summary)
        var expired = summary
        expired.groups[0].buckets[0].resetTime.seconds = 1
        let reset = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models, summary: expired)
        for dark in [false, true] {
            try await render(buttonFixture(gemini, loading: true), "button-loading-\(dark ? "dark" : "light")", dark: dark)
            try await render(buttonFixture(gemini, stale: true), "button-stale-\(dark ? "dark" : "light")", dark: dark)
            try await render(buttonFixture(unknown), "button-unknown-\(dark ? "dark" : "light")", dark: dark)
            try await render(buttonFixture(reset).environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge), "button-reset-ax3-\(dark ? "dark" : "light")", dark: dark)
        }
    }
    private func buttonFixture(_ presentation: ComposerQuotaPresentation, loading: Bool = false, stale: Bool = false) -> some View {
        VStack {
            Text("额度状态测试（合成数据）").font(.headline).padding(.top, 32)
            Spacer()
            HStack(alignment: .bottom, spacing: 8) {
                Label("模型", systemImage: "cpu").font(AGTheme.mono(.caption)).frame(minHeight: 44)
                Spacer(minLength: 4)
                ComposerQuotaButton(presentation: presentation, loading: loading, stale: stale, action: {})
            }.padding(16).modifier(AGBarMaterial())
        }.agScreen()
    }
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<300 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Composer fixture did not settle")
    }
    private func render<V: View>(_ view: V, _ name: String, dark: Bool, size: CGSize = CGSize(width: 375, height: 667)) async throws {
        let controller = UIHostingController(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.frame = window.bounds
        controller.view.backgroundColor = UIColor(AGTheme.canvas)
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        let image = UIGraphicsImageRenderer(size: size).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        window.endEditing(true); window.isHidden = true
        XCTAssertGreaterThan(try XCTUnwrap(image.pngData()).count, 4000)
        let attachment = XCTAttachment(image: image); attachment.name = "composer-" + name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

@MainActor
private final class ComposerRenderRemote: RemoteClient {
    static var modelCatalog: Agremote_Validation_AvailableModels {
        .with {
            $0.defaultAgentModelID = "gemini"
            $0.models = ["gemini": .with { $0.displayName = "Gemini 3 Pro" }, "gpt": .with { $0.displayName = "GPT-OSS 120B" }]
        }
    }
    static var quotaCatalog: Agremote_Validation_QuotaSummary {
        .with {
            $0.groups = [.with { group in
                group.displayName = "Gemini"
                group.buckets = [.with { $0.window = "5h"; $0.remainingFraction = 0.82 }, .with { $0.window = "weekly"; $0.remainingFraction = 0.64 }]
            }, .with { group in
                group.displayName = "Claude"
                group.buckets = [.with { $0.window = "5h"; $0.remainingFraction = 0.18 }, .with { $0.window = "weekly"; $0.remainingFraction = 0.35 }]
            }]
        }
    }
    func listInstances() async throws -> [WireInstance] { [.with { $0.uuid = "windows"; $0.metadata.name = "DESKTOP-STUDIO" }] }
    func listConversations(instance: String) async throws -> [RemoteConversation] {
        var root = RemoteConversation(id: "chat", title: "检查输入栏与聊天切换", stepCount: 1, status: 1)
        root.sideQuestionIDs = ["side"]; root.sideQuestionTitles = ["side": "为什么这里选择只读接口？"]
        var side = RemoteConversation(id: "side", title: "为什么这里选择只读接口？", stepCount: 1, status: 1)
        side.parentConversationID = "chat"; side.trajectoryType = 22
        return [root, side]
    }
    func subscribeConversations(instance: String, receive: @escaping ([RemoteConversation]) throws -> Void) async throws {
        try receive(try await listConversations(instance: instance)); try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    func projects(instance: String) async throws -> [RemoteProject] { [] }
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels { Self.modelCatalog }
    func quotaSummary(instance: String, forceRefresh: Bool) async throws -> Agremote_Validation_QuotaSummary { Self.quotaCatalog }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse {
        .with {
            $0.status = 1; $0.trajectory.trajectoryID = "trajectory"; $0.trajectory.cascadeID = conversation
            $0.trajectory.steps = [.with { $0.plannerResponse.response = "额度会随当前选择的模型切换。\n\n从右上角可以进入 PC 已有的侧边聊天。" }]
            $0.numTotalSteps = 1
        }
    }
    func firstState(instance: String, conversation: String) async throws -> AgentUpdate {
        .with { $0.conversationID = conversation; $0.status = 1; $0.trajectoryID = "trajectory" }
    }
    func subscribe(instance: String, conversation: String, receive: @escaping (AgentUpdate) throws -> Void) async throws {
        var value = try await firstState(instance: instance, conversation: conversation)
        let snapshot = try await history(instance: instance, conversation: conversation)
        value.mainTrajectoryUpdate.stepsUpdate.steps = snapshot.trajectory.steps
        value.mainTrajectoryUpdate.stepsUpdate.indices = [0]; value.mainTrajectoryUpdate.stepsUpdate.totalLength = 1
        try receive(value); try await Task.sleep(nanoseconds: 60_000_000_000)
    }
}
