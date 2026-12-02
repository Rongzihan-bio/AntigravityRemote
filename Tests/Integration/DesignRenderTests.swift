import XCTest
import SwiftUI
import WebKit
@testable import AntigravityRemote

/// Synthetic session, screenshots of production views. No requests to the real backend.
@MainActor
final class DesignRenderTests: XCTestCase {
    func testSemanticTextContrastInBothAppearances() {
        func luminance(_ color: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            func linear(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v / 12.92) : pow(Double((v + 0.055) / 1.055), 2.4) }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for background in [AGTheme.canvas, AGTheme.surface] {
                for foreground in [AGTheme.text, AGTheme.secondary, AGTheme.warning, AGTheme.danger, AGTheme.success, AGTheme.link, AGTheme.accent] {
                    let a = luminance(UIColor(background).resolvedColor(with: traits)), b = luminance(UIColor(foreground).resolvedColor(with: traits))
                    XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
                }
            }
        }
    }

    func testProductionScreensAndOutcomeStatesRender() async throws {
        let id = UUID().uuidString, data = WKWebsiteDataStore.nonPersistent()
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-design-" + id + "; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)[0]
        await data.httpCookieStore.setCookie(cookie)
        let vault = CredentialVault(service: "com.local.antigravity.remote.tests." + id)
        let auth = AuthSessionManager(dataStore: data, vault: vault)
        try await auth.synchronize(); auth.markVerified()
        let suite = "design-" + id
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let remote = DesignRemote()
        let store = SessionStore(auth: auth, client: remote, drafts: DraftStore(directory: folder), defaults: UserDefaults(suiteName: suite)!, stopCheckDelays: [0])
        defer { store.setActive(false); store.closeConversation(); try? vault.clear(); try? FileManager.default.removeItem(at: folder); UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.refresh(); try await until { !store.loading }
        for dark in [false, true] {
            try await render(NativeClientView(store: store, auth: auth), "home-" + (dark ? "dark" : "light"), dark: dark)
            try await render(ClientSettingsView(store: store, auth: auth), "settings-" + (dark ? "dark" : "light"), dark: dark)
            try await render(NewConversationSheet(store: store), "new-" + (dark ? "dark" : "light"), dark: dark)
        }
        XCTAssertNotNil(UIImage(named: "AntigravityMascot"), "The real mascot must be packaged in the app")
        for dark in [false, true] {
            try await render(NativeClientView(store: store, auth: auth).environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge),
                "home-mascot-ax3-" + (dark ? "dark" : "light"), dark: dark)
            try await render(MascotShowcaseSheet(auth: auth), "mascot-showcase-" + (dark ? "dark" : "light"), dark: dark)
            for state in [ChatInitialPresentation.failed, .empty] {
                try await render(NavigationStack { ScrollView { ChatInitialStateView(presentation: state, detail: "连接等待超时。", retry: {}).padding(20) }.agScreen() },
                    "chat-initial-\(state)-" + (dark ? "dark" : "light"), dark: dark)
            }
        }
        store.open("approval"); try await until { store.streamConnected }
        let activeTicket = ApprovalTicket(scope: store.scope!, trajectory: store.state.trajectoryID, index: 0, step: remote.approval)
        var verificationGate: CheckedContinuation<Void, Never>?, submissionGate: CheckedContinuation<Void, Never>?
        remote.sliceGate = { await withCheckedContinuation { verificationGate = $0 } }
        remote.interactionGate = { await withCheckedContinuation { submissionGate = $0 } }
        store.approve(activeTicket, answer: .runCommand(.init())); try await until { verificationGate != nil }
        try await render(ScrollView { ApprovalCard(store: store, ticket: activeTicket, step: remote.approval).padding(20) }.agScreen(), "approval-verifying", dark: false)
        verificationGate?.resume(); try await until { submissionGate != nil }
        try await render(ScrollView { ApprovalCard(store: store, ticket: activeTicket, step: remote.approval).padding(20) }.agScreen(), "approval-submitting", dark: true)
        submissionGate?.resume(); try await until { !store.mutationBusy }
        remote.sliceGate = nil; remote.interactionGate = nil
        store.open("chat"); try await until { store.streamConnected }
        store.draft.text = "请继续检查键盘避让。"
        for dark in [false, true] {
            try await render(NavigationStack { NativeChatView(store: store) }, "chat-" + (dark ? "dark" : "light"), dark: dark)
        }
        try await render(NavigationStack { NativeChatView(store: store) }.environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge), "chat-accessibility", dark: true, size: CGSize(width: 375, height: 812))
        try await render(NavigationStack { NativeChatView(store: store) }.environment(\.verticalSizeClass, .compact), "chat-landscape", dark: false, size: CGSize(width: 667, height: 375))
        try await render(NavigationStack { NativeChatView(store: store) }, "chat-ipad", dark: false, size: CGSize(width: 1024, height: 768))
        try await render(NavigationStack { NativeChatView(store: store) }, "chat-keyboard-small", dark: false, size: CGSize(width: 375, height: 667), focusInput: true)
        try await render(NavigationStack { NativeChatView(store: store) }.environment(\.verticalSizeClass, .compact), "chat-focused-landscape", dark: false, size: CGSize(width: 667, height: 375), focusInput: true)
        let scope = try XCTUnwrap(store.scope)
        let request = remote.approval
        let ticket = ApprovalTicket(scope: scope, trajectory: "trajectory", index: 2, step: request)
        try await render(ScrollView { ApprovalCard(store: store, ticket: ticket, step: request).padding(20) }.agScreen(), "approval-dark", dark: true)
        var question = request
        var item = Agremote_Validation_Question(); item.question = "选择下一步检查范围"; item.isMultiSelect = true
        // Question option UI is also exercised with a freeform-only request.
        question.requestedInteraction.askQuestion.questions = [item]
        try await render(ScrollView { ApprovalCard(store: store, ticket: ticket, step: question).padding(20) }.agScreen().environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge), "question-large-type", dark: false)
        let document = ArtifactDocument(uri: "fixture.swift", title: "SessionView.swift", text: "let spacing = 20\nlet status = .connected\n", original: "let spacing = 12\nlet status = .connecting\n")
        try await render(ArtifactReader(document: document, scope: scope, client: remote), "diff-dark", dark: true)
        let code = ArtifactDocument(uri: "fixture-code.swift", title: "SessionView.swift", text: "import SwiftUI\n\nstruct SessionView: View {\n    var body: some View {\n        Text(\"Antigravity\")\n    }\n}")
        try await render(ArtifactReader(document: code, scope: scope, client: remote), "artifact-code", dark: false)
        store.stop(); try await until { store.pendingStop?.phase == .unconfirmed }
        try await render(NavigationStack { NativeChatView(store: store) }, "stop-unconfirmed", dark: true)
        try await render(NavigationStack { NativeChatView(store: store) }, "stop-keyboard-small", dark: true, size: CGSize(width: 375, height: 667), focusInput: true)
        store.open("chat"); remote.status = 1; store.reconnect(); try await until { !store.state.isRunning && store.streamConnected }
        remote.failSend = true; store.draft.text = "只在合成测试中发送"; store.send(); try await until { !store.mutationBusy }
        XCTAssertNotNil(store.draft.pendingMessageID)
        try await render(NavigationStack { NativeChatView(store: store) }, "send-unconfirmed", dark: false)
        let diagnostics = ConnectionDiagnosticsStore(auth: auth, client: remote, defaults: UserDefaults(suiteName: suite)!)
        try await render(ConnectionDiagnosticsView(store: diagnostics, auth: auth), "diagnostics", dark: true)
        diagnostics.cancel()
        try vault.clear()
        let empty = SessionStore(auth: AuthSessionManager(dataStore: .nonPersistent(), vault: vault), client: remote, drafts: DraftStore(directory: folder), defaults: UserDefaults(suiteName: suite)!)
        try await render(NativeClientView(store: empty, auth: empty.auth), "welcome", dark: true)
        empty.setActive(false)
    }
    func testLoginAndSettingsStateLayoutsWithoutLiveWebKit() async throws {
        let storage = TestCookieStorage(), vault = TestCredentialStorage()
        let auth = AuthSessionManager(cookieStorage: storage, vault: vault)
        let remote = DesignRemote()
        let store = SessionStore(auth: auth, client: remote)
        defer { store.setActive(false) }
        try await render(ClientSettingsView(store: store, auth: auth), "settings-restoring", dark: false)
        await auth.restore()
        try await render(ClientSettingsView(store: store, auth: auth), "settings-needs-login", dark: false)
        storage.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-layout; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        try await auth.synchronize()
        try await render(ClientSettingsView(store: store, auth: auth).environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge), "settings-available-large", dark: true, size: CGSize(width: 375, height: 812))
        auth.markExpired()
        try await render(ClientSettingsView(store: store, auth: auth), "settings-expired", dark: true)
        for state in [AuthSessionManager.State.needsLogin, .available] {
            let name = state == .available ? "ready" : "waiting"
            try await render(ScrollView { LoginActionDock(state: state, action: {}).padding(.top, 24) }.agScreen(), "login-dock-" + name, dark: state == .available, size: CGSize(width: 375, height: 667))
            try await render(ScrollView { LoginActionDock(state: state, action: {}) }.agScreen()
                .environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge), "login-dock-landscape-large-" + name, dark: true, size: CGSize(width: 667, height: 375))
        }
        auth.performance.record(.authHeadersMs, duration: .milliseconds(2))
        auth.performance.record(.listInstancesMs, duration: .milliseconds(150))
        try await render(ConnectionDiagnosticsView(store: ConnectionDiagnosticsStore(auth: auth, client: remote), auth: auth), "diagnostics-expired", dark: true)
    }

    func testQuestionEditorPreservesTypedTextUntilQuestionContentChanges() async throws {
        let auth = AuthSessionManager(cookieStorage: TestCookieStorage(), vault: TestCredentialStorage())
        let store = SessionStore(auth: auth, client: DesignRemote())
        let fixture = QuestionEditorFixture()
        let controller = UIHostingController(rootView: QuestionEditorHarness(store: store, fixture: fixture))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.endEditing(true); window.isHidden = true; store.setActive(false) }
        func editable(_ view: UIView) -> UITextView? {
            if let text = view as? UITextView, text.isEditable { return text }
            return view.subviews.lazy.compactMap(editable).first
        }
        controller.view.layoutIfNeeded(); try await Task.sleep(nanoseconds: 200_000_000)
        let input = try XCTUnwrap(editable(controller.view))
        XCTAssertTrue(input.becomeFirstResponder())
        input.insertText("保留正在输入的回答")
        try await Task.sleep(nanoseconds: 100_000_000)
        fixture.step.metadata.toolSummary = "unrelated metadata update"
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(editable(controller.view)?.text, "保留正在输入的回答")
        fixture.step.requestedInteraction.askQuestion.questions[0].question = "换一个真正不同的问题"
        try await Task.sleep(nanoseconds: 200_000_000)
        // This is a synthetic UIWindow. Flush its pending SwiftUI/layout transaction before
        // reading UIKit subviews; a replaced text view can remain until the next rendered frame.
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        let picture = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: picture); attachment.name = "question-after-change"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertEqual(editable(controller.view)?.text, "")
    }

    private func until(_ predicate: () -> Bool) async throws {
        for _ in 0..<300 { if predicate() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Fixture state did not settle")
    }
    private func render<V: View>(_ view: V, _ name: String, dark: Bool, size: CGSize = CGSize(width: 375, height: 812), focusInput: Bool = false) async throws {
        let root = view.environment(\.colorScheme, dark ? .dark : .light)
        let controller = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = controller; window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.backgroundColor = UIColor(AGTheme.canvas)
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        var keyboardFrame: CGRect?
        let observation = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { note in
            keyboardFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        }
        defer { NotificationCenter.default.removeObserver(observation) }
        if focusInput {
            func findInput(_ view: UIView) -> UIView? {
                if let field = view as? UITextView, field.isEditable { return field }
                if let field = view as? UITextField, field.isEnabled { return field }
                return view.subviews.lazy.compactMap(findInput).first
            }
            let input = try XCTUnwrap(findInput(controller.view))
            XCTAssertTrue(input.becomeFirstResponder())
            try await Task.sleep(nanoseconds: 700_000_000)
            print("DESIGN_KEYBOARD \(name): \(keyboardFrame.map(String.init(describing:)) ?? "no software keyboard notification; focus only")")
            if let keyboardFrame, keyboardFrame.height > 0 {
                XCTAssertLessThanOrEqual(input.convert(input.bounds, to: nil).maxY, keyboardFrame.minY + 1, "Composer must clear the software keyboard")
            }
        }
        let image = UIGraphicsImageRenderer(size: size).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        window.endEditing(true)
        window.isHidden = true
        XCTAssertGreaterThan(try XCTUnwrap(image.pngData()).count, 5000)
        let attachment = XCTAttachment(image: image); attachment.name = "design-" + name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

@MainActor
private final class DesignRemote: RemoteClient {
    var status: Int32 = 2
    var failSend = false
    var sliceGate: (() async -> Void)?
    var interactionGate: (() async -> Void)?
    var approval: AgentStep {
        var step = AgentStep(); step.status = 9; step.requestedInteraction.runCommand = .init()
        step.runCommand.commandLine = "git diff --stat"; step.runCommand.cwd = "C:\\Workspace\\Antigravity"; return step
    }
    func listInstances() async throws -> [WireInstance] { var value = WireInstance(); value.uuid = "windows"; value.metadata.name = "DESKTOP-STUDIO"; return [value] }
    func listConversations(instance: String) async throws -> [RemoteConversation] {
        [RemoteConversation(id: "chat", title: "优化移动端聊天与任务反馈", stepCount: 3, status: status, modified: Date().addingTimeInterval(-120)),
         RemoteConversation(id: "review", title: "检查登录流程与会话恢复", stepCount: 5, status: 1, waiting: true, modified: Date().addingTimeInterval(-1800)),
         RemoteConversation(id: "done", title: "整理项目结构和构建说明", stepCount: 8, status: 1, modified: Date().addingTimeInterval(-7200))]
    }
    func projects(instance: String) async throws -> [RemoteProject] { var p = RemoteProject(); p.id = "app"; p.name = "Antigravity iOS"; return [p] }
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels { var value = Agremote_Validation_AvailableModels(); var model = RemoteModel(); model.displayName = "Gemini 3 Pro"; value.models = ["fixture": model]; value.defaultAgentModelID = "fixture"; return value }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse {
        var user = AgentStep(); user.userInput.query = "检查输入栏在小屏手机上的表现，并给出调整建议。"
        var answer = AgentStep(); answer.plannerResponse.response = "## 输入体验已更新\n输入栏会跟随键盘，阅读历史时保持当前位置。\n- 保留 **草稿** 与图片附件\n- 使用 `safeAreaInset` 留出操作空间\n```swift\nlet spacing = 20\nlet radius = 26\n```"
        var value = Agremote_Validation_HistoryResponse(); value.trajectory.trajectoryID = "trajectory"; value.trajectory.cascadeID = conversation; value.status = status
        value.trajectory.steps = conversation == "approval" ? [approval] : [user, answer]
        value.numTotalSteps = UInt32(value.trajectory.steps.count); return value
    }
    func firstState(instance: String, conversation: String) async throws -> AgentUpdate { var value = AgentUpdate(); value.conversationID = conversation; value.status = status; return value }
    func subscribe(instance: String, conversation: String, receive: @escaping (AgentUpdate) throws -> Void) async throws {
        var update = try await firstState(instance: instance, conversation: conversation)
        let snapshot = try await history(instance: instance, conversation: conversation)
        update.trajectoryID = snapshot.trajectory.trajectoryID
        update.mainTrajectoryUpdate.stepsUpdate.steps = snapshot.trajectory.steps
        update.mainTrajectoryUpdate.stepsUpdate.indices = snapshot.trajectory.steps.indices.map(UInt32.init)
        update.mainTrajectoryUpdate.stepsUpdate.totalLength = snapshot.numTotalSteps
        try receive(update); try await Task.sleep(nanoseconds: 60_000_000_000)
    }
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws { if failSend { throw URLError(.timedOut) } }
    func stop(instance: String, conversation: String) async throws { throw URLError(.timedOut) }
    func historySlice(instance: String, conversation: String, range: Range<UInt32>) async throws -> AgentUpdate {
        await sliceGate?()
        var update = AgentUpdate(); update.conversationID = conversation; update.trajectoryID = "trajectory"
        update.mainTrajectoryUpdate.stepsUpdate.indices = [0]; update.mainTrajectoryUpdate.stepsUpdate.steps = [approval]
        update.mainTrajectoryUpdate.stepsUpdate.totalLength = 1; return update
    }
    func interact(instance: String, conversation: String, interaction: Agremote_Validation_Interaction) async throws { await interactionGate?() }
}

@MainActor
private final class QuestionEditorFixture: ObservableObject {
    @Published var step: AgentStep = {
        var step = AgentStep(); step.status = 9
        var question = Agremote_Validation_Question(); question.question = "下一步做什么？"
        step.requestedInteraction.askQuestion.questions = [question]; return step
    }()
}
private struct QuestionEditorHarness: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var fixture: QuestionEditorFixture
    var body: some View {
        let scope = ConversationScope(account: "fixture", instance: "pc", conversation: "c")
        ScrollView {
            ApprovalCard(store: store, ticket: ApprovalTicket(scope: scope, trajectory: "t", index: 0, step: fixture.step), step: fixture.step).padding(20)
        }.agScreen()
    }
}
