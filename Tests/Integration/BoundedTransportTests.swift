import XCTest
@testable import AntigravityRemote

final class BoundedTransportTests: XCTestCase {
    private func make(limit: Int = 32 * 1024 * 1024) -> BoundedHTTPTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnaryFixtureProtocol.self]
        return BoundedHTTPTransport(configuration: configuration, limit: limit)
    }
    func testConcurrentChunkedResponsesStaySeparateAndReuseTransport() async throws {
        let transport = make()
        async let first = transport.data(for: URLRequest(url: URL(string: "https://fixture.invalid/a")!))
        async let second = transport.data(for: URLRequest(url: URL(string: "https://fixture.invalid/b")!))
        let (a, b) = try await (first, second)
        XCTAssertEqual(a.0, Data(repeating: 65, count: 1024 * 1024))
        XCTAssertEqual(b.0, Data(repeating: 66, count: 1024 * 1024))
        XCTAssertEqual(a.1.statusCode, 200)
        let again = try await transport.data(for: URLRequest(url: URL(string: "https://fixture.invalid/a")!))
        XCTAssertEqual(again.0, a.0)
    }
    func testDeclaredAndUndeclaredOversizeResponsesAreRejected() async throws {
        for path in ["/declared", "/a"] {
            do {
                _ = try await make(limit: 1024).data(for: URLRequest(url: URL(string: "https://fixture.invalid" + path)!))
                XCTFail("Expected bounded response rejection")
            } catch { XCTAssertEqual(error as? RemoteError, .oversized) }
        }
    }
    func testCancellationReachesTaskAndTransportRemainsUsable() async throws {
        let transport = make()
        let task = Task { try await transport.data(for: URLRequest(url: URL(string: "https://fixture.invalid/wait")!)) }
        try await Task.sleep(nanoseconds: 30_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        let data = try await transport.data(for: URLRequest(url: URL(string: "https://fixture.invalid/a")!))
        XCTAssertEqual(data.0.count, 1024 * 1024)
    }
    func testAlreadyCancelledRequestDoesNotStart() async throws {
        let transport = make()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await transport.data(for: URLRequest(url: URL(string: "https://fixture.invalid/wait")!))
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}

private final class UnaryFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let headers = request.url?.path == "/declared" ? ["Content-Length": "1048576"] : [:]
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if request.url?.path == "/wait" { return }
        let bytes = Data(repeating: request.url?.path == "/b" ? 66 : 65, count: 16384)
        for _ in 0..<64 { client?.urlProtocol(self, didLoad: bytes) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
