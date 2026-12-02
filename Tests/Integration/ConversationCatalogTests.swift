import XCTest
import SwiftProtobuf
@testable import AntigravityRemote

final class ConversationCatalogTests: XCTestCase {
    private func summary(_ project: String, title: String = "Title") -> Agremote_Validation_ConversationSummary {
        var value = Agremote_Validation_ConversationSummary()
        value.summary = title; value.stepCount = 3
        value.trajectoryMetadata.projectID = project
        value.trajectoryMetadata.environmentID = "environment"
        value.trajectoryMetadata.workspaceUris = ["file:///C:/repo"]
        return value
    }
    func testMetadataRoundTripAndMultipleProjectUpdatesDeletes() throws {
        var catalog = ConversationCatalog(), update = Agremote_Validation_SummariesResponse()
        update.updates = ["a": summary("project-a")]
        catalog.apply(try .init(serializedBytes: update.serializedData()))
        update.updates = ["b": summary("project-b")]; catalog.apply(update)
        XCTAssertEqual(catalog.conversations.map(\.id), ["a", "b"])
        XCTAssertEqual(catalog.conversations.map(\.projectID), ["project-a", "project-b"])
        XCTAssertEqual(catalog.conversations.first?.environmentID, "environment")
        XCTAssertEqual(catalog.conversations.first?.workspaceURIs, ["file:///C:/repo"])
        update.updates = ["a": summary("project-b", title: "Moved")]; catalog.apply(update); catalog.apply(update)
        XCTAssertEqual(catalog.conversations.count, 2)
        XCTAssertEqual(ConversationGrouping.filter(catalog.conversations, projectID: "project-b", projects: []).count, 2)
        update.updates = [:]; update.deletes = ["a", "missing"]; catalog.apply(update)
        XCTAssertEqual(catalog.conversations.map(\.id), ["b"])
        XCTAssertTrue(ConversationCatalog().conversations.isEmpty, "Reconnect must use a fresh accumulator")
    }
    func testExplicitMembershipWinsOverStaleIDsAndSharedPaths() {
        var project = RemoteProject(); project.id = "a"
        var membership = Agremote_Validation_ProjectConversation(); membership.conversationID = "moved"
        project.projectConversations.conversations = [membership]
        var resource = Agremote_Validation_Resource(); resource.folderUri = "file:///C:/repo"
        project.projectResources.resources = [resource]
        let rows = [RemoteConversation(id: "moved", title: "Moved", stepCount: 1, workspaceURIs: [resource.folderUri], projectID: "b"),
                    RemoteConversation(id: "outside", title: "Outside", stepCount: 1, workspaceURIs: [resource.folderUri], projectID: "outside-of-project"),
                    RemoteConversation(id: "correct", title: "Correct", stepCount: 1, projectID: "a")]
        XCTAssertEqual(ConversationGrouping.filter(rows, projectID: "a", projects: [project]).map(\.id), ["correct"])
        XCTAssertEqual(ConversationGrouping.filter(rows, projectID: "", projects: [project]), rows)
        XCTAssertTrue(ConversationGrouping.filter(rows, projectID: "missing", projects: [project]).isEmpty)
    }
    func testLegacyMembershipAndWindowsEnvironmentPathFallback() {
        var project = RemoteProject(); project.id = "a"
        var member = Agremote_Validation_ProjectConversation(); member.conversationID = "legacy"
        project.projectConversations.conversations = [member]
        var resource = Agremote_Validation_Resource(); resource.gitFolder.folderUri = "file:///C%3A/Work/My%20Repo/"
        var environment = Agremote_Validation_Environment(); environment.resources.resources = [resource]
        project.environments.environments = [environment]
        let rows = [RemoteConversation(id: "legacy", title: "Legacy", stepCount: 0),
                    RemoteConversation(id: "worktree", title: "Worktree", stepCount: 0, workspaceURIs: ["c:\\work\\my repo"]),
                    RemoteConversation(id: "other", title: "Other", stepCount: 0, workspaceURIs: ["C:/Work/My Repo-other"])]
        XCTAssertEqual(ConversationGrouping.filter(rows, projectID: "a", projects: [project]).map(\.id), ["legacy", "worktree"])
        XCTAssertEqual(ConversationGrouping.workspaceKey("file://localhost/C:/Repo"), ConversationGrouping.workspaceKey("c:\\repo\\"))
        XCTAssertEqual(ConversationGrouping.workspaceKey("file://SERVER/Share/Repo"), ConversationGrouping.workspaceKey("\\\\server\\share\\repo\\"))
        XCTAssertNotEqual(ConversationGrouping.workspaceKey("file:///home/Repo"), ConversationGrouping.workspaceKey("/home/repo"))
        XCTAssertNil(ConversationGrouping.workspaceKey("https://fixture.invalid/repo"))
        XCTAssertNil(ConversationGrouping.workspaceKey(""))
    }
    func testNonRootAndHiddenSummariesStayOutOfProjectLists() {
        var values = ["main": summary("a"), "child": summary("a"), "battle": summary("a"), "hidden": summary("a"), "side": summary("a"), "commit": summary("a")]
        values["child"]!.trajectoryMetadata.parentConversationID = "main"
        values["battle"]!.trajectoryMetadata.isBattleModeFork = true
        values["hidden"]!.trajectoryMetadata.sourceMetadata.hideFromConversationList = true
        values["side"]!.trajectoryType = 22; values["commit"]!.trajectoryType = 23
        values["main"]!.annotations.title = "Renamed"
        XCTAssertEqual(ConversationCatalog.conversations(values).map(\.title), ["Renamed"])
    }
    func testStreamingCatalogArrivesAcrossArbitraryChunksBeforeEOF() async throws {
        for encoded in [false, true] {
            let decoder = RemoteSummaryStreamDecoder()
            let http = HTTPURLResponse(url: URL(string: "https://fixture.invalid/stream")!, statusCode: 200, httpVersion: nil,
                                       headerFields: encoded ? ["Content-Type": "text/plain", "X-Goog-Safety-Encoding": "base64"] : ["Content-Type": "application/json+protobuf"])!
            try await decoder.configure(http)
            func wire(_ bytes: Data) -> Data { encoded ? bytes.base64EncodedData() : bytes }
            _ = try await decoder.append(wire(Data("[[".utf8)))
            for (index, project) in ["a", "b", "c"].enumerated() {
                var value = Agremote_Validation_SummariesResponse(); value.updates[project] = summary(project)
                let frame = InnerFrameDecoder.frame(try value.serializedData())
                // Also split a protobuf frame across outer messages, not just network packets.
                let parts = [frame.prefix(3), frame.dropFirst(3)]
                let json = try parts.enumerated().reduce(into: Data()) { result, part in
                    if index != 0 || part.offset != 0 { result += Data(",".utf8) }
                    result += try JSONSerialization.data(withJSONObject: [Data(part.element).base64EncodedString()])
                }
                let bytes = wire(json)
                var latest: [RemoteConversation]?
                for offset in stride(from: 0, to: bytes.count, by: 7) {
                    if let list = try await decoder.append(bytes.subdata(in: offset..<min(bytes.count, offset + 7))) { latest = list }
                }
                XCTAssertEqual(latest?.count, index + 1, "Later project batches must accumulate before the stream ends")
            }
            let trailer = InnerFrameDecoder.frame(Data("{}".utf8), flags: 2)
            _ = try await decoder.append(wire(Data(",".utf8) + JSONSerialization.data(withJSONObject: [trailer.base64EncodedString()]) + Data("],[0]]".utf8)))
            try await decoder.finish()
        }
    }
    func testTruncatedSummaryStreamAndAuthenticationErrorAreRejected() async throws {
        let http = HTTPURLResponse(url: URL(string: "https://fixture.invalid/stream")!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json+protobuf"])!
        let decoder = RemoteSummaryStreamDecoder(); try await decoder.configure(http)
        _ = try await decoder.append(Data("[[".utf8))
        do { try await decoder.finish(); XCTFail("A truncated catalog must not be treated as complete") } catch {}
        let denied = RemoteSummaryStreamDecoder(); try await denied.configure(http)
        do { _ = try await denied.append(Data("[[],[16]]".utf8)); XCTFail("RPC 16 must expire authentication") }
        catch { XCTAssertEqual(error as? RemoteError, .loginRequired) }
    }
}
