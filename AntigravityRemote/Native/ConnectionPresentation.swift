import Foundation

/// Pure mappings shared by production views and tests; credentials never imply a verified RPC.
struct ConnectionPresentation {
    enum Indicator: Equatable { case neutral, success, warning, error }
    enum Action: Hashable { case login, sync, switchLogin, diagnostics }
    let state: AuthSessionManager.State
    var title: String {
        switch state {
        case .verified: return "已连接 Google 会话"
        case .available: return "凭据已保存，待验证连接"
        case .expired: return "登录已过期，请重新登录"
        case .needsLogin: return "未登录"
        case .restoring: return "正在恢复登录…"
        }
    }
    var indicator: Indicator {
        switch state {
        case .verified: return .success
        case .available: return .warning
        case .expired: return .error
        case .needsLogin, .restoring: return .neutral
        }
    }
    var actions: [Action] {
        switch state {
        case .verified, .available: return [.sync, .switchLogin, .diagnostics]
        case .needsLogin, .expired: return [.login]
        case .restoring: return []
        }
    }
    var loginReady: Bool { state == .available || state == .verified }
    var loginTitle: String { loginReady ? "完成并连接电脑" : "我已登录，验证连接" }
    var loginHint: String { loginReady ? "已检测到登录凭据" : "在上方完成 Google 登录后，点击下方按钮验证连接" }
    var requiresLogin: Bool { state == .needsLogin || state == .expired }
    static let diagnosticsLoginHint = "当前未登录或会话已过期，请返回设置页重新登录"
}

struct ConversationPresentation {
    let status: Int32
    let waiting: Bool
    var title: String { waiting ? "待处理" : [2, 3, 4].contains(status) ? "运行中" : status == 1 ? "已完成" : "状态同步中" }
    var isUnknown: Bool { !waiting && ![1, 2, 3, 4].contains(status) }
}
