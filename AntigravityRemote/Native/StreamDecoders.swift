import Foundation

/// Official OP JSON stream shape: [[message, message, ...], google.rpc.Status].
/// Each message and the status are themselves JSPB arrays. Works across arbitrary UTF-8 chunks.
struct OuterStreamDecoder {
    enum Event: Equatable { case message(Data), status(Data) }
    private enum Phase { case root, list, message, afterMessage, afterList, status, end, done }
    private var phase: Phase = .root
    private var value = Data()
    private var depth = 0
    private var quoted = false
    private var escaped = false
    private var nullToken = ""
    private var expectingMessage = false
    // The outer JSON carries base64, which is larger than its inner binary frame.
    private let limit = 32 * 1024 * 1024

    mutating func append(_ data: Data) throws -> [Event] {
        var events: [Event] = []
        for byte in data {
            if depth > 0 {
                value.append(byte)
                guard value.count <= limit else { throw RemoteError.outerFrameTooLarge }
                if quoted {
                    if escaped { escaped = false }
                    else if byte == 92 { escaped = true }
                    else if byte == 34 { quoted = false }
                } else {
                    if byte == 34 { quoted = true }
                    else if byte == 91 || byte == 123 { depth += 1 }
                    else if byte == 93 || byte == 125 { depth -= 1 }
                }
                if depth == 0 {
                    _ = try OuterRPCCodec.array(value)
                    if phase == .message { events.append(.message(value)); phase = .afterMessage; expectingMessage = false }
                    else { events.append(.status(value)); phase = .end }
                    value.removeAll(keepingCapacity: true)
                }
                continue
            }
            if !nullToken.isEmpty {
                nullToken.append(Character(UnicodeScalar(byte)))
                guard "null".hasPrefix(nullToken) else { throw RemoteError.malformed }
                if nullToken == "null" { nullToken = ""; phase = phase == .list ? .afterList : .end }
                continue
            }
            if [9, 10, 13, 32].contains(byte) { continue }
            switch phase {
            case .root:
                guard byte == 91 else { throw RemoteError.malformed }; phase = .list
            case .list:
                if byte == 91 { phase = .message }
                else if byte == 110 { nullToken = "n" }
                else if byte == 44 { phase = .status } // compact omitted message list
                else if byte == 93 { phase = .done }
                else { throw RemoteError.malformed }
            case .message:
                if byte == 93 && !expectingMessage { phase = .afterList }
                else if byte == 91 { value.append(byte); depth = 1 }
                else { throw RemoteError.malformed }
            case .afterMessage:
                if byte == 44 { phase = .message; expectingMessage = true }
                else if byte == 93 { phase = .afterList }
                else { throw RemoteError.malformed }
            case .afterList:
                if byte == 44 { phase = .status }
                else if byte == 93 { phase = .done }
                else { throw RemoteError.malformed }
            case .status:
                if byte == 91 { value.append(byte); depth = 1 }
                else if byte == 110 { nullToken = "n" }
                else if byte == 93 { phase = .done }
                else { throw RemoteError.malformed }
            case .end:
                guard byte == 93 else { throw RemoteError.malformed }; phase = .done
            case .done: throw RemoteError.malformed
            }
        }
        return events
    }

    func finish() throws {
        guard phase == .done, depth == 0, nullToken.isEmpty else { throw RemoteError.truncated }
    }
}

struct Base64StreamDecoder {
    private var remainder = Data()
    mutating func append(_ data: Data) throws -> Data {
        var input = remainder
        input.append(data.filter { ![9, 10, 13, 32].contains($0) })
        guard input.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [43, 47, 61].contains($0) }) else { throw RemoteError.malformed }
        let complete = input.count / 4 * 4
        var offset = 0
        var output = Data()
        while offset < complete {
            // Safety encoding can concatenate separately padded base64 segments.
            let padding = input[offset..<complete].firstIndex(of: 61)
            let end = padding.map { ($0 / 4 + 1) * 4 } ?? complete
            guard let decoded = Data(base64Encoded: input.subdata(in: offset..<end)) else { throw RemoteError.malformed }
            output.append(decoded); offset = end
        }
        remainder = Data(input.dropFirst(complete))
        return output
    }
    func finish() throws { if !remainder.isEmpty { throw RemoteError.truncated } }
}

/// Inner Remote V2 Connect framing; limit applies per frame, regardless of network coalescing.
struct InnerFrameDecoder {
    private var buffer = Data()
    private(set) var ended = false
    static let limit = 16 * 1024 * 1024

    static func frame(_ data: Data, flags: UInt8 = 0) -> Data {
        let count = UInt32(data.count)
        return Data([flags, UInt8((count >> 24) & 255), UInt8((count >> 16) & 255),
                     UInt8((count >> 8) & 255), UInt8(count & 255)]) + data
    }

    mutating func append(_ data: Data) throws -> [Data] {
        guard !ended || data.isEmpty else { throw RemoteError.malformed }
        var offset = data.startIndex
        var messages: [Data] = []
        while offset < data.endIndex {
            guard !ended else { throw RemoteError.malformed }
            if buffer.count < 5 {
                let end = min(data.endIndex, offset + 5 - buffer.count)
                buffer.append(data[offset..<end]); offset = end
                if buffer.count < 5 { break }
            }
            let header = Array(buffer.prefix(5))
            let size = header.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
            guard size <= Self.limit else { throw RemoteError.innerFrameTooLarge }
            guard header[0] == 0 || header[0] == 2 else { throw RemoteError.unsupportedEncoding }
            let end = min(data.endIndex, offset + 5 + size - buffer.count)
            buffer.append(data[offset..<end]); offset = end
            guard buffer.count == 5 + size else { break }
            let body = Data(buffer.dropFirst(5).prefix(size))
            buffer.removeAll(keepingCapacity: true)
            switch header[0] {
            case 0: messages.append(body)
            case 2:
                guard let trailer = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw RemoteError.malformed }
                // Current Remote trailer uses code/message; also reject Connect's nested error form.
                if let error = trailer["error"] as? [String: Any] {
                    throw RemoteError.innerStatus(Self.safeCode(error["code"]))
                }
                if let code = trailer["code"], !["0", "ok"].contains(String(describing: code).lowercased()) {
                    throw RemoteError.innerStatus(Self.safeCode(code))
                }
                ended = true
                guard offset == data.endIndex else { throw RemoteError.malformed }
            default: throw RemoteError.unsupportedEncoding
            }
        }
        return messages
    }

    private static func safeCode(_ value: Any?) -> String {
        let text = value.map { String(describing: $0) } ?? "unknown"
        return text.count <= 32 && text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) ? text : "unknown"
    }

    func finish() throws { guard ended, buffer.isEmpty else { throw RemoteError.truncated } }
}
