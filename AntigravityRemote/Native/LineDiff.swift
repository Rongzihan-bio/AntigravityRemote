import Foundation

struct LineDiff {
    struct Row: Identifiable, Equatable {
        enum Kind { case context, added, removed }
        let id: Int
        let kind: Kind
        let text: String
        var prefix: String { kind == .added ? "+" : kind == .removed ? "−" : " " }
    }
    /// Bound quadratic work; callers retain full before/after views for larger files.
    static func rows(before: String, after: String) -> [Row]? {
        guard before.utf8.count + after.utf8.count <= 500_000 else { return nil }
        let a = before.components(separatedBy: "\n"), b = after.components(separatedBy: "\n")
        guard a.count <= 4000, b.count <= 4000, a.count * b.count <= 1_000_000 else { return nil }
        let width = b.count + 1
        var lengths = [Int32](repeating: 0, count: (a.count + 1) * width)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lengths[i * width + j] = a[i] == b[j] ? 1 + lengths[(i + 1) * width + j + 1] : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
            }
        }
        var result: [Row] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count && j < b.count && a[i] == b[j] {
                result.append(Row(id: result.count, kind: .context, text: a[i])); i += 1; j += 1
            } else if i < a.count && (j == b.count || lengths[(i + 1) * width + j] >= lengths[i * width + j + 1]) {
                result.append(Row(id: result.count, kind: .removed, text: a[i])); i += 1
            } else {
                result.append(Row(id: result.count, kind: .added, text: b[j])); j += 1
            }
        }
        return result
    }
}
