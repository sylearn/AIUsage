import Foundation
import Yams

/// 只改 YAML 文件里的一个键，其余文字（注释、空行、排版）一个字都不动。Hermes 的 config.yaml 有大量说明注释，
/// 整份重新序列化会把它们全丢掉。改完重新解析，与预期不一致就放弃，不写出含义不同的文件。
enum YAMLPatch {
    static func compose(_ text: String) throws -> Node {
        do { return try Yams.compose(yaml: text) ?? [:] } catch { throw LibraryIssue.invalid }
    }

    /// value 为 nil 表示删除这个键。中间的键不存在时会一并建立。
    static func setting(_ path: [String], to value: Node?, in text: String) throws -> String {
        precondition(!path.isEmpty)
        let root = try compose(text)
        guard root.mapping != nil else { throw LibraryIssue.invalid }
        let expected = replacing(path[...], with: value, in: root)
        if expected == root { return text }

        var lines = text.components(separatedBy: "\n")
        // 沿路径找到最深的、写成多行形式的那一层；`providers: {}` 这种单行写法要在它的上一层整体替换。
        var parent = root, start = 0, end = lines.count, depth = 0
        var column = 0
        // 删掉一层里唯一的键时，这一层会变成空的 `{}`，要连它的键一起改写。
        let last = value == nil && path.count > 1 && root.value(at: path.dropLast()[...])?.mapping?.count == 1 ? path.count - 2 : path.count - 1
        while depth < last, let entry = block(path[depth], in: parent, end: end, lines: lines),
              let child = parent[path[depth]], child.mapping?.isEmpty == false, isBlock(child, below: entry) {
            parent = child
            start = entry.lines.lowerBound; end = entry.lines.upperBound
            column = child.mapping!.first!.key.mark.map { $0.column - 1 } ?? 0
            depth += 1
        }
        let key = path[depth]
        // 删空的一层没有必要留着写成 `providers: {}`，但也不能动用户自己写的空层；所以只在这一层原本就有内容时替换。
        let replacement = expected.value(at: path[...depth])
        if let entry = block(key, in: parent, end: end, lines: lines) {
            lines.replaceSubrange(entry.lines, with: try replacement.map { try render(key, $0, column: column) } ?? [])
        } else if let replacement {
            let position = parent.mapping?.compactMap { block($0.key.string ?? "", in: parent, end: end, lines: lines)?.lines.upperBound }.max()
                ?? contentEnd(from: start, to: end, lines: lines)
            lines.insert(contentsOf: try render(key, replacement, column: column), at: position)
        }
        let result = lines.joined(separator: "\n")
        guard try compose(result) == expected else { throw LibraryIssue.invalid }
        return result
    }

    private struct Entry { let lines: Range<Int>, column: Int }

    /// 一个键连同它的值占用的行；后面的空行和注释多半属于下一个键，不算在内。
    private static func block(_ key: String, in parent: Node, end: Int, lines: [String]) -> Entry? {
        guard let mapping = parent.mapping, let index = mapping.firstIndex(where: { $0.key.string == key }),
              let mark = mapping[index].key.mark else { return nil }
        let next = mapping.compactMap { $0.key.mark?.line }.filter { $0 > mark.line }.min().map { $0 - 1 } ?? end
        return Entry(lines: mark.line - 1..<contentEnd(from: mark.line - 1, to: next, lines: lines), column: mark.column - 1)
    }

    private static func contentEnd(from start: Int, to end: Int, lines: [String]) -> Int {
        var end = min(end, lines.count)
        while end > start + 1 {
            let line = lines[end - 1].trimmingCharacters(in: .whitespaces)
            guard line.isEmpty || line.hasPrefix("#") || line == "..." || line == "---" else { break }
            end -= 1
        }
        // 空文件或全是注释时接在末尾。
        if end == start + 1, lines[start].trimmingCharacters(in: .whitespaces).isEmpty, lines.count == 1 { return 0 }
        return end
    }

    private static func isBlock(_ node: Node, below entry: Entry) -> Bool {
        guard let first = node.mapping?.first?.key.mark else { return false }
        return first.line - 1 > entry.lines.lowerBound && first.column - 1 > entry.column
    }

    private static func render(_ key: String, _ value: Node, column: Int) throws -> [String] {
        guard let text = try? Yams.serialize(node: [Node(key): value]) else { throw LibraryIssue.invalid }
        let indent = String(repeating: " ", count: column)
        return text.trimmingCharacters(in: .newlines).components(separatedBy: "\n").map { $0.isEmpty ? $0 : indent + $0 }
    }

    private static func replacing(_ path: ArraySlice<String>, with value: Node?, in node: Node) -> Node {
        guard let key = path.first else { return value ?? node }
        var mapping = node.mapping ?? [:]
        if path.count == 1 {
            mapping[Node(key)] = value
        } else if value != nil || mapping[Node(key)] != nil {
            mapping[Node(key)] = replacing(path.dropFirst(), with: value, in: mapping[Node(key)] ?? [:])
        }
        return .mapping(mapping)
    }
}

private extension Node {
    func value(at path: ArraySlice<String>) -> Node? {
        path.reduce(Optional(self)) { $0?.mapping?[Node($1)] }
    }
}
