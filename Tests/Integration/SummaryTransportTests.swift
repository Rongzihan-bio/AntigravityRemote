import XCTest
import SwiftProtobuf
@testable import AntigravityRemote

@MainActor
final class SummaryTransportTests: XCTestCase {
    private func make() async throws -> (GoogleRemoteClient, AuthSessionManager) {
        let cookies = TestCookieStorage(), vault = TestCredentialStorage()
        cookies.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-summary; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: cookies, vault: vault)
        try await auth.synchronize(); auth.markVerified()
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [SummaryFixtureProtocol.self]
        return (GoogleRemoteClient(auth: auth, sessionConfiguration: configuration, apiKey: "unit-test-api-key"), auth)
    }
    func testNativeCatalogUsesOfficialStreamingMethodAndKeepsEveryProject() async throws {
        let (client, auth) = try await make()
        var latest: [RemoteConversation] = []
        try await client.subscribeConversations(instance: "catalog") { latest = $0 }
        XCTAssertEqual(latest.map(\.projectID), ["project-a", "project-b"])
        XCTAssertNotNil(auth.performance.milliseconds[.listConversationsMs])
        XCTAssertEqual(auth.state, .verified)
    }
    func testSummaryStreamRPC16ExpiresAuthentication() async throws {
        let (client, auth) = try await make()
        do { try await client.subscribeConversations(instance: "expired") { _ in XCTFail("No list expected") }; XCTFail("Expected RPC 16") }
        catch { XCTAssertEqual(error as? RemoteError, .loginRequired) }
        XCTAssertEqual(auth.state, .expired)
    }
    func testNativeCatalogKeepsParentAnnotationsAndExistingSideQuestion() async throws {
        let (client, _) = try await make()
        var latest: [RemoteConversation] = []
        try await client.subscribeConversations(instance: "side-questions") { latest = $0 }
        XCTAssertEqual(latest.map(\.id), ["a", "b"])
        XCTAssertEqual(latest.first?.sideQuestionIDs, ["b"])
        XCTAssertEqual(latest.first?.sideQuestionTitles, ["b": "Existing PC side chat"])
        XCTAssertEqual(latest.last?.trajectoryType, 22)
        XCTAssertEqual(latest.last?.parentConversationID, "a")
        XCTAssertEqual(latest.filter(ConversationCatalog.isRoot).map(\.id), ["a"])
    }
    func testSummaryCancellationAndEmptyStreamAreNotSuccessfulCatalogs() async throws {
        let (client, _) = try await make()
        do { try await client.subscribeConversations(instance: "empty") { _ in XCTFail("No list expected") }; XCTFail("Expected missing summary") }
        catch { XCTAssertEqual(error as? RemoteError, .noState) }
        let pending = Task { try await client.subscribeConversations(instance: "wait") { _ in XCTFail("No list expected") } }
        try await Task.sleep(nanoseconds: 30_000_000); pending.cancel()
        do { try await pending.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled, "Unexpected cancellation result: \(error)") }
    }
}

private final class SummaryFixtureProtocol: URLProtocol {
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
                    if count <= 0 { break }
                    body.append(contentsOf: buffer.prefix(count))
                }
            }
            guard request.url?.lastPathComponent == "StreamProxyCommand",
                  let fields = try JSONSerialization.jsonObject(with: body) as? [Any], fields.count == 4,
                  let instance = fields[0] as? String,
                  fields[1] as? String == RemoteService.languageServer + "JetboxSubscribeToSummaries",
                  let base64 = fields[2] as? String, let payload = Data(base64Encoded: base64),
                  let pairs = fields[3] as? [[String]] else { throw RemoteError.malformed }
            let headers = Dictionary(uniqueKeysWithValues: pairs.map { ($0[0], $0[1]) })
            guard headers["Content-Type"] == "application/connect+proto", headers["x-is-streaming"] == "true",
                  payload == InnerFrameDecoder.frame(try Agremote_Validation_SummariesRequest().serializedData()) else { throw RemoteError.malformed }
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json+protobuf"])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if instance == "wait" { return }
            if instance == "expired" { client?.urlProtocol(self, didLoad: Data("[[],[16]]".utf8)) }
            else {
                client?.urlProtocol(self, didLoad: Data("[[".utf8))
                if instance != "empty" {
                    for (index, id) in ["a", "b"].enumerated() {
                        var response = Agremote_Validation_SummariesResponse()
                        response.updates[id] = .init(); response.updates[id]!.trajectoryMetadata.projectID = "project-" + id
                        if instance == "side-questions" {
                            if id == "a" {
                                response.updates[id]!.annotations.sideQuestionCascadeIds = ["b"]
                                response.updates[id]!.annotations.sideQuestionTitles = ["b": "Existing PC side chat"]
                            } else {
                                response.updates[id]!.trajectoryType = 22
                                response.updates[id]!.trajectoryMetadata.parentConversationID = "a"
                            }
                        }
                        let json = try JSONSerialization.data(withJSONObject: [InnerFrameDecoder.frame(try response.serializedData()).base64EncodedString()])
                        client?.urlProtocol(self, didLoad: (index == 0 ? Data() : Data(",".utf8)) + json)
                    }
                    client?.urlProtocol(self, didLoad: Data(",".utf8))
                }
                let trailer = InnerFrameDecoder.frame(Data("{}".utf8), flags: 2)
                client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: [trailer.base64EncodedString()]) + Data("],[0]]".utf8))
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
