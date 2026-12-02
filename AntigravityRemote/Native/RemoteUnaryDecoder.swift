import Foundation
import SwiftProtobuf

/// JSON/base64/protobuf parsing and summary sorting stay off the UI actor.
actor RemoteUnaryDecoder {
    func body(_ data: Data, response: HTTPURLResponse) throws -> Data { try OuterRPCCodec.decodedBody(data, response: response) }
    func instances(_ data: Data) throws -> [WireInstance] { try OuterRPCCodec.instances(data) }
    func proxy(_ data: Data) throws -> WireProxyResponse { try OuterRPCCodec.proxyResponse(data) }
    func message<M: SwiftProtobuf.Message>(_ data: Data, as type: M.Type) throws -> M { try M(serializedBytes: data) }
    func summaries(_ response: Agremote_Validation_ListConversationsResponse) -> [RemoteConversation] {
        ConversationCatalog.conversations(response.trajectorySummaries)
    }
}
