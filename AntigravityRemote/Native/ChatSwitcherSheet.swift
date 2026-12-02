import SwiftUI

struct ChatSwitcherSheet: View {
    @ObservedObject var store: SessionStore
    var select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("主会话") {
                    ForEach(store.chatOptions.filter(\.isMain)) { row($0) }
                }.listRowBackground(AGTheme.surface)
                Section {
                    let children = store.chatOptions.filter { !$0.isMain }
                    ForEach(children) { row($0) }
                    if children.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("暂时没有侧边聊天", systemImage: "bubble.left.and.bubble.right").font(.headline)
                            Text("在 PC 中已有的侧边聊天会显示在这里，目录更新后可直接切换。").font(.callout).foregroundStyle(AGTheme.secondary)
                            Button("同步聊天目录") { store.refresh(force: true) }.buttonStyle(AGButtonStyle()).disabled(store.loading)
                        }.padding(.vertical, 12)
                    }
                } header: { Text("PC 侧边聊天") }
                footer: { Text("切换会保留各自的未发送草稿，不会创建新会话。") }
                    .listRowBackground(AGTheme.surface)
                if !store.canSwitchChat {
                    Section { Label("请先等待当前操作或停止状态确认，再切换聊天。", systemImage: "clock").font(.callout).foregroundStyle(AGTheme.warning) }
                        .listRowBackground(Color.clear)
                }
            }.listStyle(.insetGrouped).scrollContentBackground(.hidden)
                .refreshable { store.refresh(force: true) }
                .navigationTitle("切换聊天").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { store.refresh(force: true) } label: {
                            if store.loading { ProgressView().frame(width: 44, height: 44) }
                            else { AGIcon(name: "arrow.clockwise") }
                        }.disabled(store.loading).accessibilityLabel("同步聊天目录")
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.frame(minHeight: 44) }
                }
                .agScreen()
        }.tint(AGTheme.action)
    }
    private func row(_ option: SideChatOption) -> some View {
        Button { select(option.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: option.isMain ? "bubble.left" : "bubble.left.and.bubble.right")
                    .frame(width: 22).padding(.top, 3).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(option.title).font(.body.weight(.medium)).foregroundStyle(AGTheme.text).fixedSize(horizontal: false, vertical: true)
                    if let summary = option.summary {
                        Text(summary.waiting ? "需要处理" : [2, 3, 4].contains(summary.status) ? "进行中" : summary.status == 1 ? "已完成" : "状态同步中")
                            .font(.caption).foregroundStyle(summary.waiting ? AGTheme.warning : AGTheme.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if store.scope?.conversation == option.id { Image(systemName: "checkmark").foregroundStyle(AGTheme.accent).accessibilityHidden(true) }
            }.padding(.vertical, 8).frame(minHeight: 44)
        }.disabled(!store.canSwitchChat && store.scope?.conversation != option.id)
            .accessibilityLabel((option.isMain ? "主会话，" : "侧边聊天，") + option.title)
            .accessibilityAddTraits(store.scope?.conversation == option.id ? .isSelected : [])
    }
}
