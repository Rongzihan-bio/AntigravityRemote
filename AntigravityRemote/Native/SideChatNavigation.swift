import Foundation

struct SideChatOption: Identifiable, Equatable {
    let id: String
    let title: String
    let isMain: Bool
    let summary: RemoteConversation?
}

/// Only explicit side-question links (or SIDE_QUESTION parent metadata) are navigable.
/// Subagents, commit-message generators and battle forks are not sibling chats.
enum SideChatNavigation {
    static func rootID(for current: String, in catalog: [RemoteConversation]) -> String? {
        let parents = catalog.filter { $0.sideQuestionIDs.contains(current) }
        if parents.count == 1 { return parents[0].id }
        if parents.count > 1 { return nil }
        if let item = catalog.first(where: { $0.id == current }) {
            if item.trajectoryType == 22, !item.parentConversationID.isEmpty,
               !catalog.contains(where: { $0.id == item.parentConversationID }) { return item.parentConversationID }
            if item.isRootConversation { return item.id }
        }
        return nil
    }

    static func options(rootID: String, in catalog: [RemoteConversation]) -> [SideChatOption] {
        let root = catalog.first { $0.id == rootID }
        // The official side-question list is newest first. Titles can arrive before child summaries.
        var ids = Array((root?.sideQuestionIDs ?? []).reversed())
        if root == nil {
            ids += catalog.filter { $0.trajectoryType == 22 && $0.parentConversationID == rootID && !$0.hiddenFromMainList }.map(\.id)
        }
        var seen: Set<String> = [rootID]
        let children = ids.compactMap { id -> SideChatOption? in
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            let child = catalog.first { $0.id == id }
            let recordedTitle = root?.sideQuestionTitles[id] ?? ""
            let title = !recordedTitle.isEmpty ? recordedTitle : child?.title ?? "侧边聊天"
            return SideChatOption(id: id, title: title, isMain: false, summary: child)
        }
        return [SideChatOption(id: rootID, title: root?.title ?? "主会话", isMain: true, summary: root)] + children
    }
}
