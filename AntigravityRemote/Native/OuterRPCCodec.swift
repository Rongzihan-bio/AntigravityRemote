import Foundation

typealias WireInstance = Agremote_Validation_Instance
typealias WireProxyRequest = Agremote_Validation_ProxyRequest
typealias WireProxyResponse = Agremote_Validation_ProxyResponse

// Google OP/JSPB JSON is a positional array, not protobuf's named-field JSON mapping.
enum OuterRPCCodec {
    static func listRequest() -> Data { Data("[]".utf8) }

    static func proxyRequest(_ value: WireProxyRequest) throws -> Data {
        let headers = value.headers.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        return try JSONSerialization.data(withJSONObject: [value.targetInstanceUuid, value.rpcPath,
                                                           value.payload.base64EncodedString(), headers])
    }

    static func array(_ data: Data) throws -> [Any] {
        guard let result = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw RemoteError.malformed }
        return result
    }
    static func field(_ a: [Any], _ index: Int) -> Any? { index < a.count && !(a[index] is NSNull) ? a[index] : nil }
    static func string(_ a: [Any], _ index: Int) -> String { field(a, index) as? String ?? "" }
    static func number(_ a: [Any], _ index: Int) -> Int32 { (field(a, index) as? NSNumber)?.int32Value ?? 0 }

    static func instances(_ data: Data) throws -> [WireInstance] {
        let root = try array(data)
        guard let value = field(root, 0) else { return [] }
        guard let rows = value as? [[Any]] else { throw RemoteError.malformed }
        return try rows.map { row in
            var instance = WireInstance()
            instance.uuid = string(row, 0)
            guard !instance.uuid.isEmpty else { throw RemoteError.malformed }
            if let metadata = field(row, 1) as? [Any] {
                instance.metadata.name = string(metadata, 0)
                instance.metadata.version = string(metadata, 1)
                instance.metadata.supportsChunking = (field(metadata, 2) as? Bool) ?? false
            }
            instance.status = number(row, 2)
            return instance
        }
    }

    static func proxyResponse(_ data: Data) throws -> WireProxyResponse {
        let root = try array(data)
        var response = WireProxyResponse()
        if let payload = field(root, 0) {
            guard let string = payload as? String, let bytes = Data(base64Encoded: string) else { throw RemoteError.malformed }
            response.payload = bytes
        }
        if let headers = field(root, 1) {
            guard let pairs = headers as? [[String]], pairs.allSatisfy({ $0.count == 2 }) else { throw RemoteError.malformed }
            for pair in pairs { response.headers[pair[0].lowercased()] = pair[1] }
        }
        return response
    }

    static func status(_ data: Data) throws {
        let root = try array(data)
        let code = Int(number(root, 0))
        if code == 16 { throw RemoteError.loginRequired }
        if code != 0 { throw RemoteError.rpc(code) }
    }

    static func decodedBody(_ data: Data, response: HTTPURLResponse) throws -> Data {
        let encoding = response.value(forHTTPHeaderField: "X-Goog-Safety-Encoding")?.lowercased()
        let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if encoding == "base64" || type.hasPrefix("text/plain") {
            guard let result = Data(base64Encoded: data, options: .ignoreUnknownCharacters) else { throw RemoteError.malformed }
            return result
        }
        if let encoding, encoding != "identity" { throw RemoteError.unsupportedEncoding }
        guard type.contains("json") else { throw RemoteError.unsupportedEncoding }
        return data
    }
}
