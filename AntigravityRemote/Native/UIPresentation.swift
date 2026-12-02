import Foundation
import CryptoKit

/// Presentation only: no credential, write-safety or persistence decisions live here.
enum NoticeTone: Equatable { case info, success, warning, error }
struct ClientNotice: Equatable {
    let text: String
    let tone: NoticeTone
}
struct ApprovalPresentation: Equatable {
    enum Phase: Equatable {
        case verifying, submitting, submitted
        var title: String {
            switch self {
            case .verifying: return "正在核对最新请求…"
            case .submitting: return "正在提交到电脑…"
            case .submitted: return "已提交，等待电脑响应"
            }
        }
    }
    let ticket: ApprovalTicket
    var phase: Phase
}

enum ChatInitialPresentation: Equatable {
    case content, loading, failed, empty
    init(hasSteps: Bool, connecting: Bool, connected: Bool) {
        self = hasSteps ? .content : connecting ? .loading : connected ? .empty : .failed
    }
}

enum QuestionDraftIdentity {
    /// Editor identity deliberately excludes volatile step metadata and answer fields.
    /// This is NEVER an approval fingerprint. Submission still uses the full ApprovalTicket.
    static func contentHash(_ questions: [Agremote_Validation_Question]) -> String {
        struct Option: Encodable { let id: String; let text: String }
        struct Question: Encodable { let question: String; let multiple: Bool; let options: [Option] }
        let values = questions.map { q in
            Question(question: q.question, multiple: q.isMultiSelect, options: q.options.map { Option(id: $0.id, text: $0.text) })
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: (try? encoder.encode(values)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
    static func editorID(ticket: ApprovalTicket, questions: [Agremote_Validation_Question]) -> String {
        // Identical questions on two accounts/computers/steps must not share a local editor.
        ticket.scope.storageKey + "/" + ticket.trajectory + "/\(ticket.index)/" + contentHash(questions)
    }
}
