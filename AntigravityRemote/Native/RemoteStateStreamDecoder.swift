import Foundation
import SwiftProtobuf

/// Serial parsing on a non-main actor keeps JSON/base64/protobuf work off SwiftUI's executor.
actor RemoteStateStreamDecoder {
    private var base64 = false
    private var configured = false
    private var outer = OuterStreamDecoder()
    private var inner = InnerFrameDecoder()
    private var decoder = Base64StreamDecoder()

    func configure(_ response: HTTPURLResponse) throws {
        let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let encoding = response.value(forHTTPHeaderField: "X-Goog-Safety-Encoding")?.lowercased()
        base64 = encoding == "base64" || type.hasPrefix("text/plain")
        guard base64 || type.contains("json"), encoding == nil || encoding == "base64" || encoding == "identity" else { throw RemoteError.unsupportedEncoding }
        configured = true
    }
    func append(_ data: Data) throws -> [AgentUpdate] {
        try Task.checkCancellation()
        guard configured else { throw RemoteError.malformed }
        let chunk = base64 ? try decoder.append(data) : data
        var updates: [AgentUpdate] = []
        for event in try outer.append(chunk) {
            try Task.checkCancellation()
            switch event {
            case .status(let bytes): try OuterRPCCodec.status(bytes)
            case .message(let bytes):
                let proxy = try OuterRPCCodec.proxyResponse(bytes)
                if proxy.headers["grpc-status"] == "16" { throw RemoteError.loginRequired }
                if let value = proxy.headers["grpc-status"], value != "0" { throw RemoteError.rpc(Int(value) ?? 2) }
                if let type = proxy.headers["content-type"], !type.contains("proto") { throw RemoteError.unsupportedEncoding }
                for message in try inner.append(proxy.payload) {
                    let state = try Agremote_Validation_StateResponse(serializedBytes: message)
                    if state.hasUpdate { updates.append(state.update) }
                }
            }
        }
        return updates
    }
    func finish() throws {
        if base64 { try decoder.finish() }
        try outer.finish(); try inner.finish()
    }
}
