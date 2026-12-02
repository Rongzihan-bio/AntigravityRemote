import XCTest
import SwiftUI
@testable import AntigravityRemote

/// Offscreen UIKit/SwiftUI rendering, with synthetic content; no live backend operations.
@MainActor
final class NativeRenderTests: XCTestCase {
    func testNativeLayoutsProduceReviewableRenders() async throws {
        let store = SessionStore(auth: AuthSessionManager())
        var step = AgentStep(); step.status = 9; step.requestedInteraction.runCommand = .init()
        step.runCommand.commandLine = "git status --short"; step.runCommand.cwd = "C:\\Projects\\Antigravity"
        let scope = ConversationScope(account: "fixture", instance: "fixture", conversation: "fixture")
        let ticket = ApprovalTicket(scope: scope, trajectory: "fixture", index: 2, step: step)
        for (name, size, category, style) in [
            ("phone-light", CGSize(width: 375, height: 667), ContentSizeCategory.large, UIUserInterfaceStyle.light),
            ("phone-dark", CGSize(width: 375, height: 667), ContentSizeCategory.large, UIUserInterfaceStyle.dark),
            ("landscape-large-type", CGSize(width: 667, height: 375), ContentSizeCategory.accessibilityExtraExtraExtraLarge, UIUserInterfaceStyle.dark)
        ] {
            let content = ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Antigravity").font(.title.bold())
                    NativeMarkdown(text: "## 已检查项目\n这是包含 **重点**、`变量` 和代码块的原生回复。\n```swift\nlet message = \"Hello, Antigravity\"\nprint(message)\n```")
                    ApprovalCard(store: store, ticket: ticket, step: step)
                }.padding(20)
            }.environment(\.sizeCategory, category)
            try await render(content, name: "content-" + name, size: size, style: style)
            try await render(NavigationStack { NativeChatView(store: store) }.environment(\.sizeCategory, category), name: "composer-" + name, size: size, style: style)
        }
    }
    private func render<V: View>(_ root: V, name: String, size: CGSize, style: UIUserInterfaceStyle) async throws {
        let controller = UIHostingController(rootView: root.environment(\.colorScheme, style == .dark ? .dark : .light))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller; window.isHidden = false
        controller.view.frame = window.bounds
        controller.view.backgroundColor = style == .dark ? .black : .white
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        window.isHidden = true
        let data = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(data.count, 5000, "Render should contain UI content")
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
