import SwiftUI

struct ConnectionDiagnosticsView: View {
    @ObservedObject var store: ConnectionDiagnosticsStore
    @ObservedObject var auth: AuthSessionManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsHistory = false
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("连接诊断").font(.title2.weight(.semibold)).tracking(-0.5)
                        Text("只读检查电脑与会话链路，不发送消息或执行任务。").font(.callout).foregroundStyle(AGTheme.secondary)
                        if ConnectionPresentation(state: auth.state).requiresLogin {
                            Label(ConnectionPresentation.diagnosticsLoginHint, systemImage: "exclamationmark.circle")
                                .font(.callout).foregroundStyle(AGTheme.warning)
                        }
                        Button { store.refresh() } label: {
                            Label("检查连接", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }.buttonStyle(AGButtonStyle(primary: true)).disabled(store.busy || !store.canCheck)
                    }.padding(.vertical, 8)
                }.listRowBackground(AGTheme.surface)
                if let notice = store.notice { Section { Text(notice).font(.callout).textSelection(.enabled) }.listRowBackground(AGTheme.surface) }
                if let error = auth.storageError { Section("凭据保存") { Text(error).foregroundStyle(AGTheme.danger) }.listRowBackground(AGTheme.surface) }
                Section("连接检查") {
                    ForEach(store.checks) { check in
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(check.title).font(.body.weight(.medium))
                                Text(check.detail).font(.callout).foregroundStyle(AGTheme.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            checkIcon(check).frame(width: 24, height: 24).accessibilityHidden(true)
                        }.padding(.vertical, 10).accessibilityElement(children: .combine)
                    }
                    if store.busy { Button("取消检查", role: .cancel) { store.cancel() }.frame(minHeight: 44) }
                }.listRowBackground(AGTheme.surface)
                if !store.instances.isEmpty {
                    Section("电脑") {
                        ForEach(store.instances, id: \.uuid) { instance in
                            Button { store.selectInstance(instance.uuid) } label: {
                                HStack {
                                    Text(instance.metadata.name.isEmpty ? "未命名电脑" : instance.metadata.name).font(AGTheme.mono(.body)).foregroundStyle(AGTheme.text)
                                    Spacer()
                                    if instance.uuid == store.selectedInstance { Image(systemName: "checkmark").accessibilityLabel("已选择") }
                                }.frame(minHeight: 44)
                            }.disabled(!store.canCheck)
                        }
                    }.listRowBackground(AGTheme.surface)
                }
                if !store.conversations.isEmpty {
                    Section("选择会话检查") {
                        ForEach(store.conversations.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { conversation in
                            Button { store.selectConversation(conversation.id); showsHistory = true } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(conversation.title).foregroundStyle(AGTheme.text).lineLimit(3)
                                    Text("\(conversation.stepCount) 个步骤").font(AGTheme.mono()).foregroundStyle(AGTheme.secondary)
                                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }.disabled(!store.canCheck)
                        }
                    }.listRowBackground(AGTheme.surface)
                }
                Section { LinkPerformanceView(performance: auth.performance) }.listRowBackground(AGTheme.surface)
            }.navigationTitle("连接诊断").navigationBarTitleDisplayMode(.inline)
                .scrollContentBackground(.hidden).agScreen()
                .searchable(text: $search, prompt: "搜索会话")
                .refreshable { store.refresh() }
                .sheet(isPresented: $showsHistory) { HistoryProbeView(store: store) }
                .task { await store.start() }
                .onDisappear { store.cancel() }
                .onChange(of: scenePhase) { phase in
                    if phase == .background { store.cancel() }
                    if phase == .active, store.canCheck { store.refresh() }
                }
                .onChange(of: auth.state) { if ConnectionPresentation(state: $0).requiresLogin { store.cancel() } }
                .onChange(of: auth.accountKey) { _ in store.credentialsChanged(); showsHistory = false }
        }
    }
    @ViewBuilder private func checkIcon(_ check: DiagnosticCheck) -> some View {
        switch check.result {
        case .waiting: Image(systemName: "circle.dashed").foregroundStyle(AGTheme.secondary)
        case .running: ProgressView()
        case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(AGTheme.success)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(AGTheme.warning)
        }
    }
}

struct LinkPerformanceView: View {
    @ObservedObject var performance: LinkPerformance
    var body: some View {
        DisclosureGroup("最近链路耗时（仅本地内存）") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(LinkPerformance.Metric.allCases, id: \.self) { metric in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(metric.rawValue).font(AGTheme.mono(.callout))
                        Text(metricCaption(metric)).font(.caption).foregroundStyle(AGTheme.secondary)
                        Text(performance.milliseconds[metric].map { String(format: "%.1f ms", $0) } ?? "尚未记录")
                            .font(AGTheme.mono()).foregroundStyle(AGTheme.secondary)
                    }.accessibilityElement(children: .combine)
                }
                Text("每项显示最近一次记录，不一定来自同一轮同步。电脑列表包含失败请求；首页会话指标在首批摘要到达时记录。列表含认证、网络与解码；首屏不含屏幕绘制。")
                    .font(.caption).foregroundStyle(AGTheme.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
        }.frame(minHeight: 44)
    }
    private func metricCaption(_ metric: LinkPerformance.Metric) -> String {
        switch metric {
        case .authHeadersMs: return "凭据同步与请求头构造"
        case .listInstancesMs: return "获取电脑列表"
        case .listConversationsMs: return "首页首批摘要 / 诊断全量列表耗时"
        case .chatFirstFrameMs: return "打开会话到首批步骤到达"
        }
    }
}

private struct HistoryProbeView: View {
    @ObservedObject var store: ConnectionDiagnosticsStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.checks.filter { ["history", "stream"].contains($0.id) }) { check in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(check.title).font(.headline)
                            Text(check.detail).foregroundStyle(AGTheme.secondary)
                        }
                    }
                }
                if let trajectory = store.history?.trajectory {
                    Section("历史快照") {
                        ForEach(Array(trajectory.steps.enumerated()), id: \.offset) { index, step in
                            VStack(alignment: .leading, spacing: 8) {
                                Text("步骤 \(index + 1)").font(.caption).foregroundStyle(AGTheme.secondary)
                                if step.hasUserInput {
                                    Text("你").font(.headline)
                                    Text(step.userInput.displayText)
                                } else if step.hasPlannerResponse {
                                    Text("Antigravity").font(.headline)
                                    Text(step.plannerResponse.modifiedResponse.isEmpty ? step.plannerResponse.response : step.plannerResponse.modifiedResponse)
                                } else { Text("工具或其他步骤 · 类型 \(step.type)").foregroundStyle(AGTheme.secondary) }
                            }.textSelection(.enabled).padding(.vertical, 8)
                        }
                    }
                }
            }
            .navigationTitle("只读会话检查").navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden).agScreen()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.frame(minHeight: 44) } }
        }
    }
}

struct LoginSheet: View {
    @ObservedObject var auth: AuthSessionManager
    let verify: () -> Void
    @StateObject private var browser = BrowserModel(settings: AppSettings(), initialURL: RemoteService.url)
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var keyboardVisible = false
    @State private var completing = false
    @State private var error: String?
    @State private var completionTask: Task<Void, Never>?
    private var presentation: ConnectionPresentation { ConnectionPresentation(state: auth.state) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { geometry in
                    Rectangle().fill(AGTheme.action).frame(width: geometry.size.width * (browser.isLoading ? browser.progress : 0))
                        .animation(AGTheme.motion(reduced), value: browser.progress)
                }.frame(height: 2).accessibilityLabel("网页加载进度").accessibilityValue("\(Int(browser.progress * 100))%")
                if let error = browser.loadError { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(AGTheme.danger).padding(16) }
                MainWebView(browser: browser)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !keyboardVisible {
                    LoginActionDock(state: auth.state, completing: completing, error: error, action: completeLogin)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(AGTheme.motion(reduced), value: keyboardVisible)
            .navigationTitle("Google 登录").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Label(browser.currentURL?.host ?? "antigravity.google.com", systemImage: browser.currentURL?.scheme == "http" ? "lock.open" : "lock")
                        .font(AGTheme.mono(.caption)).lineLimit(1).accessibilityLabel("当前网站：" + (browser.currentURL?.host ?? "antigravity.google.com"))
                }
                ToolbarItem(placement: .cancellationAction) { Button("取消") { completionTask?.cancel(); dismiss() }.frame(minHeight: 44) }
                ToolbarItem(placement: .primaryAction) { Button { browser.reload() } label: { AGIcon(name: "arrow.clockwise") }.accessibilityLabel("刷新登录页面") }
            }
            .sheet(isPresented: Binding(get: { !browser.popups.isEmpty }, set: { if !$0 { browser.closeAllPopups() } })) {
                PopupScreen(browser: browser).modifier(WebDialogPresenter(browser: browser, active: true))
            }
            .modifier(WebDialogPresenter(browser: browser, active: browser.popups.isEmpty))
            .onDisappear { completionTask?.cancel(); browser.endLoginPresentation() }
            .onChange(of: presentation.loginReady) { ready in
                if ready { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
            .agScreen().presentationDragIndicator(.visible)
        }
    }
    private func completeLogin() {
        guard !completing else { return }
        completing = true; error = nil
        completionTask = Task { @MainActor in
            defer { completing = false }
            do {
                try await auth.synchronize()
                try Task.checkCancellation()
                verify()
            } catch { if !Task.isCancelled { self.error = RemoteError.safeDescription(error) } }
        }
    }
}

/// Renderable without starting a WebKit/network session; uses the same state mapping as settings.
struct LoginActionDock: View {
    let state: AuthSessionManager.State
    var completing = false
    var error: String?
    let action: () -> Void
    private var presentation: ConnectionPresentation { .init(state: state) }
    var body: some View {
        VStack(spacing: 12) {
            Text(presentation.loginHint).font(.caption).foregroundStyle(AGTheme.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.caption).foregroundStyle(AGTheme.danger) }
            Button(action: action) {
                HStack { if completing { ProgressView() }; Text(presentation.loginTitle) }.frame(maxWidth: .infinity)
            }.buttonStyle(AGButtonStyle(primary: presentation.loginReady)).disabled(completing)
        }.padding(16).agGlass(radius: 0)
    }
}
