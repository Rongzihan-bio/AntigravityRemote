import SwiftUI
import WebKit

struct PopupPage: Identifiable {
    let id = UUID()
    let webView: WKWebView
}

struct JavaScriptDialog: Identifiable {
    enum Kind { case alert, confirm, prompt }
    let id = UUID()
    let source: WKWebView
    let kind: Kind
    let origin: String
    let message: String
    let defaultText: String
    let completion: (String?) -> Void
}

@MainActor
final class BrowserModel: NSObject, ObservableObject {
    static let safariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1"
    static let background = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.045, green: 0.055, blue: 0.08, alpha: 1)
            : .systemBackground
    }

    let settings: AppSettings
    private let initialURL: URL?
    private(set) var webView: WKWebView?
    private(set) var pendingURL: URL?
    private var observations: [NSKeyValueObservation] = []
    private var popupObservations: [NSKeyValueObservation] = []
    private var dialogQueue: [JavaScriptDialog] = []
    private var toastTask: Task<Void, Never>?
    private var lastRequestedURL: URL?
    private var clearingNavigation: WKNavigation?
    private var isRemovingData = false
    private var processRecoveryDates: [ObjectIdentifier: Date] = [:]
    @Published var showsMenu = false
    @Published var popups: [PopupPage] = []
    @Published var dialog: JavaScriptDialog?
    @Published var currentURL: URL?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = true
    @Published var progress = 0.0
    @Published var loadError: String?
    @Published var popupAddress = ""
    @Published var popupError: String?
    @Published var toast: String?
    @Published var isClearingData = false
    @Published var hasLoadedPage = false

    init(settings: AppSettings, initialURL: URL? = nil) {
        self.settings = settings
        self.initialURL = initialURL
    }

    func makeMainWebView() -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        configure(view)
        view.backgroundColor = UIColor(named: "LaunchBackground")
        view.scrollView.backgroundColor = UIColor(named: "LaunchBackground")
        view.underPageBackgroundColor = UIColor(named: "LaunchBackground")
        let gesture = UITapGestureRecognizer(target: self, action: #selector(openMenu))
        gesture.numberOfTouchesRequired = 3
        gesture.cancelsTouchesInView = false
        gesture.delegate = self
        view.addGestureRecognizer(gesture)
        // A VoiceOver user can also expose the menu without the three-finger gesture.
        view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "打开控制菜单", target: self, selector: #selector(accessibleOpenMenu))]
        return view
    }

    func attach(_ view: WKWebView) {
        guard webView == nil else { return }
        webView = view
        observations = [
            view.observe(\.url, options: [.new]) { [weak self] _, _ in self?.scheduleSnapshot() },
            view.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in self?.scheduleSnapshot() },
            view.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in self?.scheduleSnapshot() },
            view.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in self?.scheduleSnapshot() },
            view.observe(\.isLoading, options: [.new]) { [weak self] _, _ in self?.scheduleSnapshot() }
        ]
        if let url = pendingURL {
            pendingURL = nil
            receive(url)
            if view.url == nil && !view.isLoading { load(settings.baseURL) }
        } else {
            load(initialURL ?? settings.baseURL)
        }
        if !UserDefaults.standard.bool(forKey: "hasShownMenuHint") {
            UserDefaults.standard.set(true, forKey: "hasShownMenuHint")
            if toast == nil { showToast("三指轻点打开菜单，也可在菜单中开启悬浮按钮。", seconds: 6) }
        }
    }

    private func configure(_ view: WKWebView) {
        view.customUserAgent = Self.safariUserAgent
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.isOpaque = false
        view.backgroundColor = Self.background
        view.scrollView.backgroundColor = Self.background
        view.underPageBackgroundColor = Self.background
        // SwiftUI supplies safe-area/keyboard constraints; avoid applying insets twice.
        view.scrollView.contentInsetAdjustmentBehavior = .never
    }

    nonisolated private func scheduleSnapshot() {
        DispatchQueue.main.async { [weak self] in self?.updateSnapshot() }
    }

    private func updateSnapshot() {
        currentURL = webView?.url
        canGoBack = webView?.canGoBack ?? false
        canGoForward = webView?.canGoForward ?? false
        isLoading = webView?.isLoading ?? false
        progress = webView?.estimatedProgress ?? 0
    }

    @objc func openMenu() {
        guard popups.isEmpty else { return }
        showsMenu = true
    }

    @objc private func accessibleOpenMenu() -> Bool { openMenu(); return true }

    func receive(_ url: URL) {
        guard url.scheme?.lowercased() == "agremote" else { return }
        guard webView != nil, !isClearingData else { pendingURL = url; return }
        do {
            let route = try DeepLinkRouter.parse(url, base: settings.baseURL, template: settings.conversationTemplate)
            switch route {
            case .reload:
                closeAllPopups()
                reload()
            case let .open(target, shouldReload, conversation):
                if let conversation { showToast("来自会话：\(conversation)") }
                if let target {
                    closeAllPopups()
                    if webView?.url != target { load(target) }
                    else if shouldReload { reload() }
                } else if shouldReload {
                    closeAllPopups()
                    reload()
                } else if webView?.url == nil && webView?.isLoading != true {
                    load(settings.baseURL)
                }
            }
        } catch { showToast(error.localizedDescription) }
    }

    func load(_ url: URL) {
        loadError = nil
        lastRequestedURL = url
        webView?.load(URLRequest(url: url))
    }

    func reload() {
        loadError = nil
        if let view = webView, let url = view.url, url.scheme != "about" { view.reload() }
        else { load(lastRequestedURL ?? settings.baseURL) }
    }

    func back() { loadError = nil; webView?.goBack() }
    func forward() { loadError = nil; webView?.goForward() }

    func openInBrowser(_ url: URL? = nil) {
        let target = url ?? currentURL ?? settings.baseURL
        guard (try? DeepLinkRouter.webURL(target.absoluteString)) != nil else { return }
        UIApplication.shared.open(target) { [weak self] opened in
            if !opened { Task { @MainActor in self?.showToast("无法打开系统浏览器。") } }
        }
    }

    func showToast(_ text: String, seconds: Double = 4) {
        toastTask?.cancel()
        toast = text
        UIAccessibility.post(notification: .announcement, argument: text)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func clearWebsiteData() {
        guard !isClearingData else { return }
        isClearingData = true
        closeAllPopups()
        webView?.stopLoading()
        cancelDialogs(for: webView)
        // Unload the old document before deletion, so it cannot repopulate storage.
        clearingNavigation = webView?.loadHTMLString("<html><body style='background:#0b0e14'></body></html>", baseURL: nil)
        if clearingNavigation == nil { removeWebsiteData() }
    }

    private func removeWebsiteData() {
        guard !isRemovingData else { return }
        isRemovingData = true
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isRemovingData = false
                self.clearingNavigation = nil
                self.isClearingData = false
                if let url = self.pendingURL {
                    self.pendingURL = nil
                    self.receive(url)
                    if self.webView?.url?.scheme == "about" { self.load(self.settings.baseURL) }
                } else { self.load(self.settings.baseURL) }
                self.showToast("缓存和登录数据已清除。")
            }
        }
    }

    func closeTopPopup() {
        guard let page = popups.last else { return }
        closePopup(page.webView)
    }

    func closeAllPopups() {
        while let page = popups.last { closePopup(page.webView) }
    }

    func endLoginPresentation() {
        closeAllPopups()
        if let webView { cancelDialogs(for: webView); webView.stopLoading() }
    }

    private func closePopup(_ view: WKWebView) {
        guard let index = popups.firstIndex(where: { $0.webView === view }) else { return }
        // Close child windows as well if their opener is being removed.
        for page in popups[index...] {
            cancelDialogs(for: page.webView)
            page.webView.stopLoading()
            page.webView.uiDelegate = nil
            page.webView.navigationDelegate = nil
        }
        popups.removeSubrange(index...)
        observeTopPopup()
    }

    private func observeTopPopup() {
        popupObservations.removeAll()
        popupError = nil
        popupAddress = popups.last?.webView.url?.absoluteString ?? "正在打开…"
        if let view = popups.last?.webView {
            popupObservations = [view.observe(\.url, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.popupAddress = view.url?.absoluteString ?? "正在打开…" }
            }]
        }
    }

    private func enqueueDialog(_ request: JavaScriptDialog) {
        if dialog == nil { dialog = request } else { dialogQueue.append(request) }
    }

    func finishDialog(id: UUID, value: String?) {
        guard let request = dialog, request.id == id else { return }
        dialog = nil
        request.completion(value)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.dialog == nil, !self.dialogQueue.isEmpty else { return }
            self.dialog = self.dialogQueue.removeFirst()
        }
    }

    private func cancelDialogs(for view: WKWebView?) {
        guard let view else { return }
        let cancelled = dialogQueue.filter { $0.source === view }
        dialogQueue.removeAll { $0.source === view }
        cancelled.forEach { $0.completion(nil) }
        if let request = dialog, request.source === view { finishDialog(id: request.id, value: nil) }
    }

    private func isInternal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let googleAuth = ["accounts.google.com", "accounts.google.cn", "oauth2.googleapis.com", "accounts.youtube.com"]
        return host == settings.baseURL.host?.lowercased()
            || host == "antigravity.google.com" || host.hasSuffix(".antigravity.google.com")
            || host == "antigravity.google" || host.hasSuffix(".antigravity.google")
            || googleAuth.contains(host)
    }
}

extension BrowserModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "agremote" {
            decisionHandler(.cancel)
            receive(url)
            return
        }
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            // Script redirects/subframes remain intact for OAuth. User-clicked
            // external links in the main page go to the system browser.
            if webView === self.webView, navigationAction.navigationType == .linkActivated,
               navigationAction.targetFrame?.isMainFrame == true,
               ["http", "https"].contains(scheme), !isInternal(url) {
                decisionHandler(.cancel)
                openInBrowser(url)
            } else { decisionHandler(.allow) }
        } else {
            decisionHandler(.cancel)
            // Never launch arbitrary apps via an automatic page redirect.
            if navigationAction.navigationType == .linkActivated, ["mailto", "tel", "sms"].contains(scheme) {
                UIApplication.shared.open(url)
            }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if webView === self.webView { loadError = nil }
        else { popupError = nil }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView {
            if isClearingData {
                if navigation === clearingNavigation { removeWebsiteData() }
                return
            }
            hasLoadedPage = true
            webView.backgroundColor = Self.background
            webView.scrollView.backgroundColor = Self.background
            webView.underPageBackgroundColor = Self.background
            updateSnapshot()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error, in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView, isClearingData, navigation === clearingNavigation {
            removeWebsiteData()
            return
        }
        report(error, in: webView)
    }

    private func report(_ error: Error, in view: WKWebView) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled),
              !(nsError.domain == "WebKitErrorDomain" && nsError.code == 102)
        else { return }
        if view === webView { loadError = error.localizedDescription; isLoading = false }
        else { popupError = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        if let last = processRecoveryDates[key], Date().timeIntervalSince(last) < 10 {
            if webView === self.webView { loadError = "网页进程反复退出，请点击重试。"; isLoading = false }
            else { popupError = "网页进程反复退出，请刷新窗口。" }
            return
        }
        processRecoveryDates[key] = Date()
        if webView === self.webView {
            if isClearingData { removeWebsiteData() } else { reload() }
        } else { webView.reload() }
    }
}

extension BrowserModel: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        guard popups.count < 4 else { showToast("请先关闭已有弹窗。"); return nil }
        // Use WebKit's EXACT supplied configuration: it carries the opener,
        // process pool and persistent data store. WebKit loads the request itself.
        let popup = WKWebView(frame: .zero, configuration: configuration)
        configure(popup)
        showsMenu = false
        popups.append(PopupPage(webView: popup))
        observeTopPopup()
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        // OAuth pages call window.close() after delivering their result to opener.
        // Do not reload the opener: it may already have updated via postMessage.
        closePopup(webView)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        enqueueDialog(JavaScriptDialog(source: webView, kind: .alert, origin: frame.securityOrigin.host,
            message: message, defaultText: "", completion: { _ in completionHandler() }))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        enqueueDialog(JavaScriptDialog(source: webView, kind: .confirm, origin: frame.securityOrigin.host,
            message: message, defaultText: "", completion: { completionHandler($0 != nil) }))
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        enqueueDialog(JavaScriptDialog(source: webView, kind: .prompt, origin: frame.securityOrigin.host,
            message: prompt, defaultText: defaultText ?? "", completion: completionHandler))
    }
}

extension BrowserModel: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}
