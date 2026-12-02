import XCTest
@testable import AntigravityRemote

final class UIPresentationTests: XCTestCase {
    func testQuestionEditorRetainsIdentityAcrossMetadataButFullApprovalDoesNot() {
        let scope = ConversationScope(account: "a", instance: "pc", conversation: "c")
        var step = AgentStep(); step.status = 9
        var question = Agremote_Validation_Question(); question.question = "选择模式"; question.options = [.init()]
        question.options[0].id = "safe"; question.options[0].text = "只读"
        step.requestedInteraction.askQuestion.questions = [question]
        let first = ApprovalTicket(scope: scope, trajectory: "t", index: 0, step: step)
        step.metadata.toolSummary = "updated metadata"
        let second = ApprovalTicket(scope: scope, trajectory: "t", index: 0, step: step)
        XCTAssertNotEqual(first.fingerprint, second.fingerprint)
        XCTAssertEqual(QuestionDraftIdentity.editorID(ticket: first, questions: [question]), QuestionDraftIdentity.editorID(ticket: second, questions: [question]))
        let original = QuestionDraftIdentity.contentHash([question])
        question.options[0].text = "允许写入"
        XCTAssertNotEqual(original, QuestionDraftIdentity.contentHash([question]))
        question.options[0].text = "只读"; question.isMultiSelect = true
        XCTAssertNotEqual(original, QuestionDraftIdentity.contentHash([question]))
        question.isMultiSelect = false; question.writeInResponse = "server echo"; question.selectedOptionIds = ["safe"]
        XCTAssertEqual(original, QuestionDraftIdentity.contentHash([question]))
        let other = ApprovalTicket(scope: ConversationScope(account: "b", instance: "pc", conversation: "c"), trajectory: "t", index: 0, step: step)
        XCTAssertNotEqual(QuestionDraftIdentity.editorID(ticket: first, questions: [question]), QuestionDraftIdentity.editorID(ticket: other, questions: [question]))
    }
    func testInitialEmptyChatDistinguishesFailureLoadingAndConfirmedEmpty() {
        XCTAssertEqual(ChatInitialPresentation(hasSteps: false, connecting: true, connected: false), .loading)
        XCTAssertEqual(ChatInitialPresentation(hasSteps: false, connecting: false, connected: false), .failed)
        XCTAssertEqual(ChatInitialPresentation(hasSteps: false, connecting: false, connected: true), .empty)
        XCTAssertEqual(ChatInitialPresentation(hasSteps: true, connecting: true, connected: false), .content)
    }
}
