import XCTest
import SwiftUI
@testable import AntigravityRemote

@MainActor
final class MarkdownRenderingTests: XCTestCase {
    func testPipeTableAlignmentEscapesCodePipesAndLineBreaks() throws {
        let source = #"""
        | 名称 | 详情 | 数值 |
        | :--- | :---: | ---: |
        | **项目** | `a|b` 与 a\|b | 5 |
        | 第二行 | 首行<br/>次行<BR>第三行 | 9 |
        """#
        guard case .table(let table)? = MarkdownDocument.parse(source).first else { return XCTFail("Expected table") }
        XCTAssertEqual(table.headers, ["名称", "详情", "数值"])
        XCTAssertEqual(table.alignments, [.leading, .center, .trailing])
        XCTAssertEqual(table.rows[0], ["**项目**", "`a|b` 与 a|b", "5"])
        XCTAssertEqual(table.rows[1][1], "首行\n次行\n第三行")
    }
    func testTableKeepsStableColumnsWhenRowsAreShortOrMalformedLong() {
        let blocks = MarkdownDocument.parse("Name | Value\n--- | ---\nshort |\nextra | one | two\n\nafter")
        guard case .table(let table)? = blocks.first else { return XCTFail("Expected table") }
        XCTAssertEqual(table.rows, [["short", ""], ["extra", "one | two"]])
        XCTAssertEqual(blocks.last, .paragraph("after"))
    }
    func testIncompleteStreamingTableRemainsTextUntilSeparatorIsValid() {
        let header = "| Name | Value |\n| --"
        XCTAssertFalse(MarkdownDocument.parse(header).contains { if case .table = $0 { return true }; return false })
        guard case .table(let table)? = MarkdownDocument.parse("| Name | Value |\n| --- | --- |\n| first | currently stream").first else { return XCTFail("Expected streamed table") }
        XCTAssertEqual(table.rows, [["first", "currently stream"]])
    }
    func testCodeFencesContainLiteralTableAndPreserveUnfinishedCode() {
        let source = "paragraph with `inline`\n\n```swift\nlet table = \"a|b\"\n| a | b |\n| --- | --- |\n```\n\n~~~sh\necho unfinished"
        let blocks = MarkdownDocument.parse(source)
        XCTAssertEqual(blocks, [.paragraph("paragraph with `inline`"), .code(language: "swift", text: "let table = \"a|b\"\n| a | b |\n| --- | --- |"), .code(language: "sh", text: "echo unfinished")])
    }
    func testParagraphBreaksListsHeadingsQuotesAndDividerDoNotCollapse() {
        let source = "# Heading **strong**\n\nfirst line\nsecond line\n\n- first\n  2. second\n> quote\n> another\n\n---\n\nlast"
        XCTAssertEqual(MarkdownDocument.parse(source), [.heading(1, "Heading **strong**"), .paragraph("first line\nsecond line"), .listItem(marker: "•", text: "first", indentation: 0), .listItem(marker: "2.", text: "second", indentation: 1), .quote("quote\nanother"), .divider, .paragraph("last")])
    }
    func testUnmatchedBacktickDoesNotConsumeLaterColumnSeparators() {
        XCTAssertEqual(MarkdownDocument.tableRow("| `unfinished | right |")?.cells, ["`unfinished", "right"])
        XCTAssertEqual(MarkdownDocument.tableRow("| ``a|`b`` | right |")?.cells, ["``a|`b``", "right"])
        XCTAssertEqual(MarkdownDocument.tableRow(#"| `a\|b` | right |"#)?.cells, ["`a|b`", "right"])
    }
    func testOrdinaryHorizontalRuleIsNotSingleColumnTable() {
        XCTAssertEqual(MarkdownDocument.parse("text\n---\nmore"), [.paragraph("text"), .divider, .paragraph("more")])
        XCTAssertFalse(MarkdownDocument.parse("a | b\n-- | --").contains { if case .table = $0 { return true }; return false })
        XCTAssertFalse(MarkdownDocument.parse("a | b\n--- | --- | ---").contains { if case .table = $0 { return true }; return false })
    }
    func testExistingTextViewChangesTextLinkAndCodeColorsInBothDirections() throws {
        let view = MarkdownTextView()
        let source = "正文 **粗体** `code` [link](https://example.com)"
        let id = ObjectIdentifier(view)
        for appearance in [UIUserInterfaceStyle.light, .dark, .light] {
            view.configure(text: source, style: .body, alignment: .left, strong: false, category: .large, appearance: appearance)
            let traits = UITraitCollection(userInterfaceStyle: appearance)
            let output = try XCTUnwrap(view.attributedText)
            XCTAssertEqual(ObjectIdentifier(view), id)
            XCTAssertTrue(try color(output, at: "正文", key: .foregroundColor).isEqual(AGTheme.nativeText.resolvedColor(with: traits)))
            XCTAssertTrue(try color(output, at: "code", key: .backgroundColor).isEqual(AGTheme.nativeInset.resolvedColor(with: traits)))
            XCTAssertTrue(try XCTUnwrap(view.linkTextAttributes[.foregroundColor] as? UIColor).isEqual(AGTheme.nativeLink.resolvedColor(with: traits)))
            XCTAssertEqual(view.backgroundColor, .clear)
        }
    }
    func testUIKitAppearanceChangeRebuildsExistingAttributedTextWithoutNewSource() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let controller = UIViewController(); window.rootViewController = controller
        let view = MarkdownTextView(); controller.view.addSubview(view); view.frame = CGRect(x: 20, y: 40, width: 335, height: 100)
        window.makeKeyAndVisible(); defer { window.isHidden = true }
        view.configure(text: "正文 `code`", style: .body, alignment: .left, strong: false, category: .large, appearance: .light)
        view.overrideUserInterfaceStyle = .dark
        view.traitCollectionDidChange(UITraitCollection(userInterfaceStyle: .light))
        XCTAssertTrue(try color(view.attributedText, at: "正文", key: .foregroundColor).isEqual(AGTheme.nativeText.resolvedColor(with: .init(userInterfaceStyle: .dark))))
    }
    func testNarrowTextMeasuresMultilineHeightAndDynamicTypeGrows() {
        let view = MarkdownTextView(), text = "Long words remain inside their column and wrap onto another line.\n第二行中文与 `inline code`。"
        view.configure(text: text, style: .body, alignment: .left, strong: false, category: .large, appearance: .dark)
        let normal = view.sizeThatFits(CGSize(width: 130, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertGreaterThan(normal.height, 50)
        view.configure(text: text, style: .body, alignment: .left, strong: false, category: .accessibilityExtraExtraExtraLarge, appearance: .dark)
        let large = view.sizeThatFits(CGSize(width: 130, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertGreaterThan(large.height, normal.height)
        XCTAssertLessThanOrEqual(large.width, 131)
    }
    func testOnlyWebLinksAreInteractive() {
        let view = MarkdownTextView()
        view.configure(text: "[safe](https://example.com) [unsafe](javascript:alert)", style: .body, alignment: .left, strong: false, category: .large, appearance: .dark)
        let output = view.attributedText!
        XCTAssertNotNil(output.attribute(.link, at: (output.string as NSString).range(of: "safe").location, effectiveRange: nil))
        XCTAssertNil(output.attribute(.link, at: (output.string as NSString).range(of: "unsafe").location, effectiveRange: nil))
    }
    private func color(_ value: NSAttributedString, at text: String, key: NSAttributedString.Key) throws -> UIColor {
        let range = (value.string as NSString).range(of: text)
        XCTAssertNotEqual(range.location, NSNotFound)
        return try XCTUnwrap(value.attribute(key, at: range.location, effectiveRange: nil) as? UIColor)
    }
}
