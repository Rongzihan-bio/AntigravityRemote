import Foundation
import SwiftProtobuf

/// Uses the existing outer/inner framing without changing the chat or write-operation codecs.
/// Decoding, accumulation and sorting stay off the main actor.
actor RemoteSummaryStreamDecoder {
    private var base64 = false
    private var configured = false
    private var outer = OuterStreamDecoder()
    private var inner = InnerFrameDecoder()
    private var safety = Base64StreamDecoder()
    private var catalog = ConversationCatalog()

    func configure(_ response: HTTPURLResponse) throws {
        let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let encoding = response.value(forHTTPHeaderField: "X-Goog-Safety-Encoding")?.lowercased()
        base64 = encoding == "base64" || type.hasPrefix("text/plain")
        guard base64 || type.contains("json"), encoding == nil || encoding == "base64" || encoding == "identity" else { throw RemoteError.unsupportedEncoding }
        configured = true
    }
    func append(_ data: Data) throws -> [RemoteConversation]? {
        try Task.checkCancellation()
        guard configured else { throw RemoteError.malformed }
        let chunk = base64 ? try safety.append(data) : data
        var changed = false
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
                    catalog.apply(try Agremote_Validation_SummariesResponse(serializedBytes: message))
                    changed = true
                }
            }
        }
        return changed ? catalog.allConversations : nil
    }
    func finish() throws {
        if base64 { try safety.finish() }
        try outer.finish(); try inner.finish()
    }
}
