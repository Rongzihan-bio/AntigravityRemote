import SwiftUI

/// One small, independently observed view: quota polling never invalidates the message stream.
struct ComposerQuotaView: View {
    @ObservedObject var quota: QuotaStore
    @ObservedObject var auth: AuthSessionManager
    let instanceID: String?
    let selectedModelID: String
    let models: Agremote_Validation_AvailableModels
    var openDetails: () -> Void
    @Environment(\.scenePhase) private var scene
    private struct LoadKey: Hashable { let context: QuotaContext?; let active: Bool; let epoch: Int }
    private var context: QuotaContext? {
        guard auth.state == .available || auth.state == .verified,
              let account = auth.accountKey, let instanceID else { return nil }
        return QuotaContext(account: account, instance: instanceID)
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let scoped = context != nil && quota.context == context
            let stale = scoped && (quota.error != nil || quota.updatedAt.map { timeline.date.timeIntervalSince($0) >= 120 } == true)
            let presentation = ComposerQuotaPresentation(selectedModelID: selectedModelID, availableModels: models,
                summary: scoped && !stale ? quota.summary : nil, now: timeline.date)
            ComposerQuotaButton(presentation: presentation, loading: scoped && quota.loading,
                                stale: stale, action: openDetails)
        }
        .task(id: LoadKey(context: context, active: scene == .active, epoch: auth.sessionEpoch)) {
            guard scene == .active, let context else { return }
            await quota.observe(context: context)
        }
    }
}

struct ComposerQuotaButton: View {
    let presentation: ComposerQuotaPresentation
    var loading = false
    var stale = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if loading { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                else if stale { Image(systemName: "exclamationmark.circle").foregroundStyle(AGTheme.warning).accessibilityHidden(true) }
                slot("5h", presentation.fiveHour)
                slot("week", presentation.week)
            }.padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(AGQuietButtonStyle())
            .accessibilityLabel((presentation.family?.title ?? "当前模型") + "剩余额度")
            .accessibilityValue(stale ? "额度未更新，点按查看详情" : "5 小时，" + presentation.fiveHour.accessibilityText + "；每周，" + presentation.week.accessibilityText)
            .accessibilityHint("查看额度明细和刷新")
    }
    private func slot(_ title: String, _ value: ComposerQuotaPresentation.Slot) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title).font(AGTheme.mono(.caption2)).foregroundStyle(AGTheme.secondary).lineLimit(1).fixedSize()
            Text(stale ? "—" : value.text).font(AGTheme.mono(.caption).weight(.semibold))
                .foregroundStyle(color(value)).lineLimit(1)
        }
    }
    private func color(_ value: ComposerQuotaPresentation.Slot) -> Color {
        guard !stale, value.status == .available else { return AGTheme.secondary }
        switch value.remaining {
        case .fraction(let left) where left <= 0.1: return AGTheme.danger
        case .amount(0): return AGTheme.danger
        case .fraction(let left) where left <= 0.25: return AGTheme.warning
        default: return AGTheme.text
        }
    }
}
