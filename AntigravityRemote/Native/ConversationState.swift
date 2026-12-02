import Foundation
import CryptoKit
import SwiftProtobuf

typealias AgentStep = Agremote_Validation_Step
typealias AgentUpdate = Agremote_Validation_StateUpdate
typealias RemoteProject = Agremote_Validation_Project
typealias RemoteModel = Agremote_Validation_ModelDetails

extension Agremote_Validation_UserInput {
    var displayText: String {
        // Official 2.35.1 fy/hQa render items, falling back to user_response.
        // query is an older compatibility field, not an additional message.
        let text = items.map(\.text).joined()
        if !text.isEmpty { return text }
        return !userResponse.isEmpty ? userResponse : query
    }
}

struct ConversationScope: Codable, Hashable {
    let account: String
    let instance: String
    let conversation: String
    var storageKey: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return SHA256.hash(data: (try? encoder.encode(self)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
}

struct ConversationState {
    var trajectoryID = ""
    var status: Int32 = 0
    var steps: [UInt32: AgentStep] = [:]
    var total: UInt32 = 0
    var artifacts: [UInt32: Agremote_Validation_Artifact] = [:]
    var diffs: [UInt32: Agremote_Validation_FileDiff] = [:]
    var orderedSteps: [(UInt32, AgentStep)] { steps.sorted { $0.key < $1.key } }
    var isRunning: Bool { [2, 3, 4].contains(status) }
    var waitingCount: Int { steps.values.filter { $0.status == 9 && $0.hasRequestedInteraction }.count }
    var nextMissing: UInt32? { (0..<min(total, 100_000)).first { steps[$0] == nil } }

    /// Walk backwards from the newest gap; never jump straight to the oldest message.
    var previousPageRange: Range<UInt32>? {
        guard let end = (0..<min(total, 100_000)).reversed().first(where: { steps[$0] == nil }) else { return nil }
        let upper = end + 1
        return (upper > 50 ? upper - 50 : 0)..<upper
    }
    mutating func insertSlice(_ update: AgentUpdate, range: Range<UInt32>) throws {
        guard update.trajectoryID.isEmpty || update.trajectoryID == trajectoryID,
              update.hasMainTrajectoryUpdate, update.mainTrajectoryUpdate.hasStepsUpdate else { throw RemoteError.malformed }
        let page = update.mainTrajectoryUpdate.stepsUpdate
        guard page.indices.count == page.steps.count, page.indices.allSatisfy({ range.contains($0) }) else { throw RemoteError.malformed }
        // Historical slices must not roll back a newer live status, total length, or updated step.
        for (index, step) in zip(page.indices, page.steps) where index < total && steps[index] == nil { steps[index] = step.displayProjection() }
    }

    mutating func snapshot(_ snapshot: Agremote_Validation_HistoryResponse) {
        if trajectoryID != snapshot.trajectory.trajectoryID { artifacts = [:]; diffs = [:] }
        trajectoryID = snapshot.trajectory.trajectoryID
        status = snapshot.status
        total = max(snapshot.numTotalSteps, UInt32(snapshot.trajectory.steps.count))
        steps = Dictionary(uniqueKeysWithValues: snapshot.trajectory.steps.enumerated().map { (UInt32($0.offset), $0.element.displayProjection()) })
    }
    mutating func merge(_ update: AgentUpdate) throws {
        var next = self
        try next.apply(update)
        self = next
    }
    private mutating func apply(_ update: AgentUpdate) throws {
        if !update.trajectoryID.isEmpty && update.trajectoryID != trajectoryID {
            trajectoryID = update.trajectoryID; steps = [:]; artifacts = [:]; diffs = [:]; total = 0
        }
        if update.status != 0 { status = update.status }
        if update.hasMainTrajectoryUpdate {
            let trajectory = update.mainTrajectoryUpdate
            if trajectory.status != 0 { status = trajectory.status }
            if trajectory.hasStepsUpdate {
                let change = trajectory.stepsUpdate
                try Self.mergeIndexed(&steps, indices: change.indices, values: change.steps.map { $0.displayProjection() }, total: change.totalLength)
                total = change.totalLength
            }
            for waiting in trajectory.waitingSteps where waiting.stepIndex < total { steps[waiting.stepIndex] = waiting.step.displayProjection() }
        }
        if update.hasArtifactSnapshotsUpdate {
            let change = update.artifactSnapshotsUpdate
            try Self.mergeIndexed(&artifacts, indices: change.indices, values: change.artifactSnapshots, total: change.totalLength)
        }
        if update.hasTrajectoryFileDiffsUpdate {
            let change = update.trajectoryFileDiffsUpdate
            try Self.mergeIndexed(&diffs, indices: change.indices, values: change.trajectoryFileDiffs, total: change.totalLength)
        }
    }
    private static func mergeIndexed<T>(_ target: inout [UInt32: T], indices: [UInt32], values: [T], total: UInt32) throws {
        guard total <= 100_000, indices.count == values.count, indices.allSatisfy({ $0 < total }) else { throw RemoteError.malformed }
        target = target.filter { $0.key < total }
        for (index, value) in zip(indices, values) { target[index] = value }
    }
    mutating func insertPage(_ page: [AgentStep], offset: UInt32) {
        for (index, value) in page.enumerated() where offset + UInt32(index) < total {
            // A page must not overwrite steps already refreshed by a newer stream event.
            let key = offset + UInt32(index)
            if steps[key] == nil { steps[key] = value.displayProjection() }
        }
    }
    func containsMessage(_ id: String) -> Bool { steps.values.contains { $0.userInput.clientMessageID == id } }
}

extension AgentStep {
    func displayProjection(depth: Int = 0) -> AgentStep {
        guard depth < 4 else { return self }
        var nested: AgentStep?
        if hasGenericStep { nested = genericStep.displayProjection(depth: depth + 1) }
        else if generic.result.payload.typeURL.hasSuffix("/gemini_coder.Step") {
            nested = (try? AgentStep(serializedBytes: generic.result.payload.value))?.displayProjection(depth: depth + 1)
        }
        guard let nested else { return self }
        var result = self // Keep the original wrapper/unknown fields for approval fingerprinting.
        if !result.hasUserInput && nested.hasUserInput { result.userInput = nested.userInput }
        if !result.hasPlannerResponse && nested.hasPlannerResponse { result.plannerResponse = nested.plannerResponse }
        if !result.hasRunCommand && nested.hasRunCommand { result.runCommand = nested.runCommand }
        if !result.hasNotifyUser && nested.hasNotifyUser { result.notifyUser = nested.notifyUser }
        if !result.hasAskQuestion && nested.hasAskQuestion { result.askQuestion = nested.askQuestion }
        if !result.hasRequestedInteraction && nested.hasRequestedInteraction { result.requestedInteraction = nested.requestedInteraction }
        if !result.hasMetadata && nested.hasMetadata { result.metadata = nested.metadata }
        if !result.hasError && nested.hasError { result.error = nested.error }
        if result.status == 0 { result.status = nested.status }
        return result
    }
}

struct ApprovalTicket: Identifiable, Equatable {
    struct Target: Equatable {
        let conversation: String
        let trajectory: String
        let index: UInt32
    }
    let scope: ConversationScope
    let trajectory: String
    let index: UInt32
    let fingerprint: String
    let target: Target?
    var id: String { scope.storageKey + "/" + trajectory + "/\(index)/" + fingerprint }
    init(scope: ConversationScope, trajectory: String, index: UInt32, step: AgentStep) {
        self.scope = scope; self.trajectory = trajectory; self.index = index
        if step.metadata.hasSourceTrajectoryStepInfo {
            let source = step.metadata.sourceTrajectoryStepInfo
            // Displayed indices may belong to a flattened trajectory. Use the server's source
            // identity for the actual interaction, never substitute a different visible row.
            target = source.cascadeID.isEmpty || source.trajectoryID.isEmpty ? nil
                : Target(conversation: source.cascadeID, trajectory: source.trajectoryID, index: source.stepIndex)
        } else {
            // Older servers omit source metadata; keep the original, fully verified identity.
            target = Target(conversation: scope.conversation, trajectory: trajectory, index: index)
        }
        // Bind all displayed command/request content and execution metadata, not just the row number.
        fingerprint = SHA256.hash(data: (try? step.serializedData()) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
    func matches(scope: ConversationScope, state: ConversationState) -> Bool {
        guard scope == self.scope, state.trajectoryID == trajectory, let step = state.steps[index],
              step.status == 9, step.hasRequestedInteraction else { return false }
        return self == ApprovalTicket(scope: scope, trajectory: trajectory, index: index, step: step)
    }
}

struct DraftImage: Codable, Identifiable, Equatable {
    var id = UUID()
    let data: Data
    let name: String
}
struct ConversationDraft: Codable, Equatable {
    var text = ""
    var images: [DraftImage] = []
    var modelID = ""
    var pendingMessageID: String?
}

/// Protected local drafts, keyed by account session + computer + conversation. No credentials here.
struct DraftStore {
    let directory: URL
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("NativeDrafts", isDirectory: true)
    }
    func read(_ scope: ConversationScope) -> ConversationDraft {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(scope.storageKey + ".json")),
              let value = try? JSONDecoder().decode(ConversationDraft.self, from: data) else { return ConversationDraft() }
        return value
    }
    func write(_ draft: ConversationDraft, scope: ConversationScope) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(draft).write(to: directory.appendingPathComponent(scope.storageKey + ".json"), options: [.atomic, .completeFileProtectionUnlessOpen])
    }
    func clear() throws { if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) } }
}
