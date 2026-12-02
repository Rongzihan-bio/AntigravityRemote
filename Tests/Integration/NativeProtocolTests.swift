import XCTest
import SwiftProtobuf
@testable import AntigravityRemote

final class NativeProtocolTests: XCTestCase {
    func testCombinedLegalInnerFramesCanExceedSingleFrameLimit() throws {
        let message = Data(repeating: 42, count: 9 * 1024 * 1024)
        var decoder = InnerFrameDecoder()
        let messages = try decoder.append(InnerFrameDecoder.frame(message) + InnerFrameDecoder.frame(message) + InnerFrameDecoder.frame(Data("{}".utf8), flags: 2))
        try decoder.finish()
        XCTAssertEqual(messages, [message, message])
    }
    func testRealAnonymousErrorFixtures() throws {
        let bundle = Bundle(for: Self.self)
        let hexURL = try XCTUnwrap(bundle.url(forResource: "anonymous-list-instances", withExtension: "hex"))
        let hex = try String(contentsOf: hexURL).trimmingCharacters(in: .whitespacesAndNewlines)
        var bytes = Data()
        var cursor = hex.startIndex
        while cursor < hex.endIndex {
            let end = hex.index(cursor, offsetBy: 2)
            bytes.append(try XCTUnwrap(UInt8(hex[cursor..<end], radix: 16)))
            cursor = end
        }
        let status = try Agremote_Validation_RPCStatus(serializedBytes: bytes)
        XCTAssertEqual(status.code, 16)
        XCTAssertFalse(status.unknownFields.data.isEmpty)
        let jspbURL = try XCTUnwrap(bundle.url(forResource: "anonymous-list-instances", withExtension: "jspb"))
        XCTAssertThrowsError(try OuterRPCCodec.status(Data(contentsOf: jspbURL))) { error in
            XCTAssertEqual(error as? RemoteError, .loginRequired)
        }
    }

    func testBinaryJSONAndUnknownFieldsRoundTrip() throws {
        var input = Agremote_Validation_StateResponse()
        input.update.conversationID = "test-conversation"
        input.update.status = 99
        input.update.fullyIdle = true
        let binary = try input.serializedData() + Data([0xA0, 0x06, 0x2A]) // unknown field 100
        let parsed = try Agremote_Validation_StateResponse(serializedBytes: binary)
        XCTAssertEqual(parsed.update, input.update)
        XCTAssertEqual(try parsed.serializedData(), binary)
        XCTAssertEqual(try Agremote_Validation_StateResponse(jsonUTF8Data: input.jsonUTF8Data()), input)
    }

    func testJSPBEnvelopeIsNotNamedProtobufJSON() throws {
        let body = Data(#"[[["instance-1",["Windows","2.35.1",true],1]],5]"#.utf8)
        let instances = try OuterRPCCodec.instances(body)
        XCTAssertEqual(instances.count, 1)
        XCTAssertEqual(instances[0].metadata.name, "Windows")
        XCTAssertEqual(instances[0].uuid, "instance-1")
        XCTAssertEqual(try OuterRPCCodec.instances(Data("[]".utf8)).count, 0)
        XCTAssertThrowsError(try OuterRPCCodec.instances(Data("{}".utf8)))
        var request = WireProxyRequest()
        request.targetInstanceUuid = "host"
        request.rpcPath = "/service/Read"
        request.payload = Data([0, 255, 34])
        request.headers = ["x-is-streaming": "false"]
        let encoded = try OuterRPCCodec.array(OuterRPCCodec.proxyRequest(request))
        XCTAssertEqual(encoded[0] as? String, "host")
        XCTAssertEqual(encoded[2] as? String, "AP8i")
        XCTAssertEqual((encoded[3] as? [[String]])?.first, ["x-is-streaming", "false"])
        XCTAssertThrowsError(try OuterRPCCodec.proxyResponse(Data(#"["not-base64!!!"]"#.utf8)))
    }

    func testOuterStreamEveryPossibleSplitAndUTF8() throws {
        let first = Data(#"["YWJj",[["note","中文 \"引号\" ] ["]]]"#.utf8)
        let second = Data(#"["ZA==",[]]"#.utf8)
        let wire = Data("[[".utf8) + first + Data(",".utf8) + second + Data("],[0]]".utf8)
        for cut in 0...wire.count {
            var decoder = OuterStreamDecoder()
            var events = try decoder.append(Data(wire.prefix(cut)))
            events += try decoder.append(Data(wire.dropFirst(cut)))
            try decoder.finish()
            XCTAssertEqual(events, [.message(first), .message(second), .status(Data("[0]".utf8))], "split \(cut)")
        }
        var decoder = OuterStreamDecoder()
        var events: [OuterStreamDecoder.Event] = []
        for byte in wire { events += try decoder.append(Data([byte])) }
        try decoder.finish()
        XCTAssertEqual(events.count, 3)
    }

    func testOuterHalfFrameInvalidAndErrorEnd() throws {
        for text in ["[", "[[[", "[[[\"abc\"]]", "[null,[0]", "[nu"] {
            var decoder = OuterStreamDecoder()
            _ = try decoder.append(Data(text.utf8))
            XCTAssertThrowsError(try decoder.finish(), text)
        }
        for text in ["SSE:hello", "[[[1],]]", "[[[1]]]garbage", "[nope]"] {
            var decoder = OuterStreamDecoder()
            XCTAssertThrowsError(try decoder.append(Data(text.utf8)), text)
        }
        var empty = OuterStreamDecoder()
        XCTAssertEqual(try empty.append(Data("[null,[16]]".utf8)), [.status(Data("[16]".utf8))])
        try empty.finish()
        XCTAssertThrowsError(try OuterRPCCodec.status(Data("[16,\"secret must not be surfaced\"]".utf8))) { error in
            XCTAssertEqual(error as? RemoteError, .loginRequired)
        }
    }

    func testInnerEverySplitEndAndErrors() throws {
        let message = Data([0, 1, 2, 255])
        let wire = InnerFrameDecoder.frame(message) + InnerFrameDecoder.frame(Data("{}".utf8), flags: 2)
        for cut in 0...wire.count {
            var decoder = InnerFrameDecoder()
            var messages = try decoder.append(Data(wire.prefix(cut)))
            messages += try decoder.append(Data(wire.dropFirst(cut)))
            try decoder.finish()
            XCTAssertEqual(messages, [message])
        }
        var half = InnerFrameDecoder()
        _ = try half.append(Data(wire.prefix(7)))
        XCTAssertThrowsError(try half.finish())
        var noEnd = InnerFrameDecoder()
        _ = try noEnd.append(InnerFrameDecoder.frame(message))
        XCTAssertThrowsError(try noEnd.finish())
        for trailer in [#"{"code":14}"#, #"{"code":"unavailable"}"#, #"{"error":{"code":"permission_denied"}}"#] {
            var decoder = InnerFrameDecoder()
            XCTAssertThrowsError(try decoder.append(InnerFrameDecoder.frame(Data(trailer.utf8), flags: 2)))
        }
        var compressed = InnerFrameDecoder()
        XCTAssertThrowsError(try compressed.append(InnerFrameDecoder.frame(message, flags: 1)))
        var oversized = InnerFrameDecoder()
        XCTAssertThrowsError(try oversized.append(Data([0, 127, 255, 255, 255])))
        var trailing = InnerFrameDecoder()
        XCTAssertThrowsError(try trailing.append(wire + Data([1])))
    }

    func testBase64StreamingEverySplit() throws {
        let original = Data("[[[\"中文与emoji🙂\"]],[0]]".utf8)
        let encoded = original.base64EncodedData()
        for cut in 0...encoded.count {
            var decoder = Base64StreamDecoder()
            let a = try decoder.append(Data(encoded.prefix(cut)))
            let b = try decoder.append(Data(encoded.dropFirst(cut)))
            try decoder.finish()
            XCTAssertEqual(a + b, original)
        }
        var partial = Base64StreamDecoder()
        _ = try partial.append(Data("YW".utf8))
        XCTAssertThrowsError(try partial.finish())
        XCTAssertThrowsError(try partial.append(Data("!!".utf8)))
        let segments = Data((Data("a".utf8).base64EncodedString() + "\n" + Data("bc".utf8).base64EncodedString() + Data("def".utf8).base64EncodedString()).utf8)
        for cut in 0...segments.count {
            var decoder = Base64StreamDecoder()
            let first = try decoder.append(Data(segments.prefix(cut)))
            let last = try decoder.append(Data(segments.dropFirst(cut)))
            try decoder.finish()
            XCTAssertEqual(first + last, Data("abcdef".utf8))
        }
    }

    func testAuthHashFreshnessCookieScopeAndExpiry() throws {
        let cookie = HTTPCookie(properties: [.name: "SAPISID", .value: "test-cookie", .domain: ".google.com", .path: "/", .secure: "TRUE"])!
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let value = try FirstPartyAuth.authorization(cookies: [cookie], now: date)
        XCTAssertEqual(value, "SAPISIDHASH 1700000000_3328a2b9f96391ec7bd4702c7f27e2ebb16d7604")
        XCTAssertNotEqual(value, try FirstPartyAuth.authorization(cookies: [cookie], now: date.addingTimeInterval(1)))
        XCTAssertFalse(FirstPartyAuth.matches(cookie, url: URL(string: "https://google.com.evil.example")!))
        XCTAssertFalse(FirstPartyAuth.matches(cookie, url: URL(string: "http://antigravity.google.com")!))
        let hostOnly = HTTPCookie(properties: [.name: "SAPISID", .value: "x", .domain: "google.com", .path: "/"])!
        XCTAssertFalse(FirstPartyAuth.matches(hostOnly))
        let restricted = HTTPCookie(properties: [.name: "SAPISID", .value: "x", .domain: ".google.com", .path: "/auth"])!
        XCTAssertFalse(FirstPartyAuth.matches(restricted, url: URL(string: "https://antigravity.google.com/auth2")!))
        XCTAssertTrue(FirstPartyAuth.matches(restricted, url: URL(string: "https://antigravity.google.com/auth/next")!))
        let expired = HTTPCookie(properties: [.name: "SAPISID", .value: "x", .domain: ".google.com", .path: "/", .expires: date])!
        XCTAssertThrowsError(try FirstPartyAuth.authorization(cookies: [expired], now: date.addingTimeInterval(1)))
        XCTAssertFalse(RemoteService.accepts(URL(string: "https://antigravity.google.com.evil.example")!))
        XCTAssertFalse(RemoteService.accepts(URL(string: "https://user@antigravity.google.com")!))
    }
}
