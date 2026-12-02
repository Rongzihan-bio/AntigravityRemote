import XCTest
import SwiftProtobuf
@testable import AntigravityRemote

@MainActor
final class QuotaTests: XCTestCase {
    private func auth() async throws -> AuthSessionManager {
        let cookies = TestCookieStorage()
        cookies.values = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=synthetic-quota; Domain=.google.com; Path=/; Secure"], for: RemoteService.url)
        let auth = AuthSessionManager(cookieStorage: cookies, vault: TestCredentialStorage())
        try await auth.synchronize(); auth.markVerified(); return auth
    }
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<300 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Quota fixture did not settle")
    }
    func testOneofDistinguishesMissingZeroAndNumericAmountInBinaryAndJSON() throws {
        var bucket = Agremote_Validation_QuotaBucket()
        XCTAssertEqual(QuotaRemaining(bucket), .unknown)
        XCTAssertTrue(try bucket.serializedData().isEmpty)
        bucket.remainingFraction = 0
        XCTAssertEqual(try bucket.serializedData(), Data([0x25, 0, 0, 0, 0])) // float, field 4, explicitly zero
        XCTAssertEqual(QuotaRemaining(try .init(serializedBytes: bucket.serializedData())), .fraction(0))
        XCTAssertEqual(try Agremote_Validation_QuotaBucket(jsonString: bucket.jsonString()).remaining, .remainingFraction(0))
        bucket.remainingAmount = 1234567890123
        XCTAssertEqual(try Agremote_Validation_QuotaBucket(jsonString: bucket.jsonString()).remaining, .remainingAmount(1234567890123))
        XCTAssertEqual(QuotaRemaining(bucket), .amount(1234567890123))
        bucket.remainingAmount = 0
        XCTAssertEqual(QuotaRemaining(bucket), .amount(0))
    }
    func testUnknownFieldsAndNestedSummarySurviveRoundTrip() throws {
        var bucket = Agremote_Validation_QuotaBucket(); bucket.remainingFraction = 0.75
        var bytes = try bucket.serializedData(); bytes.append(contentsOf: [0x98, 0x06, 0x01]) // unknown field 99
        let decoded = try Agremote_Validation_QuotaBucket(serializedBytes: bytes)
        XCTAssertEqual(try decoded.serializedData(), bytes)
        var wrapper = Agremote_Validation_QuotaResponse()
        wrapper.response.groups = [.with { $0.displayName = "Model group"; $0.buckets = [decoded] }]
        XCTAssertEqual(try Agremote_Validation_QuotaResponse(serializedBytes: wrapper.serializedData()), wrapper)
        XCTAssertFalse(try Agremote_Validation_QuotaResponse(serializedBytes: Data()).hasResponse)
        XCTAssertThrowsError(try Agremote_Validation_QuotaResponse(serializedBytes: Data([0x0a, 0xff])))
    }
    func testInvalidDisabledAndMissingValuesNeverInventBalances() {
        var bucket = Agremote_Validation_QuotaBucket()
        for value in [Float.nan, .infinity, -0.1, 1.1] {
            bucket.remainingFraction = value; XCTAssertEqual(QuotaRemaining(bucket), .unknown)
        }
        bucket.remainingAmount = -1; XCTAssertEqual(QuotaRemaining(bucket), .unknown)
        bucket.remainingFraction = 1; bucket.disabled = true; XCTAssertEqual(QuotaRemaining(bucket), .unavailable)
        bucket.disabled = false; bucket.remainingFraction = 0.1234; XCTAssertEqual(QuotaRemaining(bucket).text, "12%")
    }
    func testGroupFallbackAvoidsDuplicatingBucketsAndResetNeverRefills() {
        var summary = Agremote_Validation_QuotaSummary()
        var bucket = Agremote_Validation_QuotaBucket(); bucket.remainingFraction = 0
        XCTAssertNil(QuotaPresentation.resetDate(bucket))
        bucket.resetTime.seconds = 1; XCTAssertEqual(QuotaPresentation.resetDate(bucket), Date(timeIntervalSince1970: 1))
        XCTAssertEqual(QuotaRemaining(bucket), .fraction(0))
        bucket.resetTime.nanos = -1; XCTAssertNil(QuotaPresentation.resetDate(bucket))
        summary.buckets = [bucket]; XCTAssertEqual(QuotaPresentation.groups(summary).count, 1)
        summary.groups = [.with { $0.displayName = "Grouped" }]
        XCTAssertEqual(QuotaPresentation.groups(summary), summary.groups)
    }
    func testCacheForceRefreshAndExpiredTTL() async throws {
        let auth = try await auth(), remote = QuotaRemote()
        var now = Date(timeIntervalSince1970: 1000)
        let store = QuotaStore(auth: auth, client: remote, now: { now })
        let context = QuotaContext(account: auth.accountKey!, instance: "A")
        await store.refresh(context: context); await store.refresh(context: context)
        XCTAssertEqual(remote.requests.map(\.1), [false])
        await store.refresh(context: context, force: true)
        XCTAssertEqual(remote.requests.map(\.1), [false, true])
        now.addTimeInterval(61); await store.refresh(context: context)
        XCTAssertEqual(remote.requests.map(\.1), [false, true, false])
        XCTAssertEqual(store.updatedAt, now)
    }
    func testConcurrentReadsCoalesceAndForceSupersedesLateResponse() async throws {
        let auth = try await auth(), remote = QuotaRemote(), gate = QuotaGate()
        remote.handler = { _ in await gate.wait() }
        let store = QuotaStore(auth: auth, client: remote), context = QuotaContext(account: auth.accountKey!, instance: "A")
        let first = Task { await store.refresh(context: context) }
        try await until { gate.count == 1 }
        let second = Task { await store.refresh(context: context) }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(remote.requests.count, 1)
        let forced = Task { await store.refresh(context: context, force: true) }
        try await until { gate.count == 2 }
        gate.finish(1, "new"); await forced.value
        gate.finish(0, "old"); await first.value; await second.value
        XCTAssertEqual(store.summary?.description_p, "new"); XCTAssertFalse(store.loading)
    }
    func testComputerSwitchRejectsLateResponseAndCancelRetainsNoNewResult() async throws {
        let auth = try await auth(), remote = QuotaRemote(), gate = QuotaGate()
        remote.handler = { _ in await gate.wait() }
        let store = QuotaStore(auth: auth, client: remote)
        let first = Task { await store.refresh(context: .init(account: auth.accountKey!, instance: "A")) }
        try await until { gate.count == 1 }
        let second = Task { await store.refresh(context: .init(account: auth.accountKey!, instance: "B")) }
        try await until { gate.count == 2 }
        gate.finish(0, "A"); await first.value; XCTAssertNil(store.summary)
        gate.finish(1, "B"); await second.value; XCTAssertEqual(store.summary?.description_p, "B")
        let third = Task { await store.refresh(context: .init(account: auth.accountKey!, instance: "B"), force: true) }
        try await until { gate.count == 3 }; store.cancel(); gate.finish(2, "cancelled"); await third.value
        XCTAssertEqual(store.summary?.description_p, "B"); XCTAssertFalse(store.loading)
    }
    func testSignOutAndCredentialRotationDiscardPendingQuota() async throws {
        for signOut in [false, true] {
            let auth = try await auth(), remote = QuotaRemote(), gate = QuotaGate()
            remote.handler = { _ in await gate.wait() }
            let store = QuotaStore(auth: auth, client: remote)
            let task = Task { await store.refresh(context: .init(account: auth.accountKey!, instance: "A")) }
            try await until { gate.count == 1 }
            if signOut { try await auth.signOut() }
            else {
                let response = HTTPURLResponse(url: RemoteService.url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Set-Cookie": "SAPISID=synthetic-other; Domain=.google.com; Path=/; Secure"])!
                try await auth.receiveCookies(from: response, expectedEpoch: auth.sessionEpoch)
            }
            gate.finish(0, "old-account"); await task.value
            XCTAssertNil(store.summary); XCTAssertNil(store.context); XCTAssertNil(store.updatedAt)
        }
    }
    func testFailedRefreshKeepsTimestampButExpiryClearsData() async throws {
        let auth = try await auth(), remote = QuotaRemote()
        let store = QuotaStore(auth: auth, client: remote), context = QuotaContext(account: auth.accountKey!, instance: "A")
        await store.refresh(context: context); let previous = store.updatedAt
        remote.handler = { _ in throw URLError(.timedOut) }
        await store.refresh(context: context, force: true)
        XCTAssertNotNil(store.summary); XCTAssertEqual(store.updatedAt, previous); XCTAssertNotNil(store.error)
        remote.handler = { _ in throw RemoteError.rpc(12) }
        await store.refresh(context: context, force: true); XCTAssertTrue(store.error?.contains("未提供额度查询") == true)
        remote.handler = { _ in throw RemoteError.loginRequired }
        await store.refresh(context: context, force: true)
        XCTAssertEqual(auth.state, .expired); XCTAssertNil(store.summary)
    }
    func testRealClientUsesVerifiedMethodAndForceFieldThroughExistingProxy() async throws {
        let auth = try await auth()
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [QuotaProtocol.self]
        let client = GoogleRemoteClient(auth: auth, sessionConfiguration: config, apiKey: "unit-test-api-key")
        let result = try await client.quotaSummary(instance: "synthetic-computer", forceRefresh: true)
        XCTAssertEqual(result.description_p, "verified-request")
        XCTAssertEqual(result.groups.first?.buckets.first?.remaining, .remainingFraction(0.5))
    }
    func testVisibleComposerAndSheetShareReadAndOneDismissalDoesNotCancelIt() async throws {
        let auth = try await auth(), remote = QuotaRemote(), gate = QuotaGate()
        remote.handler = { _ in await gate.wait() }
        let store = QuotaStore(auth: auth, client: remote), context = QuotaContext(account: auth.accountKey!, instance: "A")
        var composerFinished = false, sheetFinished = false
        let composer = Task { await store.observe(context: context); composerFinished = true }
        try await until { gate.count == 1 }
        let sheet = Task { await store.observe(context: context); sheetFinished = true }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(remote.requests.count, 1)
        composer.cancel()
        try await until { composerFinished }
        XCTAssertTrue(store.loading); XCTAssertFalse(sheetFinished)
        gate.finish(0, "shared-result")
        try await until { store.summary != nil }
        XCTAssertEqual(store.summary?.description_p, "shared-result")
        sheet.cancel(); try await until { sheetFinished }
        XCTAssertEqual(store.summary?.description_p, "shared-result"); XCTAssertFalse(store.loading)
    }
    func testLastObserverCancellationReturnsPromptlyAndRetainsPreviousSnapshot() async throws {
        let auth = try await auth(), remote = QuotaRemote(), gate = QuotaGate()
        var now = Date(timeIntervalSince1970: 1000)
        let store = QuotaStore(auth: auth, client: remote, now: { now }), context = QuotaContext(account: auth.accountKey!, instance: "A")
        remote.handler = { _ in .with { $0.description_p = "previous" } }
        await store.refresh(context: context); let updated = store.updatedAt
        now.addTimeInterval(61); remote.handler = { _ in await gate.wait() }
        var finished = false
        let observer = Task { await store.observe(context: context); finished = true }
        try await until { gate.count == 1 }
        observer.cancel(); try await until { finished }
        // The fixture deliberately ignores task cancellation until released.
        XCTAssertFalse(store.loading); XCTAssertEqual(store.summary?.description_p, "previous")
        XCTAssertEqual(store.updatedAt, updated)
        gate.finish(0, "late-result")
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(store.summary?.description_p, "previous")
    }
    func testObservationContextSwitchReleasesOldLeaseWithoutCancellingNewRead() async throws {
        let auth = try await auth(), remote = QuotaRemote(), gate = QuotaGate()
        remote.handler = { _ in await gate.wait() }
        let store = QuotaStore(auth: auth, client: remote)
        var firstFinished = false, secondFinished = false
        let first = Task { await store.observe(context: .init(account: auth.accountKey!, instance: "A")); firstFinished = true }
        try await until { gate.count == 1 }
        let second = Task { await store.observe(context: .init(account: auth.accountKey!, instance: "B")); secondFinished = true }
        try await until { gate.count == 2 && firstFinished }
        first.cancel(); gate.finish(0, "A")
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(store.loading); XCTAssertNil(store.summary); XCTAssertEqual(store.context?.instance, "B")
        gate.finish(1, "B"); try await until { store.summary?.description_p == "B" }
        second.cancel(); try await until { secondFinished }
        XCTAssertEqual(store.summary?.description_p, "B")
    }
    func testResetAndSignOutEndVisibilityLeasesAndDiscardLateResponses() async throws {
        for signOut in [false, true] {
            let auth = try await auth(), remote = QuotaRemote(), gate = QuotaGate()
            remote.handler = { _ in await gate.wait() }
            let store = QuotaStore(auth: auth, client: remote)
            var finished = false
            let observer = Task { await store.observe(context: .init(account: auth.accountKey!, instance: "A")); finished = true }
            try await until { gate.count == 1 }
            if signOut { try await auth.signOut() } else { store.reset() }
            gate.finish(0, "stale")
            try await until { finished }
            observer.cancel()
            XCTAssertNil(store.summary); XCTAssertNil(store.context); XCTAssertFalse(store.loading)
        }
    }
}

@MainActor
private final class QuotaGate {
    var continuations: [CheckedContinuation<Agremote_Validation_QuotaSummary, Never>] = []
    var count: Int { continuations.count }
    func wait() async -> Agremote_Validation_QuotaSummary { await withCheckedContinuation { continuations.append($0) } }
    func finish(_ index: Int, _ text: String) { continuations[index].resume(returning: .with { $0.description_p = text }) }
}
@MainActor
private final class QuotaRemote: RemoteClient {
    var requests: [(String, Bool)] = []
    var handler: ((Bool) async throws -> Agremote_Validation_QuotaSummary)?
    func quotaSummary(instance: String, forceRefresh: Bool) async throws -> Agremote_Validation_QuotaSummary {
        requests.append((instance, forceRefresh)); return try await handler?(forceRefresh) ?? .init()
    }
    func listInstances() async throws -> [WireInstance] { [] }
    func listConversations(instance: String) async throws -> [RemoteConversation] { [] }
    func history(instance: String, conversation: String) async throws -> Agremote_Validation_HistoryResponse { .init() }
    func firstState(instance: String, conversation: String) async throws -> Agremote_Validation_StateUpdate { .init() }
}
private final class QuotaProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; body.append(contentsOf: buffer.prefix(count)) }
            }
            let array = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [Any])
            XCTAssertEqual(request.url?.lastPathComponent, "ProxyCommand")
            XCTAssertEqual(array[0] as? String, "synthetic-computer")
            XCTAssertEqual(array[1] as? String, RemoteService.languageServer + "RetrieveUserQuotaSummary")
            let payload = try XCTUnwrap(Data(base64Encoded: array[2] as! String))
            XCTAssertEqual(payload, Data([0x10, 1])) // force_refresh is field 2; no project/auth payload invented.
            var reply = Agremote_Validation_QuotaResponse(); reply.response.description_p = "verified-request"
            reply.response.groups = [.with { $0.buckets = [.with { $0.remainingFraction = 0.5 }] }]
            let bytes = try JSONSerialization.data(withJSONObject: [reply.serializedData().base64EncodedString(), [["grpc-status", "0"]]])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json+protobuf"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
