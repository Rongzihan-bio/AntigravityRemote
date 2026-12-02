import XCTest
import SwiftProtobuf
@testable import AntigravityRemote

final class SideConversationCatalogTests: XCTestCase {
    private func parent(_ ids: [String], titles: [String: String] = [:]) -> Agremote_Validation_ConversationSummary {
        .with {
            $0.summary = "Main conversation"
            $0.annotations.sideQuestionCascadeIds = ids
            $0.annotations.sideQuestionTitles = titles
            $0.trajectoryMetadata.projectID = "project"
        }
    }
    private func child(_ id: String, type: Int32 = 22) -> Agremote_Validation_ConversationSummary {
        .with {
            $0.summary = id
            $0.trajectoryType = type
            $0.trajectoryMetadata.parentConversationID = "parent"
            $0.stepCount = 4
            $0.status = 2
        }
    }
    func testSideQuestionAnnotationsUseVerifiedFieldsAndPreserveUnicodeTitles() throws {
        var annotations = Agremote_Validation_ConversationAnnotations()
        annotations.sideQuestionCascadeIds = ["a"]
        annotations.sideQuestionTitles = ["a": "标题"]
        // Field 17 length-delimited repeated string, followed by field 18 map entry.
        XCTAssertEqual(try annotations.serializedData(), Data([0x8a, 0x01, 0x01, 0x61, 0x92, 0x01, 0x0b,
                                                             0x0a, 0x01, 0x61, 0x12, 0x06, 0xe6, 0xa0, 0x87, 0xe9, 0xa2, 0x98]))
        XCTAssertEqual(try Agremote_Validation_ConversationAnnotations(jsonString: annotations.jsonString()), annotations)
        var data = try annotations.serializedData(); data.append(contentsOf: [0xf8, 0x07, 0x01])
        XCTAssertEqual(try Agremote_Validation_ConversationAnnotations(serializedBytes: data).serializedData(), data)
    }
    func testCompleteCatalogRetainsSideQuestionsWithoutLeakingIntoHomepage() {
        var catalog = ConversationCatalog()
        let values = ["parent": parent(["a", "b"], titles: ["a": "First side question"]),
                      "a": child("a"), "b": child("b"), "agent": child("agent", type: 17)]
        catalog.apply(.with { $0.updates = values })
        XCTAssertEqual(catalog.conversations.map(\.id), ["parent"])
        XCTAssertEqual(catalog.allConversations.count, 4)
        let main = catalog.allConversations.first { $0.id == "parent" }!
        XCTAssertEqual(main.sideQuestionIDs, ["a", "b"])
        XCTAssertEqual(main.sideQuestionTitles, ["a": "First side question"])
        let side = catalog.allConversations.first { $0.id == "a" }!
        XCTAssertEqual(side.parentConversationID, "parent")
        XCTAssertEqual(side.trajectoryType, 22)
        XCTAssertEqual(side.status, 2)
        XCTAssertEqual(side.stepCount, 4)
        XCTAssertEqual(catalog.allConversations.filter(ConversationCatalog.isRoot), catalog.conversations)
        XCTAssertFalse(main.sideQuestionIDs.contains("agent"), "A parent relationship alone must not treat a subagent as a side question")
    }
    func testParentIdsRemainAvailableBeforeChildSummaryAndReplacementRemovesOldLinks() {
        var catalog = ConversationCatalog()
        catalog.apply(.with { $0.updates = ["parent": parent(["late"], titles: ["late": "Available before child snapshot"])] })
        XCTAssertEqual(catalog.allConversations.first?.sideQuestionIDs, ["late"])
        XCTAssertEqual(catalog.allConversations.count, 1)
        catalog.apply(.with { $0.updates = ["late": child("late")] })
        XCTAssertEqual(catalog.allConversations.count, 2)
        catalog.apply(.with { $0.updates = ["parent": parent([])] })
        XCTAssertEqual(catalog.conversations.first?.sideQuestionIDs, [])
        XCTAssertEqual(catalog.conversations.first?.sideQuestionTitles, [:])
        catalog.apply(.with { $0.deletes = ["late"] })
        XCTAssertEqual(catalog.allConversations.map(\.id), ["parent"])
        catalog.apply(.with { $0.deletes = ["parent"] })
        XCTAssertTrue(catalog.allConversations.isEmpty)
    }
    func testRootPredicateStillExcludesBattleHiddenCommitAndOtherChildren() {
        var values = ["parent": parent([]), "battle": parent([]), "hidden": parent([]), "commit": parent([]), "child": child("child", type: 17)]
        values["battle"]!.trajectoryMetadata.isBattleModeFork = true
        values["hidden"]!.trajectoryMetadata.sourceMetadata.hideFromConversationList = true
        values["commit"]!.trajectoryType = 23
        let all = ConversationCatalog.allConversations(values)
        XCTAssertEqual(all.filter(ConversationCatalog.isRoot).map(\.id), ["parent"])
        XCTAssertTrue(all.first { $0.id == "battle" }!.hiddenFromMainList)
        XCTAssertTrue(all.first { $0.id == "hidden" }!.hiddenFromMainList)
    }
    func testSummaryDecoderDeliversSideQuestionAndParentAcrossChunks() async throws {
        let decoder = RemoteSummaryStreamDecoder()
        let response = HTTPURLResponse(url: URL(string: "https://fixture.invalid/summary")!, statusCode: 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "application/json+protobuf"])!
        try await decoder.configure(response)
        _ = try await decoder.append(Data("[[".utf8))
        let batches: [Agremote_Validation_SummariesResponse] = [
            .with { $0.updates = ["parent": parent(["side"], titles: ["side": "PC sidebar question"])] },
            .with { $0.updates = ["side": child("side")] }
        ]
        var latest: [RemoteConversation] = []
        for (index, batch) in batches.enumerated() {
            let frame = InnerFrameDecoder.frame(try batch.serializedData())
            let bytes = (index == 0 ? Data() : Data(",".utf8)) + (try JSONSerialization.data(withJSONObject: [frame.base64EncodedString()]))
            for byte in bytes {
                if let result = try await decoder.append(Data([byte])) { latest = result }
            }
        }
        XCTAssertEqual(Set(latest.map(\.id)), Set(["parent", "side"]))
        XCTAssertEqual(latest.first { $0.id == "parent" }?.sideQuestionIDs, ["side"])
        let end = InnerFrameDecoder.frame(Data("{}".utf8), flags: 2)
        _ = try await decoder.append(Data(",".utf8) + (try JSONSerialization.data(withJSONObject: [end.base64EncodedString()])) + Data("],[0]]".utf8))
        try await decoder.finish()
    }
}
