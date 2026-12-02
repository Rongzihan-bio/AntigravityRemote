import Foundation
import CryptoKit

enum RemoteService {
    static let origin = "https://antigravity.google.com"
    static let url = URL(string: origin)!
    // Local build configuration only. No service key is stored in tracked source.
    static var apiKey: String? { validatedAPIKey(Bundle.main.object(forInfoDictionaryKey: "AGRemoteAPIKey") as? String) }

    static func validatedAPIKey(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.count <= 256,
              value.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        return value
    }
    static let service = "/$rpc/devtools_jetski_boq_api_proto.ApiService/"
    static let languageServer = "/exa.language_server_pb.LanguageServerService/"

    static func accepts(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == self.url.host && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil
    }
}

enum FirstPartyAuth {
    static func matches(_ cookie: HTTPCookie, url: URL = RemoteService.url, now: Date = Date()) -> Bool {
        guard let host = url.host?.lowercased(), cookie.expiresDate.map({ $0 > now }) ?? true,
              !cookie.isSecure || url.scheme == "https" else { return false }
        let domain = cookie.domain.lowercased()
        let domainMatches = domain.hasPrefix(".")
            ? (host == String(domain.dropFirst()) || host.hasSuffix(domain)) : host == domain
        let path = url.path.isEmpty ? "/" : url.path
        let prefix = cookie.path
        let pathMatches = path == prefix || (path.hasPrefix(prefix) && (prefix.hasSuffix("/") || path.dropFirst(prefix.count).hasPrefix("/")))
        return domainMatches && pathMatches
    }

    static func serviceCookie(_ cookie: HTTPCookie) -> Bool {
        // This app only imports cookies that can belong to its one service, never all Google domains.
        let domain = cookie.domain.lowercased()
        return [".google.com", ".antigravity.google.com", "antigravity.google.com"].contains(domain)
    }

    static func authorization(cookies: [HTTPCookie], now: Date = Date()) throws -> String {
        let selected = cookies.filter { matches($0, now: now) }.sorted { $0.path.count > $1.path.count }
        func value(_ name: String) -> String? { selected.first { $0.name == name }?.value }
        let epoch = Int64(now.timeIntervalSince1970)
        func token(_ scheme: String, _ secret: String?) -> String? {
            guard let secret, !secret.isEmpty else { return nil }
            let input = "\(epoch) \(secret) \(RemoteService.origin)"
            let digest = Insecure.SHA1.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
            return "\(scheme) \(epoch)_\(digest)"
        }
        let parts = [token("SAPISIDHASH", value("SAPISID") ?? value("__Secure-3PAPISID")),
                     token("SAPISID1PHASH", value("__Secure-1PAPISID")),
                     token("SAPISID3PHASH", value("__Secure-3PAPISID"))].compactMap { $0 }
        guard !parts.isEmpty else { throw RemoteError.loginRequired }
        return parts.joined(separator: " ")
    }
}
