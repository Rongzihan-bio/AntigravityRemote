import XCTest
import SwiftUI
@testable import AntigravityRemote

@MainActor
final class QuotaRenderTests: XCTestCase {
    func testQuotaScreensAcrossAppearanceSizeAndOutcomes() async throws {
        var summary = Agremote_Validation_QuotaSummary()
        summary.groups = [.with {
            $0.displayName = "Gemini · synthetic model group"; $0.description_p = "此组模型共用额度（测试数据）"
            $0.buckets = [.with { $0.displayName = "短期额度"; $0.remainingFraction = 0.73; $0.resetTime.seconds = Int64(Date().timeIntervalSince1970) + 5000 },
                         .with { $0.displayName = "每周额度"; $0.remainingFraction = 0.12 },
                         .with { $0.displayName = "已耗尽额度"; $0.remainingAmount = 0 },
                         .with { $0.displayName = "服务端未返回数值" }]
        }]
        for dark in [false, true] {
            for large in [false, true] {
                try await render(summary: summary, loading: false, error: nil, name: "quota-\(dark ? "dark" : "light")-\(large ? "ax3" : "normal")", dark: dark, large: large)
            }
        }
        try await render(summary: nil, loading: true, error: nil, name: "quota-loading", dark: true)
        try await render(summary: .init(), loading: false, error: nil, name: "quota-empty", dark: false)
        try await render(summary: summary, loading: false, error: "额度刷新失败：网络连接超时。", name: "quota-stale", dark: true)
        summary.groups[0].displayName = "数量额度"
        summary.groups[0].buckets = [.with { $0.displayName = "剩余数量"; $0.remainingAmount = Int64.max }]
        try await render(summary: summary, loading: false, error: nil, name: "quota-large-amount-ax3", dark: false, large: true)
    }
    private func render(summary: Agremote_Validation_QuotaSummary?, loading: Bool, error: String?, name: String, dark: Bool, large: Bool = false) async throws {
        let root = NavigationStack {
            List { QuotaContent(summary: summary, loading: loading, error: error, retry: {}) }
                .listStyle(.insetGrouped).scrollContentBackground(.hidden).navigationTitle("剩余额度").navigationBarTitleDisplayMode(.inline).agScreen()
        }.environment(\.colorScheme, dark ? .dark : .light).environment(\.sizeCategory, large ? .accessibilityExtraExtraExtraLarge : .large)
        let controller = UIHostingController(rootView: root), size = CGSize(width: 375, height: 667)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size)); window.rootViewController = controller
        window.overrideUserInterfaceStyle = dark ? .dark : .light; window.makeKeyAndVisible(); controller.view.frame = window.bounds
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded(); try await Task.sleep(nanoseconds: 300_000_000)
        let image = UIGraphicsImageRenderer(size: size).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertEqual(image.size, size); window.isHidden = true
    }
}
