import SwiftUI
import SwiftProtobuf

@MainActor
final class SessionStore: ObservableObject {
    let auth: AuthSessionManager
    let settings = AppSettings()
    let client: RemoteClient
    let quota: QuotaStore
    private let drafts: DraftStore
    private var conversationCache = ConversationCache()
    private var stateObservedAt: Date?
    private var freshStepIndices: Set<UInt32> = []
    private var memoryWarningObserver: NSObjectProtocol?
    @Published private(set) var showingCachedState = false
    @Published private(set) var scrollPosition = ChatScrollPosition()
    private var listTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var projectTask: Task<Void, Never>?
    private var modelTask: Task<Void, Never>?
    private var pageTask: Task<Void, Never>?
    private var metadataEpoch = 0
    private var metadataAccount: String?
    private var metadataInstance: String?
    private var projectsUpdated: Date?
    private var modelsUpdated: Date?
    private var instancesUpdated: Date?
    private var saveTask: Task<Void, Never>?
    private var mutationTask: Task<Void, Never>?
    private var stopCheckTask: Task<Void, Never>?
    private let stopCheckDelays: [UInt64]
    private var stateRevision = 0
    private var stopNotice: String?
    private var epoch = 0
    private var listEpoch = 0
    private var resumed = true
    private var catalogAccount: String?
    private var reconnectNotice: String?
    private var catalogNotice: String?
    private var approvalNotice: String?
    private let defaults: UserDefaults
    @Published private(set) var instances: [WireInstance] = []
    @Published private(set) var conversations: [RemoteConversation] = []
    @Published private(set) var allConversations: [RemoteConversation] = []
    @Published private(set) var sideChatRootID: String?
    @Published private(set) var projects: [RemoteProject] = []
    @Published private(set) var availableModels = Agremote_Validation_AvailableModels()
    @Published private(set) var instanceID: String?
    @Published var projectID = ""
    @Published var path: [String] = []
    @Published private(set) var scope: ConversationScope?
    @Published private(set) var state = ConversationState()
    @Published var draft = ConversationDraft()
    @Published private(set) var loading = false
    @Published private(set) var connecting = false
    @Published private(set) var mutationBusy = false
    @Published private(set) var pageLoading = false
    @Published private(set) var streamConnected = false
    @Published private(set) var pendingChecked = false
    @Published private(set) var pendingStop: PendingStop?
    @Published private(set) var banner: ClientNotice?
    @Published private(set) var approvalPhase: ApprovalPresentation?
    var notice: String? {
        get { banner?.text }
        set { banner = newValue.map { ClientNotice(text: $0, tone: .info) } }
    }
    var noticeTone: NoticeTone { banner?.tone ?? .info }
    var connectionIssue: Bool { auth.state == .expired || auth.storageError != nil || noticeTone == .error }
    func showNotice(_ text: String, tone: NoticeTone) { banner = ClientNotice(text: text, tone: tone) }
    @Published var showsLogin = false
    @Published var pendingRoute: NativeRoute?
    var title: String {
        chatOptions.first { $0.id == scope?.conversation }?.title ?? allConversations.first { $0.id == scope?.conversation }?.title ?? (isSideChat ? "侧边聊天" : "新会话")
    }
    var chatOptions: [SideChatOption] {
        guard let current = scope?.conversation,
              let root = sideChatRootID ?? SideChatNavigation.rootID(for: current, in: allConversations) else { return [] }
        return SideChatNavigation.options(rootID: root, in: allConversations)
    }
    var isSideChat: Bool {
        guard let current = scope?.conversation else { return false }
        if let root = sideChatRootID { return current != root }
        return chatOptions.first(where: { $0.id == current }).map { !$0.isMain } ?? false
    }
    var canSwitchChat: Bool { !mutationBusy && pendingStop == nil }
    var instanceName: String { instances.first { $0.uuid == instanceID }?.metadata.name ?? "选择电脑" }
    var filteredConversations: [RemoteConversation] {
        ConversationGrouping.filter(conversations, projectID: projectID, projects: projects)
    }
    var modelChoices: [(String, RemoteModel)] {
        let allowed = Set(availableModels.agentModelSorts.flatMap(\.groups).flatMap(\.modelIds))
        return availableModels.models.filter { allowed.isEmpty || allowed.contains($0.key) }.sorted { $0.value.displayName < $1.value.displayName }
    }

    init(auth: AuthSessionManager, client: RemoteClient? = nil, drafts: DraftStore = DraftStore(), defaults: UserDefaults = .standard,
         stopCheckDelays: [UInt64] = [0, 250_000_000, 1_000_000_000, 2_000_000_000]) {
        self.auth = auth; self.client = client ?? GoogleRemoteClient(auth: auth); self.drafts = drafts; self.defaults = defaults
        self.quota = QuotaStore(auth: auth, client: self.client)
        self.stopCheckDelays = stopCheckDelays
        memoryWarningObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.clearConversationCache() }
        }
        pendingRoute = defaults.data(forKey: "native.pendingRoute").flatMap { try? JSONDecoder().decode(NativeRoute.self, from: $0) }
    }
    deinit { if let memoryWarningObserver { NotificationCenter.default.removeObserver(memoryWarningObserver) } }
    func start() async { await auth.restore(); if auth.state == .available || auth.state == .verified { refresh() } }
    func refresh(force: Bool = false) {
        if loading && !force { return }
        listTask?.cancel(); listEpoch += 1
        let ticket = listEpoch
        loading = true; notice = nil
        listTask = Task { [weak self] in
            guard let self else { return }
            defer { if ticket == self.listEpoch { self.loading = false } }
            do {
                let instances: [WireInstance]
                if !force, self.catalogAccount == self.auth.accountKey, self.auth.state == .verified,
                   !self.instances.isEmpty, let updated = self.instancesUpdated, Date().timeIntervalSince(updated) < 30 {
                    instances = self.instances
                } else {
                    instances = try await self.client.listInstances()
                    try Task.checkCancellation()
                    guard ticket == self.listEpoch else { return }
                    self.instancesUpdated = Date()
                }
                try Task.checkCancellation()
                guard ticket == self.listEpoch else { return }
                self.catalogAccount = self.auth.accountKey
                self.instances = instances
                let saved = self.auth.accountKey.flatMap { self.defaults.string(forKey: "native.instance." + $0) }
                let preferred = self.pendingRoute?.instance ?? self.instanceID ?? saved
                let selected = instances.first { $0.uuid == preferred }?.uuid ?? (self.pendingRoute?.instance == nil && instances.count == 1 ? instances.first?.uuid : nil)
                guard self.instanceID == selected || self.canSwitchChat else { return }
                if let selected {
                    if self.instanceID != selected { self.closeConversation(); self.projectID = "" }
                    self.instanceID = selected
                    try await self.loadWorkspace(selected, ticket: ticket, force: force)
                } else {
                    self.closeConversation(); self.resetCatalogs(); self.instanceID = nil; self.conversations = []; self.allConversations = []; self.projectID = ""
                    if preferred != nil { self.showNotice("目标电脑暂不可用，请检查 Windows 的 Remote 连接。", tone: .warning) }
                }
            } catch { if ticket == self.listEpoch && !Task.isCancelled { self.showNotice(RemoteError.safeDescription(error), tone: .error) } }
        }
    }
    func selectInstance(_ id: String) {
        guard instances.contains(where: { $0.uuid == id }) else { return }
        if let target = pendingRoute?.instance, target != id { notice = "待处理链接绑定另一台电脑，请先取消该链接。"; return }
        closeConversation(); resetCatalogs(); conversations = []; allConversations = []; projectID = ""; instanceID = id
        listTask?.cancel(); loading = false
        refresh()
    }
    private func loadWorkspace(_ id: String, ticket: Int, force: Bool) async throws {
        updateCatalogs(instance: id, force: force)
        let account = auth.accountKey
        var attempt = 0
        while ticket == listEpoch, instanceID == id, auth.accountKey == account, resumed {
            do {
                try await client.subscribeConversations(instance: id) { [weak self] list in
                    try Task.checkCancellation()
                    guard let self, ticket == self.listEpoch, self.instanceID == id, self.auth.accountKey == account else { return }
                    self.allConversations = list; self.conversations = list.filter(\.isRootConversation); self.loading = false; attempt = 0
                    if let account { self.defaults.set(id, forKey: "native.instance." + account) }
                    if let message = self.catalogNotice, self.notice == message { self.notice = nil }
                    self.catalogNotice = nil
                    self.resolveCatalogRoute()
                }
                try Task.checkCancellation()
            } catch {
                guard ticket == listEpoch, instanceID == id, auth.accountKey == account, !Task.isCancelled else { return }
                loading = false
                if (error as? RemoteError) == .loginRequired { auth.markExpired(); showNotice(RemoteError.safeDescription(error), tone: .error); return }
                let message = "会话列表连接暂时中断，正在重新同步：" + RemoteError.safeDescription(error)
                if notice == nil || notice == catalogNotice { showNotice(message, tone: .error) }
                catalogNotice = message
            }
            // Read-only catalog streams may end at a server lease boundary. Reconnect with a fresh map.
            // Never reconnect a chat or retry a write as a side effect of this subscription.
            attempt += 1
            try await Task.sleep(nanoseconds: UInt64(min(30, 1 << min(attempt, 4))) * 1_000_000_000)
        }
    }
    private func resolveCatalogRoute() {
        // Optional catalogs load independently; they never delay the conversation list or a Bark route.
        if let route = pendingRoute, route.externalURL == nil {
            if let conversation = route.conversation {
                // There is no protocol marker declaring the initial summary batch complete.
                // Keep the route pending so a later project batch can resolve it.
                guard allConversations.contains(where: { $0.id == conversation && $0.isRootConversation }) ||
                      SideChatNavigation.rootID(for: conversation, in: allConversations).map({ root in
                          SideChatNavigation.options(rootID: root, in: allConversations).contains { $0.id == conversation }
                      }) == true else { return }
                if scope?.conversation == conversation, !route.reload { clearRoute(); return }
                guard canSwitchChat else { return }
                open(conversation)
            } else if scope != nil, route.reload {
                guard canSwitchChat else { return }
                reconnect()
            }
            clearRoute()
        }
    }
    func resumePendingNavigation() {
        guard resumed, canSwitchChat, let route = pendingRoute else { return }
        if let target = route.instance, target != instanceID { refresh() }
        else { resolveCatalogRoute() }
    }

    private func resetCatalogs() {
        quota.reset()
        metadataEpoch += 1; projectTask?.cancel(); modelTask?.cancel()
        projectTask = nil; modelTask = nil; projectsUpdated = nil; modelsUpdated = nil
        metadataAccount = nil; metadataInstance = nil; projects = []; availableModels = .init()
    }
    private func updateCatalogs(instance: String, force: Bool) {
        guard let account = auth.accountKey else { return }
        if metadataAccount != account || metadataInstance != instance { resetCatalogs(); metadataAccount = account; metadataInstance = instance }
        let generation = metadataEpoch
        if projectTask == nil, force || projectsUpdated.map({ Date().timeIntervalSince($0) >= 300 }) ?? true {
            projectTask = Task { [weak self] in
                guard let self else { return }
                defer { if self.metadataEpoch == generation { self.projectTask = nil } }
                do {
                    let projects = try await self.client.projects(instance: instance)
                    try Task.checkCancellation()
                    guard self.metadataEpoch == generation, self.instanceID == instance, self.auth.accountKey == account else { return }
                    self.projects = projects; self.projectsUpdated = Date()
                } catch {
                    if !Task.isCancelled, self.metadataEpoch == generation, self.auth.accountKey == account, self.notice == nil {
                        self.showNotice("项目列表未加载：" + RemoteError.safeDescription(error), tone: .warning)
                    }
                }
            }
        }
        if modelTask == nil, force || modelsUpdated.map({ Date().timeIntervalSince($0) >= 300 }) ?? true {
            modelTask = Task { [weak self] in
                guard let self else { return }
                defer { if self.metadataEpoch == generation { self.modelTask = nil } }
                do {
                    let models = try await self.client.models(instance: instance)
                    try Task.checkCancellation()
                    guard self.metadataEpoch == generation, self.instanceID == instance, self.auth.accountKey == account else { return }
                    self.availableModels = models; self.modelsUpdated = Date()
                } catch {
                    if !Task.isCancelled, self.metadataEpoch == generation, self.auth.accountKey == account, self.notice == nil {
                        self.showNotice("模型列表未加载，将使用电脑端默认模型。", tone: .warning)
                    }
                }
            }
        }
    }

    func open(_ conversation: String, preservingNavigation: Bool = false) {
        let openedAt = ContinuousClock.now
        guard let id = instanceID, let account = auth.accountKey else { showsLogin = true; return }
        let previousPath = path
        closeConversation()
        sideChatRootID = SideChatNavigation.rootID(for: conversation, in: allConversations)
        let scope = ConversationScope(account: account, instance: id, conversation: conversation)
        self.scope = scope; draft = drafts.read(scope); pendingChecked = false
        if draft.modelID.isEmpty { draft.modelID = availableModels.defaultAgentModelID }
        let cached = conversationCache.value(for: scope)
        if let cached {
            state = cached.state; scrollPosition = cached.scroll; stateObservedAt = cached.observedAt
            showingCachedState = true
        }
        path = preservingNavigation && !previousPath.isEmpty ? previousPath : [conversation]
        auth.performance.reset(.chatFirstFrameMs)
        reconnect(openedAt: openedAt, preservingCachedHistory: cached != nil)
    }
    func switchChat(_ id: String) {
        guard id != scope?.conversation else { return }
        guard canSwitchChat else { showNotice("请先等待当前操作或停止状态确认，再切换聊天。", tone: .warning); return }
        guard let root = chatOptions.first(where: \.isMain)?.id, chatOptions.contains(where: { $0.id == id }) else {
            showNotice("侧边聊天列表已变化，请重新选择。", tone: .warning); return
        }
        open(id, preservingNavigation: true)
        sideChatRootID = root
    }
    func closeConversation() {
        cacheCurrentConversation()
        if let approvalNotice, notice == approvalNotice { notice = nil }
        approvalNotice = nil
        approvalPhase = nil
        clearReconnectNotice()
        clearPendingStop()
        flushDraft(); saveTask?.cancel(); epoch += 1; streamTask?.cancel(); streamTask = nil; pageTask?.cancel(); pageTask = nil
        scope = nil; sideChatRootID = nil; path = []; state = .init(); connecting = false; streamConnected = false; pageLoading = false
        draft = .init(); pendingChecked = false
        showingCachedState = false; stateObservedAt = nil; freshStepIndices = []; scrollPosition = .init()
    }
    func saveScrollPosition(_ position: ChatScrollPosition, for source: ConversationScope) {
        if source == scope { scrollPosition = position }
        conversationCache.updateScroll(position, for: source)
    }
    func clearConversationCache() { conversationCache.removeAll() }
    private func cacheCurrentConversation() {
        guard let scope, scope.account == auth.accountKey, let stateObservedAt else { return }
        conversationCache.insert(state, scope: scope, scroll: scrollPosition, observedAt: stateObservedAt)
    }
    func saveDraftSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000); self?.flushDraft() } catch {}
        }
    }
    func flushDraft() {
        guard let scope else { return }
        do { try drafts.write(draft, scope: scope) } catch { showNotice("草稿保存失败，请先复制输入内容。", tone: .error) }
    }
    func setActive(_ active: Bool) {
        resumed = active
        if active {
            // Returning from a Google authorization window must not validate before the login CTA.
            guard !showsLogin else { return }
            if scope != nil { reconnect(); checkStop() }
            if auth.state == .verified || auth.state == .available { refresh() }
        } else {
            flushDraft(); epoch += 1; listEpoch += 1; streamTask?.cancel(); listTask?.cancel(); stopCheckTask?.cancel(); pageTask?.cancel()
            metadataEpoch += 1; projectTask?.cancel(); modelTask?.cancel(); projectTask = nil; modelTask = nil
            connecting = false; streamConnected = false; loading = false; pageLoading = false; approvalPhase = nil
        }
    }
    func reconnect(openedAt: ContinuousClock.Instant? = nil, preservingCachedHistory: Bool = false) {
        guard let scope, resumed else { return }
        streamTask?.cancel(); pageTask?.cancel(); pageLoading = false; epoch += 1
        let ticket = epoch
        approvalPhase = nil
        freshStepIndices = []
        connecting = true; streamConnected = false
        streamTask = Task { [weak self] in
            guard let self else { return }
            var attempt = 0
            var recordedFirstFrame = false
            while self.current(scope, ticket) && self.resumed {
                self.connecting = true
                self.freshStepIndices = []
                do {
                    let previousDisplay = preservingCachedHistory ? self.state : ConversationState()
                    var firstPage = true
                    var bootstrap = ConversationState()
                    if !preservingCachedHistory { bootstrap.trajectoryID = self.state.trajectoryID; bootstrap.status = self.state.status }
                    // StreamAgentStateUpdates supplies the initial indexed tail itself (last 50 steps).
                    // Do not download a full GetCascadeTrajectory before this same snapshot.
                    try await self.client.subscribe(instance: scope.instance, conversation: scope.conversation) { update in
                        guard self.current(scope, ticket), update.conversationID == scope.conversation else { return }
                        if firstPage {
                            try bootstrap.merge(update)
                            if update.hasMainTrajectoryUpdate, update.mainTrajectoryUpdate.hasStepsUpdate {
                                self.state = ConversationCache.retainingEarlierPages(from: previousDisplay, in: bootstrap,
                                    tailStart: update.mainTrajectoryUpdate.stepsUpdate.indices.min())
                                self.showingCachedState = false; firstPage = false
                                if let openedAt, !recordedFirstFrame {
                                    self.auth.performance.record(.chatFirstFrameMs, since: openedAt)
                                    recordedFirstFrame = true
                                }
                            } else { try self.state.merge(update) }
                        } else { try self.state.merge(update) }
                        if update.hasMainTrajectoryUpdate {
                            let trajectory = update.mainTrajectoryUpdate
                            if trajectory.hasStepsUpdate { self.freshStepIndices.formUnion(trajectory.stepsUpdate.indices) }
                            self.freshStepIndices.formUnion(trajectory.waitingSteps.map(\.stepIndex))
                        }
                        if !firstPage { self.stateObservedAt = Date() }
                        self.stateRevision += 1
                        if let phase = self.approvalPhase, phase.phase == .submitted,
                           !phase.ticket.matches(scope: scope, state: self.state) { self.approvalPhase = nil }
                        if !firstPage { self.reconcileStop() }
                        self.streamConnected = true
                        self.connecting = firstPage && (self.state.steps.isEmpty || self.showingCachedState)
                        attempt = 0
                        self.clearReconnectNotice()
                        if !firstPage { self.reconcileDelivery(scope) }
                    }
                    guard self.current(scope, ticket) else { return }
                    self.streamConnected = false; self.connecting = false
                    // Re-subscribe for a fresh bounded tail at a server lease boundary.
                } catch {
                    guard self.current(scope, ticket), !Task.isCancelled else { return }
                    self.streamConnected = false; self.connecting = false
                    if (error as? RemoteError) == .loginRequired { self.auth.markExpired(); self.showNotice(RemoteError.safeDescription(error), tone: .error); return }
                    let message = "连接暂时中断，正在重新同步：" + RemoteError.safeDescription(error)
                    self.reconnectNotice = message; self.showNotice(message, tone: .error)
                }
                attempt += 1
                do { try await Task.sleep(nanoseconds: UInt64(min(30, 1 << min(attempt, 4))) * 1_000_000_000) } catch { return }
            }
        }
    }
    private func clearReconnectNotice() {
        if let reconnectNotice, notice == reconnectNotice { notice = nil }
        reconnectNotice = nil
    }
    private func current(_ scope: ConversationScope, _ ticket: Int) -> Bool { self.scope == scope && epoch == ticket && auth.accountKey == scope.account }
    func loadMore() {
        guard let scope, let range = state.previousPageRange, !pageLoading else { return }
        let ticket = epoch, trajectory = state.trajectoryID
        pageLoading = true
        pageTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.current(scope, ticket) { self.pageLoading = false; self.pageTask = nil } }
            do {
                let update = try await self.client.historySlice(instance: scope.instance, conversation: scope.conversation, range: range)
                try Task.checkCancellation()
                guard self.current(scope, ticket), self.state.trajectoryID == trajectory else { return }
                try self.state.insertSlice(update, range: range)
                // insertSlice preserves displayed rows already refreshed by the live stream.
                // A historical response must not grant freshness to a retained cached row
                // whose content differs from the actual response we just checked.
                let page = update.mainTrajectoryUpdate.stepsUpdate
                for (index, step) in zip(page.indices, page.steps) where self.state.steps[index] == step.displayProjection() {
                    self.freshStepIndices.insert(index)
                }
                if update.mainTrajectoryUpdate.stepsUpdate.indices.isEmpty { self.notice = "服务端暂未返回更多历史，请重新同步。" }
                self.reconcileDelivery(scope)
            } catch { if self.current(scope, ticket), !Task.isCancelled { self.showNotice(RemoteError.safeDescription(error), tone: .error) } }
        }
    }

    func create(project: RemoteProject?, environment: Agremote_Validation_Environment?) {
        guard let instance = instanceID, !mutationBusy else { return }
        let account = auth.accountKey
        var request = Agremote_Validation_StartRequest()
        request.cascadeID = UUID().uuidString; request.source = 1; request.trajectoryType = 4; request.backend = 1
        request.remoteControlDetails = Self.remoteDetails
        if let project {
            request.projectEnvConfig.projectID = project.id
            request.projectEnvConfig.environmentID = environment?.id ?? ""
            request.workspaceUris = (environment?.resources ?? project.projectResources).resources.flatMap { [$0.folderUri, $0.gitFolder.folderUri] }.filter { !$0.isEmpty }
        }
        let requestCopy = request
        notice = "正在电脑端创建会话…"
        mutationBusy = true
        mutationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.mutationBusy = false
                if self.notice == "正在电脑端创建会话…" { self.notice = nil }
            }
            do {
                let conversation = try await self.client.create(instance: instance, request: requestCopy)
                guard self.instanceID == instance, self.auth.accountKey == account else { return }
                if self.notice == "正在电脑端创建会话…" { self.notice = nil }
                self.conversations.insert(RemoteConversation(id: conversation, title: "新会话", stepCount: 0), at: 0)
                self.allConversations.insert(RemoteConversation(id: conversation, title: "新会话", stepCount: 0), at: 0)
                self.open(conversation)
            } catch {
                // Never repeat StartCascade after an ambiguous response; reconcile the chosen UUID first.
                if let list = try? await self.client.listConversations(instance: instance), self.instanceID == instance, self.auth.accountKey == account {
                    self.conversations = list
                    self.allConversations = list + self.allConversations.filter { !$0.isRootConversation }
                    if list.contains(where: { $0.id == requestCopy.cascadeID }) { self.open(requestCopy.cascadeID); return }
                }
                self.showNotice("新建结果尚未确认，已重新核对会话列表。" + RemoteError.safeDescription(error), tone: .warning)
            }
        }
    }
    static var remoteDetails: Agremote_Validation_RemoteDetails {
        var value = Agremote_Validation_RemoteDetails()
        value.userAgent = "AntigravityRemote-iOS/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")
        value.transport = 1; return value
    }
    func send() {
        guard !showingCachedState else { showNotice("正在核对当前会话，请同步完成后发送。", tone: .info); return }
        guard let scope, auth.accountKey == scope.account, !mutationBusy, pendingStop == nil, draft.pendingMessageID == nil, !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty else { return }
        if !draft.images.isEmpty, let model = availableModels.models[draft.modelID], !model.supportsImages { notice = "当前模型不支持图片，请先选择支持图片的模型。"; return }
        let sent = draft
        let messageID = UUID().uuidString
        var request = Agremote_Validation_SendRequest(); request.cascadeID = scope.conversation; request.clientMessageID = messageID
        if !sent.text.isEmpty { var item = Agremote_Validation_TextItem(); item.text = sent.text; request.items = [item] }
        request.media = sent.images.map { image in var value = Agremote_Validation_Media(); value.inlineData = image.data; value.mimeType = "image/jpeg"; value.displayName = image.name; return value }
        if let model = availableModels.models[sent.modelID], !model.disabled {
            request.cascadeConfig.plannerConfig.requestedModel.model = model.model
            request.cascadeConfig.plannerConfig.modelName = sent.modelID
        }
        request.remoteControlDetails = Self.remoteDetails
        draft.pendingMessageID = messageID; pendingChecked = false
        do { try drafts.write(draft, scope: scope) } catch { draft.pendingMessageID = nil; showNotice("无法安全记录待发送内容，消息未发送。", tone: .error); return }
        mutationBusy = true
        let outbound = request
        mutationTask = Task { [weak self] in
            guard let self else { return }; defer { self.mutationBusy = false }
            do {
                try await self.client.send(instance: scope.instance, request: outbound)
                self.completeDelivery(scope, messageID: messageID, sent: sent)
            } catch {
                if self.scope == scope { self.showNotice("发送结果未确认，正在核对服务器；不会自动重发。" + RemoteError.safeDescription(error), tone: .warning); self.checkPending() }
            }
        }
    }
    private func completeDelivery(_ scope: ConversationScope, messageID: String, sent: ConversationDraft) {
        guard auth.accountKey == scope.account else { return }
        var latest = self.scope == scope ? draft : drafts.read(scope)
        guard latest.pendingMessageID == messageID else { return }
        latest.pendingMessageID = nil
        if latest.text == sent.text { latest.text = "" }
        let ids = Set(sent.images.map(\.id)); latest.images.removeAll { ids.contains($0.id) }
        try? drafts.write(latest, scope: scope)
        if self.scope == scope { draft = latest; pendingChecked = false }
    }
    private func reconcileDelivery(_ scope: ConversationScope) {
        guard self.scope == scope, let id = draft.pendingMessageID,
              freshStepIndices.contains(where: { state.steps[$0]?.userInput.clientMessageID == id }) else { return }
        completeDelivery(scope, messageID: id, sent: draft)
    }
    func checkPending() {
        guard let scope, let messageID = draft.pendingMessageID else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.client.history(instance: scope.instance, conversation: scope.conversation)
                guard self.scope == scope, self.auth.accountKey == scope.account, self.draft.pendingMessageID == messageID else { return }
                var checked = ConversationState(); checked.snapshot(snapshot)
                if checked.containsMessage(messageID) { self.completeDelivery(scope, messageID: messageID, sent: self.draft) }
                else { self.pendingChecked = true; self.notice = "已核对当前历史，尚未找到这条消息；可能仍在排队，请稍后再次核对。" }
                self.reconnect()
            } catch { if self.scope == scope { self.showNotice(RemoteError.safeDescription(error), tone: .error) } }
        }
    }
    func releasePendingAfterConfirmation() { guard pendingChecked else { return }; draft.pendingMessageID = nil; pendingChecked = false; flushDraft() }
    func stop() {
        guard !showingCachedState else { showNotice("正在核对当前会话，请同步完成后停止。", tone: .info); return }
        guard let scope, auth.accountKey == scope.account, state.isRunning, !mutationBusy, pendingStop == nil else { return }
        let operation = PendingStop(scope: scope)
        pendingStop = operation // Immediate feedback, before any network await.
        mutationBusy = true
        mutationTask = Task { [weak self] in
            guard let self else { return }; defer { self.mutationBusy = false }
            guard self.isCurrentStop(operation) else { return }
            do {
                try await self.client.stop(instance: scope.instance, conversation: scope.conversation)
                guard self.isCurrentStop(operation) else { return }
                self.pendingStop?.phase = .waiting
            } catch {
                guard self.isCurrentStop(operation) else { return }
                self.pendingStop?.phase = .unconfirmed
                self.showStopNotice("停止结果待核对：" + RemoteError.safeDescription(error))
            }
            // Keep the healthy subscription alive so its terminal event arrives without reloading history.
            self.checkStop()
        }
    }
    func checkStop() {
        guard let operation = pendingStop, operation.phase != .requesting, resumed else { return }
        stopCheckTask?.cancel()
        if operation.phase == .unconfirmed { pendingStop?.phase = .checking }
        stopCheckTask = Task { [weak self] in
            guard let self else { return }
            for delay in self.stopCheckDelays {
                do {
                    try await Task.sleep(nanoseconds: delay)
                    guard self.isCurrentStop(operation), self.resumed else { return }
                    let revision = self.stateRevision
                    // Side questions are deliberately absent from the diagnostics root catalog.
                    // Probe the exact child stream instead; an unknown/mismatched status never confirms a stop.
                    let stopped: Bool
                    if self.isSideChat || self.allConversations.first(where: { $0.id == operation.scope.conversation })?.trajectoryType == 22 {
                        let update = try await self.client.firstState(instance: operation.scope.instance, conversation: operation.scope.conversation)
                        var checked = ConversationState()
                        try checked.merge(update)
                        stopped = update.conversationID == operation.scope.conversation && checked.status == 1
                    } else {
                        let list = try await self.client.listConversations(instance: operation.scope.instance)
                        stopped = list.first(where: { $0.id == operation.scope.conversation })?.status == 1
                    }
                    try Task.checkCancellation()
                    guard self.isCurrentStop(operation), self.resumed else { return }
                    if revision == self.stateRevision, stopped {
                        self.state.status = 1; self.stateRevision += 1
                        if let index = self.conversations.firstIndex(where: { $0.id == operation.scope.conversation }) { self.conversations[index].status = 1 }
                        if let index = self.allConversations.firstIndex(where: { $0.id == operation.scope.conversation }) { self.allConversations[index].status = 1 }
                        self.clearPendingStop(); return
                    }
                } catch {
                    guard self.isCurrentStop(operation), !Task.isCancelled else { return }
                    if error as? RemoteError == .loginRequired { self.auth.markExpired(); break }
                }
            }
            guard self.isCurrentStop(operation), self.resumed else { return }
            self.pendingStop?.phase = .unconfirmed
            self.showStopNotice("尚未确认电脑已停止，可点按同步核对状态。")
        }
    }
    private func isCurrentStop(_ operation: PendingStop) -> Bool {
        pendingStop?.id == operation.id && scope == operation.scope && auth.accountKey == operation.scope.account
    }
    private func reconcileStop() {
        if state.status == 1, pendingStop?.scope == scope { clearPendingStop() }
    }
    private func showStopNotice(_ message: String) { stopNotice = message; showNotice(message, tone: .warning) }
    private func clearPendingStop() {
        stopCheckTask?.cancel(); stopCheckTask = nil; pendingStop = nil
        if let stopNotice, notice == stopNotice { notice = nil }
        stopNotice = nil
    }

    private func showApprovalNotice(_ text: String, tone: NoticeTone) {
        approvalNotice = text; showNotice(text, tone: tone)
    }

    func approve(_ ticket: ApprovalTicket, answer: Agremote_Validation_Interaction.OneOf_Answer) {
        guard !showingCachedState, freshStepIndices.contains(ticket.index) else {
            showApprovalNotice("此请求尚未完成实时核对，请等待同步后再处理。", tone: .info); return
        }
        guard pendingStop == nil else { notice = "请先等待停止状态确认。"; return }
        guard let scope, !mutationBusy, ticket.matches(scope: scope, state: state) else { showApprovalNotice("此请求已过期，请同步后重新查看。", tone: .warning); return }
        guard let target = ticket.target, ticket.index < UInt32(Int32.max) else { showApprovalNotice("请求缺少完整的来源标识，未提交，请在电脑端处理。", tone: .warning); return }
        let generation = epoch
        approvalPhase = ApprovalPresentation(ticket: ticket, phase: .verifying)
        mutationBusy = true
        mutationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.mutationBusy = false
                if self.approvalPhase?.ticket.id == ticket.id, self.approvalPhase?.phase != .submitted { self.approvalPhase = nil }
            }
            var submissionStarted = false
            do {
                // Verify a fresh, bounded historical slice through the same PROD_UI projection
                // as the displayed stream. GetCascadeTrajectory can use a different representation
                // and index space, so its bytes cannot safely stand in for this displayed step.
                let update = try await self.client.historySlice(instance: scope.instance, conversation: scope.conversation,
                                                                range: ticket.index..<(ticket.index + 1))
                try Task.checkCancellation()
                guard update.conversationID == scope.conversation, update.trajectoryID == ticket.trajectory else { throw ClientActionError.expiredApproval }
                var fresh = ConversationState(); try fresh.merge(update)
                guard self.current(scope, generation),
                      ticket.matches(scope: scope, state: fresh), ticket.matches(scope: scope, state: self.state) else { throw ClientActionError.expiredApproval }
                var interaction = Agremote_Validation_Interaction()
                interaction.trajectoryID = target.trajectory; interaction.stepIndex = target.index
                interaction.answer = answer; interaction.remoteControlDetails = Self.remoteDetails
                self.approvalPhase = ApprovalPresentation(ticket: ticket, phase: .submitting)
                submissionStarted = true
                try await self.client.interact(instance: scope.instance, conversation: target.conversation, interaction: interaction)
                if self.current(scope, generation) {
                    self.approvalPhase = ticket.matches(scope: scope, state: self.state) ? ApprovalPresentation(ticket: ticket, phase: .submitted) : nil
                    self.showApprovalNotice("回答或审批已提交，等待电脑更新。", tone: .success)
                }
            } catch {
                guard self.current(scope, generation), !Task.isCancelled else { return }
                if (error as? RemoteError) == .loginRequired { self.auth.markExpired() }
                if error is ClientActionError { self.showApprovalNotice("请求已变化或过期，未提交回答或审批；请同步后核对最新内容。", tone: .warning) }
                else if submissionStarted { self.showApprovalNotice("回答或审批结果待核对，不会自动重试。" + RemoteError.safeDescription(error), tone: .warning) }
                else { self.showApprovalNotice("未能核对最新请求，尚未提交回答或审批。" + RemoteError.safeDescription(error), tone: .warning) }
            }
            // Keep the live stream and the question editor mounted. A preflight mismatch is not
            // a connection failure; restarting after every decision discarded the current state.
        }
    }
    func receive(_ url: URL) {
        do {
            let route = try NativeRoute.parse(url, settings: settings)
            guard route != NativeRoute() else { return }
            pendingRoute = route
            defaults.set(try JSONEncoder().encode(route), forKey: "native.pendingRoute")
            if route.externalURL == nil, canSwitchChat, auth.state == .verified || auth.state == .available { refresh() }
        } catch { notice = "无法识别跳转链接。" }
    }
    func clearRoute() { pendingRoute = nil; defaults.removeObject(forKey: "native.pendingRoute") }
    func credentialsChanged(_ key: String?) {
        guard catalogAccount != nil && catalogAccount != key || scope.map({ $0.account != key }) == true else { return }
        clearMemory(); notice = "登录会话已更新，请重新同步电脑和会话。"
    }
    private func clearMemory() {
        mutationTask?.cancel(); closeConversation(); conversationCache.removeAll(); listTask?.cancel(); listEpoch += 1
        resetCatalogs(); instancesUpdated = nil
        instances = []; conversations = []; allConversations = []; projects = []; availableModels = .init(); instanceID = nil; projectID = ""
        catalogAccount = nil; catalogNotice = nil; loading = false
    }
    func beginLogin() { clearMemory(); showsLogin = true }
    func signOut() async {
        clearMemory(); clearRoute()
        do { try drafts.clear(); try await auth.signOut() } catch { showNotice(RemoteError.safeDescription(error), tone: .error) }
    }
}

struct PendingStop: Equatable {
    enum Phase {
        case requesting, waiting, checking, unconfirmed
        var title: String {
            switch self {
            case .requesting: return "正在停止…"
            case .waiting: return "停止指令已发送，等待电脑确认…"
            case .checking: return "正在核对停止状态…"
            case .unconfirmed: return "停止结果待确认，点按同步核对"
            }
        }
    }
    let id = UUID()
    let scope: ConversationScope
    var phase: Phase = .requesting
}

private enum ClientActionError: Error { case expiredApproval }
