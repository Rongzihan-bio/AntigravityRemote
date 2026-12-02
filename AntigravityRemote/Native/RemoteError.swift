import Foundation

enum RemoteError: Error, LocalizedError, Equatable {
    case loginRequired, malformed, truncated, oversized, unsupportedEncoding, redirected
    case http(Int), rpc(Int), innerStatus(String), noState, credentialStorage(Int32)
    case streamBufferLimit, outerFrameTooLarge, innerFrameTooLarge
    case initialStateTimeout, missingRemoteConfiguration

    var errorDescription: String? {
        switch self {
        case .missingRemoteConfiguration: return "此构建未配置 Remote 服务密钥，请配置本机 Secrets.xcconfig 后重新构建。"
        case .initialStateTimeout: return "首批会话状态等待超时，将重新核对连接。"
        case .loginRequired: return "需要登录或重新验证 Google 会话。"
        case .malformed: return "服务返回了无法识别的协议数据。"
        case .truncated: return "连接在完整数据或结束状态到达前中断。"
        case .oversized: return "响应超过客户端的大小限制。"
        case .streamBufferLimit: return "实时接收缓冲超过 32 MB（stream-buffer）。"
        case .outerFrameTooLarge: return "单个外层实时消息超过 32 MB（outer-frame）。"
        case .innerFrameTooLarge: return "单个会话状态帧超过 16 MB（inner-frame）。"
        case .unsupportedEncoding: return "服务返回了尚未支持的编码，不能确认接口可用。"
        case .redirected: return "接口发生重定向；认证信息没有转发。"
        case .http(let code): return "接口返回 HTTP \(code)。"
        case .rpc(let code): return "Google RPC 返回状态 \(code)。"
        case .innerStatus(let code): return "电脑端流返回状态 \(code)。"
        case .noState: return "只读状态流没有返回匹配的会话状态。"
        case .credentialStorage(let status): return "无法安全保存登录信息（Keychain \(status)）。"
        }
    }

    static func safeDescription(_ error: Error) -> String {
        if let error = error as? RemoteError { return error.localizedDescription }
        if error is CancellationError || (error as NSError).code == NSURLErrorCancelled { return "检查已取消。" }
        // Never surface response bodies, URLs, cookies or request headers in diagnostics.
        if let urlError = error as? URLError { return "网络连接失败（\(urlError.code.rawValue)）。" }
        return "检查未完成，响应格式或本地数据无法处理。"
    }
}
