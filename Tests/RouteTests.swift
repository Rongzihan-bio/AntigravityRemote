import Foundation

@main
enum RouteTests {
    static func main() throws {
        let base = URL(string: "https://example.com/remote")!
        var checks = 0
        func expect(_ condition: Bool, _ name: String) {
            checks += 1
            guard condition else { fatalError("FAIL: \(name)") }
        }
        func parse(_ text: String, template: String = "") throws -> RemoteRoute {
            try DeepLinkRouter.parse(URL(string: text)!, base: base, template: template)
        }
        func rejects(_ name: String, _ operation: () throws -> Void) {
            do { try operation(); fatalError("FAIL: accepted \(name)") }
            catch { checks += 1 }
        }
        func link(_ name: String, _ value: String) -> String {
            var parts = URLComponents(string: "agremote://open")!
            parts.queryItems = [URLQueryItem(name: name, value: value)]
            return parts.url!.absoluteString
        }

        expect(try parse("agremote://") == .open(target: nil, reload: false, conversation: nil), "bare wake")
        expect(try parse("agremote://open") == .open(target: nil, reload: false, conversation: nil), "preserve page")
        expect(try parse("agremote://open?reload=1") == .open(target: nil, reload: true, conversation: nil), "wake+reload")
        expect(try parse("agremote://reload") == .reload, "reload")
        let target = URL(string: "https://example.org/thread/a%2Fb?q=x%26y#last")!
        expect(try parse(link("url", target.absoluteString)) == .open(target: target, reload: false, conversation: nil), "decode exactly once")
        expect(try parse(link("url", "http://localhost:8080/test")) == .open(target: URL(string: "http://localhost:8080/test"), reload: false, conversation: nil), "http and custom port")
        expect(try parse(link("path", "/threads/a?q=hello%20world#last")) == .open(target: URL(string: "https://example.com/remote/threads/a?q=hello%20world#last"), reload: false, conversation: nil), "base-path prefix")
        expect(try parse("agremote://open?conversation=abc") == .open(target: base, reload: false, conversation: "abc"), "no guessed conversation path")
        expect(try parse("agremote://open?conversation=abc&reload=1", template: "/chat/{id}") == .open(target: URL(string: "https://example.com/remote/chat/abc"), reload: true, conversation: "abc"), "conversation template and reload")
        let encoded = try DeepLinkRouter.conversationURL(id: "a/b?x=1&y=2#z", template: "/chat/{id}", base: base)
        expect(encoded.absoluteString == "https://example.com/remote/chat/a%2Fb%3Fx%3D1%26y%3D2%23z", "conversation ID cannot inject path/query")
        expect(try parse("AGREMOTE://OPEN") == .open(target: nil, reload: false, conversation: nil), "case insensitive scheme/host")
        expect(try DeepLinkRouter.webURL(" https://example.com \n").absoluteString == "https://example.com", "trim settings whitespace")
        expect(try parse(link("path", "/聊天")) == .open(target: URL(string: "https://example.com/remote/聊天"), reload: false, conversation: nil), "unicode path")
        expect(try parse("agremote://open?url=https%3A%2F%2Fexample.org&path=%2Fignored&conversation=ignored") == .open(target: URL(string: "https://example.org"), reload: false, conversation: nil), "url > path > conversation")
        for value in ["javascript:alert(1)", "file:///tmp/x", "https:///", "https://", "example.com", "https://a b.com", "https://user:secret@example.com", "ftp://example.com", "https://example.com:99999"] {
            rejects(value) { _ = try DeepLinkRouter.webURL(value) }
        }
        for path in ["//evil.com/path", "https://evil.com", "../escape", "/a/../escape", "/%2e%2e/escape", "/a\\b"] {
            rejects(path) { _ = try DeepLinkRouter.appending(path: path, to: base) }
        }
        for bad in ["agremote://unknown", "agremote://open/extra", "agremote://open?reload=1&reload=0", "agremote://user@open", "agremote://open:123", "https://open", "agremote://open#fragment", "agremote://open?url="] {
            rejects(bad) { _ = try parse(bad) }
        }
        rejects("template without placeholder") { _ = try DeepLinkRouter.conversationURL(id: "123", template: "/chat", base: base) }
        rejects("template with origin") { _ = try DeepLinkRouter.conversationURL(id: "123", template: "https://evil.com/{id}", base: base) }
        print("PASS: \(checks) deep-link and URL validation checks")
    }
}
