import XCTest
import SwiftProtobuf
@testable import AntigravityRemote

final class StreamPipelineTests: XCTestCase {
    func testLiveRepliesArriveBeforeOuterAndInnerEnd() async throws {
        for safetyEncoded in [false, true] {
            let decoder = RemoteStateStreamDecoder()
            let response = HTTPURLResponse(url: URL(string: "https://fixture.invalid/stream")!, statusCode: 200, httpVersion: nil,
                                           headerFields: safetyEncoded ? ["Content-Type": "text/plain", "X-Goog-Safety-Encoding": "base64"] : ["Content-Type": "application/json+protobuf"])!
            try await decoder.configure(response)
            func encoded(_ text: Data) -> Data { safetyEncoded ? text.base64EncodedData() : text }
            let opening = try await decoder.append(encoded(Data("[[".utf8)))
            XCTAssertTrue(opening.isEmpty)
            for index in 1...12 {
                var response = Agremote_Validation_StateResponse()
                response.update.conversationID = "test"; response.update.trajectoryID = "trajectory"
                response.update.mainTrajectoryUpdate.stepsUpdate.indices = [0]
                response.update.mainTrajectoryUpdate.stepsUpdate.totalLength = 1
                var step = AgentStep(); step.plannerResponse.response = String(repeating: "字", count: index)
                response.update.mainTrajectoryUpdate.stepsUpdate.steps = [step]
                let frame = InnerFrameDecoder.frame(try response.serializedData())
                let json = try JSONSerialization.data(withJSONObject: [frame.base64EncodedString()])
                let chunk = encoded((index == 1 ? Data() : Data(",".utf8)) + json)
                var updates: [AgentUpdate] = []
                for offset in stride(from: 0, to: chunk.count, by: 7) {
                    updates += try await decoder.append(chunk.subdata(in: offset..<min(chunk.count, offset + 7)))
                }
                XCTAssertEqual(updates.count, 1, "Reply must arrive without waiting for stream EOF")
                XCTAssertEqual(updates[0].mainTrajectoryUpdate.stepsUpdate.steps[0].plannerResponse.response, String(repeating: "字", count: index))
            }
            let trailer = InnerFrameDecoder.frame(Data("{}".utf8), flags: 2)
            let close = Data(",".utf8) + (try JSONSerialization.data(withJSONObject: [trailer.base64EncodedString()])) + Data("],[0]]".utf8)
            let ending = try await decoder.append(encoded(close))
            XCTAssertTrue(ending.isEmpty)
            try await decoder.finish()
        }
    }
}
