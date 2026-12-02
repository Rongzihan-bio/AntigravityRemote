import XCTest
import WebKit
@testable import AntigravityRemote

@MainActor
final class AuthSessionTests: XCTestCase {
    private func cookie(_ value: String) -> HTTPCookie {
        HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "SAPISID=\(value); Domain=.google.com; Path=/; Secure; HttpOnly"], for: RemoteService.url)[0]
    }
    private func make() async throws -> (AuthSessionManager, TestCookieStorage, TestCredentialStorage) {
        let storage = TestCookieStorage(); storage.values = [cookie("synthetic-original")]
        let vault = TestCredentialStorage()
        let auth = AuthSessionManager(cookieStorage: storage, vault: vault)
        try await auth.synchronize(); auth.markVerified()
        return (auth, storage, vault)
    }
    private func response(_ setCookie: String? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: RemoteService.url, statusCode: 200, httpVersion: nil,
                        headerFields: setCookie.map { ["Set-Cookie": $0] } ?? [:])!
    }
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<300 { if condition() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("Fixture did not settle")
    }
    func testParallelHeadersUseMemoryWithoutReadingOrSavingAgain() async throws {
        let (auth, storage, vault) = try await make()
        let reads = storage.reads, saves = vault.saves
        let headers = try await withThrowingTaskGroup(of: [String: String].self) { group in
            for _ in 0..<20 { group.addTask { try await auth.headers(for: RemoteService.url) } }
            var result: [[String: String]] = []; for try await header in group { result.append(header) }; return result
        }
        XCTAssertEqual(headers.count, 20)
        XCTAssertTrue(headers.allSatisfy { $0["Authorization"]?.hasPrefix("SAPISIDHASH ") == true })
        XCTAssertEqual(storage.reads, reads); XCTAssertEqual(vault.saves, saves)
        XCTAssertEqual(auth.state, .verified)
    }
    func testResponseWithoutServiceCookiePerformsNoIO() async throws {
        let (auth, storage, vault) = try await make()
        let reads = storage.reads, saves = vault.saves
        try await auth.receiveCookies(from: response())
        let foreign = HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "SID=foreign; Path=/"])!
        try await auth.receiveCookies(from: foreign)
        XCTAssertEqual(storage.reads, reads); XCTAssertEqual(vault.saves, saves); XCTAssertEqual(storage.sets, 0)
    }
    func testSetCookiePersistsAndReplacesMemoryBeforeNextHeader() async throws {
        let (auth, storage, vault) = try await make()
        try await auth.receiveCookies(from: response("SAPISID=synthetic-new; Domain=.google.com; Path=/; Secure"))
        XCTAssertEqual(storage.sets, 1); XCTAssertEqual(vault.saves, 2)
        XCTAssertEqual(vault.records.first?.value, "synthetic-new")
        XCTAssertEqual(auth.state, .available)
        let reads = storage.reads
        let headers = try await auth.headers(for: RemoteService.url)
        XCTAssertEqual(headers["Cookie"], "SAPISID=synthetic-new")
        XCTAssertEqual(storage.reads, reads)
    }
    func testObserverChangesAreCoalescedAndUnchangedSnapshotIsNotRewritten() async throws {
        let (auth, storage, vault) = try await make()
        storage.values = [cookie("synthetic-observer")]
        for _ in 0..<6 { auth.cookieStoreDidChange() }
        let headers = try await auth.headers(for: RemoteService.url)
        XCTAssertEqual(headers["Cookie"], "SAPISID=synthetic-observer")
        XCTAssertEqual(vault.saves, 2)
        let reads = storage.reads
        try await auth.synchronize() // Explicit login completion really re-reads WebKit.
        XCTAssertGreaterThan(storage.reads, reads)
        XCTAssertEqual(vault.saves, 2, "An identical cookie snapshot should not rewrite Keychain")
    }
    func testRestoreUsesWebKitBeforeVaultAndCanRestoreEmptyWebKit() async throws {
        let storage = TestCookieStorage(), vault = TestCredentialStorage()
        storage.values = [cookie("synthetic-current")]; vault.records = [CookieRecord(cookie("synthetic-old"))]
        let auth = AuthSessionManager(cookieStorage: storage, vault: vault)
        await auth.restore()
        XCTAssertEqual(auth.state, .available); XCTAssertEqual(storage.sets, 0)
        XCTAssertEqual(vault.records.first?.value, "synthetic-current")
        let empty = TestCookieStorage()
        let restored = AuthSessionManager(cookieStorage: empty, vault: vault)
        await restored.restore()
        XCTAssertEqual(empty.sets, 1)
        let headers = try await restored.headers(for: RemoteService.url)
        XCTAssertEqual(headers["Cookie"], "SAPISID=synthetic-current")
    }
    func testSignOutDrainsLateReadAndCannotResurrectCredentials() async throws {
        let (auth, storage, vault) = try await make()
        var gate: CheckedContinuation<Void, Never>?
        storage.readGate = { await withCheckedContinuation { gate = $0 } }
        let sync = Task { try await auth.synchronize() }
        try await until { gate != nil }
        let logout = Task { try await auth.signOut() }
        try await until { auth.state == .needsLogin }
        do { _ = try await auth.headers(for: RemoteService.url); XCTFail("No headers during logout") } catch {}
        gate?.resume(); storage.readGate = nil
        do { try await sync.value; XCTFail("Stale sync must fail") } catch {}
        try await logout.value
        XCTAssertEqual(auth.state, .needsLogin); XCTAssertNil(auth.accountKey)
        XCTAssertTrue(storage.values.isEmpty); XCTAssertTrue(vault.records.isEmpty)
        XCTAssertEqual(vault.saves, 1); XCTAssertEqual(vault.clears, 1)
    }
    func testSignOutDrainsLateSetCookieBeforeClearingWebKit() async throws {
        let (auth, storage, vault) = try await make()
        let oldEpoch = auth.sessionEpoch
        var gate: CheckedContinuation<Void, Never>?
        storage.setGate = { await withCheckedContinuation { gate = $0 } }
        let update = Task { try await auth.receiveCookies(from: response("SAPISID=late; Domain=.google.com; Path=/; Secure"), expectedEpoch: oldEpoch) }
        try await until { gate != nil }
        let logout = Task { try await auth.signOut() }
        try await until { auth.state == .needsLogin }
        XCTAssertEqual(storage.clears, 0, "Clear must wait for the already-started WebKit write")
        gate?.resume(); storage.setGate = nil
        do { try await update.value; XCTFail("Stale response must fail") } catch {}
        try await logout.value
        XCTAssertEqual(storage.clears, 1); XCTAssertTrue(storage.values.isEmpty); XCTAssertTrue(vault.records.isEmpty)
        do { try await auth.receiveCookies(from: response("SAPISID=later; Domain=.google.com; Path=/; Secure"), expectedEpoch: oldEpoch); XCTFail("Old network response must be rejected") } catch {}
        auth.markVerified(ifEpoch: oldEpoch)
        XCTAssertEqual(auth.state, .needsLogin); XCTAssertEqual(storage.sets, 1)
    }
    func testExpiredStateStaysExpiredUntilChangedCredentialsOrSuccessfulValidation() async throws {
        let (auth, _, _) = try await make()
        auth.markExpired()
        _ = try await auth.headers(for: RemoteService.url)
        try await auth.synchronize()
        XCTAssertEqual(auth.state, .expired)
        try await auth.receiveCookies(from: response("SAPISID=new-login; Domain=.google.com; Path=/; Secure"))
        XCTAssertEqual(auth.state, .available)
        auth.markVerified(); XCTAssertEqual(auth.state, .verified)
    }
    func testKeychainFailureDoesNotPublishNewCredentialsAndLogoutStillClearsWebKit() async throws {
        let (auth, storage, vault) = try await make()
        vault.failSave = true; storage.values = [cookie("unsaved")]
        do { try await auth.synchronize(); XCTFail("Expected storage error") } catch {}
        XCTAssertNotNil(auth.storageError)
        do { _ = try await auth.headers(for: RemoteService.url); XCTFail("Dirty credentials must not bypass persistence failure") } catch {}
        vault.failClear = true
        do { try await auth.signOut(); XCTFail("Expected clear error") } catch {}
        XCTAssertTrue(storage.values.isEmpty); XCTAssertEqual(auth.state, .needsLogin)
    }
}

@MainActor
final class TestCookieStorage: AuthCookieStorage {
    var values: [HTTPCookie] = []
    var reads = 0, sets = 0, clears = 0
    var readGate: (() async -> Void)?
    var setGate: (() async -> Void)?
    func allCookies() async -> [HTTPCookie] { reads += 1; let snapshot = values; await readGate?(); return snapshot }
    func setCookie(_ cookie: HTTPCookie) async {
        sets += 1; await setGate?()
        values.removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
        if cookie.expiresDate.map({ $0 > Date() }) ?? true { values.append(cookie) }
    }
    func removeAllData() async { clears += 1; values = [] }
}
@MainActor
final class TestCredentialStorage: CredentialStorage {
    var records: [CookieRecord] = []
    var saves = 0, clears = 0
    var failSave = false, failClear = false
    func load() throws -> [CookieRecord] { records }
    func save(_ cookies: [HTTPCookie]) throws {
        if failSave { throw RemoteError.credentialStorage(-1) }
        saves += 1; records = cookies.map(CookieRecord.init)
    }
    func clear() throws {
        if failClear { throw RemoteError.credentialStorage(-1) }
        clears += 1; records = []
    }
}
