import XCTest
import SwiftProtobuf
@testable import AntigravityRemote

@MainActor
final class StateHandshakeTests: XCTestCase {
    private func client(timeout: Duration = .milliseconds(200)) async throws -> GoogleRemoteClient {
        let cookies = TestCookieStorage(), vault = TestCredentialStorage()
        cookies.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-handshake; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: cookies, vault: vault)
        try await auth.synchronize(); auth.markVerified()
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [StateFixtureProtocol.self]
        return GoogleRemoteClient(auth: auth, sessionConfiguration: configuration, initialStateTimeout: timeout, apiKey: "unit-test-api-key")
    }
    func testSilentOrStatusOnlyStreamCannotRemainConnectingForever() async throws {
        for id in ["silent", "status-only"] {
            let client = try await client()
            var updates = 0
            do { try await client.subscribe(instance: "windows", conversation: id) { _ in updates += 1 }; XCTFail("Expected initial-state deadline") }
            catch { XCTAssertEqual(error as? RemoteError, .initialStateTimeout) }
            XCTAssertEqual(updates, id == "status-only" ? 1 : 0)
        }
    }
    func testSilentSummaryCatalogAlsoHasInitialDeadline() async throws {
        let client = try await client()
        do { try await client.subscribeConversations(instance: "windows") { _ in XCTFail("No summary received") }; XCTFail("Expected initial deadline") }
        catch { XCTAssertEqual(error as? RemoteError, .initialStateTimeout) }
    }
    func testWaitingForAnswerDoesNotKeepInitialDeadlineArmed() async throws {
        let client = try await client(timeout: .seconds(1))
        let received = expectation(description: "Received pending question")
        var completed = false
        let task = Task {
            defer { completed = true }
            try await client.subscribe(instance: "windows", conversation: "idle") { update in
                XCTAssertEqual(update.mainTrajectoryUpdate.stepsUpdate.steps.first?.status, 9)
                received.fulfill()
            }
        }
        await fulfillment(of: [received], timeout: 2)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(completed, "Waiting for a human answer must not count as a failed handshake")
        task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
    }
    func testFreshApprovalReadRequestsOneExactStepAndPreservesSource() async throws {
        let client = try await client(timeout: .seconds(2))
        let update = try await client.historySlice(instance: "windows", conversation: "slice", range: 17..<18)
        XCTAssertEqual(update.mainTrajectoryUpdate.stepsUpdate.indices, [17])
        let step = try XCTUnwrap(update.mainTrajectoryUpdate.stepsUpdate.steps.first)
        XCTAssertEqual(step.metadata.sourceTrajectoryStepInfo.cascadeID, "source-conversation")
        XCTAssertEqual(step.metadata.sourceTrajectoryStepInfo.trajectoryID, "source-trajectory")
        XCTAssertEqual(step.metadata.sourceTrajectoryStepInfo.stepIndex, 4)
        XCTAssertEqual(step.requestedInteraction.askQuestion.questions.first?.question, "Which option?")
    }
    func testEmptyFinishedStateStreamIsNotASuccessfulConnection() async throws {
        let client = try await client()
        do { try await client.subscribe(instance: "windows", conversation: "empty") { _ in XCTFail("No state") }; XCTFail("Expected missing state") }
        catch { XCTAssertEqual(error as? RemoteError, .noState) }
    }
    func testFreshSliceCarriesIdentityFromEarlierFrameInSameSubscription() async throws {
        let client = try await client(timeout: .seconds(2))
        let update = try await client.historySlice(instance: "windows", conversation: "split-slice", range: 17..<18)
        XCTAssertEqual(update.trajectoryID, "displayed-trajectory")
        XCTAssertEqual(update.mainTrajectoryUpdate.stepsUpdate.indices, [17])
    }
}

private final class StateFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }; body.append(contentsOf: buffer.prefix(count))
                }
            }
            guard request.url?.lastPathComponent == "StreamProxyCommand",
                  let fields = try JSONSerialization.jsonObject(with: body) as? [Any], fields.count == 4,
                  let method = fields[1] as? String, let base64 = fields[2] as? String,
                  let bytes = Data(base64Encoded: base64), bytes.count >= 5 else { throw RemoteError.malformed }
            if method.hasSuffix("JetboxSubscribeToSummaries") {
                respond(); return // Deliberately silent catalog.
            }
            guard method == RemoteService.languageServer + "StreamAgentStateUpdates" else { throw RemoteError.malformed }
            let input = try Agremote_Validation_StateRequest(serializedBytes: bytes.dropFirst(5))
            let id = input.conversationID
            if id == "slice" || id == "split-slice" {
                guard input.initialStepsPageBounds.startIndex == 17, input.initialStepsPageBounds.endIndexExclusive == 18,
                      input.trajectoryVerbosity == 2, input.disableRehydration else { throw RemoteError.malformed }
            } else {
                guard input.initialStepsPageBounds.startIndex == -50, request.timeoutInterval == 300 else { throw RemoteError.malformed }
            }
            respond()
            if id == "silent" { return }
            if id == "empty" {
                let trailer = InnerFrameDecoder.frame(Data("{}".utf8), flags: 2)
                let wire = Data("[[".utf8) + (try JSONSerialization.data(withJSONObject: [trailer.base64EncodedString()])) + Data("],[0]]".utf8)
                client?.urlProtocol(self, didLoad: wire); client?.urlProtocolDidFinishLoading(self); return
            }
            var response = Agremote_Validation_StateResponse()
            response.update.conversationID = id; response.update.trajectoryID = "displayed-trajectory"; response.update.status = 4
            if id == "split-slice" {
                let header = InnerFrameDecoder.frame(try response.serializedData())
                client?.urlProtocol(self, didLoad: Data("[[".utf8) + (try JSONSerialization.data(withJSONObject: [header.base64EncodedString()])) + Data(",".utf8))
                response.update.trajectoryID = ""
            }
            if id != "status-only" {
                var step = AgentStep(); step.status = 9
                var question = Agremote_Validation_Question(); question.question = "Which option?"
                step.requestedInteraction.askQuestion.questions = [question]
                step.metadata.sourceTrajectoryStepInfo.cascadeID = "source-conversation"
                step.metadata.sourceTrajectoryStepInfo.trajectoryID = "source-trajectory"
                step.metadata.sourceTrajectoryStepInfo.stepIndex = 4
                response.update.mainTrajectoryUpdate.stepsUpdate.indices = [17]
                response.update.mainTrajectoryUpdate.stepsUpdate.steps = [step]
                response.update.mainTrajectoryUpdate.stepsUpdate.totalLength = 18
            }
            let frame = InnerFrameDecoder.frame(try response.serializedData())
            let wire = (id == "split-slice" ? Data() : Data("[[".utf8)) + (try JSONSerialization.data(withJSONObject: [frame.base64EncodedString()]))
            client?.urlProtocol(self, didLoad: wire) // Remain connected with a pending question and no further bytes.
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    private func respond() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json+protobuf"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    override func stopLoading() {}
}
