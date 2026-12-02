import Foundation
import WebKit

/// Small injectable boundary for deterministic storage and logout-race tests.
@MainActor
protocol AuthCookieStorage: AnyObject {
    func allCookies() async -> [HTTPCookie]
    func setCookie(_ cookie: HTTPCookie) async
    func removeAllData() async
}

@MainActor
protocol CredentialStorage {
    func load() throws -> [CookieRecord]
    func save(_ cookies: [HTTPCookie]) throws
    func clear() throws
}

@MainActor
final class WebKitAuthStorage: AuthCookieStorage {
    let dataStore: WKWebsiteDataStore
    init(_ dataStore: WKWebsiteDataStore) { self.dataStore = dataStore }
    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            dataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
    }
    func setCookie(_ cookie: HTTPCookie) async { await dataStore.httpCookieStore.setCookie(cookie) }
    func removeAllData() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { continuation.resume() }
        }
    }
}
