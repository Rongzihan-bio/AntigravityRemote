import SwiftUI

struct NativeClientView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var auth: AuthSessionManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var search = ""
    @State private var visibleCount = 30
    @State private var showsSettings = false
    @State private var showsNew = false
    @State private var showsQuota = false
    @State private var showsMascot = false
    @State private var verifyLogin = false
    @State private var pendingLoginAfterSettings = false

    private var needsLogin: Bool { auth.state != .verified && store.instances.isEmpty }
    private var matches: [RemoteConversation] { store.filteredConversations.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) } }
    private var ordered: [RemoteConversation] { matches.filter(ongoing) + matches.filter { !ongoing($0) } }
    private var visible: [RemoteConversation] { Array(ordered.prefix(visibleCount)) }
    private func ongoing(_ value: RemoteConversation) -> Bool { value.waiting || [2, 3, 4].contains(value.status) }

    var body: some View {
        NavigationStack(path: $store.path) {
            homeContent
                .scrollDismissesKeyboard(.interactively)
                .refreshable { store.refresh(force: true) }
                .navigationTitle("Antigravity").navigationBarTitleDisplayMode(needsLogin ? .inline : .large)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { showsSettings = true } label: {
                            AGIcon(name: "gearshape").symbolRenderingMode(.hierarchical).overlay(alignment: .topTrailing) {
                                if store.connectionIssue { Circle().fill(AGTheme.danger).frame(width: 6, height: 6).padding(7) }
                            }
                        }.accessibilityLabel(store.connectionIssue ? "设置与连接，连接异常" : "设置与连接")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { showsNew = true } label: { AGIcon(name: "square.and.pencil") }
                            .accessibilityLabel("新建会话").disabled(store.instanceID == nil || store.mutationBusy)
                            .opacity(store.instanceID == nil || store.mutationBusy ? 0.4 : 1)
                    }
                }
                .overlay(alignment: .top) {
                    if let notice = store.notice {
                        AGBoundedPanel(limit: 160) { NoticeView(text: notice, tone: store.noticeTone) { store.notice = nil } }
                            .padding(12).transition(.opacity)
                    }
                }
                .animation(AGTheme.motion(reduced), value: store.notice)
                .agScreen()
                .navigationDestination(for: String.self) { _ in NativeChatView(store: store) }
                .sheet(isPresented: $showsNew) { NewConversationSheet(store: store) }
                .sheet(isPresented: $showsQuota) { QuotaView(store: store) }
                .sheet(isPresented: $showsMascot) { MascotShowcaseSheet(auth: auth) }
                .sheet(isPresented: $showsSettings, onDismiss: {
                    if pendingLoginAfterSettings { pendingLoginAfterSettings = false; store.beginLogin() }
                }) {
                    ClientSettingsView(store: store, auth: auth) { pendingLoginAfterSettings = true; showsSettings = false }
                }
                .sheet(isPresented: $store.showsLogin, onDismiss: { if verifyLogin { verifyLogin = false; store.refresh(force: true) } }) {
                    LoginSheet(auth: auth) { verifyLogin = true; store.showsLogin = false }
                }
                .task { await store.start() }
                .onChange(of: search) { _ in visibleCount = 30 }
                .onChange(of: store.instanceID) { _ in visibleCount = 30 }
                .onChange(of: store.projectID) { _ in visibleCount = 30 }
                .onChange(of: scenePhase) { store.setActive($0 == .active) }
                .onChange(of: store.path) { if $0.isEmpty && store.scope != nil { store.closeConversation(); store.refresh() } }
                .onChange(of: auth.accountKey) { store.credentialsChanged($0) }
                .onChange(of: store.mutationBusy) { if !$0 { store.resumePendingNavigation() } }
                .onChange(of: store.pendingStop?.id) { if $0 == nil { store.resumePendingNavigation() } }
        }.tint(AGTheme.action)
    }

    @ViewBuilder private var homeContent: some View {
        if !store.instances.isEmpty {
            sessionList.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索会话标题")
        } else { sessionList }
    }
    private var sessionList: some View {
        List {
            if needsLogin && !store.loading {
                Section {
                    VStack(spacing: 24) {
                        AGMascotStage(style: .hero).padding(.top, 32)
                        VStack(spacing: 12) {
                            Text("你的电脑，随身连接").font(.title2.weight(.semibold)).tracking(-0.6)
                            Text("登录 Google，继续电脑上的 Antigravity 会话。")
                                .font(.callout).foregroundStyle(AGTheme.secondary).multilineTextAlignment(.center)
                        }
                        Button { showsSettings = true } label: {
                            Label("前往设置登录", systemImage: "person.crop.circle").frame(maxWidth: .infinity)
                        }.buttonStyle(AGButtonStyle(primary: true)).padding(.top, 12)
                    }.frame(maxWidth: 440).frame(maxWidth: .infinity).padding(.bottom, 32)
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if !store.instances.isEmpty {
                Section {
                    workspaceCard.padding(.vertical, 8)
                    Button { showsQuota = true } label: {
                        HStack(spacing: 12) {
                            Label("剩余额度", systemImage: "gauge")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }.disabled(store.instanceID == nil)
                }.listRowBackground(AGTheme.surface)
            }
            if store.loading {
                Section {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("同步电脑与会话…").font(.caption).foregroundStyle(AGTheme.secondary)
                    }.padding(.vertical, 4).accessibilityElement(children: .combine)
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let route = store.pendingRoute {
                Section("待处理跳转") {
                    if let url = route.externalURL { Link("在浏览器打开网页", destination: url).frame(minHeight: 44) }
                    else { Text("连接所属电脑后，继续打开目标会话。").font(.callout).foregroundStyle(AGTheme.secondary) }
                    Button("取消此跳转") { store.clearRoute() }.frame(minHeight: 44)
                }.listRowBackground(AGTheme.surface)
            }
            if !needsLogin {
                if matches.contains(where: ongoing) {
                    Section("进行中与待处理") { conversationRows(visible.filter(ongoing)) }.listRowBackground(AGTheme.surface)
                    if visible.contains(where: { !ongoing($0) }) {
                        Section("最近会话") { conversationRows(visible.filter { !ongoing($0) }) }.listRowBackground(AGTheme.surface)
                    }
                } else {
                    Section("最近会话") { conversationRows(visible) }.listRowBackground(AGTheme.surface)
                }
                if matches.count > visibleCount {
                    Section {
                        Button { visibleCount += 30 } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("显示更早会话", systemImage: "clock.arrow.circlepath")
                                Text("当前已展示 \(visible.count) / \(matches.count)").font(AGTheme.mono(.caption)).foregroundStyle(AGTheme.secondary)
                            }.frame(minHeight: 44)
                        }
                    }.listRowBackground(AGTheme.surface)
                }
                if matches.isEmpty && !store.loading { Section { emptyState }.listRowBackground(Color.clear).listRowSeparator(.hidden) }
            }
        }.listStyle(.insetGrouped).scrollContentBackground(.hidden)
    }
    @ViewBuilder private func conversationRows(_ values: [RemoteConversation]) -> some View {
        ForEach(values) { conversation in
            Button { store.open(conversation.id) } label: { ConversationRow(conversation: conversation) }
                .buttonStyle(AGQuietButtonStyle())
        }
    }
    private var workspaceCard: some View {
        Group {
            if typeSize.isAccessibilitySize { VStack(alignment: .leading, spacing: 12) { mascotButton; contextMenus } }
            else { HStack(alignment: .center, spacing: 16) { mascotButton; contextMenus } }
        }
    }
    private var mascotButton: some View {
        Button { showsMascot = true } label: { AGMascotStage(style: .compact) }
            .buttonStyle(AGQuietButtonStyle()).accessibilityLabel("查看 Antigravity 形象与版本")
    }
    private var contextMenus: some View {
        VStack(alignment: .leading, spacing: 4) { computerMenu; projectMenu }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var computerMenu: some View {
        Menu {
            Picker("电脑", selection: Binding(get: { store.instanceID ?? "" }, set: { store.selectInstance($0) })) {
                Text("选择电脑").tag("")
                ForEach(store.instances, id: \.uuid) { Text($0.metadata.name.isEmpty ? "未命名电脑" : $0.metadata.name).tag($0.uuid) }
            }
        } label: {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "desktopcomputer").font(.system(size: 18)).accessibilityHidden(true)
                        Text("电脑").font(.caption)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 14)).accessibilityHidden(true)
                    }.foregroundStyle(AGTheme.secondary)
                    Text(store.instanceName).font(AGTheme.mono(.subheadline, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(AGTheme.text)
                    HStack(spacing: 6) {
                        if store.loading { ProgressView().controlSize(.small) }
                        else { Image(systemName: "checkmark.circle").font(.system(size: 16)).foregroundStyle(AGTheme.success).accessibilityHidden(true) }
                        Text(store.loading ? "同步中" : "已同步").font(.caption).foregroundStyle(AGTheme.secondary)
                    }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "desktopcomputer").font(.system(size: 18)).symbolRenderingMode(.hierarchical).accessibilityHidden(true)
                    Text(store.instanceName).font(AGTheme.mono(.subheadline, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 12)).accessibilityHidden(true)
                    Spacer(minLength: 0)
                    if store.loading { ProgressView().controlSize(.small).accessibilityLabel("同步中") }
                    else { Image(systemName: "checkmark.circle").font(.system(size: 16)).foregroundStyle(AGTheme.success).accessibilityLabel("已同步") }
                }.frame(minHeight: 44).foregroundStyle(AGTheme.text)
            }
        }.multilineTextAlignment(.leading).accessibilityLabel("电脑：" + store.instanceName)
    }

    private var projectMenu: some View {
        Menu {
            Picker("项目", selection: $store.projectID) {
                Text("全部项目").tag("")
                ForEach(store.projects, id: \.id) { Text($0.name).tag($0.id) }
            }
        } label: {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: "folder").font(.system(size: 18)).accessibilityHidden(true)
                            Spacer()
                            Image(systemName: "chevron.down").font(.system(size: 12)).accessibilityHidden(true)
                        }
                        Text(store.projects.first { $0.id == store.projectID }?.name ?? "全部项目").fixedSize(horizontal: false, vertical: true)
                        Text("\(matches.count) 个会话").font(AGTheme.mono(.caption)).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "folder").font(.system(size: 14)).accessibilityHidden(true)
                        Text(store.projects.first { $0.id == store.projectID }?.name ?? "全部项目").lineLimit(1)
                        Text("\(matches.count)").font(AGTheme.mono(.caption)).padding(.horizontal, 6).background(AGTheme.surface, in: Capsule())
                        Image(systemName: "chevron.down").font(.system(size: 10)).accessibilityHidden(true)
                    }
                }
            }.font(.caption).foregroundStyle(AGTheme.secondary).padding(.horizontal, 10).padding(.vertical, 6)
                .background(AGTheme.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).frame(minHeight: 44)
        }.accessibilityLabel("筛选项目").accessibilityValue("\(matches.count) 个已收到的匹配会话")
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            AGEmptyState(icon: search.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass", title: !search.isEmpty ? "没有匹配的会话" : store.instanceID == nil ? "选择你的电脑" : "暂未收到匹配会话", detail: !search.isEmpty ? "试试其他关键词，或清除搜索。" : store.instanceID == nil ? "从上方选择电脑；没有找到时，请检查电脑上的 Remote 连接。" : "当前筛选下暂无已收到的会话，可下拉重新同步或新建会话。")
            if !search.isEmpty { Button("清除搜索") { search = "" }.buttonStyle(AGButtonStyle()) }
            else if store.instanceID != nil { Button("新建会话") { showsNew = true }.buttonStyle(AGButtonStyle(primary: true)).disabled(store.mutationBusy) }
            else { Button("重新查找电脑") { store.refresh(force: true) }.buttonStyle(AGButtonStyle()) }
        }.frame(maxWidth: .infinity).padding(.bottom, 24)
    }
}

struct ConversationRow: View {
    let conversation: RemoteConversation
    private var presentation: ConversationPresentation { .init(status: conversation.status, waiting: conversation.waiting) }
    private var status: AGStatus { presentation.isUnknown ? .idle : conversation.waiting ? .waiting : [2, 3, 4].contains(conversation.status) ? .running : .complete }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AGStatusMark(status: status).padding(.top, 3)
            VStack(alignment: .leading, spacing: 6) {
                Text(conversation.title).font(.body.weight(.medium)).lineSpacing(3).lineLimit(3).foregroundStyle(AGTheme.text)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { metadata }
                    VStack(alignment: .leading, spacing: 4) { metadata }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(AGTheme.secondary).padding(.top, 5).accessibilityHidden(true)
        }.padding(.vertical, 8).frame(minHeight: 44).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    @ViewBuilder private var metadata: some View {
        Text(presentation.title).font(.caption).foregroundStyle(status.color)
        if conversation.modified != .distantPast { AGRelativeTime(date: conversation.modified) }
    }
}

struct NewConversationSheet: View {
    @ObservedObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var project = ""
    @State private var environment = ""
    var selected: RemoteProject? { store.projects.first { $0.id == project } }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "desktopcomputer").font(.title2).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("当前电脑").font(.caption).foregroundStyle(AGTheme.secondary)
                            Text(store.instanceName).font(AGTheme.mono(.body, weight: .medium))
                        }
                        Spacer()
                        VStack(spacing: 4) {
                            AGStatusMark(status: store.loading ? .running : .complete)
                            Text(store.loading ? "同步中" : "已同步").font(.caption).foregroundStyle(AGTheme.secondary)
                        }
                    }.padding(.vertical, 8).accessibilityElement(children: .combine)
                }.listRowBackground(AGTheme.surface)
                Section {
                    Picker("项目", selection: $project) {
                        Text("电脑当前工作区").tag("")
                        ForEach(store.projects, id: \.id) { Text($0.name).tag($0.id) }
                    }.frame(minHeight: 44)
                    if let selected, !selected.environments.environments.isEmpty {
                        Picker("环境", selection: $environment) {
                            Text("项目默认环境").tag("")
                            ForEach(selected.environments.environments, id: \.id) { Text($0.name.isEmpty ? $0.id : $0.name).tag($0.id) }
                        }.frame(minHeight: 44).transition(.opacity)
                    }
                } footer: { Text("在所选电脑上创建会话，随后即可发送消息。").foregroundStyle(AGTheme.secondary) }
                    .listRowBackground(AGTheme.surface)
            }.scrollContentBackground(.hidden).animation(AGTheme.motion(reduced), value: project)
                .navigationTitle("新建会话").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.frame(minHeight: 44) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("创建会话") {
                            store.create(project: selected, environment: selected?.environments.environments.first { $0.id == environment })
                            dismiss()
                        }.buttonStyle(AGButtonStyle(primary: true)).disabled(store.mutationBusy)
                    }
                }.agScreen().presentationDragIndicator(.visible)
                .onAppear { project = store.projectID }
                .onChange(of: project) { _ in environment = "" }
        }
    }
}

struct ClientSettingsView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var auth: AuthSessionManager
    var requestLogin: () -> Void = {}
    @State private var showsMascot = false
    @Environment(\.dismiss) private var dismiss
    @State private var confirmLogout = false
    @State private var diagnostics = false
    @State private var showsQuota = false
    private var presentation: ConnectionPresentation { .init(state: auth.state) }
    private var indicator: AGStatus {
        switch presentation.indicator {
        case .success: return .complete
        case .warning: return .waiting
        case .error: return .error
        case .neutral: return .idle
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { showsMascot = true } label: {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { AGMascotStage(); appIdentity }
                            VStack(alignment: .leading, spacing: 16) { AGMascotStage(); appIdentity }
                        }.padding(.vertical, 8)
                    }.buttonStyle(AGQuietButtonStyle()).accessibilityLabel("查看 Antigravity 形象与版本")
                }.listRowBackground(AGTheme.surface)
                Section("连接") {
                    HStack(alignment: .top, spacing: 12) {
                        Circle().fill(indicator.color).frame(width: 8, height: 8).frame(width: 18, height: 18).padding(.top, 3).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(presentation.title).font(.body.weight(.medium))
                            if auth.state == .verified {
                                Text(store.instanceID == nil ? "点击下方可切换账号" : store.instanceName)
                                    .font(AGTheme.mono()).foregroundStyle(AGTheme.secondary)
                            }
                            if let error = auth.storageError { Text(error).font(.caption).foregroundStyle(AGTheme.danger) }
                        }
                    }.padding(.vertical, 8).accessibilityElement(children: .combine)
                    ForEach(presentation.actions, id: \.self) { action in
                        switch action {
                        case .login:
                            Button(action: openLogin) { Text("登录 Google 账号").frame(maxWidth: .infinity) }.buttonStyle(AGButtonStyle(primary: true))
                        case .sync:
                            Button { store.refresh(force: true) } label: { settingsRow("验证并同步电脑", icon: "arrow.clockwise") }
                        case .switchLogin:
                            Button(action: openLogin) {
                                VStack(alignment: .leading, spacing: 4) {
                                    settingsRow("切换或重新登录", icon: "person.crop.circle")
                                    Text("打开 Google 登录页，保留本地草稿").font(.caption).foregroundStyle(AGTheme.secondary)
                                }
                            }
                        case .diagnostics:
                            Button { diagnostics = true } label: { settingsRow("连接诊断", icon: "waveform.path.ecg") }
                        }
                    }
                }.listRowBackground(AGTheme.surface)
                if auth.state == .available || auth.state == .verified {
                    Section("使用情况") {
                        Button { showsQuota = true } label: { settingsRow("剩余额度", icon: "gauge") }
                    }.listRowBackground(AGTheme.surface)
                }
                Section("Bark 通知") {
                    AGCopyButton(text: "agremote://open", title: "复制 Bark 唤起链接").frame(maxWidth: .infinity, alignment: .leading)
                    Text("从通知直接进入会话；未登录时会保留跳转，登录后继续。").font(.callout).foregroundStyle(AGTheme.secondary)
                }.listRowBackground(AGTheme.surface)
                Section {
                    Button { confirmLogout = true } label: {
                        Label("退出登录并清除本地数据", systemImage: "rectangle.portrait.and.arrow.right").foregroundStyle(AGTheme.danger).frame(minHeight: 44)
                    }
                }.listRowBackground(AGTheme.surface)
            }.scrollContentBackground(.hidden).navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.frame(minHeight: 44) } }
                .confirmationDialog("退出登录并清除本地数据？", isPresented: $confirmLogout, titleVisibility: .visible) {
                    Button("退出并清除", role: .destructive) { Task { await store.signOut(); dismiss() } }
                } message: { Text("将清除登录凭据、全部本地未发草稿及待确认发送记录、待处理跳转链接；不影响 Windows 端项目与会话。") }
                .sheet(isPresented: $showsMascot) { MascotShowcaseSheet(auth: auth) }
                .sheet(isPresented: $diagnostics) { DiagnosticsContainer(auth: auth) }
                .sheet(isPresented: $showsQuota) { QuotaView(store: store) }
                .agScreen().presentationDragIndicator(.visible)
        }
    }
    private func openLogin() {
        requestLogin()
    }
    private var appIdentity: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Antigravity").font(.headline).foregroundStyle(AGTheme.text)
            Text(MascotShowcaseSheet.version).font(AGTheme.mono()).foregroundStyle(AGTheme.secondary)
            Text("Windows 远程协作客户端").font(.caption).foregroundStyle(AGTheme.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func settingsRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 12) { Image(systemName: icon).frame(width: 22).foregroundStyle(AGTheme.secondary).accessibilityHidden(true); Text(title); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(AGTheme.secondary).accessibilityHidden(true) }.frame(minHeight: 44)
    }
}

private struct DiagnosticsContainer: View {
    @StateObject private var diagnostics: ConnectionDiagnosticsStore
    let auth: AuthSessionManager
    @Environment(\.dismiss) private var dismiss
    init(auth: AuthSessionManager) { self.auth = auth; _diagnostics = StateObject(wrappedValue: ConnectionDiagnosticsStore(auth: auth)) }
    var body: some View {
        ConnectionDiagnosticsView(store: diagnostics, auth: auth)
            .safeAreaInset(edge: .bottom) {
                Button { diagnostics.cancel(); dismiss() } label: { Text("关闭诊断").frame(maxWidth: .infinity) }.buttonStyle(AGButtonStyle(primary: true)).padding(16).modifier(AGBarMaterial())
            }
    }
}
