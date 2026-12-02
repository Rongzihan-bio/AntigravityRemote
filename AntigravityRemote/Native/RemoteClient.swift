import Foundation
import SwiftProtobuf

struct RemoteConversation: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let stepCount: UInt32
    var status: Int32 = 0
    var waiting = false
    var modified: Date = .distantPast
    var workspaceURIs: [String] = []
    var projectID = ""
    var environmentID = ""
    var parentConversationID = ""
    var trajectoryType: Int32 = 0
    var hiddenFromMainList = false
    var sideQuestionIDs: [String] = []
    var sideQuestionTitles: [String: String] = [:]

    var isRootConversation: Bool {
        ConversationCatalog.isRoot(self)
    }
}

/// Native capabilities. The same read-only calls remain available in connection diagnostics.
@MainActor
protocol RemoteClient {
    func listInstances() async throws -> [WireInstance]
    func listConversations(instance: String) async throws -> [RemoteConversation]
    func subscribeConversations(instance: String, receive: @escaping ([RemoteConversation]) throws -> Void) async throws
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse
    func firstState(instance: String, conversation: String) async throws -> Agremote_Validation_StateUpdate
    func projects(instance: String) async throws -> [Agremote_Validation_Project]
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels
    func quotaSummary(instance: String, forceRefresh: Bool) async throws -> Agremote_Validation_QuotaSummary
    func create(instance: String, request: Agremote_Validation_StartRequest) async throws -> String
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws
    func stop(instance: String, conversation: String) async throws
    func interact(instance: String, conversation: String, interaction: Agremote_Validation_Interaction) async throws
    func historyPage(instance: String, conversation: String, offset: UInt32) async throws -> [Agremote_Validation_Step]
    func historySlice(instance: String, conversation: String, range: Range<UInt32>) async throws -> AgentUpdate
    func subscribe(instance: String, conversation: String, receive: @escaping (Agremote_Validation_StateUpdate) throws -> Void) async throws
    func readFile(instance: String, conversation: String, uri: String) async throws -> Agremote_Validation_ReadFileResponse
}

extension RemoteClient {
    func subscribeConversations(instance: String, receive: @escaping ([RemoteConversation]) throws -> Void) async throws {
        try receive(try await listConversations(instance: instance))
    }
    func projects(instance: String) async throws -> [Agremote_Validation_Project] { throw RemoteError.unsupportedEncoding }
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels { throw RemoteError.unsupportedEncoding }
    func quotaSummary(instance: String, forceRefresh: Bool) async throws -> Agremote_Validation_QuotaSummary { throw RemoteError.unsupportedEncoding }
    func create(instance: String, request: Agremote_Validation_StartRequest) async throws -> String { throw RemoteError.unsupportedEncoding }
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws { throw RemoteError.unsupportedEncoding }
    func stop(instance: String, conversation: String) async throws { throw RemoteError.unsupportedEncoding }
    func interact(instance: String, conversation: String, interaction: Agremote_Validation_Interaction) async throws { throw RemoteError.unsupportedEncoding }
    func historyPage(instance: String, conversation: String, offset: UInt32) async throws -> [Agremote_Validation_Step] { throw RemoteError.unsupportedEncoding }
    func subscribe(instance: String, conversation: String, receive: @escaping (Agremote_Validation_StateUpdate) throws -> Void) async throws { throw RemoteError.unsupportedEncoding }
    func historySlice(instance: String, conversation: String, range: Range<UInt32>) async throws -> AgentUpdate {
        let page = try await historyPage(instance: instance, conversation: conversation, offset: range.lowerBound)
        var update = AgentUpdate(); update.conversationID = conversation
        update.mainTrajectoryUpdate.stepsUpdate.steps = Array(page.prefix(range.count))
        update.mainTrajectoryUpdate.stepsUpdate.indices = (0..<min(page.count, range.count)).map { range.lowerBound + UInt32($0) }
        update.mainTrajectoryUpdate.stepsUpdate.totalLength = range.upperBound
        return update
    }
    func readFile(instance: String, conversation: String, uri: String) async throws -> Agremote_Validation_ReadFileResponse { throw RemoteError.unsupportedEncoding }
}

@MainActor
final class GoogleRemoteClient: RemoteClient {
    private let auth: AuthSessionManager
    private let configuration: URLSessionConfiguration
    private let transport: BoundedHTTPTransport
    private let decoder = RemoteUnaryDecoder()
    private let initialStateTimeout: Duration
    private let apiKey: String?

    func quotaSummary(instance: String, forceRefresh: Bool) async throws -> Agremote_Validation_QuotaSummary {
        var request = Agremote_Validation_QuotaRequest()
        request.forceRefresh = forceRefresh
        let result = try await proxy(instance: instance, method: "RetrieveUserQuotaSummary", input: request,
                                     output: Agremote_Validation_QuotaResponse.self)
        guard result.hasResponse else { throw RemoteError.malformed }
        return result.response
    }

    init(auth: AuthSessionManager, sessionConfiguration: URLSessionConfiguration = .ephemeral,
         initialStateTimeout: Duration = .seconds(20), apiKey: String? = RemoteService.apiKey) {
        self.auth = auth
        self.initialStateTimeout = initialStateTimeout
        self.apiKey = RemoteService.validatedAPIKey(apiKey)
        let configuration = sessionConfiguration.copy() as! URLSessionConfiguration
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        self.configuration = configuration
        transport = BoundedHTTPTransport(configuration: configuration)
    }

    private func request(method: String, body: Data) async throws -> URLRequest {
        guard let apiKey else { throw RemoteError.missingRemoteConfiguration }
        let url = URL(string: RemoteService.origin + RemoteService.service + method)!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        for (name, value) in try await authenticationHeaders(for: url) { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue("application/json+protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue("grpc-web-javascript/0.1", forHTTPHeaderField: "X-User-Agent")
        request.setValue("base64", forHTTPHeaderField: "X-Goog-Encode-Response-If-Executable")
        request.setValue(BrowserModel.safariUserAgent, forHTTPHeaderField: "User-Agent")
        // Public RemoteControlComponent metadata, matched to the recorded web bundle.
        request.setValue("true", forHTTPHeaderField: "x-antigravity-test-72e4dd1c-e8ae-4e97-873b-c3d3a01b735d")
        return request
    }

    private func authenticationHeaders(for url: URL) async throws -> [String: String] {
        let start = ContinuousClock.now, generation = auth.sessionEpoch
        defer { if auth.sessionEpoch == generation { auth.performance.record(.authHeadersMs, since: start) } }
        return try await auth.headers(for: url)
    }

    private func validate(_ response: URLResponse, generation: Int) async throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else { throw RemoteError.malformed }
        try Task.checkCancellation()
        try await auth.receiveCookies(from: response, expectedEpoch: generation)
        if response.statusCode == 401 { auth.markExpired(); throw RemoteError.loginRequired }
        if (300..<400).contains(response.statusCode) { throw RemoteError.redirected }
        guard (200..<300).contains(response.statusCode) else { throw RemoteError.http(response.statusCode) }
        return response
    }

    private func unary(method: String, body: Data) async throws -> Data {
        let generation = auth.sessionEpoch
        let request = try await request(method: method, body: body)
        let (data, response) = try await transport.data(for: request)
        let http = try await validate(response, generation: generation)
        return try await decoder.body(data, response: http)
    }

    func listInstances() async throws -> [WireInstance] {
        let start = ContinuousClock.now, generation = auth.sessionEpoch
        defer { if auth.sessionEpoch == generation { auth.performance.record(.listInstancesMs, since: start) } }
        let data = try await unary(method: "ListInstances", body: OuterRPCCodec.listRequest())
        let instances = try await decoder.instances(data)
        guard auth.sessionEpoch == generation else { throw RemoteError.loginRequired }
        auth.markVerified(ifEpoch: generation)
        return instances
    }

    private func proxyRequest<M: SwiftProtobuf.Message>(instance: String, method: String, message: M, streaming: Bool = false) throws -> Data {
        var proxy = WireProxyRequest()
        proxy.targetInstanceUuid = instance
        proxy.rpcPath = RemoteService.languageServer + method
        let bytes = try message.serializedData()
        proxy.payload = streaming ? InnerFrameDecoder.frame(bytes) : bytes
        proxy.headers = ["Content-Type": streaming ? "application/connect+proto" : "application/proto",
                         "Connect-Protocol-Version": "1", "x-is-streaming": String(streaming),
                         "x-jetski-remote-control-user-agent": BrowserModel.safariUserAgent]
        return try OuterRPCCodec.proxyRequest(proxy)
    }

    private func proxy<Input: SwiftProtobuf.Message, Output: SwiftProtobuf.Message>(
        instance: String, method: String, input: Input, output: Output.Type
    ) async throws -> Output {
        let body = try proxyRequest(instance: instance, method: method, message: input)
        let data = try await unary(method: "ProxyCommand", body: body)
        let response = try await decoder.proxy(data)
        try validateInnerHeaders(response.headers)
        return try await decoder.message(response.payload, as: output)
    }

    private func validateInnerHeaders(_ headers: [String: String]) throws {
        if headers["grpc-status"] == "16" { auth.markExpired(); throw RemoteError.loginRequired }
        if let value = headers["grpc-status"], value != "0" { throw RemoteError.rpc(Int(value) ?? 2) }
        if let contentType = headers["content-type"], !contentType.contains("proto") { throw RemoteError.unsupportedEncoding }
    }

    func listConversations(instance: String) async throws -> [RemoteConversation] {
        let start = ContinuousClock.now, generation = auth.sessionEpoch
        defer { if auth.sessionEpoch == generation { auth.performance.record(.listConversationsMs, since: start) } }
        var input = Agremote_Validation_ListConversationsRequest()
        input.excludeSubtrajectories = true
        let response = try await proxy(instance: instance, method: "GetAllCascadeTrajectories", input: input,
                                       output: Agremote_Validation_ListConversationsResponse.self)
        return await decoder.summaries(response)
    }

    /// The official workspace catalog is a stream of map updates/deletes, not the diagnostics snapshot.
    /// Keep consuming after the first batch: other projects may arrive in subsequent messages.
    func subscribeConversations(instance: String, receive: @escaping ([RemoteConversation]) throws -> Void) async throws {
        let start = ContinuousClock.now, generation = auth.sessionEpoch
        let body = try proxyRequest(instance: instance, method: "JetboxSubscribeToSummaries",
                                    message: Agremote_Validation_SummariesRequest(), streaming: true)
        var request = try await request(method: "StreamProxyCommand", body: body)
        request.timeoutInterval = 300
        let configuration = self.configuration.copy() as! URLSessionConfiguration
        configuration.timeoutIntervalForResource = 86400
        configuration.timeoutIntervalForRequest = 300
        let transport = ChunkedHTTPStream(request: request, configuration: configuration)
        let deadline = Task { [initialStateTimeout] in
            do {
                try await Task.sleep(for: initialStateTimeout)
                try Task.checkCancellation()
                transport.cancel(throwing: RemoteError.initialStateTimeout)
            } catch {}
        }
        defer { deadline.cancel(); transport.cancel() }
        let decoder = RemoteSummaryStreamDecoder()
        var received = false
        do {
            for try await packet in transport.events {
                try Task.checkCancellation()
                guard auth.sessionEpoch == generation else { throw CancellationError() }
                switch packet {
                case .response(let response):
                    try await decoder.configure(try await validate(response, generation: generation))
                case .data(let data):
                    if let list = try await decoder.append(data) {
                        try Task.checkCancellation()
                        guard auth.sessionEpoch == generation else { throw CancellationError() }
                        if !received { deadline.cancel(); auth.performance.record(.listConversationsMs, since: start); received = true }
                        try receive(list)
                    }
                }
            }
            // AsyncThrowingStream may end normally when its consumer is cancelled.
            // Do not interpret that lifecycle cancellation as a truncated protocol frame.
            try Task.checkCancellation()
            try await decoder.finish()
            if !received { throw RemoteError.noState }
        } catch {
            if auth.sessionEpoch == generation, !Task.isCancelled, (error as? RemoteError) == .loginRequired { auth.markExpired() }
            throw error
        }
    }

    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse {
        var input = Agremote_Validation_HistoryRequest()
        input.cascadeID = conversation
        input.trajectoryVerbosity = 2
        input.disableRehydration = true
        return try await proxy(instance: instance, method: "GetCascadeTrajectory", input: input,
                               output: Agremote_Validation_HistoryResponse.self)
    }

    func firstState(instance: String, conversation: String) async throws -> Agremote_Validation_StateUpdate {
        var first: Agremote_Validation_StateUpdate?
        try await consumeStates(instance: instance, conversation: conversation, probe: true) { value in first = value; return false }
        guard let first else { throw RemoteError.noState }
        return first
    }

    func subscribe(instance: String, conversation: String, receive: @escaping (Agremote_Validation_StateUpdate) throws -> Void) async throws {
        try await consumeStates(instance: instance, conversation: conversation, probe: false) { value in try receive(value); return true }
    }

    func historySlice(instance: String, conversation: String, range: Range<UInt32>) async throws -> AgentUpdate {
        var result: AgentUpdate?
        var trajectory = ""
        try await consumeStates(instance: instance, conversation: conversation, probe: true, range: range) { update in
            // Initial identity and steps may arrive in separate frames. Only use identity
            // observed on this fresh subscription; never fill it from a cached approval ticket.
            if !update.trajectoryID.isEmpty { trajectory = update.trajectoryID }
            guard update.hasMainTrajectoryUpdate, update.mainTrajectoryUpdate.hasStepsUpdate else { return true }
            let steps = update.mainTrajectoryUpdate.stepsUpdate
            guard steps.indices.allSatisfy({ range.contains($0) }) else { throw RemoteError.malformed }
            var snapshot = update
            if snapshot.trajectoryID.isEmpty { snapshot.trajectoryID = trajectory }
            result = snapshot
            return false
        }
        guard let result else { throw RemoteError.noState }
        return result
    }

    private func consumeStates(instance: String, conversation: String, probe: Bool, range: Range<UInt32>? = nil,
                               receive: (Agremote_Validation_StateUpdate) throws -> Bool) async throws {
        var input = Agremote_Validation_StateRequest()
        input.conversationID = conversation
        input.subscriberID = UUID().uuidString
        input.trajectoryVerbosity = 2
        if let range {
            guard range.upperBound <= UInt32(Int32.max), range.count <= 50 else { throw RemoteError.malformed }
            input.initialStepsPageBounds.startIndex = Int32(range.lowerBound)
            input.initialStepsPageBounds.endIndexExclusive = Int32(range.upperBound)
        } else if probe { input.initialStepsPageBounds.endIndexExclusive = 1 }
        else { input.initialStepsPageBounds.startIndex = -50 } // Official UI follows the moving tail; no fixed end bound.
        input.disableRehydration = true
        let body = try proxyRequest(instance: instance, method: "StreamAgentStateUpdates", message: input, streaming: true)
        let generation = auth.sessionEpoch
        var request = try await request(method: "StreamProxyCommand", body: body)
        request.timeoutInterval = probe ? 30 : 300
        // A separate session gives this probe explicit ownership of cancellation after the first state.
        let configuration = self.configuration.copy() as! URLSessionConfiguration
        configuration.timeoutIntervalForResource = probe ? 45 : 86400
        configuration.timeoutIntervalForRequest = probe ? 30 : 300
        let transport = ChunkedHTTPStream(request: request, configuration: configuration)
        let deadline = Task { [initialStateTimeout] in
            do {
                try await Task.sleep(for: initialStateTimeout)
                try Task.checkCancellation()
                transport.cancel(throwing: RemoteError.initialStateTimeout)
            } catch {}
        }
        defer { deadline.cancel(); transport.cancel() }
        let decoder = RemoteStateStreamDecoder()
        var receivedSteps = false
        for try await packet in transport.events {
            try Task.checkCancellation()
            guard auth.sessionEpoch == generation else { throw CancellationError() }
            switch packet {
            case .response(let response):
                let http = try await validate(response, generation: generation)
                try await decoder.configure(http)
            case .data(let data):
                for state in try await decoder.append(data) {
                    try Task.checkCancellation()
                    guard auth.sessionEpoch == generation else { throw CancellationError() }
                    if state.conversationID == conversation {
                        if state.hasMainTrajectoryUpdate, state.mainTrajectoryUpdate.hasStepsUpdate {
                            receivedSteps = true; deadline.cancel()
                        }
                        if try !receive(state) { return }
                    }
                }
            }
        }
        try Task.checkCancellation()
        try await decoder.finish()
        if probe || !receivedSteps { throw RemoteError.noState }
    }

    func projects(instance: String) async throws -> [Agremote_Validation_Project] {
        var input = Agremote_Validation_ListProjectsRequest(); input.backend = 1
        let ids = try await proxy(instance: instance, method: "ListProjects", input: input, output: Agremote_Validation_ListProjectsResponse.self)
        guard !ids.projectIds.isEmpty else { return [] }
        var request = Agremote_Validation_ReadProjectsRequest(); request.ids = ids.projectIds
        let result = try await proxy(instance: instance, method: "ReadProjects", input: request, output: Agremote_Validation_ReadProjectsResponse.self)
        return result.projects.filter { !$0.archived }
    }
    func models(instance: String) async throws -> Agremote_Validation_AvailableModels {
        let request = Agremote_Validation_ModelsRequest() // Use the server catalog cache; do not force provider refresh on navigation.
        let result = try await proxy(instance: instance, method: "GetAvailableModels", input: request, output: Agremote_Validation_ModelsResponse.self)
        return result.response
    }
    func create(instance: String, request: Agremote_Validation_StartRequest) async throws -> String {
        let response = try await proxy(instance: instance, method: "StartCascade", input: request, output: Agremote_Validation_StartResponse.self)
        guard !response.cascadeID.isEmpty else { throw RemoteError.malformed }
        return response.cascadeID
    }
    func send(instance: String, request: Agremote_Validation_SendRequest) async throws {
        let _: Agremote_Validation_Empty = try await proxy(instance: instance, method: "SendUserCascadeMessage", input: request, output: Agremote_Validation_Empty.self)
    }
    func stop(instance: String, conversation: String) async throws {
        var request = Agremote_Validation_StopRequest(); request.cascadeID = conversation
        let _: Agremote_Validation_Empty = try await proxy(instance: instance, method: "CancelCascadeInvocation", input: request, output: Agremote_Validation_Empty.self)
    }
    func interact(instance: String, conversation: String, interaction: Agremote_Validation_Interaction) async throws {
        var request = Agremote_Validation_InteractionRequest(); request.cascadeID = conversation; request.interaction = interaction
        let _: Agremote_Validation_Empty = try await proxy(instance: instance, method: "HandleCascadeUserInteraction", input: request, output: Agremote_Validation_Empty.self)
    }
    func historyPage(instance: String, conversation: String, offset: UInt32) async throws -> [Agremote_Validation_Step] {
        var request = Agremote_Validation_HistoryPageRequest(); request.cascadeID = conversation; request.stepOffset = offset; request.disableRehydration = true; request.trajectoryVerbosity = 2
        let result = try await proxy(instance: instance, method: "GetCascadeTrajectorySteps", input: request, output: Agremote_Validation_HistoryPageResponse.self)
        return result.steps
    }
    func readFile(instance: String, conversation: String, uri: String) async throws -> Agremote_Validation_ReadFileResponse {
        var request = Agremote_Validation_ReadFileRequest(); request.uri = uri; request.conversationID = conversation; request.userInitiated = true
        return try await proxy(instance: instance, method: "ReadFile", input: request, output: Agremote_Validation_ReadFileResponse.self)
    }
}
