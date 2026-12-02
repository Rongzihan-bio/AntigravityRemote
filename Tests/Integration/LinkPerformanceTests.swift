import XCTest
@testable import AntigravityRemote

@MainActor
final class LinkPerformanceTests: XCTestCase {
    func testOnlyFourFixedMillisecondMeasurementsAreRetained() {
        let metrics = LinkPerformance()
        XCTAssertTrue(metrics.milliseconds.isEmpty)
        XCTAssertEqual(LinkPerformance.Metric.allCases.count, 4)
        metrics.record(.authHeadersMs, duration: .microseconds(1500))
        XCTAssertEqual(metrics.milliseconds[.authHeadersMs], 1.5)
        metrics.record(.authHeadersMs, duration: .milliseconds(2))
        XCTAssertEqual(metrics.milliseconds.count, 1)
        XCTAssertEqual(metrics.milliseconds[.authHeadersMs], 2)
        metrics.reset(.authHeadersMs); XCTAssertTrue(metrics.milliseconds.isEmpty)
        metrics.record(.chatFirstFrameMs, since: .now)
        XCTAssertGreaterThanOrEqual(metrics.milliseconds[.chatFirstFrameMs]!, 0)
        metrics.clear(); XCTAssertTrue(metrics.milliseconds.isEmpty)
    }
    func testNativeClientRecordsHeaderAndListStagesWithoutLiveNetwork() async throws {
        let storage = TestCookieStorage(), vault = TestCredentialStorage()
        storage.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-performance; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: storage, vault: vault)
        try await auth.synchronize()
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [TimingProtocol.self]
        let client = GoogleRemoteClient(auth: auth, sessionConfiguration: configuration, apiKey: "unit-test-api-key")
        let instances = try await client.listInstances()
        let summaries = try await client.listConversations(instance: "synthetic")
        XCTAssertTrue(instances.isEmpty); XCTAssertTrue(summaries.isEmpty)
        for metric in [LinkPerformance.Metric.authHeadersMs, .listInstancesMs, .listConversationsMs] {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(auth.performance.milliseconds[metric]), 0)
        }
        XCTAssertNil(auth.performance.milliseconds[.chatFirstFrameMs])
        XCTAssertEqual(storage.reads, 1); XCTAssertEqual(vault.saves, 1)
        try await auth.signOut(); XCTAssertTrue(auth.performance.milliseconds.isEmpty)
    }
}
private final class TimingProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = Data((request.url!.lastPathComponent == "ListInstances" ? "[]" : "[\"\"]").utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json+protobuf"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
