import XCTest
@testable import AntigravityRemote

final class ChunkedTransportTests: XCTestCase {
    func testBackpressureBalancesPauseResumeAndKeepsHardCeiling() throws {
        var pauses = 0, resumes = 0
        let budget = StreamBufferBudget(high: 16, low: 8, limit: 64)
        budget.attach(suspend: { pauses += 1 }, resume: { resumes += 1 })
        try budget.reserve(16); try budget.reserve(20)
        XCTAssertEqual(pauses, 1)
        budget.release(20); XCTAssertEqual(resumes, 0)
        budget.release(16); XCTAssertEqual(resumes, 1)
        try budget.reserve(32)
        XCTAssertThrowsError(try budget.reserve(33)) { XCTAssertEqual($0 as? RemoteError, .streamBufferLimit) }
        XCTAssertEqual(pauses, 2)
        budget.stop(); budget.release(32)
        XCTAssertEqual(resumes, 1, "Cancellation must never resume the stopped task")
        XCTAssertThrowsError(try budget.reserve(1)) { XCTAssertTrue($0 is CancellationError) }
    }
    func testBurstOfSmallChunksIsNotMistakenForOversizedResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BurstFixtureProtocol.self]
        let stream = ChunkedHTTPStream(request: URLRequest(url: URL(string: "https://fixture.invalid/burst")!), configuration: configuration)
        defer { stream.cancel() }
        // Simulate UI work while the server delivers a small, highly fragmented response.
        try await Task.sleep(nanoseconds: 150_000_000)
        var received = Data()
        for try await event in stream.events {
            if case .data(let bytes) = event { received.append(bytes) }
        }
        XCTAssertEqual(received, BurstFixtureProtocol.body)
    }
    func testNetworkBurstResumesAfterConsumerDrainsByteBudget() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BurstFixtureProtocol.self]
        let stream = ChunkedHTTPStream(request: URLRequest(url: URL(string: "https://fixture.invalid/large-burst")!), configuration: configuration)
        let timeout = Task { try await Task.sleep(nanoseconds: 5_000_000_000); stream.cancel() }
        defer { timeout.cancel(); stream.cancel() }
        try await Task.sleep(nanoseconds: 300_000_000)
        var received = Data()
        for try await event in stream.events {
            if case .data(let bytes) = event { received.append(bytes) }
        }
        XCTAssertEqual(received, BurstFixtureProtocol.largeBody)
    }
    func testActualURLSessionDeliversChunksAndCancels() async throws {
        let stopped = expectation(description: "URLSession cancellation reaches URLProtocol")
        StreamFixtureProtocol.stopped = stopped
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamFixtureProtocol.self]
        let stream = ChunkedHTTPStream(request: URLRequest(url: URL(string: "https://fixture.invalid/stream")!), configuration: configuration)
        var receivedResponse = false
        var received = Data()
        for try await event in stream.events {
            switch event {
            case .response(let response): receivedResponse = response.statusCode == 200
            case .data(let data): received.append(data)
            }
            if received.count == 6 { stream.cancel(); break }
        }
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertTrue(receivedResponse)
        XCTAssertEqual(received, Data("abcdef".utf8))
        StreamFixtureProtocol.stopped = nil
    }
}

private final class BurstFixtureProtocol: URLProtocol {
    private let deliveryQueue = DispatchQueue(label: "agremote.tests.burst")
    static let body = Data((0..<512).flatMap { index in [UInt8](repeating: UInt8(index % 251), count: 64) })
    static let largeBody = Data((0..<512).flatMap { index in [UInt8](repeating: UInt8(index % 251), count: 16384) })
    override class func canInit(with request: URLRequest) -> Bool { ["/burst", "/large-burst"].contains(request.url?.path ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        let payload = request.url?.path == "/large-burst" ? Self.largeBody : Self.body
        let chunkSize = payload.count / 512
        for index in 0..<512 {
            deliveryQueue.asyncAfter(deadline: .now() + Double(index) * 0.002) { [self] in
                let offset = index * chunkSize
                client?.urlProtocol(self, didLoad: payload.subdata(in: offset..<offset + chunkSize))
                if index == 511 { client?.urlProtocolDidFinishLoading(self) }
            }
        }
    }
    override func stopLoading() {}
}

private final class StreamFixtureProtocol: URLProtocol {
    static var stopped: XCTestExpectation?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json+protobuf"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("abc".utf8))
        client?.urlProtocol(self, didLoad: Data("def".utf8))
        // Keep the server stream open so the test exercises explicit cancellation.
    }
    override func stopLoading() { Self.stopped?.fulfill() }
}
