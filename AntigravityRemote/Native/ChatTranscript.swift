import SwiftUI

private struct TranscriptBottom: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
private struct TranscriptRows: PreferenceKey {
    static var defaultValue: [UInt32: CGRect] = [:]
    static func reduce(value: inout [UInt32: CGRect], nextValue: () -> [UInt32: CGRect]) { value.merge(nextValue()) { _, new in new } }
}

/// A stable, scoped transcript. During a transition the outgoing view keeps its last
/// display snapshot; it cannot accidentally render or act on the destination scope.
struct ChatTranscript: View {
    @ObservedObject var store: SessionStore
    let scope: ConversationScope
    @Binding var preview: DraftImage?
    @State private var displayed: ConversationState
    @State private var nearBottom: Bool
    @State private var visibleAnchor: UInt32?
    @State private var historyAnchor: UInt32?
    @State private var restored = false
    @State private var restoreScheduled = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(store: SessionStore, scope: ConversationScope, preview: Binding<DraftImage?>) {
        self.store = store; self.scope = scope; self._preview = preview
        self._displayed = State(initialValue: store.state)
        self._nearBottom = State(initialValue: store.scrollPosition.nearBottom)
        self._visibleAnchor = State(initialValue: store.scrollPosition.anchor)
    }
    private var active: Bool { store.scope == scope }
    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 32) {
                        if displayed.nextMissing != nil {
                            Button { historyAnchor = displayed.orderedSteps.first?.0; store.loadMore() } label: {
                                HStack(spacing: 8) {
                                    if store.pageLoading { ProgressView().controlSize(.small) }
                                    else { Image(systemName: "clock.arrow.circlepath") }
                                    Text("加载更多历史").font(.caption)
                                }.padding(.horizontal, 16).frame(minHeight: 44).agSurface(radius: 22)
                            }.frame(maxWidth: .infinity).disabled(store.pageLoading || store.showingCachedState)
                        }
                        if displayed.steps.isEmpty {
                            ChatInitialStateView(presentation: ChatInitialPresentation(hasSteps: false, connecting: store.connecting, connected: store.streamConnected), detail: store.notice, retry: { store.reconnect() })
                                .frame(minHeight: max(120, geometry.size.height * 0.6))
                        }
                        ForEach(displayed.orderedSteps, id: \.0) { index, step in
                            AgentMessageView(store: store, index: index, step: step, preview: $preview,
                                             availableWidth: max(0, min(geometry.size.width, AGTheme.readingWidth) - 40))
                                .id("step-\(index)")
                                .background(GeometryReader { row in
                                    Color.clear.preference(key: TranscriptRows.self, value: [index: row.frame(in: .named("transcript-scroll"))])
                                })
                        }
                        Color.clear.frame(height: 1).id("chat-bottom")
                            .background(GeometryReader { bottom in
                                Color.clear.preference(key: TranscriptBottom.self, value: bottom.frame(in: .named("transcript-scroll")).maxY)
                            })
                    }.padding(.horizontal, 20).padding(.vertical, 24)
                        .frame(maxWidth: AGTheme.readingWidth, alignment: .leading).frame(maxWidth: .infinity)
                }
                .coordinateSpace(name: "transcript-scroll")
                .scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(TranscriptBottom.self) { bottom in
                    guard active, restored else { return }
                    let atBottom = bottom <= geometry.size.height + 100
                    if nearBottom != atBottom { nearBottom = atBottom; rememberPosition() }
                }
                .onPreferenceChange(TranscriptRows.self) { rows in
                    guard active, restored else { return }
                    let first = rows.filter { $0.value.maxY > 0 && $0.value.minY < geometry.size.height }
                        .min { $0.value.minY < $1.value.minY }?.key
                    if let first, first != visibleAnchor { visibleAnchor = first; rememberPosition() }
                }
                .onAppear { restore(proxy) }
                .onReceive(store.$state) { incoming in
                    guard active else { return }
                    displayed = incoming
                    if !restored { restore(proxy, hasSteps: !incoming.steps.isEmpty) }
                    else if nearBottom && historyAnchor == nil && !incoming.steps.isEmpty {
                        DispatchQueue.main.async { if active { proxy.scrollTo("chat-bottom", anchor: .bottom) } }
                    }
                }
                .onChange(of: store.pageLoading) { loading in
                    guard active else { return }
                    if !loading, let anchor = historyAnchor {
                        DispatchQueue.main.async {
                            guard active else { return }
                            if displayed.steps[anchor] != nil { proxy.scrollTo("step-\(anchor)", anchor: .top) }
                            historyAnchor = nil
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !nearBottom && !displayed.steps.isEmpty {
                        Button {
                            nearBottom = true; rememberPosition()
                            withAnimation(AGTheme.motion(reduced)) { proxy.scrollTo("chat-bottom", anchor: .bottom) }
                        } label: { AGIcon(name: "arrow.down").agGlass(radius: 22) }
                            .accessibilityLabel("回到最新消息").padding(16).transition(.opacity)
                    }
                }
            }
        }.allowsHitTesting(active).accessibilityHidden(!active)
    }
    private func restore(_ proxy: ScrollViewProxy, hasSteps: Bool? = nil) {
        guard active, !restored, !restoreScheduled, hasSteps ?? !displayed.steps.isEmpty else { return }
        restoreScheduled = true
        let saved = store.scrollPosition
        DispatchQueue.main.async {
            guard active else { return }
            if !saved.nearBottom, let anchor = saved.anchor, store.state.steps[anchor] != nil {
                nearBottom = false; visibleAnchor = anchor
                proxy.scrollTo("step-\(anchor)", anchor: .top)
            } else {
                nearBottom = true
                proxy.scrollTo("chat-bottom", anchor: .bottom)
            }
            // Let the new ScrollView perform its scoped restore before accepting scroll geometry.
            DispatchQueue.main.async { if active { restored = true; restoreScheduled = false } }
        }
    }
    private func rememberPosition() {
        guard active else { return }
        let position = ChatScrollPosition(anchor: visibleAnchor, nearBottom: nearBottom)
        if position != store.scrollPosition { store.saveScrollPosition(position, for: scope) }
    }
}
