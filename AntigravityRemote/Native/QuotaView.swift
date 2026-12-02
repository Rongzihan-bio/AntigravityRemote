import SwiftUI

struct QuotaView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var auth: AuthSessionManager
    @ObservedObject private var quota: QuotaStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    private struct LoadKey: Hashable { let context: QuotaContext?; let active: Bool; let epoch: Int }
    private var context: QuotaContext? {
        guard auth.state == .available || auth.state == .verified,
              let account = auth.accountKey, let instance = store.instanceID else { return nil }
        return QuotaContext(account: account, instance: instance)
    }
    init(store: SessionStore) {
        self.store = store; self.auth = store.auth; self.quota = store.quota
    }
    var body: some View {
        NavigationStack {
            List {
                if context == nil {
                    Section {
                        Label(auth.state == .expired || auth.state == .needsLogin ? "请返回设置登录并连接电脑，再查看额度。" : "请先在首页选择一台电脑。", systemImage: "desktopcomputer")
                            .font(.callout).foregroundStyle(AGTheme.secondary).padding(.vertical, 16)
                    }.listRowBackground(AGTheme.surface)
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(store.instanceName, systemImage: "desktopcomputer").font(AGTheme.mono(.subheadline))
                            if let updated = quota.updatedAt, quota.context == context {
                                Text("更新于 \(updated.formatted(date: .abbreviated, time: .shortened))")
                                    .font(AGTheme.mono(.caption)).foregroundStyle(AGTheme.secondary)
                            }
                            Text("按模型组查看剩余额度与重置时间。")
                                .font(.caption).foregroundStyle(AGTheme.secondary)
                        }.padding(.vertical, 8)
                    }.listRowBackground(AGTheme.surface)
                    if quota.context == context {
                        QuotaContent(summary: quota.summary, loading: quota.loading, error: quota.error) { refresh() }
                    } else {
                        QuotaContent(summary: nil, loading: true, error: nil) { refresh() }
                    }
                }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .refreshable { if let context { await quota.refresh(context: context, force: true) } }
            .navigationTitle("剩余额度").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.frame(minHeight: 44) }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: refresh) {
                        if quota.loading { ProgressView().frame(width: 44, height: 44) }
                        else { AGIcon(name: "arrow.clockwise") }
                    }.disabled(context == nil || quota.loading).accessibilityLabel(quota.loading ? "正在读取额度" : "刷新额度")
                }
            }.agScreen()
        }.tint(AGTheme.action)
        .task(id: LoadKey(context: context, active: scene == .active, epoch: auth.sessionEpoch)) {
            guard scene == .active, let context else { return }
            await quota.observe(context: context)
        }
    }
    private func refresh() {
        guard let context else { return }
        Task { await quota.refresh(context: context, force: true) }
    }
}

/// Separate content keeps empty, cached/error and large-type states independently renderable.
struct QuotaContent: View {
    let summary: Agremote_Validation_QuotaSummary?
    let loading: Bool
    let error: String?
    var retry: () -> Void
    var body: some View {
        if loading {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(summary == nil ? "正在读取剩余额度…" : "正在更新额度…").font(.callout)
                }.padding(.vertical, 12).accessibilityElement(children: .combine)
            }.listRowBackground(Color.clear)
        }
        if let error {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(AGTheme.warning).font(.callout)
                    if summary != nil {
                        Text("下方保留上次查询结果，当前额度尚未确认。").font(.caption).foregroundStyle(AGTheme.secondary)
                    }
                    Button("重新读取", action: retry).buttonStyle(AGButtonStyle()).disabled(loading)
                }.padding(.vertical, 6)
            }.listRowBackground(AGTheme.surface)
        }
        if let summary {
            let groups = QuotaPresentation.groups(summary)
            if !summary.description_p.isEmpty {
                Section { Text(summary.description_p).font(.callout).foregroundStyle(AGTheme.secondary) }.listRowBackground(Color.clear)
            }
            if groups.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("暂未提供额度信息", systemImage: "gauge").font(.headline)
                        Text("电脑已响应，但没有返回可显示的额度。可稍后刷新或在电脑端查看。").font(.callout).foregroundStyle(AGTheme.secondary)
                        Button("刷新额度", action: retry).buttonStyle(AGButtonStyle()).disabled(loading)
                    }.padding(.vertical, 12)
                }.listRowBackground(AGTheme.surface)
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                Section {
                    if group.buckets.isEmpty {
                        Text("此模型组暂未提供额度明细").font(.callout).foregroundStyle(AGTheme.secondary)
                    }
                    ForEach(Array(group.buckets.enumerated()), id: \.offset) { index, bucket in
                        QuotaBucketRow(bucket: bucket, fallbackTitle: "额度 \(index + 1)")
                    }
                } header: {
                    Text(group.displayName.isEmpty ? "模型组 \(index + 1)" : group.displayName)
                        .font(AGTheme.mono(.subheadline).weight(.semibold)).textCase(nil).foregroundStyle(AGTheme.text)
                } footer: {
                    if !group.description_p.isEmpty { Text(group.description_p).font(.caption) }
                }.listRowBackground(AGTheme.surface)
            }
            Section {
                Text("额度由所选电脑返回；同组模型可能共用额度，各重置窗口分别计算。未返回的数值不会估算，实际可用量以服务端最新结果为准。")
                    .font(.caption).foregroundStyle(AGTheme.secondary)
            }.listRowBackground(Color.clear)
        }
    }
}

struct QuotaBucketRow: View {
    let bucket: Agremote_Validation_QuotaBucket
    var fallbackTitle = "额度"
    private var remaining: QuotaRemaining { QuotaRemaining(bucket) }
    private var title: String { bucket.displayName.isEmpty ? (bucket.window.isEmpty ? fallbackTitle : bucket.window) : bucket.displayName }
    private var tint: Color {
        switch remaining {
        case .fraction(let value) where value <= 0.1: return AGTheme.danger
        case .fraction(let value) where value <= 0.25: return AGTheme.warning
        case .amount(0): return AGTheme.danger
        case .unavailable, .unknown: return AGTheme.secondary
        default: return AGTheme.success
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { bucketTitle; Spacer(minLength: 16); amount.fixedSize() }
                VStack(alignment: .leading, spacing: 8) { bucketTitle; amount.fixedSize(horizontal: false, vertical: true) }
            }
            if case .fraction(let value) = remaining {
                ProgressView(value: value).tint(tint)
                    .accessibilityLabel(title + "剩余额度").accessibilityValue(remaining.text)
            }
            if !bucket.window.isEmpty, bucket.window != title {
                Text(bucket.window).font(AGTheme.mono(.caption)).foregroundStyle(AGTheme.secondary)
            }
            if !bucket.description_p.isEmpty {
                Text(bucket.description_p).font(.callout).foregroundStyle(AGTheme.secondary)
            }
            if let reset = QuotaPresentation.resetDate(bucket) {
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("重置时间 · \(reset.formatted(date: .abbreviated, time: .shortened))")
                        if reset <= timeline.date { Text("已到重置时间，请刷新确认额度").foregroundStyle(AGTheme.warning) }
                    }.font(AGTheme.mono(.caption)).foregroundStyle(AGTheme.secondary)
                }
            }
        }.padding(.vertical, 10)
    }
    private var bucketTitle: some View { Text(title).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true) }
    private var amount: some View {
        Text(remaining.text).font(AGTheme.mono(.title3).weight(.semibold)).foregroundStyle(tint)
            .accessibilityLabel("剩余额度，" + remaining.text)
    }
}
