import Foundation

enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(Int, String)
    case listItem(marker: String, text: String, indentation: Int)
    case quote(String)
    case divider
    case code(language: String, text: String)
    case table(MarkdownTable)
}

struct MarkdownTable: Equatable {
    enum Alignment: Equatable { case leading, center, trailing }
    var headers: [String]
    var alignments: [Alignment]
    var rows: [[String]]
}

/// Small deterministic block parser. No HTML execution, network requests or dependencies.
/// Incomplete streamed tables stay ordinary text until a valid header separator arrives.
enum MarkdownDocument {
    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = [], paragraph: [String] = []
        var index = 0
        func flush() { if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] } }
        while index < lines.count {
            let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flush(); index += 1; continue }
            if let fence = fenceStart(line) {
                flush(); index += 1
                var content: [String] = []
                while index < lines.count, !isFenceEnd(lines[index], fence: fence) { content.append(lines[index]); index += 1 }
                if index < lines.count { index += 1 }
                blocks.append(.code(language: fence.language, text: content.joined(separator: "\n"))); continue
            }
            if index + 1 < lines.count, let header = tableRow(line), let delimiter = tableRow(lines[index + 1]),
               header.hasSeparator || delimiter.hasSeparator,
               header.cells.count == delimiter.cells.count,
               let alignments = tableAlignments(delimiter.cells) {
                flush(); index += 2
                var rows: [[String]] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty,
                      let row = tableRow(lines[index]), row.hasSeparator {
                    rows.append(normalize(row.cells, count: header.cells.count)); index += 1
                }
                blocks.append(.table(MarkdownTable(headers: header.cells.map(cellBreaks), alignments: alignments, rows: rows.map { $0.map(cellBreaks) })))
                continue
            }
            let heading = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(heading), trimmed.dropFirst(heading).hasPrefix(" ") {
                flush(); blocks.append(.heading(heading, String(trimmed.dropFirst(heading + 1)))); index += 1; continue
            }
            if let item = listItem(line) { flush(); blocks.append(item); index += 1; continue }
            if trimmed.hasPrefix(">") {
                flush(); var quoted: [String] = []
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    guard next.hasPrefix(">") else { break }
                    let withoutMarker = next.dropFirst(); quoted.append(String(withoutMarker.first == " " ? withoutMarker.dropFirst() : withoutMarker))
                    index += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n"))); continue
            }
            if isDivider(trimmed) { flush(); blocks.append(.divider); index += 1; continue }
            paragraph.append(line); index += 1
        }
        flush(); return blocks
    }

    struct Row { let cells: [String]; let hasSeparator: Bool }
    static func tableRow(_ line: String) -> Row? {
        let characters = Array(line.trimmingCharacters(in: .whitespaces))
        guard !characters.isEmpty else { return nil }
        var cells: [String] = [], cell = "", index = 0, codeFence = 0, hasSeparator = false
        var firstIsSeparator = false, lastIsSeparator = false
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                if characters[index + 1] != "|" { cell.append(character) }
                cell.append(characters[index + 1]); index += 2; lastIsSeparator = false; continue
            }
            if character == "`" {
                var end = index
                while end < characters.count, characters[end] == "`" { end += 1 }
                let count = end - index
                if codeFence == count { codeFence = 0 }
                else if codeFence == 0, hasClosingBackticks(characters, after: end, count: count) { codeFence = count }
                cell += String(repeating: "`", count: count); index = end; lastIsSeparator = false; continue
            }
            if character == "|", codeFence == 0 {
                hasSeparator = true; firstIsSeparator = firstIsSeparator || index == 0
                cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""; lastIsSeparator = true
            } else { cell.append(character); lastIsSeparator = false }
            index += 1
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        if firstIsSeparator { cells.removeFirst() }
        if lastIsSeparator, !cells.isEmpty { cells.removeLast() }
        return cells.isEmpty ? nil : Row(cells: cells, hasSeparator: hasSeparator)
    }
    private static func hasClosingBackticks(_ characters: [Character], after start: Int, count: Int) -> Bool {
        var index = start
        while index < characters.count {
            if characters[index] == "`" {
                let begin = index
                while index < characters.count, characters[index] == "`" { index += 1 }
                if index - begin == count { return true }
            } else { index += 1 }
        }
        return false
    }
    private static func tableAlignments(_ cells: [String]) -> [MarkdownTable.Alignment]? {
        var result: [MarkdownTable.Alignment] = []
        for cell in cells {
            var value = cell[...]
            let left = value.first == ":", right = value.last == ":"
            if left { value = value.dropFirst() }; if right && !value.isEmpty { value = value.dropLast() }
            guard value.count >= 3, value.allSatisfy({ $0 == "-" }) else { return nil }
            result.append(left && right ? .center : right ? .trailing : .leading)
        }
        return result
    }
    private static func normalize(_ cells: [String], count: Int) -> [String] {
        if cells.count <= count { return cells + Array(repeating: "", count: count - cells.count) }
        // Retain malformed extra-cell content in the last column rather than discarding it
        // or changing column positions partway through a streaming table.
        return Array(cells.prefix(count - 1)) + [cells.dropFirst(count - 1).joined(separator: " | ")]
    }
    private static func cellBreaks(_ value: String) -> String {
        value.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
    }
    private struct Fence { let character: Character; let count: Int; let language: String }
    private static func fenceStart(_ line: String) -> Fence? {
        let indentation = line.prefix(while: { $0 == " " }).count
        guard indentation <= 3 else { return nil }
        let trimmed = line.dropFirst(indentation)
        guard let character = trimmed.first, character == "`" || character == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == character }).count
        guard count >= 3 else { return nil }
        let language = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
        guard character != "`" || !language.contains("`") else { return nil }
        return Fence(character: character, count: count, language: language)
    }
    private static func isFenceEnd(_ line: String, fence: Fence) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= fence.count && trimmed.allSatisfy { $0 == fence.character }
    }
    private static func listItem(_ line: String) -> MarkdownBlock? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let indent = min(4, (line.count - trimmed.count) / 2)
        if ["- ", "* ", "+ "].contains(where: trimmed.hasPrefix) { return .listItem(marker: "•", text: String(trimmed.dropFirst(2)), indentation: indent) }
        if let range = trimmed.range(of: #"^\d+[.)] "#, options: .regularExpression) {
            let marker = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
            return .listItem(marker: marker, text: String(trimmed[range.upperBound...]), indentation: indent)
        }
        return nil
    }
    private static func isDivider(_ text: String) -> Bool {
        let value = text.filter { !$0.isWhitespace }
        return value.count >= 3 && [Character("-"), "*", "_"].contains { marker in value.allSatisfy { $0 == marker } }
    }
}
