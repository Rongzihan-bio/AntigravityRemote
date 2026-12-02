import XCTest
import WebKit
@testable import AntigravityRemote

@MainActor
final class BrowserTests: XCTestCase {
    private var window: UIWindow!
    private var model: BrowserModel!
    private var view: WKWebView!
    private var suite: String!

    override func setUp() async throws {
        suite = "AntigravityRemoteTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("https://fixture.invalid", forKey: "baseURL")
        model = BrowserModel(settings: AppSettings(defaults: defaults))
        view = model.makeMainWebView()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.addSubview(view)
        view.frame = controller.view.bounds
    }

    override func tearDown() async throws {
        model.closeAllPopups()
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeFromSuperview()
        window.isHidden = true
        window = nil
        model = nil
        view = nil
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func eventually(_ description: String, _ condition: @escaping () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Timed out: \(description)")
    }

    private func fixture() async throws {
        model.attach(view)
        view.stopLoading()
        view.loadHTMLString("<html><head><meta name='viewport' content='width=device-width'></head><body><input id='draft'><p>Fixture</p></body></html>", baseURL: URL(string: "https://fixture.invalid"))
        try await eventually("fixture loaded") { self.model.hasLoadedPage && !self.view.isLoading }
    }

    func testColdLaunchConsumesPendingURL() async throws {
        let link = URL(string: "agremote://open?url=https%3A%2F%2Ffixture.invalid%2Fcold")!
        model.receive(link)
        XCTAssertEqual(model.pendingURL, link)
        model.attach(view)
        XCTAssertNil(model.pendingURL)
        try await eventually("cold target requested") { self.view.url?.path == "/cold" }
        XCTAssertEqual(view.url?.host, "fixture.invalid")
    }

    func testWarmWakeKeepsDOMAndDraft() async throws {
        try await fixture()
        _ = try await view.evaluateJavaScript("document.getElementById('draft').value = 'unsent'; window.sessionMarker = 42")
        model.receive(URL(string: "agremote://open")!)
        try await Task.sleep(nanoseconds: 250_000_000)
        let draft = try await view.evaluateJavaScript("document.getElementById('draft').value") as? String
        let marker = try await view.evaluateJavaScript("window.sessionMarker") as? Int
        XCTAssertEqual(draft, "unsent")
        XCTAssertEqual(marker, 42)
    }

    func testSafariUAAndPersistentStore() async throws {
        try await fixture()
        let ua = try await view.evaluateJavaScript("navigator.userAgent") as? String
        XCTAssertEqual(ua, BrowserModel.safariUserAgent)
        XCTAssertTrue(view.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(view.allowsBackForwardNavigationGestures)
        let tap = view.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first { $0.numberOfTouchesRequired == 3 }
        XCTAssertNotNil(tap)
        XCTAssertEqual(tap?.cancelsTouchesInView, false)
    }

    func testPopupSharesCookiesAndClosesViaJavaScript() async throws {
        try await fixture()
        let cookie = HTTPCookie(properties: [.domain: "fixture.invalid", .path: "/", .name: "test-session", .value: "shared", .expires: Date().addingTimeInterval(3600)])!
        await view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        _ = try await view.evaluateJavaScript("void window.open('about:blank', '_blank')")
        try await eventually("popup created") { self.model.popups.count == 1 }
        let popup = try XCTUnwrap(model.popups.first?.webView)
        window.rootViewController?.view.addSubview(popup)
        popup.frame = view.frame
        try await eventually("popup loaded") { popup.url != nil && !popup.isLoading }
        XCTAssertTrue(popup.configuration.websiteDataStore === view.configuration.websiteDataStore)
        XCTAssertEqual(popup.customUserAgent, BrowserModel.safariUserAgent)
        let cookies = await popup.configuration.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertTrue(cookies.contains { $0.name == "test-session" && $0.value == "shared" })
        _ = try await popup.evaluateJavaScript("void window.close()")
        try await eventually("window.close returns to opener") { self.model.popups.isEmpty }
        popup.removeFromSuperview()
        await view.configuration.websiteDataStore.httpCookieStore.deleteCookie(cookie)
    }

    func testJavaScriptAlertConfirmAndPromptComplete() async throws {
        try await fixture()
        for (script, kind, response) in [
            ("alert('hello'); 'finished'", JavaScriptDialog.Kind.alert, ""),
            ("confirm('continue?')", JavaScriptDialog.Kind.confirm, ""),
            ("prompt('name?', 'initial')", JavaScriptDialog.Kind.prompt, "answer")
        ] {
            let completed = expectation(description: script)
            view.evaluateJavaScript(script) { result, error in
                XCTAssertNil(error)
                if kind == .confirm { XCTAssertEqual(result as? Bool, true) }
                if kind == .prompt { XCTAssertEqual(result as? String, "answer") }
                completed.fulfill()
            }
            try await eventually("dialog presented") { self.model.dialog != nil }
            let dialog = try XCTUnwrap(model.dialog)
            XCTAssertEqual(dialog.kind, kind)
            if kind == .prompt { XCTAssertEqual(dialog.defaultText, "initial") }
            model.finishDialog(id: dialog.id, value: response)
            // Repeated dismissal must not invoke WebKit's completion twice.
            model.finishDialog(id: dialog.id, value: nil)
            await fulfillment(of: [completed], timeout: 5)
        }
    }

    func testClearDataAndQueuedDeepLink() async throws {
        try await fixture()
        _ = try await view.evaluateJavaScript("localStorage.setItem('test', 'stored')")
        let cookie = HTTPCookie(properties: [.domain: "fixture.invalid", .path: "/", .name: "clear-me", .value: "yes"])!
        await view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        model.clearWebsiteData()
        model.receive(URL(string: "agremote://open?path=%2Fafter-clear")!)
        try await eventually("clear finishes and pending link opens") {
            !self.model.isClearingData && self.view.url?.path == "/after-clear"
        }
        let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertFalse(cookies.contains { $0.name == "clear-me" })
        XCTAssertNil(model.pendingURL)
        XCTAssertEqual(model.settings.baseURL.absoluteString, "https://fixture.invalid")
    }

    func testConversationWithoutTemplateUsesBaseAndToast() async throws {
        try await fixture()
        model.receive(URL(string: "agremote://open?conversation=example-id")!)
        XCTAssertEqual(model.toast, "来自会话：example-id")
        XCTAssertFalse(view.url?.absoluteString.contains("example-id") ?? true)
    }
}
