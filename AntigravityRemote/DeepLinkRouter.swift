import Foundation

enum RouteError: LocalizedError {
    case invalidLink, invalidURL, invalidPath, invalidTemplate

    var errorDescription: String? {
        switch self {
        case .invalidLink: return "无法识别此 agremote 链接。"
        case .invalidURL: return "请输入包含主机名的完整 http 或 https 地址。"
        case .invalidPath: return "路径必须相对于 Base URL，不能包含其他域名或上级目录。"
        case .invalidTemplate: return "会话模板须为相对路径，且包含 {id}，例如 /chat/{id}。"
        }
    }
}

enum RemoteRoute: Equatable {
    case open(target: URL?, reload: Bool, conversation: String?)
    case reload
}

enum DeepLinkRouter {
    static let defaultURL = URL(string: "https://antigravity.google.com")!

    static func webURL(_ value: String) throws -> URL {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: { $0.isWhitespace || $0.isNewline }),
              let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, !host.contains("\\"),
              parts.user == nil, parts.password == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let url = parts.url else { throw RouteError.invalidURL }
        return url
    }

    /// Append to the configured base path; never allow a network-path reference
    /// (//evil.example) to replace its origin. Query/fragment are preserved.
    static func appending(path: String, to base: URL) throws -> URL {
        guard !path.hasPrefix("//"), !path.contains("\\"),
              let relative = URLComponents(string: path),
              relative.scheme == nil, relative.host == nil,
              !relative.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              var result = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw RouteError.invalidPath
        }
        let basePath = result.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let extraPath = relative.percentEncodedPath.drop(while: { $0 == "/" })
        result.percentEncodedPath = "/" + (basePath.isEmpty ? "" : basePath + "/") + extraPath
        result.percentEncodedQuery = relative.percentEncodedQuery
        result.percentEncodedFragment = relative.percentEncodedFragment
        guard let url = result.url else { throw RouteError.invalidPath }
        return try webURL(url.absoluteString)
    }

    static func conversationURL(id: String, template: String, base: URL) throws -> URL {
        guard template.contains("{id}"),
              let encoded = id.addingPercentEncoding(withAllowedCharacters:
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))
        else { throw RouteError.invalidTemplate }
        return try appending(path: template.replacingOccurrences(of: "{id}", with: encoded), to: base)
    }

    static func parse(_ url: URL, base: URL, template: String) throws -> RemoteRoute {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "agremote", parts.user == nil,
              parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw RouteError.invalidLink }
        let command = (parts.host ?? "").lowercased()
        guard ["", "open", "reload"].contains(command) else { throw RouteError.invalidLink }
        // URLComponents decodes query values exactly once. A second pass would
        // corrupt encoded URL path separators, OAuth state, and nested queries.
        var query: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            guard query[item.name] == nil else { throw RouteError.invalidLink }
            query[item.name] = item.value ?? ""
        }
        if command == "reload" { return .reload }
        let reload = query["reload"] == "1"
        if let value = query["url"] {
            return .open(target: try webURL(value), reload: reload, conversation: nil)
        }
        if let path = query["path"] {
            return .open(target: try appending(path: path, to: base), reload: reload, conversation: nil)
        }
        if let id = query["conversation"], !id.isEmpty {
            let target = template.isEmpty ? base : try conversationURL(id: id, template: template, base: base)
            return .open(target: target, reload: reload, conversation: id)
        }
        return .open(target: nil, reload: reload, conversation: nil)
    }
}
