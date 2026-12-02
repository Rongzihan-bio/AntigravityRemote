import XCTest
@testable import AntigravityRemote

final class RemoteConfigurationTests: XCTestCase {
    func testRejectsEmptyUnexpandedAndHeaderInjectionConfiguration() {
        let invalid: [String?] = [nil, "", "  \n", "$(AGREMOTE_API_KEY)", "${AGREMOTE_API_KEY}", "value\r\nHeader: injected", "has spaces", "value/invalid", String(repeating: "x", count: 257)]
        for value in invalid { XCTAssertNil(RemoteService.validatedAPIKey(value)) }
        XCTAssertEqual(RemoteService.validatedAPIKey(" unit-test-api-key \n"), "unit-test-api-key")
    }
}

@MainActor
final class MissingRemoteConfigurationTests: XCTestCase {
    func testMissingConfigStopsBeforeCredentialIOOrNetwork() async {
        for value: String? in [nil, "", "$(AGREMOTE_API_KEY)"] {
            let cookies = TestCookieStorage(), vault = TestCredentialStorage()
            let auth = AuthSessionManager(cookieStorage: cookies, vault: vault)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ForbiddenConfigurationNetwork.self]
            let client = GoogleRemoteClient(auth: auth, sessionConfiguration: configuration, apiKey: value)
            do { _ = try await client.listInstances(); XCTFail("Missing configuration must fail") }
            catch { XCTAssertEqual(error as? RemoteError, .missingRemoteConfiguration) }
            XCTAssertEqual(cookies.reads, 0); XCTAssertEqual(cookies.sets, 0); XCTAssertEqual(vault.saves, 0)
        }
    }
}

private final class ForbiddenConfigurationNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTFail("No network request may start with missing service configuration")
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
    }
    override func stopLoading() {}
}
