import XCTest
import SwiftUI
@testable import AntigravityRemote

@MainActor
final class MarkdownRenderTests: XCTestCase {
    private let sample = """
    ## 比较结果
    正文、**重点**、`inline code` 和 [参考链接](https://example.com) 都应跟随外观变化。

    | 功能 | 说明 | 状态 |
    | :--- | :--- | ---: |
    | 表格换行 | 较长的中文说明应在本单元格内换行，不与下一列串行。 | 正常 |
    | 多行内容 | 第一行<br>第二行<br>第三行与 `a|b` | 100% |
    | 路径 | C:\\Projects\\Antigravity\\README.md | 只读 |

    - 列表正文和代码背景随系统外观更新。
    > 引用与 [链接](https://example.com) 保持清晰。

    ```swift
    let message = "Hello, Antigravity"
    print(message)
    ```
    """
    func testTablesInPhoneLandscapeAndLargeTextAppearances() async throws {
        for dark in [false, true] {
            for (name, size, category) in [
                ("phone", CGSize(width: 375, height: 812), ContentSizeCategory.large),
                ("landscape", CGSize(width: 667, height: 375), .large),
                ("ax3", CGSize(width: 375, height: 812), .accessibilityExtraExtraExtraLarge)
            ] {
                let content = ScrollView { NativeMarkdown(text: sample).padding(20) }
                    .environment(\.sizeCategory, category).agScreen()
                try await render(content, name: "markdown-table-\(name)-\(dark ? "dark" : "light")", size: size, dark: dark)
            }
        }
    }
    func testSameMountedSwiftUITextViewChangesAppearanceWithoutChangingContent() async throws {
        let state = ThemeState()
        let root = ThemeFixture(state: state)
        let controller = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.frame = window.bounds
        defer { window.isHidden = true }
        try await settle(controller)
        let original = try XCTUnwrap(textViews(controller.view).first)
        let identifier = ObjectIdentifier(original)
        for (scheme, name) in [(ColorScheme.dark, "dark"), (.light, "light")] {
            state.scheme = scheme
            try await settle(controller)
            let current = try XCTUnwrap(textViews(controller.view).first)
            XCTAssertEqual(ObjectIdentifier(current), identifier, "Appearance must update an already mounted view")
            let actual = try XCTUnwrap(current.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
            XCTAssertTrue(actual.isEqual(AGTheme.nativeText.resolvedColor(with: traits)))
            let code = (current.attributedText.string as NSString).range(of: "code")
            let codeBackground = try XCTUnwrap(current.attributedText.attribute(.backgroundColor, at: code.location, effectiveRange: nil) as? UIColor)
            XCTAssertTrue(codeBackground.isEqual(AGTheme.nativeInset.resolvedColor(with: traits)))
            capture(controller, name: "markdown-live-switch-" + name, size: window.bounds.size)
        }
    }
    func testTableRowsAlignColumnsAndGrowBeforeNextRowWithoutOverlap() async throws {
        try await tableGeometry(category: .large, dark: false, name: "markdown-table-layout-proof")
    }
    func testTableMaximumDynamicTypeWrapsWithinViewportAndRowsDoNotOverlap() async throws {
        for dark in [false, true] {
            try await tableGeometry(category: .accessibilityExtraExtraExtraLarge, dark: dark, name: "markdown-table-only-ax3-\(dark ? "dark" : "light")")
        }
    }
    private func tableGeometry(category: ContentSizeCategory, dark: Bool, name: String) async throws {
        let text = """
        | Header A | Header B |
        | --- | ---: |
        | ROW1-A | ROW1-B has enough long words and 中文内容 to wrap onto multiple lines.<br>Another line. |
        | ROW2-A | ROW2-B |
        """
        let controller = UIHostingController(rootView: ScrollView { NativeMarkdown(text: text).padding(20) }.agScreen()
            .environment(\.sizeCategory, category).environment(\.colorScheme, dark ? .dark : .light))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.frame = window.bounds
        defer { window.isHidden = true }
        try await settle(controller)
        let views = textViews(controller.view)
        func cell(_ prefix: String) throws -> CGRect {
            let view = try XCTUnwrap(views.first { $0.attributedText.string.hasPrefix(prefix) })
            let measured = view.sizeThatFits(CGSize(width: view.bounds.width, height: CGFloat.greatestFiniteMagnitude))
            XCTAssertGreaterThan(view.bounds.width, 40)
            XCTAssertLessThanOrEqual(view.bounds.width, 335, "One cell must fit the table viewport even at maximum Dynamic Type")
            XCTAssertGreaterThanOrEqual(view.bounds.height + 1, ceil(measured.height), "Text must not be clipped inside its row")
            return view.convert(view.bounds, to: controller.view)
        }
        let headerA = try cell("Header A"), headerB = try cell("Header B")
        let a1 = try cell("ROW1-A"), b1 = try cell("ROW1-B"), a2 = try cell("ROW2-A"), b2 = try cell("ROW2-B")
        XCTAssertEqual(headerA.minX, a1.minX, accuracy: 1); XCTAssertEqual(a1.minX, a2.minX, accuracy: 1)
        XCTAssertEqual(headerB.minX, b1.minX, accuracy: 1); XCTAssertEqual(b1.minX, b2.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(a2.minY, max(a1.maxY, b1.maxY))
        XCTAssertGreaterThan(b1.height, a1.height)
        XCTAssertLessThanOrEqual(a1.maxX, b1.minX)
        capture(controller, name: name, size: window.bounds.size)
        if category == .accessibilityExtraExtraExtraLarge {
            let scroll = try XCTUnwrap(scrollViews(controller.view).first { $0.contentSize.width > $0.bounds.width + 10 })
            scroll.setContentOffset(CGPoint(x: scroll.contentSize.width - scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
            try await settle(controller)
            capture(controller, name: name + "-last-column", size: window.bounds.size)
        }
    }
    private func render<V: View>(_ content: V, name: String, size: CGSize, dark: Bool) async throws {
        let controller = UIHostingController(rootView: content.environment(\.colorScheme, dark ? .dark : .light))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size)); window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.frame = window.bounds
        defer { window.isHidden = true }
        try await settle(controller)
        capture(controller, name: name, size: size)
    }
    private func settle<V: View>(_ controller: UIHostingController<V>) async throws {
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 250_000_000)
        controller.view.layoutIfNeeded()
        _ = UIGraphicsImageRenderer(size: controller.view.bounds.size).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
    }
    private func capture<V: View>(_ controller: UIHostingController<V>, name: String, size: CGSize) {
        let image = UIGraphicsImageRenderer(size: size).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertGreaterThan(image.pngData()?.count ?? 0, 4000)
    }
    private func textViews(_ view: UIView) -> [MarkdownTextView] {
        (view as? MarkdownTextView).map { [$0] } ?? view.subviews.flatMap(textViews)
    }
    private func scrollViews(_ view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] + view.subviews.flatMap(scrollViews) } ?? view.subviews.flatMap(scrollViews)
    }
}

@MainActor
private final class ThemeState: ObservableObject { @Published var scheme: ColorScheme = .light }
private struct ThemeFixture: View {
    @ObservedObject var state: ThemeState
    var body: some View {
        ScrollView {
            NativeMarkdown(text: "同一段正文 **bold** `code` [链接](https://example.com)").padding(20)
        }.agScreen().environment(\.colorScheme, state.scheme)
    }
}
