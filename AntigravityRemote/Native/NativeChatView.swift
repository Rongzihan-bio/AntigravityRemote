import SwiftUI
import PhotosUI
import ImageIO

struct NativeChatView: View {
    @ObservedObject var store: SessionStore
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var preview: DraftImage?
    @State private var showsArtifacts = false
    @State private var showsQuota = false
    @State private var showsChatSwitcher = false
    @State private var pendingChatSelection: String?
    @State private var entryEdge: Edge = .trailing
    @State private var edgeProgress: CGFloat = 0
    @State private var recentSideChats: [ConversationScope: String] = [:]
    @State private var confirmRetry = false
    @State private var copiedLink = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var inputFocused: Bool
    private var compactInput: Bool { inputFocused && verticalSizeClass == .compact }

    var body: some View {
        ZStack {
            if let scope = store.scope {
                ChatTranscript(store: store, scope: scope, preview: $preview)
                    .id(scope)
                    .transition(reduced ? .opacity : .asymmetric(insertion: .move(edge: entryEdge).combined(with: .opacity), removal: .opacity))
            }
        }.clipped()
        .overlay {
            SideChatEdgeGesture(enabled: edgeEnabled, onProgress: { edgeProgress = $0 }) { completed in
                if completed { enterSideChat() }
            }.allowsHitTesting(false)
        }
        .overlay(alignment: .trailing) {
            if edgeProgress > 0 {
                Label("侧边聊天", systemImage: "bubble.left.and.bubble.right")
                    .font(.callout.weight(.medium)).padding(12).agGlass(radius: 16)
                    .padding(.trailing, 12).opacity(min(1, edgeProgress * 4))
                    .offset(x: reduced ? 0 : max(0, 1 - edgeProgress * 4) * 50)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .navigationTitle(store.title).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(store.isSideChat)
        .toolbar {
            if store.isSideChat, let main = store.chatOptions.first(where: \.isMain) {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { switchChat(main.id) } label: { Label("主会话", systemImage: "chevron.left").font(.subheadline).frame(minHeight: 44) }
                        .disabled(!store.canSwitchChat).accessibilityLabel("返回主会话")
                }
            }
            ToolbarItem(placement: .principal) {
                Button { showsChatSwitcher = true } label: {
                VStack(spacing: 1) {
                    HStack(spacing: 5) {
                        Text(store.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true)
                    }.foregroundStyle(AGTheme.text)
                    HStack(spacing: 2) {
                        AGStatusMark(status: store.connecting ? .running : store.streamConnected ? .complete : .error)
                        Text((store.isSideChat ? "侧边聊天 · " : "") + (store.showingCachedState ? (store.connecting ? "缓存 · 同步中…" : "缓存 · 未实时连接") : store.connecting ? "同步中…" : store.streamConnected ? "已连接" : "连接已断开") + " · " + store.instanceName)
                            .font(AGTheme.mono(.caption2)).foregroundStyle(AGTheme.secondary).lineLimit(1)
                    }
                }.frame(minHeight: 44)
                }.buttonStyle(AGQuietButtonStyle()).accessibilityLabel("切换主会话与侧边聊天").accessibilityValue(store.title)

            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("查看产物", systemImage: "doc.text") { showsArtifacts = true }
                    Button("剩余额度", systemImage: "gauge") { showsQuota = true }
                    Button("同步会话", systemImage: "arrow.clockwise") { store.reconnect() }
                    Button("复制 Bark 会话链接", systemImage: "link") {
                        guard let scope = store.scope else { return }
                        var parts = URLComponents(); parts.scheme = "agremote"; parts.host = "open"
                        parts.queryItems = [URLQueryItem(name: "instance", value: scope.instance), URLQueryItem(name: "conversation", value: scope.conversation)]
                        UIPasteboard.general.string = parts.url?.absoluteString
                        UINotificationFeedbackGenerator().notificationOccurred(.success); copiedLink = true
                    }
                } label: { AGIcon(name: "ellipsis") }.accessibilityLabel("会话菜单")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .overlay(alignment: .top) {
            if copiedLink { Text("会话链接已复制").font(.callout).padding(14).agGlass().padding(12).allowsHitTesting(false) }
        }
        .task(id: copiedLink) { if copiedLink { try? await Task.sleep(nanoseconds: 2_000_000_000); if !Task.isCancelled { copiedLink = false } } }
        .agScreen()
        .onChange(of: photos) { selected in importPhotos(selected) }
        .onChange(of: store.scope) { _ in
            edgeProgress = 0; inputFocused = false
            // The host survives main/side navigation, but message-specific sheets
            // and confirmations must never follow an external route into another chat.
            confirmRetry = false; showsArtifacts = false; preview = nil; copiedLink = false
        }
        .onChange(of: store.draft) { _ in store.saveDraftSoon() }
        .onDisappear { store.flushDraft() }
        .fullScreenCover(item: $preview) { ImagePreview(image: $0) }
        .sheet(isPresented: $showsArtifacts) { ArtifactsView(store: store) }
        .sheet(isPresented: $showsQuota) { QuotaView(store: store) }
        .sheet(isPresented: $showsChatSwitcher, onDismiss: {
            if let selected = pendingChatSelection { pendingChatSelection = nil; switchChat(selected) }
        }) {
            ChatSwitcherSheet(store: store) { id in pendingChatSelection = id; showsChatSwitcher = false }
        }
        .confirmationDialog("解除这条消息的待确认状态？", isPresented: $confirmRetry, titleVisibility: .visible) {
            Button("保留内容并允许手动重发") { store.releasePendingAfterConfirmation() }
        } message: { Text("已查询当前服务端历史，但消息可能仍在排队。再次发送可能产生重复任务，请先核对电脑端。") }
    }

    private var edgeEnabled: Bool {
        store.scope != nil && !store.isSideChat && store.canSwitchChat && !inputFocused &&
            !showsChatSwitcher && !showsQuota && !showsArtifacts && preview == nil && !confirmRetry && !store.showsLogin
    }
    private var mainScope: ConversationScope? {
        guard let scope = store.scope, let main = store.chatOptions.first(where: \.isMain) else { return nil }
        return ConversationScope(account: scope.account, instance: scope.instance, conversation: main.id)
    }
    private func enterSideChat() {
        let children = store.chatOptions.filter { !$0.isMain }
        guard let root = mainScope, !children.isEmpty else { showsChatSwitcher = true; return }
        let target = recentSideChats[root].flatMap { id in children.first { $0.id == id } } ?? children[0]
        switchChat(target.id)
    }
    private func switchChat(_ id: String) {
        guard id != store.scope?.conversation else { return }
        let root = mainScope
        entryEdge = id == root?.conversation ? .leading : .trailing
        inputFocused = false
        withAnimation(AGTheme.motion(reduced)) { store.switchChat(id) }
        if let root, store.scope?.conversation == id, id != root.conversation { recentSideChats[root] = id }
    }

    private var composer: some View {
        VStack(spacing: 10) {
            if store.pendingStop != nil || store.draft.pendingMessageID != nil {
                AGBoundedPanel(limit: verticalSizeClass == .compact ? 120 : 200) { outcomeCard }
            } else if let notice = store.notice {
                AGBoundedPanel(limit: verticalSizeClass == .compact ? 100 : 160) {
                    NoticeView(text: notice, tone: store.noticeTone) { store.notice = nil }
                }
            }
            if !store.draft.images.isEmpty { attachments }
            HStack(alignment: .bottom, spacing: 4) {
                PhotosPicker(selection: $photos, maxSelectionCount: max(1, 4 - store.draft.images.count), matching: .images) {
                    if importing { ProgressView().frame(width: 44, height: 44) }
                    else { AGIcon(name: "plus") }
                }.accessibilityLabel("添加图片").disabled(importing || store.draft.images.count >= 4 || store.draft.pendingMessageID != nil)
                TextField("发送消息…", text: $store.draft.text, axis: .vertical)
                    .lineLimit(1...(verticalSizeClass == .compact ? 1 : typeSize.isAccessibilitySize ? 2 : 5))
                    .padding(.vertical, 12).padding(.horizontal, 4)
                    .focused($inputFocused).accessibilityLabel("消息输入框").disabled(store.draft.pendingMessageID != nil)
                actionButton
            }.padding(5).background(AGTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(AGTheme.border, lineWidth: 1))
            if !compactInput { modelStatus.transition(.opacity.combined(with: .move(edge: .bottom))) }
        }.padding(10).agGlass(radius: AGTheme.Radius.dock)
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
            .frame(maxWidth: 820).frame(maxWidth: .infinity)
            .animation(AGTheme.motion(reduced), value: compactInput)
    }
    private var outcomeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pending = store.pendingStop {
                Label(pending.phase == .unconfirmed ? "停止结果待确认" : pending.phase.title, systemImage: pending.phase == .unconfirmed ? "exclamationmark.circle" : "stop.circle")
                    .font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let notice = store.notice { Text(notice).font(.caption).foregroundStyle(AGTheme.secondary) }
                if pending.phase == .unconfirmed { Button("核对服务端状态") { store.checkStop() }.buttonStyle(AGButtonStyle()) }
            } else {
                Label(store.mutationBusy ? "正在发送…" : "发送结果待确认", systemImage: store.mutationBusy ? "arrow.up.circle" : "exclamationmark.circle").font(.callout.weight(.semibold))
                if let notice = store.notice { Text(notice).font(.caption).foregroundStyle(AGTheme.secondary) }
                ViewThatFits(in: .horizontal) { HStack { pendingActions }; VStack(alignment: .leading) { pendingActions } }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).modifier(PendingOutcomeStyle())
    }
    @ViewBuilder private var pendingActions: some View {
        Button("核对服务端状态") { store.checkPending() }.buttonStyle(AGButtonStyle()).disabled(store.mutationBusy)
        if store.pendingChecked { Button("继续编辑") { confirmRetry = true }.buttonStyle(AGButtonStyle()) }
    }
    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(store.draft.images) { item in
                    ZStack(alignment: .topTrailing) {
                        Button { preview = item } label: {
                            if let image = UIImage(data: item.data) {
                                Image(uiImage: image).resizable().scaledToFill().frame(width: 88, height: 88).clipped().clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                        }.accessibilityLabel("预览附件 \(item.name)")
                        Button { store.draft.images.removeAll { $0.id == item.id } } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(AGTheme.text)
                                .frame(width: 24, height: 24).agGlass(radius: 12).frame(width: 44, height: 44)
                        }.accessibilityLabel("移除附件 \(item.name)").disabled(store.draft.pendingMessageID != nil)
                    }
                }
            }.padding(4)
        }
    }
    @ViewBuilder private var actionButton: some View {
        if let pending = store.pendingStop {
            if pending.phase == .unconfirmed {
                Button { store.checkStop() } label: { AGIcon(name: "arrow.clockwise", filled: true) }.accessibilityLabel("核对停止状态")
            } else { ProgressView().frame(width: 44, height: 44).accessibilityLabel(pending.phase.title) }
        } else if store.state.isRunning {
            Button { store.stop() } label: { AGIcon(name: "stop.fill", filled: true) }.accessibilityLabel("停止当前任务").disabled(store.mutationBusy || store.showingCachedState)
        } else {
            Button { store.send() } label: { AGIcon(name: "arrow.up", filled: true) }.accessibilityLabel("发送消息")
                .disabled(sendDisabled).opacity(sendDisabled ? 0.35 : 1)
        }
    }
    private var sendDisabled: Bool { store.showingCachedState || store.mutationBusy || importing || store.draft.pendingMessageID != nil || store.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.draft.images.isEmpty }
    private var modelStatus: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    modelMenu
                    inlineQuota.frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 8) { modelMenu; Spacer(minLength: 4); inlineQuota.frame(maxWidth: 160, alignment: .trailing) }
            }
        }
    }
    private var inlineQuota: some View {
        ComposerQuotaView(quota: store.quota, auth: store.auth, instanceID: store.scope?.instance,
                          selectedModelID: store.draft.modelID, models: store.availableModels) { showsQuota = true }
    }
    private var modelMenu: some View {
        Menu {
            Button { store.draft.modelID = "" } label: { Label("电脑默认模型", systemImage: store.draft.modelID.isEmpty ? "checkmark" : "cpu") }
            ForEach(store.modelChoices, id: \.0) { id, model in
                Button { store.draft.modelID = id } label: { Label(model.displayName.isEmpty ? id : model.displayName, systemImage: id == store.draft.modelID ? "checkmark" : "cpu") }.disabled(model.disabled)
            }
            Divider()
            Button("查看剩余额度", systemImage: "gauge") { showsQuota = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "cpu").font(.system(size: 12)).accessibilityHidden(true)
                Text(typeSize.isAccessibilitySize ? "模型" : store.availableModels.models[store.draft.modelID]?.displayName ?? "电脑默认模型").font(AGTheme.mono()).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10)).accessibilityHidden(true)
            }.padding(.horizontal, 10).frame(minHeight: 44).background(AGTheme.inset.opacity(0.65), in: Capsule())
        }.accessibilityLabel("模型选择").accessibilityValue(store.availableModels.models[store.draft.modelID]?.displayName ?? "电脑默认模型").disabled(store.draft.pendingMessageID != nil)
    }
    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty, let scope = store.scope else { return }
        importing = true
        Task {
            defer { importing = false; photos = [] }
            do {
                for (index, item) in items.enumerated() {
                    guard let bytes = try await item.loadTransferable(type: Data.self) else { continue }
                    let compressed = try await Task.detached(priority: .userInitiated) { try ImageCompressor.jpeg(bytes) }.value
                    guard store.scope == scope, store.draft.images.count < 4, store.draft.pendingMessageID == nil else { return }
                    store.draft.images.append(DraftImage(data: compressed, name: "图片 \(index + 1)"))
                }
            } catch { if store.scope == scope { store.showNotice("图片读取或压缩失败，请换一张图片重试。", tone: .warning) } }
        }
    }
}

struct PendingOutcomeStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(AGTheme.warning)
            .background(AGTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AGTheme.warning.opacity(0.5), lineWidth: 1))
    }
}
enum ImageCompressor {
    static func jpeg(_ bytes: Data) throws -> Data {
        guard bytes.count <= 50 * 1024 * 1024, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { throw RemoteError.malformed }
        for quality in [0.8, 0.6, 0.4] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { throw RemoteError.malformed }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), output.length <= 1_500_000 { return output as Data }
        }
        throw RemoteError.oversized
    }
}

struct ImagePreview: View {
    let image: DraftImage
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            AGTheme.canvas.ignoresSafeArea()
            if let value = UIImage(data: image.data) { ZoomableImage(image: value).accessibilityLabel(image.name) }
        }
        .safeAreaInset(edge: .top) {
            HStack {
                Text(image.name).font(AGTheme.mono(.caption)).lineLimit(1).padding(.leading, 16)
                Spacer()
                Button("完成") { dismiss() }.font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44).agGlass(radius: 22)
            }.padding(12)
        }.foregroundStyle(AGTheme.text)
    }
}

struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> ImageScrollView { ImageScrollView(image: image) }
    func updateUIView(_ view: ImageScrollView, context: Context) {}

    final class ImageScrollView: UIScrollView, UIScrollViewDelegate {
        private let picture: UIImageView
        private var previousSize = CGSize.zero
        init(image: UIImage) {
            picture = UIImageView(image: image)
            super.init(frame: .zero)
            delegate = self; minimumZoomScale = 1; maximumZoomScale = 6
            showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
            addSubview(picture)
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
            doubleTap.numberOfTapsRequired = 2; addGestureRecognizer(doubleTap)
            isAccessibilityElement = true; accessibilityTraits = [.image]
            accessibilityHint = "双指缩放，双击放大或还原"
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != previousSize, bounds.width > 0, bounds.height > 0, let image = picture.image else { return }
            previousSize = bounds.size
            setZoomScale(1, animated: false)
            let ratio = min(bounds.width / image.size.width, bounds.height / image.size.height)
            picture.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * ratio, height: image.size.height * ratio))
            contentSize = picture.bounds.size
            centerPicture()
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture() }
        private func centerPicture() {
            contentInset = UIEdgeInsets(top: max(0, (bounds.height - contentSize.height) / 2), left: max(0, (bounds.width - contentSize.width) / 2), bottom: 0, right: 0)
        }
        @objc private func toggleZoom() { setZoomScale(zoomScale > 1 ? 1 : 3, animated: true) }
        override func accessibilityActivate() -> Bool { toggleZoom(); return true }
    }
}

struct ChatInitialStateView: View {
    let presentation: ChatInitialPresentation
    var detail: String?
    let retry: () -> Void
    var body: some View {
        switch presentation {
        case .content: EmptyView()
        case .loading:
            VStack(spacing: 14) {
                ProgressView().tint(AGTheme.secondary)
                Text("正在同步最近对话…").font(.callout).foregroundStyle(AGTheme.secondary)
            }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
        case .failed:
            VStack(spacing: 12) {
                AGEmptyState(icon: "wifi.exclamationmark", title: "未能加载对话内容", detail: detail ?? "连接暂不可用，请检查电脑上的 Remote 连接后重试。")
                Button("重新同步", action: retry).buttonStyle(AGButtonStyle(primary: true))
            }.padding(.bottom, 24)
        case .empty:
            VStack(spacing: 16) {
                AGMascotStage(style: .medium)
                Text("从这里继续").font(.title3.weight(.semibold))
                Text("发送文字或图片，交给电脑上的 Antigravity。")
                    .font(.callout).foregroundStyle(AGTheme.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(.vertical, 32)
        }
    }
}
