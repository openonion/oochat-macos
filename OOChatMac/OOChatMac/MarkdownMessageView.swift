import SwiftUI
import SharedCore

struct MarkdownMessageView: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MessageMarkdown(text).blocks.enumerated()), id: \.offset) { _, block in
                switch block.kind {
                case .paragraph:
                    inline(block.text)
                case .heading(let level):
                    inline(block.text).font(level == 1 ? .title2 : level == 2 ? .title3 : .headline).fontWeight(.semibold)
                case .listItem(let marker, let indent):
                    HStack(alignment: .top, spacing: 8) {
                        Text(verbatim: marker).monospacedDigit()
                        inline(block.text)
                    }.padding(.leading, CGFloat(indent) * 4)
                case .quote:
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3)
                        inline(block.text).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                case .table(let table):
                    MarkdownTableView(table: table)
                case .divider:
                    Divider()
                case .code(let language):
                    VStack(alignment: .leading, spacing: 8) {
                        if !language.isEmpty { Text(verbatim: language).font(.caption).foregroundStyle(.secondary) }
                        ScrollView(.horizontal) {
                            Text(verbatim: block.text).font(.system(.callout, design: .monospaced))
                                .fixedSize(horizontal: true, vertical: false).padding(.bottom, 4)
                        }
                    }.padding(12).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ source: String) -> Text {
        let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(parsed ?? AttributedString(source))
    }
}

#Preview {
    MarkdownMessageView(text: "# Reply\n\n**Bold**, *italic*, and `inline code`.\n\n- First item\n- Second item\n\n```swift\nlet value = \"**literal**\"\n```")
        .padding()
}

private struct MarkdownTableView: View {
    let table: MessageMarkdown.Table
    var body: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(table.headers.indices, id: \.self) { column in
                        cell(table.headers[column], column: column, header: true)
                    }
                }.background(.quaternary.opacity(0.5))
                ForEach(table.rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(table.headers.indices, id: \.self) { column in
                            cell(table.rows[row][column], column: column, header: false)
                        }
                    }.background(row.isMultiple(of: 2) ? Color.clear : Color.secondary.opacity(0.04))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(.bottom, 4)
        }
        .accessibilityLabel("Table")
    }

    private func cell(_ source: String, column: Int, header: Bool) -> some View {
        let alignment: Alignment = switch table.alignments[column] {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
        let parsed = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)
        return Text(parsed)
            .fontWeight(header ? .semibold : .regular)
            .multilineTextAlignment(table.alignments[column] == .right ? .trailing : table.alignments[column] == .center ? .center : .leading)
            .frame(minWidth: 110, maxWidth: 260, alignment: alignment)
            .padding(12)
            .frame(maxHeight: .infinity, alignment: .top)
            .overlay(Rectangle().strokeBorder(.quaternary, lineWidth: 0.5))
    }
}

#Preview("Markdown table") {
    MarkdownMessageView(text: "| Feature | Mac | iOS |\n| :--- | :---: | ---: |\n| **Chat** | Ready | Ready |\n| Code | `Swift` | `Swift` |")
        .padding().frame(width: 360)
}
