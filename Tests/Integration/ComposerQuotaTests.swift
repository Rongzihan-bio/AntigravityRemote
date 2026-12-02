import XCTest
@testable import AntigravityRemote

final class ComposerQuotaTests: XCTestCase {
    private func bucket(_ window: String, _ fraction: Float, name: String = "", id: String = "") -> Agremote_Validation_QuotaBucket {
        .with { $0.window = window; $0.remainingFraction = fraction; $0.displayName = name; $0.bucketID = id }
    }
    private func group(_ name: String, _ buckets: [Agremote_Validation_QuotaBucket]) -> Agremote_Validation_QuotaGroup {
        .with { $0.displayName = name; $0.buckets = buckets }
    }
    private func models(defaultID: String = "gemini", labels: [String: String] = ["gemini": "Gemini Pro", "gpt": "GPT", "claude": "Claude Sonnet"]) -> Agremote_Validation_AvailableModels {
        .with { result in result.defaultAgentModelID = defaultID; result.models = labels.mapValues { label in .with { $0.displayName = label } } }
    }
    private var summary: Agremote_Validation_QuotaSummary {
        .with { $0.groups = [group("Gemini", [bucket("weekly", 0.8), bucket("5h", 0.9)]),
                            group("Claude", [bucket("5h", 0.2), bucket("weekly", 0.4)])] }
    }
    func testSelectedFamilyMapsGeminiAndGPTClaudeIndependentlyOfWindowOrder() {
        let gemini = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: summary)
        XCTAssertEqual(gemini.family, .gemini); XCTAssertEqual(gemini.fiveHour.text, "90%"); XCTAssertEqual(gemini.week.text, "80%")
        for id in ["gpt", "claude"] {
            let value = ComposerQuotaPresentation(selectedModelID: id, availableModels: models(), summary: summary)
            XCTAssertEqual(value.family, .claude); XCTAssertEqual(value.fiveHour.text, "20%"); XCTAssertEqual(value.week.text, "40%")
        }
    }
    func testGPTSelectionUsesClaudeEvenWhenSeparateGPTGroupExists() {
        let distinct: Agremote_Validation_QuotaSummary = .with {
            $0.groups = [group("GPT", [bucket("5h", 0.9), bucket("weekly", 0.8)]),
                         group("Claude", [bucket("5h", 0.2), bucket("weekly", 0.3)])]
        }
        for id in ["gpt", "claude"] {
            let value = ComposerQuotaPresentation(selectedModelID: id, availableModels: models(), summary: distinct)
            XCTAssertEqual(value.family, .claude); XCTAssertEqual(value.fiveHour.text, "20%"); XCTAssertEqual(value.week.text, "30%")
        }
        let gptOnly: Agremote_Validation_QuotaSummary = .with { $0.groups = [distinct.groups[0]] }
        XCTAssertEqual(ComposerQuotaPresentation(selectedModelID: "gpt", availableModels: models(), summary: gptOnly).fiveHour.status, .missing)
    }
    func testExplicitSharedClaudeGPTMarkersAreAcceptedButIndependentGPTBucketIsNot() {
        let shared: Agremote_Validation_QuotaSummary = .with {
            $0.groups = [group("Claude / GPT", [bucket("5h", 0.2, id: "claude_gpt_5h"), bucket("weekly", 0.3)])]
        }
        let value = ComposerQuotaPresentation(selectedModelID: "gpt", availableModels: models(), summary: shared)
        XCTAssertEqual(value.fiveHour.text, "20%"); XCTAssertEqual(value.week.text, "30%")
        let mislabeled: Agremote_Validation_QuotaSummary = .with {
            $0.groups = [group("Claude", [bucket("5h", 0.9, id: "gpt_5h"), bucket("weekly", 0.8, name: "GPT weekly")])]
        }
        let missing = ComposerQuotaPresentation(selectedModelID: "gpt", availableModels: models(), summary: mislabeled)
        XCTAssertEqual(missing.fiveHour.status, .missing); XCTAssertEqual(missing.week.status, .missing)
    }
    func testDefaultUsesServerDefaultIDAndOpaqueIDUsesDisplayName() {
        let value = ComposerQuotaPresentation(selectedModelID: "", availableModels: models(defaultID: "opaque", labels: ["opaque": "Gemini 3 Pro"]), summary: summary)
        XCTAssertEqual(value.family, .gemini); XCTAssertEqual(value.fiveHour.text, "90%")
        let unspecified = ComposerQuotaPresentation(selectedModelID: "", availableModels: models(defaultID: "", labels: [:]), summary: summary)
        XCTAssertNil(unspecified.family); XCTAssertEqual(unspecified.fiveHour.status, .missing)
        let contradictory = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(labels: ["gemini": "Claude"]), summary: summary)
        XCTAssertNil(contradictory.family)
    }
    func testUnknownModelDoesNotFallbackToFirstGroup() {
        let value = ComposerQuotaPresentation(selectedModelID: "unrecognized", availableModels: models(), summary: summary)
        XCTAssertNil(value.family); XCTAssertEqual(value.fiveHour.text, "—"); XCTAssertEqual(value.week.status, .missing)
    }
    func testOnlyVerifiedExplicitWindowIdentifiersMapToRequestedDurations() {
        for window in ["5h", " 5H ", "300m", "18000s"] { XCTAssertEqual(ComposerQuotaPresentation.windowSeconds(window), 18000) }
        for window in ["weekly", "7d", "168h", "604800s"] { XCTAssertEqual(ComposerQuotaPresentation.windowSeconds(window), 604800) }
        for window in ["5 hours", "rolling", "", "week-ish", "99999999999999999999999999999h", "-5h", "5.0h"] {
            XCTAssertNil(ComposerQuotaPresentation.windowSeconds(window))
        }
        let value = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: .with { $0.groups = [group("Gemini", [bucket("daily", 1), bucket("rolling", 1, name: "5h")])] })
        XCTAssertEqual(value.fiveHour.status, .missing); XCTAssertEqual(value.week.status, .missing)
    }
    func testMultipleGroupsNeverMergeAndExactModelLabelCanDisambiguate() {
        let many: Agremote_Validation_QuotaSummary = .with { $0.groups = [group("Gemini Pro", [bucket("5h", 0.2)]), group("Gemini Flash", [bucket("weekly", 0.8)])] }
        let ambiguous = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(labels: ["gemini": "Gemini"]), summary: many)
        XCTAssertEqual(ambiguous.fiveHour.status, .ambiguous); XCTAssertEqual(ambiguous.week.status, .ambiguous)
        let specific = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: many)
        XCTAssertEqual(specific.fiveHour.text, "20%"); XCTAssertEqual(specific.week.status, .missing)
    }
    func testDuplicateWindowsAreAmbiguousRatherThanSummedOrMinimumTaken() {
        let value = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: .with { $0.groups = [group("Gemini", [bucket("5h", 0.2), bucket("300m", 0.7)])] })
        XCTAssertEqual(value.fiveHour.status, .ambiguous); XCTAssertEqual(value.fiveHour.text, "—")
    }
    func testTopLevelAndGenericGroupBucketsRequireFamilyMarkers() {
        let top: Agremote_Validation_QuotaSummary = .with { $0.buckets = [bucket("5h", 0.6, id: "gemini_5h"), bucket("weekly", 0.7, name: "Gemini weekly"), bucket("5h", 0.1, id: "claude_5h")] }
        let value = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: top)
        XCTAssertEqual(value.fiveHour.text, "60%"); XCTAssertEqual(value.week.text, "70%")
        let grouped: Agremote_Validation_QuotaSummary = .with { $0.groups = [group("Model quotas", top.buckets)] }
        XCTAssertEqual(ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: grouped), value)
        let missing: Agremote_Validation_QuotaSummary = .with { $0.buckets = [bucket("5h", 1), bucket("weekly", 1)] }
        XCTAssertEqual(ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: missing).fiveHour.status, .missing)
    }
    func testZeroMissingDisabledInvalidAndQuantityStayDistinct() {
        var b = bucket("5h", 0)
        XCTAssertEqual(ComposerQuotaPresentation.Slot(bucket: b, now: .now).text, "0%")
        b.remaining = nil; XCTAssertEqual(ComposerQuotaPresentation.Slot(bucket: b, now: .now).text, "—")
        b.remainingFraction = .nan; XCTAssertEqual(ComposerQuotaPresentation.Slot(bucket: b, now: .now).status, .missing)
        b.remainingAmount = 24; XCTAssertEqual(ComposerQuotaPresentation.Slot(bucket: b, now: .now).text, "24")
        b.disabled = true; XCTAssertEqual(ComposerQuotaPresentation.Slot(bucket: b, now: .now).status, .disabled)
    }
    func testExpiredResetRequiresRefreshAndNeverFillsBalance() {
        var b = bucket("5h", 0.2); b.resetTime.seconds = 1000
        let now = Date(timeIntervalSince1970: 2000)
        let slot = ComposerQuotaPresentation.Slot(bucket: b, now: now)
        XCTAssertEqual(slot.status, .resetDue); XCTAssertEqual(slot.text, "待刷新")
        XCTAssertEqual(slot.resetAt, Date(timeIntervalSince1970: 1000))
        let value = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: .with { $0.groups = [group("Gemini", [b])] }, now: now)
        XCTAssertTrue(value.requiresRefresh)
    }
    func testContradictoryBucketFamilyCannotOverrideSelectedFamily() {
        let value = ComposerQuotaPresentation(selectedModelID: "gemini", availableModels: models(), summary: .with { $0.groups = [group("Gemini", [bucket("5h", 0.9, id: "claude"), bucket("weekly", 0.5, name: "Gemini / Claude")])] })
        XCTAssertEqual(value.fiveHour.status, .missing); XCTAssertEqual(value.week.status, .missing)
    }
}
