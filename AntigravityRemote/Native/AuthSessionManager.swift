import Foundation
import WebKit
import CryptoKit

@MainActor
final class AuthSessionManager: NSObject, ObservableObject, WKHTTPCookieStoreObserver {
    enum State: Equatable { case restoring, needsLogin, available, verified, expired }
    @Published private(set) var state: State = .restoring
    @Published private(set) var storageError: String?
    @Published private(set) var accountKey: String?
    let performance = LinkPerformance()
    private let vault: any CredentialStorage
    private let cookieStorage: any AuthCookieStorage
    private var restoring = false
    private var signingOut = false
    private var epoch = 0
    var sessionEpoch: Int { epoch }
    private var cookies: [HTTPCookie] = []
    private var ready = false
    private var dirty = true
    private var revision = 0
    private var savedRecords: [CookieRecord]?
    private var cookieWork: Task<Void, Error>?
    private var workID = 0
    private var syncWork: Task<Void, Error>?
    private var syncID = 0

    override convenience init() { self.init(dataStore: .default(), vault: CredentialVault()) }
    convenience init(dataStore: WKWebsiteDataStore, vault: any CredentialStorage) {
        self.init(cookieStorage: WebKitAuthStorage(dataStore), vault: vault)
        dataStore.httpCookieStore.add(self)
    }
    init(cookieStorage: any AuthCookieStorage, vault: any CredentialStorage) {
        self.cookieStorage = cookieStorage; self.vault = vault
        super.init()
    }
    private func check(_ generation: Int) throws {
        guard generation == epoch, !signingOut else { throw RemoteError.loginRequired }
    }

    /// Serialize WebKit I/O. Logout drains earlier operations before clearing the data store.
    private func perform(_ operation: @escaping @MainActor (Int) async throws -> Void) async throws {
        try check(epoch)
        let generation = epoch, previous = cookieWork
        workID += 1; let id = workID
        let task = Task {
            _ = try? await previous?.value
            try self.check(generation)
            try await operation(generation)
            try self.check(generation)
        }
        cookieWork = task
        defer { if id == workID { cookieWork = nil } }
        try await task.value
    }

    func restore() async {
        guard state == .restoring, !restoring, !signingOut else { return }
        restoring = true
        defer { restoring = false }
        let generation = epoch
        do {
            try await perform { generation in
                let current = await self.cookieStorage.allCookies().filter(FirstPartyAuth.serviceCookie)
                try self.check(generation)
                // Existing WebKit data wins over an older vault.
                if current.isEmpty {
                    for record in try self.vault.load() {
                        try self.check(generation)
                        if let cookie = record.cookie, FirstPartyAuth.serviceCookie(cookie),
                           cookie.expiresDate.map({ $0 > Date() }) ?? true {
                            await self.cookieStorage.setCookie(cookie)
                            try self.check(generation)
                        }
                    }
                }
                try await self.synchronizeNow(generation)
            }
        } catch {
            guard generation == epoch, !signingOut else { return }
            storageError = RemoteError.safeDescription(error); state = .needsLogin
        }
    }

    /// Explicit refresh (login completion), or a single flight shared by dirty-header callers.
    func synchronize() async throws {
        try check(epoch)
        let generation = epoch
        if let work = syncWork { try await work.value; try check(generation); return }
        syncID += 1; let id = syncID
        let task = Task { try await self.perform { try await self.synchronizeNow($0) } }
        syncWork = task
        defer { if id == syncID { syncWork = nil } }
        try await task.value
        try check(generation)
    }

    private func synchronizeNow(_ generation: Int) async throws {
        while true {
            try check(generation)
            let observedRevision = revision
            let latest = await cookieStorage.allCookies().filter {
                FirstPartyAuth.serviceCookie($0) && ($0.expiresDate.map { $0 > Date() } ?? true)
            }.sorted { ($0.domain, $0.path, $0.name) < ($1.domain, $1.path, $1.name) }
            try check(generation)
            if observedRevision != revision { continue }
            let records = latest.map(CookieRecord.init)
            do {
                if savedRecords != records { try vault.save(latest); savedRecords = records }
                storageError = nil
            } catch { dirty = true; storageError = RemoteError.safeDescription(error); throw error }
            let keys: Set<String> = ["SAPISID", "__Secure-1PAPISID", "__Secure-3PAPISID"]
            func identity(_ values: [HTTPCookie]) -> [String] {
                values.filter { keys.contains($0.name) }.map { $0.domain + $0.name + $0.value }.sorted()
            }
            if identity(cookies) != identity(latest), state == .verified || state == .expired { state = .available }
            cookies = latest; ready = true; dirty = false
            let identityCookie = latest.first { $0.name == "__Secure-1PSID" } ?? latest.first { $0.name == "SID" } ?? latest.first { $0.name == "SAPISID" }
            accountKey = identityCookie.map { cookie in
                SHA256.hash(data: Data((cookie.domain + "|0|" + cookie.value).utf8)).map { String(format: "%02x", $0) }.joined()
            }
            if (try? FirstPartyAuth.authorization(cookies: latest)) == nil { state = .needsLogin }
            else if state != .verified && state != .expired { state = .available }
            return
        }
    }

    func headers(for url: URL) async throws -> [String: String] {
        guard RemoteService.accepts(url) else { throw RemoteError.redirected }
        let generation = epoch
        try check(generation)
        if state == .restoring { await restore() }
        // A Set-Cookie write or restore may already be in progress; don't sign from stale memory.
        while let work = cookieWork { try await work.value; try check(generation); await Task.yield() }
        if dirty || !ready { try await synchronize() }
        try check(generation)
        let eligible = cookies.filter { FirstPartyAuth.matches($0, url: url) }
        var headers = HTTPCookie.requestHeaderFields(with: eligible)
        do { headers["Authorization"] = try FirstPartyAuth.authorization(cookies: cookies) }
        catch { if state != .expired { state = .needsLogin }; throw error }
        headers["X-Goog-AuthUser"] = "0"
        headers["X-Goog-Api-Key"] = RemoteService.apiKey
        headers["Origin"] = RemoteService.origin
        headers["X-Origin"] = RemoteService.origin
        headers["X-Referer"] = RemoteService.origin
        headers["Referer"] = RemoteService.origin + "/"
        return headers
    }

    func receiveCookies(from response: HTTPURLResponse, expectedEpoch: Int? = nil) async throws {
        let generation = expectedEpoch ?? epoch
        try check(generation)
        guard let url = response.url, RemoteService.accepts(url) else { return }
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { out, entry in
            if let key = entry.key as? String, let value = entry.value as? String { out[key] = value }
        }
        let incoming = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).filter(FirstPartyAuth.serviceCookie)
        guard !incoming.isEmpty else { return } // Most RPC responses need no WebKit/Keychain work.
        dirty = true; revision += 1
        try await perform { generation in
            for cookie in incoming {
                try self.check(generation)
                await self.cookieStorage.setCookie(cookie)
                try self.check(generation)
            }
            try await self.synchronizeNow(generation)
        }
    }

    func markVerified(ifEpoch expected: Int? = nil) {
        guard !signingOut, expected == nil || expected == epoch else { return }
        state = .verified
    }
    func markExpired() { guard !signingOut else { return }; state = .expired }

    func signOut() async throws {
        guard !signingOut else { return }
        epoch += 1; signingOut = true
        defer { signingOut = false }
        cookies = []; accountKey = nil; ready = false; dirty = true; revision += 1
        savedRecords = nil; state = .needsLogin; performance.clear()
        // In-flight reads/setCookie may ignore cancellation. Drain before clearing so none can repopulate storage.
        let outstanding = cookieWork, synchronizing = syncWork
        _ = try? await outstanding?.value
        _ = try? await synchronizing?.value
        var failure: Error?
        do { try vault.clear() } catch { failure = error }
        await cookieStorage.removeAllData()
        if let failure { storageError = RemoteError.safeDescription(failure); throw failure }
        storageError = nil
    }

    /// Observer entry is also used by the injectable cookie-store tests.
    func cookieStoreDidChange() {
        guard !restoring, !signingOut else { return }
        dirty = true; revision += 1
        Task { @MainActor [weak self] in
            guard let self, !self.signingOut, self.dirty else { return }
            try? await self.synchronize()
        }
    }
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in self?.cookieStoreDidChange() }
    }
}
