import Foundation

/// Basic chat Markdown block layout. Inline formatting is handled by Apple's
/// AttributedString parser in each platform's view; code is always literal.
public struct MessageMarkdown: Sendable, Equatable {
    public struct Table: Sendable, Equatable {
        public enum Alignment: Sendable { case left, center, right }
        public let headers: [String]
        public let rows: [[String]]
        public let alignments: [Alignment]
    }
    public struct Block: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case paragraph, heading(Int), listItem(String, indent: Int), quote, code(String), divider, table(Table)
        }
        public let kind: Kind
        public let text: String
    }
    public let blocks: [Block]

    public init(_ source: String) {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String] = []
        var fence: (character: Character, count: Int, language: String)?
        func flush() {
            if !paragraph.isEmpty {
                blocks.append(Block(kind: .paragraph, text: paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var consumedThrough = -1
        for (index, line) in lines.enumerated() {
            if index <= consumedThrough { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let opened = fence {
                if trimmed.first == opened.character,
                   trimmed.prefix(while: { $0 == opened.character }).count >= opened.count,
                   trimmed.allSatisfy({ $0 == opened.character }) {
                    blocks.append(Block(kind: .code(opened.language), text: code.joined(separator: "\n")))
                    code.removeAll(); fence = nil
                } else { code.append(line) }
                continue
            }
            if let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix(while: { $0 == first }).count
                if count >= 3 {
                    flush()
                    fence = (first, count, String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces))
                    continue
                }
            }
            if index + 1 < lines.count, let header = Self.cells(line),
               let alignments = Self.separator(lines[index + 1]), header.count == alignments.count {
                flush()
                var rows: [[String]] = []
                var next = index + 2
                while next < lines.count, let cells = Self.cells(lines[next]) {
                    // GFM pads short rows and ignores surplus cells.
                    rows.append(Array((cells + Array(repeating: "", count: header.count)).prefix(header.count)))
                    next += 1
                }
                let table = Table(headers: header, rows: rows, alignments: alignments)
                blocks.append(Block(kind: .table(table), text: ""))
                consumedThrough = next - 1
                continue
            }
            if trimmed.isEmpty { flush(); continue }
            let hashes = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flush()
                blocks.append(Block(kind: .heading(hashes), text: String(trimmed.dropFirst(hashes + 1))))
            } else if ["*", "-", "_"].contains(String(trimmed.first!)),
                      trimmed.filter({ !$0.isWhitespace }).count >= 3,
                      trimmed.allSatisfy({ $0.isWhitespace || $0 == trimmed.first! }) {
                flush(); blocks.append(Block(kind: .divider, text: ""))
            } else if trimmed.hasPrefix(">") {
                flush(); blocks.append(Block(kind: .quote, text: String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else if let range = trimmed.range(of: #"^(?:[-+*]|[0-9]+[.)])\s+"#, options: .regularExpression) {
                flush()
                let prefix = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
                let marker = ["-", "*", "+"].contains(prefix) ? "•" : prefix
                let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                blocks.append(Block(kind: .listItem(marker, indent: min(indent, 16)), text: String(trimmed[range.upperBound...])))
            } else { paragraph.append(line) }
        }
        if let opened = fence { blocks.append(Block(kind: .code(opened.language), text: code.joined(separator: "\n"))) }
        flush()
        self.blocks = blocks
    }
    /// Split on unescaped pipes. Keep other Markdown escapes intact so the
    /// platform inline parser can still render emphasis and code correctly.
    private static func cells(_ line: String, requirePipe: Bool = true) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        var hasPipe = false
        var trailingPipe = false
        for character in trimmed {
            trailingPipe = false
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""
                hasPipe = true; trailingPipe = true
            } else { cell.append(character) }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        guard hasPipe || !requirePipe else { return nil }
        if trimmed.hasPrefix("|") { cells.removeFirst() }
        if trailingPipe { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }

    private static func separator(_ line: String) -> [Table.Alignment]? {
        guard let cells = cells(line, requirePipe: false) else { return nil }
        var alignments: [Table.Alignment] = []
        for cell in cells {
            guard cell.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil else { return nil }
            alignments.append(cell.hasPrefix(":") && cell.hasSuffix(":") ? .center : cell.hasSuffix(":") ? .right : .left)
        }
        return alignments
    }

}
