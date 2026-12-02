import SwiftUI

struct ArtifactDocument: Identifiable {
    var id: String { uri }
    let uri: String
    let title: String
    var text: String?
    var original: String?
    var icon: String {
        if original != nil { return "doc.on.doc" }
        switch (title as NSString).pathExtension.lowercased() {
        case "md", "markdown": return "text.alignleft"
        case "png", "jpg", "jpeg", "gif", "webp", "heic": return "photo"
        case "swift", "js", "ts", "py", "json", "html", "css", "sh": return "chevron.left.forwardslash.chevron.right"
        default: return "doc.text"
        }
    }
}

struct ArtifactsView: View {
    @ObservedObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: ArtifactDocument?
    private var documents: [ArtifactDocument] {
        var result: [String: ArtifactDocument] = [:]
        for artifact in store.state.artifacts.values where !artifact.artifactAbsoluteUri.isEmpty {
            result[artifact.artifactAbsoluteUri] = ArtifactDocument(uri: artifact.artifactAbsoluteUri, title: artifact.artifactName.isEmpty ? (artifact.artifactAbsoluteUri as NSString).lastPathComponent : artifact.artifactName, text: artifact.content.isEmpty ? nil : artifact.content)
        }
        for diff in store.state.diffs.values where !diff.uri.isEmpty {
            result[diff.uri] = ArtifactDocument(uri: diff.uri, title: (diff.uri as NSString).lastPathComponent, text: diff.modifiedContent, original: diff.originalContent)
        }
        for step in store.state.steps.values where step.hasNotifyUser {
            for uri in step.notifyUser.reviewAbsoluteUris + (step.notifyUser.diffsUri.isEmpty ? [] : [step.notifyUser.diffsUri]) where result[uri] == nil {
                result[uri] = ArtifactDocument(uri: uri, title: (uri as NSString).lastPathComponent)
            }
        }
        return result.values.sorted { $0.title < $1.title }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if documents.isEmpty { AGEmptyState(icon: "doc.text", title: "暂无产物", detail: "此会话生成的文档、代码与图片会显示在这里。") }
                    ForEach(documents) { item in
                        Button { selected = item } label: {
                            HStack(spacing: 14) {
                                Image(systemName: item.icon).font(.title3).frame(width: 36).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
                                Text(item.title).font(AGTheme.mono(.callout)).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
                            }.padding(16).frame(minHeight: 64).agSurface()
                        }.buttonStyle(AGQuietButtonStyle())
                    }
                }.padding(20).frame(maxWidth: 800).frame(maxWidth: .infinity)
            }.navigationTitle("产物").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.frame(minHeight: 44) } }
                .fullScreenCover(item: $selected) { item in
                    if let scope = store.scope { ArtifactReader(document: item, scope: scope, client: store.client) }
                }.agScreen().presentationDragIndicator(.visible)
        }.tint(AGTheme.action)
    }
}

struct ArtifactReader: View {
    let document: ArtifactDocument
    let scope: ConversationScope
    let client: RemoteClient
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var image: Data?
    @State private var error: String?
    @State private var truncated = false
    @State private var version = 0
    @State private var diff: [LineDiff.Row]?
    @State private var diffReady = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let before = document.original {
                        Picker("差异版本", selection: $version) { Text("差异").tag(0); Text("修改后").tag(1); Text("修改前").tag(2) }.pickerStyle(.segmented)
                        if version == 0 {
                            if let diff {
                                ScrollView(.horizontal) {
                                    LazyVStack(alignment: .leading, spacing: 0) {
                                        ForEach(diff) { row in
                                            Text(row.prefix + " " + row.text).font(AGTheme.mono(.callout)).textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
                                                .padding(.vertical, 2).frame(maxWidth: .infinity, alignment: .leading)
                                                .background(row.kind == .added ? AGTheme.success.opacity(0.12) : row.kind == .removed ? AGTheme.danger.opacity(0.12) : Color.clear)
                                                .accessibilityLabel((row.kind == .added ? "新增 " : row.kind == .removed ? "删除 " : "") + row.text)
                                        }
                                    }.fixedSize(horizontal: true, vertical: false)
                                }.padding(12).agSurface(radius: 14)
                            } else if diffReady { Label("文件较大，请切换到修改前或修改后阅读。", systemImage: "info.circle").font(.callout).padding(14).modifier(PendingOutcomeStyle()) }
                            else { ProgressView("比较差异…") }
                        } else { CodeBlock(code: version == 2 ? before : document.text ?? "", language: document.title, lineNumbers: true) }
                    } else if let bytes = image, let value = UIImage(data: bytes) {
                        ZoomableImage(image: value).frame(minHeight: 400).accessibilityLabel(document.title)
                    } else if let text {
                        if ["md", "markdown"].contains((document.title as NSString).pathExtension.lowercased()) { NativeMarkdown(text: text) }
                        else { CodeBlock(code: text, language: document.title, lineNumbers: true) }
                    } else if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(AGTheme.danger).padding(16).agSurface() }
                    else { ProgressView("读取产物…") }
                    if truncated { Text("服务端只返回了部分文件；完整内容请在电脑端查看。").font(.callout).foregroundStyle(AGTheme.secondary) }
                }.padding(20).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
            }.navigationTitle(document.title).navigationBarTitleDisplayMode(.inline)
                .agScreen()
                .toolbar {
                    ToolbarItem(placement: .principal) { Text(document.title).font(AGTheme.mono(.subheadline, weight: .medium)).lineLimit(1) }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.frame(minHeight: 44) }
                }
                .task {
                    text = document.text
                    if let before = document.original {
                        let after = document.text ?? ""
                        diff = await Task.detached(priority: .userInitiated) { LineDiff.rows(before: before, after: after) }.value
                        diffReady = true
                    }
                    guard text == nil && document.original == nil else { return }
                    do {
                        let result = try await client.readFile(instance: scope.instance, conversation: scope.conversation, uri: document.uri)
                        try Task.checkCancellation()
                        truncated = result.truncated
                        if UIImage(data: result.content) != nil { image = result.content }
                        else if let content = String(data: result.content, encoding: .utf8) { text = content }
                        else { error = "此文件不是可显示的文字或图片。" }
                    } catch { if !Task.isCancelled { self.error = RemoteError.safeDescription(error) } }
                }
        }.tint(AGTheme.action)
    }
}
