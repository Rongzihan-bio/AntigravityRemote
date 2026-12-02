import SwiftUI

struct DiagnosticCheck: Identifiable {
    enum Result { case waiting, running, passed, failed }
    let id: String
    let title: String
    var result: Result = .waiting
    var detail = "尚未检查"
}

/// Read-only diagnostics. Account changes, Bark routing and logout belong to the main SessionStore.
@MainActor
final class ConnectionDiagnosticsStore: ObservableObject {
    let auth: AuthSessionManager
    private let client: RemoteClient
    private let defaults: UserDefaults
    private var work: Task<Void, Never>?
    private var generation = 0
    private var workAccount: String?
    @Published private(set) var instances: [WireInstance] = []
    @Published private(set) var conversations: [RemoteConversation] = []
    @Published private(set) var selectedInstance: String?
    @Published private(set) var selectedConversation: String?
    @Published private(set) var history: Agremote_Validation_HistoryResponse?
    @Published private(set) var busy = false
    @Published var notice: String?
    @Published private(set) var checks = ConnectionDiagnosticsStore.freshChecks()
    var canCheck: Bool { auth.state == .available || auth.state == .verified }
    private static func freshChecks() -> [DiagnosticCheck] {
        [DiagnosticCheck(id: "instances", title: "电脑列表"), DiagnosticCheck(id: "conversations", title: "会话列表"),
         DiagnosticCheck(id: "history", title: "历史快照"), DiagnosticCheck(id: "stream", title: "只读状态流")]
    }
    init(auth: AuthSessionManager, client: RemoteClient? = nil, defaults: UserDefaults = .standard) {
        self.auth = auth; self.client = client ?? GoogleRemoteClient(auth: auth); self.defaults = defaults
        selectedInstance = defaults.string(forKey: "native.lastInstance")
    }
    func start() async { await auth.restore(); if canCheck { refresh() } }
    func refresh() {
        guard canCheck else { cancel(); return }
        run { store, ticket in
            store.instances = []; store.conversations = []; store.history = nil; store.checks = Self.freshChecks()
            store.update("instances", .running, "正在使用 URLSession 验证")
            do {
                let instances = try await store.client.listInstances()
                try store.check(ticket)
                store.instances = instances
                store.update("instances", .passed, "接口成功，返回 \(instances.count) 台电脑")
                let previous = store.selectedInstance
                if let previous, instances.contains(where: { $0.uuid == previous }) { store.selectedInstance = previous }
                else { store.selectedInstance = instances.count == 1 ? instances[0].uuid : nil }
                if previous != store.selectedInstance { store.selectedConversation = nil }
                if let instance = store.selectedInstance { try await store.loadConversations(instance, ticket: ticket) }
            } catch { store.failRunning(error, ticket: ticket) }
        }
    }
    func selectInstance(_ id: String) {
        guard canCheck, instances.contains(where: { $0.uuid == id }) else { return }
        run { store, ticket in
            store.selectedInstance = id; store.selectedConversation = nil; store.conversations = []; store.history = nil
            for key in ["conversations", "history", "stream"] { store.update(key, .waiting, "尚未检查") }
            do { try await store.loadConversations(id, ticket: ticket) }
            catch { store.failRunning(error, ticket: ticket) }
        }
    }
    private func loadConversations(_ instance: String, ticket: Int) async throws {
        defaults.set(instance, forKey: "native.lastInstance")
        update("conversations", .running, "正在读取电脑端会话")
        let result = try await client.listConversations(instance: instance)
        try check(ticket)
        conversations = result
        update("conversations", .passed, "已读取 \(result.count) 个会话")
        if let conversation = selectedConversation, result.contains(where: { $0.id == conversation }) {
            try await probeHistory(instance: instance, conversation: conversation, ticket: ticket)
        } else { selectedConversation = nil }
    }
    func selectConversation(_ conversation: String) {
        guard canCheck, let instance = selectedInstance, conversations.contains(where: { $0.id == conversation }) else { return }
        run { store, ticket in
            store.selectedConversation = conversation
            do { try await store.probeHistory(instance: instance, conversation: conversation, ticket: ticket) }
            catch { store.failRunning(error, ticket: ticket) }
        }
    }
    private func probeHistory(instance: String, conversation: String, ticket: Int) async throws {
        history = nil
        update("history", .running, "正在读取历史快照"); update("stream", .waiting, "等待历史检查")
        let history = try await client.history(instance: instance, conversation: conversation)
        try check(ticket)
        guard history.hasTrajectory, history.trajectory.cascadeID.isEmpty || history.trajectory.cascadeID == conversation else { throw RemoteError.malformed }
        self.history = history
        update("history", .passed, "快照含 \(history.trajectory.steps.count) 个步骤；总数 \(history.numTotalSteps)")
        update("stream", .running, "等待首批匹配步骤（首批等待 20 秒，总探测上限 45 秒）")
        let state = try await client.firstState(instance: instance, conversation: conversation)
        try check(ticket)
        guard state.conversationID == conversation else { throw RemoteError.noState }
        update("stream", .passed, "收到匹配状态，已主动取消只读订阅")
    }
    func cancel() {
        generation += 1; work?.cancel(); work = nil; busy = false
        for index in checks.indices where checks[index].result == .running {
            checks[index].result = .waiting; checks[index].detail = "检查已取消"
        }
    }
    func credentialsChanged() {
        cancel(); instances = []; conversations = []; history = nil; selectedConversation = nil; checks = Self.freshChecks()
    }
    private func run(_ operation: @escaping (ConnectionDiagnosticsStore, Int) async -> Void) {
        cancel(); let ticket = generation; workAccount = auth.accountKey
        busy = true; notice = nil
        work = Task { [weak self] in
            guard let self, ticket == self.generation, !Task.isCancelled else { return }
            await operation(self, ticket)
            if ticket == self.generation { self.busy = false; self.work = nil }
        }
    }
    private func check(_ ticket: Int) throws {
        try Task.checkCancellation()
        if ticket != generation || workAccount != auth.accountKey { throw CancellationError() }
    }
    private func update(_ id: String, _ result: DiagnosticCheck.Result, _ detail: String) {
        guard let index = checks.firstIndex(where: { $0.id == id }) else { return }
        checks[index].result = result; checks[index].detail = detail
    }
    private func failRunning(_ error: Error, ticket: Int) {
        guard ticket == generation, workAccount == auth.accountKey else { return }
        if error as? RemoteError == .loginRequired { auth.markExpired() }
        let detail = RemoteError.safeDescription(error)
        for index in checks.indices where checks[index].result == .running { checks[index].result = .failed; checks[index].detail = detail }
        notice = detail
    }
}
