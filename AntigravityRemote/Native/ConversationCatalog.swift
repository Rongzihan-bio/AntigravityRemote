import Foundation

/// A fresh accumulator belongs to each summary subscription. Updates replace map entries;
/// deletes remove them. A network chunk or the first response is never a complete catalog.
struct ConversationCatalog {
    private var summaries: [String: Agremote_Validation_ConversationSummary] = [:]

    mutating func apply(_ update: Agremote_Validation_SummariesResponse) {
        summaries.merge(update.updates) { _, new in new }
        for id in update.deletes { summaries.removeValue(forKey: id) }
    }
    var conversations: [RemoteConversation] { Self.conversations(summaries) }
    /// Side questions are deliberately absent from the main list, but must remain
    /// addressable from their parent's server-provided annotations.
    var allConversations: [RemoteConversation] { Self.allConversations(summaries) }

    static func conversations(_ summaries: [String: Agremote_Validation_ConversationSummary]) -> [RemoteConversation] {
        allConversations(summaries).filter(isRoot)
    }

    static func isRoot(_ conversation: RemoteConversation) -> Bool {
        conversation.parentConversationID.isEmpty && !conversation.hiddenFromMainList &&
            conversation.trajectoryType != 22 && conversation.trajectoryType != 23
    }

    static func allConversations(_ summaries: [String: Agremote_Validation_ConversationSummary]) -> [RemoteConversation] {
        summaries.map { id, value in
            let metadata = value.trajectoryMetadata
            let title = value.annotations.title.isEmpty ? value.summary : value.annotations.title
            return RemoteConversation(id: id, title: title.isEmpty ? "未命名会话" : title, stepCount: value.stepCount,
                                      status: value.status, waiting: !value.waitingSteps.isEmpty,
                                      modified: Date(timeIntervalSince1970: TimeInterval(value.lastModifiedTime.seconds)
                                                     + Double(value.lastModifiedTime.nanos) / 1_000_000_000),
                                      workspaceURIs: metadata.workspaceUris + value.workspaces.map(\.workspaceFolderAbsoluteUri),
                                      projectID: metadata.projectID, environmentID: metadata.environmentID,
                                      parentConversationID: metadata.parentConversationID,
                                      trajectoryType: value.trajectoryType,
                                      hiddenFromMainList: metadata.isBattleModeFork || metadata.sourceMetadata.hideFromConversationList,
                                      sideQuestionIDs: value.annotations.sideQuestionCascadeIds,
                                      sideQuestionTitles: value.annotations.sideQuestionTitles)
        }.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
    }
}

enum ConversationGrouping {
    static func filter(_ conversations: [RemoteConversation], projectID: String, projects: [RemoteProject]) -> [RemoteConversation] {
        guard !projectID.isEmpty else { return conversations }
        let project = projects.first { $0.id == projectID }
        let ids = Set(project?.projectConversations.conversations.map(\.conversationID) ?? [])
        let resources = (project?.projectResources.resources ?? [])
            + (project?.environments.environments.flatMap { $0.resources.resources } ?? [])
        let paths = Set(resources.flatMap { [$0.folderUri, $0.gitFolder.folderUri] }.compactMap(workspaceKey))
        return conversations.filter { conversation in
            // Explicit server membership wins, including the outside-of-project sentinel.
            // Legacy IDs/resources are only a fallback for older summaries without metadata.
            if !conversation.projectID.isEmpty { return conversation.projectID == projectID }
            if ids.contains(conversation.id) { return true }
            return !paths.isDisjoint(with: conversation.workspaceURIs.compactMap(workspaceKey))
        }
    }

    static func workspaceKey(_ value: String) -> String? {
        var path = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        guard !path.isEmpty else { return nil }
        if path.lowercased().hasPrefix("file://") {
            path = String(path.dropFirst(7))
            if path.lowercased().hasPrefix("localhost/") { path = String(path.dropFirst(9)) }
            else if !path.hasPrefix("/") { path = "//" + path }
            guard let decoded = path.removingPercentEncoding else { return nil }
            path = decoded.replacingOccurrences(of: "\\", with: "/")
        } else if path.contains("://") { return nil }
        if path.range(of: "^/[A-Za-z]:/", options: .regularExpression) != nil { path.removeFirst() }
        let windows = path.hasPrefix("//") || path.range(of: "^[A-Za-z]:/", options: .regularExpression) != nil
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return windows ? path.lowercased() : path
    }
}
