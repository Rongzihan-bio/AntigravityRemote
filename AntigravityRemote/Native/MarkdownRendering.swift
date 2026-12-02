import SwiftUI

struct NativeMarkdown: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownDocument.parse(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let value): RichInlineText(text: value)
                case .heading(let level, let value):
                    RichInlineText(text: value, style: level == 1 ? .title2 : level == 2 ? .title3 : .headline, strong: true)
                        .padding(.top, level < 3 ? 12 : 4).accessibilityAddTraits(.isHeader)
                case .listItem(let marker, let value, let indentation):
                    HStack(alignment: .top, spacing: 10) {
                        Text(marker).font(AGTheme.mono(.body)).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
                        RichInlineText(text: value)
                    }.padding(.leading, CGFloat(indentation) * 12 + 4)
                case .quote(let value):
                    HStack(spacing: 12) {
                        Rectangle().fill(AGTheme.accent.opacity(0.6)).frame(width: 3)
                        RichInlineText(text: value)
                    }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
                case .divider: Rectangle().fill(AGTheme.border).frame(height: 1).padding(.vertical, 8)
                case .code(let language, let value): CodeBlock(code: value, language: language)
                case .table(let table): MarkdownTableView(table: table)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(AGTheme.text)
    }
}

struct MarkdownTableView: View {
    let table: MarkdownTable
    @ScaledMetric(relativeTo: .body) private var columnScale: CGFloat = 1
    @State private var viewportWidth: CGFloat = 320
    private var widths: [CGFloat] {
        table.headers.indices.map { column in
            let samples = [table.headers[column]] + table.rows.prefix(30).compactMap { column < $0.count ? $0[column] : nil }
            let longest = samples.map { $0.count }.max() ?? 0
            // The same width is used by every row; long text grows vertically inside its cell.
            return min(CGFloat(min(220, max(132, 80 + min(longest, 24) * 6))) * columnScale, max(68, viewportWidth))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    tableRow(table.headers, header: true, index: -1)
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                        tableRow(row, header: false, index: index)
                    }
                }.background(AGTheme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(AGTheme.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 3)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geometry in Color.clear.preference(key: MarkdownTableWidth.self, value: geometry.size.width) })
                .onPreferenceChange(MarkdownTableWidth.self) { width in
                    if width.isFinite, width > 0, abs(viewportWidth - width) > 0.5 { viewportWidth = width }
                }
            Text("左右滑动查看表格").font(.caption2).foregroundStyle(AGTheme.secondary)
                .accessibilityHidden(true)
        }.accessibilityElement(children: .contain).accessibilityLabel("表格，共 \(table.headers.count) 列，\(table.rows.count) 行数据")
    }
    private func tableRow(_ cells: [String], header: Bool, index: Int) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(table.headers.indices, id: \.self) { column in
                let value = column < cells.count ? cells[column] : ""
                RichInlineText(text: value, alignment: table.alignments[column].textAlignment, strong: header)
                    .frame(width: max(44, widths[column] - 24), alignment: table.alignments[column].viewAlignment)
                    .padding(.horizontal, 12).padding(.vertical, 11)
                    .accessibilityLabel(header ? "列标题，" + value : (table.headers[column].isEmpty ? "第 \(column + 1) 列" : table.headers[column]) + "，" + (value.isEmpty ? "空" : value))
                    .accessibilityAddTraits(header ? .isHeader : [])
                    .accessibilityIdentifier("markdown-table-\(index)-\(column)")
            }
        }
        .background(header ? AGTheme.inset : index.isMultiple(of: 2) ? AGTheme.surface : AGTheme.inset.opacity(0.4))
        .overlay(alignment: .bottom) { Rectangle().fill(AGTheme.border).frame(height: 1) }
    }
}

private struct MarkdownTableWidth: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private extension MarkdownTable.Alignment {
    var textAlignment: NSTextAlignment { switch self { case .leading: return .left; case .center: return .center; case .trailing: return .right } }
    var viewAlignment: SwiftUI.Alignment { switch self { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing } }
}

/// UITextView keeps selection and accessible links. Both SwiftUI environment changes
/// and UIKit trait changes rebuild semantic attributes on the existing mounted view.
struct RichInlineText: UIViewRepresentable {
    let text: String
    var style: UIFont.TextStyle = .body
    var alignment: NSTextAlignment = .left
    var strong = false
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.colorScheme) private var scheme
    func makeUIView(context: Context) -> MarkdownTextView { MarkdownTextView() }
    func updateUIView(_ view: MarkdownTextView, context: Context) {
        view.configure(text: text, style: style, alignment: alignment, strong: strong,
                       category: sizeCategory.uiCategory, appearance: scheme == .dark ? .dark : .light)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MarkdownTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}

final class MarkdownTextView: UITextView {
    private var source = ""
    private var parsed = AttributedString("")
    private var fontStyle: UIFont.TextStyle = .body
    private var paragraphAlignment: NSTextAlignment = .left
    private var strong = false
    private var category: UIContentSizeCategory = .large
    private var configured = false
    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        isEditable = false; isScrollEnabled = false; backgroundColor = .clear
        textContainerInset = .zero; self.textContainer.lineFragmentPadding = 0
        self.textContainer.lineBreakMode = .byWordWrapping
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }
    convenience init() { self.init(frame: .zero, textContainer: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, style: UIFont.TextStyle, alignment: NSTextAlignment, strong: Bool,
                   category: UIContentSizeCategory, appearance: UIUserInterfaceStyle) {
        if !configured || source != text {
            source = text
            parsed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        }
        fontStyle = style; paragraphAlignment = alignment; self.strong = strong; self.category = category
        configured = true
        overrideUserInterfaceStyle = appearance
        rebuildAttributes()
    }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if configured, previousTraitCollection == nil || traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) ||
            traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory {
            rebuildAttributes()
        }
    }
    private func rebuildAttributes() {
        let traits = UITraitCollection(traitsFrom: [traitCollection,
            UITraitCollection(preferredContentSizeCategory: category), UITraitCollection(userInterfaceStyle: overrideUserInterfaceStyle)])
        let output = NSMutableAttributedString(string: "")
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 5; paragraph.alignment = paragraphAlignment
        paragraph.lineBreakMode = .byWordWrapping
        let baseSize: CGFloat
        switch fontStyle { case .title2: baseSize = 22; case .title3: baseSize = 20; default: baseSize = 17 }
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            let weight: UIFont.Weight = strong || intent.contains(.stronglyEmphasized) ? .semibold : .regular
            let base = intent.contains(.code) ? UIFont.monospacedSystemFont(ofSize: baseSize - 1, weight: weight) : UIFont.systemFont(ofSize: baseSize, weight: weight)
            let font = UIFontMetrics(forTextStyle: fontStyle).scaledFont(for: base, compatibleWith: traits)
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: AGTheme.nativeText.resolvedColor(with: traits), .paragraphStyle: paragraph]
            if intent.contains(.emphasized), let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                attributes[.font] = UIFont(descriptor: descriptor, size: font.pointSize)
            }
            if intent.contains(.code) { attributes[.backgroundColor] = AGTheme.nativeInset.resolvedColor(with: traits) }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link, ["http", "https"].contains(link.scheme?.lowercased() ?? "") { attributes[.link] = link }
            output.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        let selection = selectedRange
        if attributedText?.isEqual(to: output) != true {
            attributedText = output
            if selection.location != NSNotFound, NSMaxRange(selection) <= output.length { selectedRange = selection }
            invalidateIntrinsicContentSize(); setNeedsLayout()
        }
        linkTextAttributes = [.foregroundColor: AGTheme.nativeLink.resolvedColor(with: traits), .underlineStyle: NSUnderlineStyle.single.rawValue]
        tintColor = AGTheme.nativeLink.resolvedColor(with: traits)
    }
}

private extension ContentSizeCategory {
    var uiCategory: UIContentSizeCategory {
        switch self {
        case .extraSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .extraLarge: return .extraLarge
        case .extraExtraLarge: return .extraExtraLarge
        case .extraExtraExtraLarge: return .extraExtraExtraLarge
        case .accessibilityMedium: return .accessibilityMedium
        case .accessibilityLarge: return .accessibilityLarge
        case .accessibilityExtraLarge: return .accessibilityExtraLarge
        case .accessibilityExtraExtraLarge: return .accessibilityExtraExtraLarge
        case .accessibilityExtraExtraExtraLarge: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}
