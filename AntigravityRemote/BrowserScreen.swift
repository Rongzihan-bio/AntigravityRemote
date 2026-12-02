import SwiftUI
import WebKit

struct MainWebView: UIViewRepresentable {
    let browser: BrowserModel

    func makeUIView(context: Context) -> WKWebView {
        let view = browser.makeMainWebView()
        // onOpenURL may arrive before this block; attach consumes pendingURL.
        DispatchQueue.main.async { browser.attach(view) }
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PopupWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct BrowserScreen: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var settings: AppSettings
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        ZStack {
            (browser.hasLoadedPage ? Color(uiColor: BrowserModel.background) : Color("LaunchBackground"))
                .ignoresSafeArea()
            MainWebView(browser: browser)
            if let error = browser.loadError {
                VStack(spacing: 16) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle).accessibilityHidden(true)
                    Text("暂时无法打开网页").font(.headline)
                    Text(error).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack(spacing: 24) {
                        Button("重试") { browser.reload() }.buttonStyle(.borderedProminent)
                        Button("菜单") { browser.openMenu() }.buttonStyle(.bordered)
                    }
                }
                .padding(24)
                .frame(maxWidth: 420)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .padding(24)
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if browser.isLoading {
                    ProgressView(value: browser.progress).tint(.accentColor)
                        .accessibilityLabel("网页加载进度")
                }
                if let toast = browser.toast {
                    Text(toast).font(.callout).multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 16)
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .trailing) {
            if settings.showsFloatingButton || voiceOverEnabled {
                Button { browser.openMenu() } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .accessibilityLabel("打开控制菜单")
                .padding(.trailing, 8)
            }
        }
        .sheet(isPresented: $browser.showsMenu) {
            ControlMenu(browser: browser, settings: settings)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .modifier(WebDialogPresenter(browser: browser, active: browser.popups.isEmpty))
        }
        .sheet(isPresented: Binding(get: { !browser.popups.isEmpty }, set: { if !$0 { browser.closeAllPopups() } })) {
            PopupScreen(browser: browser)
                .modifier(WebDialogPresenter(browser: browser, active: true))
        }
        .modifier(WebDialogPresenter(browser: browser, active: !browser.showsMenu && browser.popups.isEmpty))
    }
}

struct PopupScreen: View {
    @ObservedObject var browser: BrowserModel
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(browser.popupAddress).font(AGTheme.mono(.caption)).foregroundStyle(AGTheme.secondary)
                    .textSelection(.enabled).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).padding(12).background(AGTheme.surface)
                if let error = browser.popupError { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(AGTheme.danger).padding(16) }
                if let page = browser.popups.last { PopupWebView(webView: page.webView).id(page.id) }
            }
            .navigationTitle("授权窗口").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { browser.closeTopPopup() } label: { AGIcon(name: "xmark") }.accessibilityLabel("关闭授权窗口") }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { browser.popups.last?.webView.reload() } label: { AGIcon(name: "arrow.clockwise") }.accessibilityLabel("刷新窗口")
                    Button { browser.openInBrowser(browser.popups.last?.webView.url) } label: { AGIcon(name: "safari") }.accessibilityLabel("在 Safari 打开")
                }
            }.agScreen().presentationDragIndicator(.visible)
        }
    }
}

struct WebDialogPresenter: ViewModifier {
    @ObservedObject var browser: BrowserModel
    let active: Bool
    @State private var input = ""

    func body(content: Content) -> some View {
        content
            .onAppear { input = browser.dialog?.defaultText ?? "" }
            .onChange(of: browser.dialog?.id) { _ in input = browser.dialog?.defaultText ?? "" }
            .alert(browser.dialog?.origin ?? "网页消息",
                   isPresented: Binding(get: { active && browser.dialog != nil }, set: { _ in }),
                   presenting: browser.dialog) { dialog in
                if dialog.kind == .prompt { TextField("输入内容", text: $input) }
                if dialog.kind != .alert {
                    Button("取消", role: .cancel) { browser.finishDialog(id: dialog.id, value: nil) }
                }
                Button("确定") { browser.finishDialog(id: dialog.id, value: dialog.kind == .prompt ? input : "") }
            } message: { dialog in Text(dialog.message) }
    }
}
