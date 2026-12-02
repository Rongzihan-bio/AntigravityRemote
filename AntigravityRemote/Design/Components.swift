import SwiftUI

struct AGButtonStyle: ButtonStyle {
    var primary = false
    var destructive = false
    var showsProgress = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).frame(minHeight: AGTheme.touch)
            .foregroundStyle(primary ? AGTheme.onAction : destructive ? AGTheme.danger : AGTheme.text)
            .background(primary ? AGTheme.action : AGTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(primary ? Color.clear : AGTheme.border, lineWidth: 1))
            .opacity(!enabled && !showsProgress ? 0.4 : configuration.isPressed ? 0.68 : 1)
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .animation(reduced ? nil : .spring(response: 0.28, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

struct AGIcon: View {
    let name: String
    var filled = false
    var body: some View {
        Image(systemName: name).font(.system(size: 20, weight: .medium))
            .frame(width: AGTheme.touch, height: AGTheme.touch)
            .foregroundStyle(filled ? AGTheme.onAction : AGTheme.text)
            .background(filled ? AGTheme.action : Color.clear, in: Circle())
            .contentShape(Circle())
    }
}

struct AGFilterLabel: View {
    let title: String
    let icon: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 14)).accessibilityHidden(true)
            Text(title).font(AGTheme.mono(.caption)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
        }.padding(.horizontal, 14).frame(minHeight: 44).agSurface(radius: 22)
    }
}

enum AGStatus {
    case running, waiting, complete, error, idle
    var color: Color {
        switch self { case .running, .waiting: return AGTheme.warning; case .complete: return AGTheme.success; case .error: return AGTheme.danger; case .idle: return AGTheme.secondary }
    }
    var icon: String {
        switch self { case .complete: return "checkmark"; case .waiting: return "exclamationmark"; case .error: return "xmark"; default: return "circle.fill" }
    }
}

struct AGStatusMark: View {
    let status: AGStatus
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @State private var pulse = false
    var body: some View {
        ZStack {
            if status == .running {
                Circle().fill(status.color.opacity(0.16)).frame(width: 18, height: 18)
                    .scaleEffect(pulse ? 1 : 0.65).opacity(pulse ? 0.5 : 1)
            }
            Image(systemName: status.icon).font(.system(size: status == .running || status == .idle ? 6 : 10, weight: .bold)).foregroundStyle(status.color)
        }.frame(width: 18, height: 18).accessibilityHidden(true)
            .onAppear { animate() }
            .onChange(of: scene) { _ in animate() }
            .onChange(of: reduced) { _ in animate() }
            .onChange(of: status) { _ in animate() }
    }
    private func animate() {
        pulse = false
        guard !reduced, scene == .active, status == .running else { return }
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
    }
}

struct AGCopyButton: View {
    let text: String
    var title = "复制"
    var terminal = false
    @State private var copied = false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Button {
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            copied = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 16, weight: .medium)).accessibilityHidden(true)
                if !terminal || !typeSize.isAccessibilitySize { Text(copied ? "已复制" : title).font(terminal ? .caption.weight(.medium) : .body) }
            }.frame(minWidth: 44, minHeight: 44).foregroundStyle(terminal ? AGTheme.terminalText : AGTheme.text)

        }
        .accessibilityLabel(copied ? "已复制" : title)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { copied = false }
        }
    }
}

struct NoticeView: View {
    let text: String
    var tone: NoticeTone = .info
    var dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tone.icon).font(.system(size: 18)).foregroundStyle(tone.color).padding(.top, 13).accessibilityHidden(true)
            Text(text).font(.callout).foregroundStyle(AGTheme.text).fixedSize(horizontal: false, vertical: true).padding(.vertical, 11)
            Spacer(minLength: 0)
            Button(action: dismiss) { AGIcon(name: "xmark") }.accessibilityLabel("关闭提示")
        }.padding(.leading, 14).padding(.trailing, 4).agGlass()
            .shadow(color: .black.opacity(0.08), radius: 14, y: 5)
    }
}

struct AGEmptyState: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.largeTitle.weight(.ultraLight)).foregroundStyle(AGTheme.secondary).frame(height: 56).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(AGTheme.text)
            Text(detail).font(.callout).foregroundStyle(AGTheme.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity).padding(.vertical, 32).padding(.horizontal, 24)
    }
}

struct AGBrandMark: View {
    var body: some View {
        ZStack {
            Circle().stroke(AGTheme.border, lineWidth: 1).frame(width: 132, height: 132)
            Ellipse().stroke(AGTheme.text.opacity(0.45), lineWidth: 1).frame(width: 112, height: 44).rotationEffect(.degrees(-40))
            Ellipse().stroke(AGTheme.text.opacity(0.22), lineWidth: 1).frame(width: 112, height: 44).rotationEffect(.degrees(40))
            Image(systemName: "desktopcomputer").font(.system(size: 30, weight: .ultraLight)).padding(16).background(AGTheme.canvas, in: Circle())
            Circle().fill(AGTheme.text).frame(width: 5, height: 5).offset(x: 43, y: -34)
        }.frame(width: 160, height: 160).accessibilityHidden(true)
    }
}

struct AGMetadata: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(AGTheme.secondary)
            Text(value).font(AGTheme.mono(.callout)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AGQuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(!enabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
    }
}

struct AGRelativeTime: View {
    let date: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(Self.label(date, relativeTo: context.date)).font(AGTheme.mono()).monospacedDigit()
                .foregroundStyle(AGTheme.secondary).multilineTextAlignment(.trailing)
        }.accessibilityLabel("更新于 " + date.formatted(date: .abbreviated, time: .shortened))
    }
    private static func label(_ date: Date, relativeTo now: Date) -> String {
        let formatter = RelativeDateTimeFormatter(); formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// Grows to its contents; long outcome messages scroll rather than displacing the input.
struct AGBoundedPanel<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 140
    var body: some View {
        ScrollView {
            content.fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { updateHeight(proxy.size.height) }
                        .onChange(of: proxy.size.height) { updateHeight($0) }
                })
        }.frame(height: min(height, limit))
    }
    private func updateHeight(_ value: CGFloat) {
        guard value > 0, abs(height - value) > 0.5 else { return }
        height = value
    }
}

extension NoticeTone {
    var icon: String {
        switch self {
        case .info: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "exclamationmark.circle.fill"
        }
    }
    var color: Color {
        switch self {
        case .info: return AGTheme.link
        case .success: return AGTheme.success
        case .warning: return AGTheme.warning
        case .error: return AGTheme.danger
        }
    }
}

struct AGMascotStage: View {
    enum Style {
        case compact, medium, hero
        var size: CGFloat { switch self { case .compact: return 60; case .medium: return 92; case .hero: return 184 } }
    }
    var style: Style = .compact
    @Environment(\.colorScheme) private var scheme
    // Decoded once; nil is also cached for asset-free preview/test hosts.
    private static let artwork = UIImage(named: "AntigravityMascot")
    var body: some View {
        let size = style.size, radius = size * 0.24
        ZStack {
            Color(red: 10/255, green: 11/255, blue: 15/255)
            if let artwork = Self.artwork {
                Image(uiImage: artwork).resizable().scaledToFit().padding(size * 0.04)
            } else {
                Image(systemName: "macbook.and.iphone").symbolRenderingMode(.hierarchical)
                    .font(.system(size: size * 0.4)).foregroundStyle(Color.white)
            }
        }.frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(
                LinearGradient(colors: scheme == .light ? [.white.opacity(0.22), .purple.opacity(0.12)] : [.cyan.opacity(0.24), .purple.opacity(0.24), .white.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: scheme == .light ? .black.opacity(0.14) : .purple.opacity(0.12), radius: scheme == .light ? 14 : 6, y: scheme == .light ? 6 : 0)
            .accessibilityHidden(true)
    }
}

struct MascotShowcaseSheet: View {
    @ObservedObject var auth: AuthSessionManager
    @Environment(\.dismiss) private var dismiss
    static var version: String { "v" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—") }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    AGMascotStage(style: .hero).padding(.top, 16)
                    VStack(spacing: 8) {
                        Text("Antigravity").font(.title2.weight(.semibold))
                        Text(Self.version).font(AGTheme.mono()).foregroundStyle(AGTheme.secondary)
                    }
                    Text(ConnectionPresentation(state: auth.state).title).font(.callout)
                    Text("Windows 远程协作客户端\n由社区开发的非官方客户端，与 Google 无隶属关系。")
                        .font(.callout).foregroundStyle(AGTheme.secondary).multilineTextAlignment(.center)
                }.padding(24).frame(maxWidth: .infinity)
            }.navigationTitle("关于 Antigravity").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.frame(minHeight: 44) } }
                .agScreen()
        }.presentationDragIndicator(.visible)
    }
}
