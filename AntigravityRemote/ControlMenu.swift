import SwiftUI

struct ControlMenu: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var settings: AppSettings
    @State private var confirmsClear = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { browser.reload(); browser.showsMenu = false } label: {
                        Label("刷新当前页面", systemImage: "arrow.clockwise")
                    }
                    Button { browser.back(); browser.showsMenu = false } label: {
                        Label("后退", systemImage: "chevron.left")
                    }.disabled(!browser.canGoBack)
                    Button { browser.forward(); browser.showsMenu = false } label: {
                        Label("前进", systemImage: "chevron.right")
                    }.disabled(!browser.canGoForward)
                }
                Section {
                    NavigationLink { SettingsScreen(browser: browser, settings: settings) } label: {
                        Label("目标地址与会话模板", systemImage: "slider.horizontal.3")
                    }
                    Toggle("显示悬浮按钮", isOn: $settings.showsFloatingButton)
                    Button {
                        UIPasteboard.general.string = "agremote://open"
                        copied = true
                    } label: {
                        Label(copied ? "测试链接已复制" : "复制 Bark 测试链接", systemImage: copied ? "checkmark" : "link")
                    }
                    Button { browser.openInBrowser() } label: {
                        Label("在系统浏览器中打开", systemImage: "safari")
                    }
                } footer: {
                    Text(browser.currentURL?.absoluteString ?? settings.baseURLString).textSelection(.enabled)
                }
                Section {
                    Button(role: .destructive) { confirmsClear = true } label: {
                        Label(browser.isClearingData ? "正在清除…" : "清除缓存并重新登录", systemImage: "trash")
                    }.disabled(browser.isClearingData)
                } footer: {
                    Text("三指轻点网页即可再次打开菜单。VoiceOver 开启时始终显示悬浮按钮。")
                }
            }
            .navigationTitle("Antigravity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { browser.showsMenu = false } } }
            .confirmationDialog("清除所有网页缓存、Cookie 和本地存储？", isPresented: $confirmsClear, titleVisibility: .visible) {
                Button("清除并退出登录", role: .destructive) {
                    browser.showsMenu = false
                    browser.clearWebsiteData()
                }
                Button("取消", role: .cancel) {}
            } message: { Text("将退出本 App 内的所有网页账号，保留目标地址与会话模板。") }
        }
    }
}

struct SettingsScreen: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var baseURL: String
    @State private var template: String
    @State private var error: String?

    init(browser: BrowserModel, settings: AppSettings) {
        self.browser = browser
        self.settings = settings
        _baseURL = State(initialValue: settings.baseURLString)
        _template = State(initialValue: settings.conversationTemplate)
    }

    var body: some View {
        Form {
            Section {
                TextField("Base URL", text: $baseURL, axis: .vertical)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("使用默认主页") { baseURL = DeepLinkRouter.defaultURL.absoluteString }
            } header: { Text("默认目标地址") }
              footer: { Text("修改后将立即加载新地址。支持 http / https，推荐 https。") }

            Section {
                TextField("例如 /chat/{id}", text: $template, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("会话路径模板")
            } header: { Text("会话路径模板 · 可留空") }
              footer: { Text("仅在确认真实会话路径后配置。{id} 会替换为编码后的会话 ID，路径追加到 Base URL；留空时打开主页并提示会话 ID。示例不代表官方路由。") }

            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("目标设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) } }
    }

    private func save() {
        do {
            let url = try DeepLinkRouter.webURL(baseURL)
            let cleanTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTemplate.isEmpty {
                _ = try DeepLinkRouter.conversationURL(id: "example", template: cleanTemplate, base: url)
            }
            let changed = settings.baseURL != url
            settings.baseURLString = url.absoluteString
            settings.conversationTemplate = cleanTemplate
            if changed { browser.load(url) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
