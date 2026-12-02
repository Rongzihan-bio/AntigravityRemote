import Foundation

/// Composer-only projection of the server's quota groups. It never invents a balance
/// or chooses a group/window by array position. GPT uses Claude's family as requested.
struct ComposerQuotaPresentation: Equatable {
    enum Family: String, Equatable {
        case gemini, claude
        var title: String { self == .gemini ? "Gemini" : "Claude" }
    }
    struct Slot: Equatable {
        enum Status: Equatable { case available, missing, ambiguous, disabled, resetDue }
        var remaining: QuotaRemaining = .unknown
        var status: Status = .missing
        var resetAt: Date?
        var text: String {
            switch status {
            case .available:
                if case .amount(let amount) = remaining { return amount.formatted() }
                return remaining.text
            case .missing, .ambiguous: return "—"
            case .disabled: return "不可用"
            case .resetDue: return "待刷新"
            }
        }
        var accessibilityText: String {
            switch status {
            case .available: return "剩余 " + text
            case .missing: return "暂未提供"
            case .ambiguous: return "无法确定对应额度，请查看详情"
            case .disabled: return "不可用"
            case .resetDue: return "已到重置时间，请刷新确认"
            }
        }
        init() {}
        init(status: Status) { self.status = status }
        init(bucket: Agremote_Validation_QuotaBucket, now: Date) {
            remaining = QuotaRemaining(bucket)
            resetAt = QuotaPresentation.resetDate(bucket)
            switch remaining {
            case .unavailable: status = .disabled
            case .unknown: status = .missing
            default: status = resetAt.map { $0 <= now } == true ? .resetDue : .available
            }
        }
    }
    let family: Family?
    let modelName: String
    let fiveHour: Slot
    let week: Slot
    var requiresRefresh: Bool { fiveHour.status == .resetDue || week.status == .resetDue }

    init(selectedModelID: String, availableModels: Agremote_Validation_AvailableModels,
         summary: Agremote_Validation_QuotaSummary?, now: Date = Date()) {
        let id = selectedModelID.isEmpty ? availableModels.defaultAgentModelID : selectedModelID
        let label = availableModels.models[id]?.displayName ?? ""
        modelName = label.isEmpty ? (id.isEmpty ? "电脑默认模型" : id) : label
        let selectedFamily = Self.selectedFamily(in: [id, label])
        family = selectedFamily
        guard let selectedFamily, let summary else {
            fiveHour = Slot(); week = Slot(); return
        }
        let candidates: [(name: String, buckets: [Agremote_Validation_QuotaBucket])]
        if summary.groups.isEmpty {
            // The summary may use only top-level buckets. Require a family marker on each.
            let buckets = summary.buckets.filter { Self.sourceFamily(in: [$0.displayName, $0.bucketID]).matches(selectedFamily) }
            candidates = buckets.isEmpty ? [] : [(name: "", buckets: buckets)]
        } else {
            candidates = summary.groups.compactMap { group in
                let groupFamily = Self.sourceFamily(in: [group.displayName])
                if groupFamily == .gpt || groupFamily.isKnown && !groupFamily.matches(selectedFamily) { return nil }
                let buckets = group.buckets.filter { bucket in
                    let bucketFamily = Self.sourceFamily(in: [bucket.displayName, bucket.bucketID])
                    // An independent GPT bucket is not proof of the shared Claude allowance.
                    // Only an explicitly shared Claude/GPT marker or an unmarked bucket under
                    // the Claude group may supply the Claude value.
                    switch bucketFamily {
                    case .unspecified: return groupFamily.matches(selectedFamily)
                    default: return bucketFamily.matches(selectedFamily)
                    }
                }
                guard groupFamily.matches(selectedFamily) || !buckets.isEmpty else { return nil }
                return (group.displayName, buckets)
            }
        }
        let buckets: [Agremote_Validation_QuotaBucket]
        if candidates.count > 1 {
            // Multiple Gemini model groups can have independent quotas. An exact server model
            // label can disambiguate; a generic Gemini selection cannot safely merge them.
            let specific = candidates.filter { !Self.normalizedName(label).isEmpty && Self.normalizedName($0.name) == Self.normalizedName(label) }
            guard specific.count == 1 else {
                fiveHour = Slot(status: .ambiguous); week = Slot(status: .ambiguous); return
            }
            buckets = specific[0].buckets
        } else { buckets = candidates.first?.buckets ?? [] }
        fiveHour = Self.slot(buckets, seconds: 5 * 60 * 60, now: now)
        week = Self.slot(buckets, seconds: 7 * 24 * 60 * 60, now: now)
    }

    private static func slot(_ buckets: [Agremote_Validation_QuotaBucket], seconds: Int, now: Date) -> Slot {
        let matches = buckets.filter { windowSeconds($0.window) == seconds }
        guard matches.count <= 1 else { return Slot(status: .ambiguous) }
        return matches.first.map { Slot(bucket: $0, now: now) } ?? Slot()
    }

    // Official main.js 2.35.1 `cra`: weekly/daily or /^\d+[smhd]$/.
    // Do not infer a 5h/week window from time-until-reset, display order or prose.
    static func windowSeconds(_ window: String) -> Int? {
        let value = window.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "weekly" { return 7 * 24 * 60 * 60 }
        if value == "daily" { return 24 * 60 * 60 }
        guard let unit = value.last, let count = Int(value.dropLast()), count > 0,
              value.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let factor: Int
        switch unit { case "s": factor = 1; case "m": factor = 60; case "h": factor = 3600; case "d": factor = 86400; default: return nil }
        let result = count.multipliedReportingOverflow(by: factor)
        return result.overflow ? nil : result.partialValue
    }

    private static func selectedFamily(in values: [String]) -> Family? {
        let value = values.joined(separator: " ").lowercased()
        let gemini = value.contains("gemini"), claude = value.contains("claude") || value.contains("gpt")
        guard gemini != claude else { return nil }
        return gemini ? .gemini : .claude
    }
    private enum SourceFamily {
        case gemini, claude, gpt, ambiguous, unspecified
        var isKnown: Bool { self == .gemini || self == .claude }
        func matches(_ family: Family) -> Bool {
            self == .gemini && family == .gemini || self == .claude && family == .claude
        }
    }
    private static func sourceFamily(in values: [String]) -> SourceFamily {
        let value = values.joined(separator: " ").lowercased()
        let gemini = value.contains("gemini"), claude = value.contains("claude"), gpt = value.contains("gpt")
        if gemini && (claude || gpt) { return .ambiguous }
        if gemini { return .gemini }
        if claude { return .claude } // Includes explicitly shared "Claude / GPT" buckets/groups.
        if gpt { return .gpt }
        return .unspecified
    }
    private static func normalizedName(_ value: String) -> String {
        value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
