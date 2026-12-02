import Foundation
import SwiftProtobuf

struct ChatScrollPosition: Equatable {
    var anchor: UInt32? = nil
    var nearBottom = true
}

/// Bounded display cache only. No credentials, pending operations, or authority to write.
/// Values are copied by Swift's value semantics and never persisted to disk.
struct ConversationCache {
    struct Entry {
        var state: ConversationState
        var scroll: ChatScrollPosition
        let observedAt: Date
        fileprivate var accessed: UInt64
        fileprivate let cost: Int
    }
    private(set) var entries: [ConversationScope: Entry] = [:]
    private var clock: UInt64 = 0
    let maximumEntries: Int
    let maximumBytes: Int
    let perEntryBytes: Int
    let maximumSteps: Int
    let lifetime: TimeInterval
    init(maximumEntries: Int = 6, maximumBytes: Int = 24 * 1024 * 1024,
         perEntryBytes: Int = 4 * 1024 * 1024, maximumSteps: Int = 400, lifetime: TimeInterval = 600) {
        self.maximumEntries = maximumEntries; self.maximumBytes = maximumBytes
        self.perEntryBytes = perEntryBytes; self.maximumSteps = maximumSteps; self.lifetime = lifetime
    }
    var count: Int { entries.count }
    var byteCount: Int { entries.values.reduce(0) { $0 + $1.cost } }
    mutating func value(for scope: ConversationScope, now: Date = Date()) -> Entry? {
        evictExpired(now: now)
        guard var entry = entries[scope] else { return nil }
        clock &+= 1; entry.accessed = clock; entries[scope] = entry
        return entry
    }
    mutating func insert(_ state: ConversationState, scope: ConversationScope, scroll: ChatScrollPosition,
                         observedAt: Date, now: Date = Date()) {
        evictExpired(now: now); entries.removeValue(forKey: scope)
        guard maximumEntries > 0, maximumBytes > 0, perEntryBytes > 0, maximumSteps > 0,
              !state.trajectoryID.isEmpty, !state.steps.isEmpty,
              (0..<lifetime).contains(now.timeIntervalSince(observedAt)) else { return }
        let budget = min(maximumBytes, perEntryBytes)
        var copy = state, cost = 256
        copy.steps = [:]; copy.artifacts = [:]; copy.diffs = [:]
        // Preserve the reading neighborhood first, then the newest tail. Huge individual
        // media/steps are skipped; their history can be loaded again instead of retaining RAM.
        let keys = state.steps.keys.sorted { a, b in
            if let anchor = scroll.anchor, !scroll.nearBottom {
                let da = abs(Int64(a) - Int64(anchor)), db = abs(Int64(b) - Int64(anchor))
                if (da < 30) != (db < 30) { return da < 30 }
                if da < 30 && db < 30 && da != db { return da < db }
            }
            return a > b
        }
        for key in keys {
            if copy.steps.count >= maximumSteps || budget - cost < 2048 { break }
            guard let step = state.steps[key], let bytes = try? step.serializedData().count else { continue }
            let itemCost = bytes * 2 + 2048
            guard itemCost <= budget - cost else { continue }
            copy.steps[key] = step; cost += itemCost
        }
        guard !copy.steps.isEmpty else { return }
        for (key, artifact) in state.artifacts.sorted(by: { $0.key < $1.key }) {
            if budget - cost < 128 { break }
            guard let bytes = try? artifact.serializedData().count else { continue }
            let itemCost = bytes * 2 + 128
            if itemCost <= budget - cost { copy.artifacts[key] = artifact; cost += itemCost }
        }
        for (key, diff) in state.diffs.sorted(by: { $0.key < $1.key }) {
            if budget - cost < 128 { break }
            guard let bytes = try? diff.serializedData().count else { continue }
            let itemCost = bytes * 2 + 128
            if itemCost <= budget - cost { copy.diffs[key] = diff; cost += itemCost }
        }
        var position = scroll
        if let anchor = position.anchor, copy.steps[anchor] == nil { position = .init() }
        clock &+= 1
        entries[scope] = Entry(state: copy, scroll: position, observedAt: observedAt, accessed: clock, cost: cost)
        while entries.count > maximumEntries || byteCount > maximumBytes {
            guard let oldest = entries.min(by: { $0.value.accessed < $1.value.accessed })?.key else { break }
            entries.removeValue(forKey: oldest)
        }
    }
    mutating func updateScroll(_ position: ChatScrollPosition, for scope: ConversationScope) {
        guard var entry = entries[scope] else { return }
        entry.scroll = position; entries[scope] = entry
    }
    mutating func removeAll() { entries.removeAll(); clock = 0 }
    private mutating func evictExpired(now: Date) {
        entries = entries.filter { (0..<lifetime).contains(now.timeIntervalSince($0.value.observedAt)) }
    }

    /// Keep only earlier loaded pages after a fresh tail for the same concrete trajectory.
    /// Fresh entries always win; truncation and trajectory replacement cannot resurrect rows.
    static func retainingEarlierPages(from cached: ConversationState, in fresh: ConversationState, tailStart: UInt32? = nil) -> ConversationState {
        guard !fresh.trajectoryID.isEmpty, fresh.trajectoryID == cached.trajectoryID,
              let firstFresh = tailStart ?? fresh.steps.keys.min() else { return fresh }
        var merged = fresh
        for (index, step) in cached.steps where index < firstFresh && index < fresh.total && merged.steps[index] == nil {
            merged.steps[index] = step
        }
        return merged
    }
}
