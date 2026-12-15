import Foundation
import Testing
@testable import SharedCore

@Test func markdownBlocksPreserveLayoutAndLiteralCode() {
    let parsed = MessageMarkdown("# Title\n\n**Bold** and *italic*\n\n- One\n2. Two\n\n```swift\nlet value = \"**literal**\"\n```\n> Quote\n---")
    #expect(parsed.blocks.map(\.kind) == [.heading(1), .paragraph, .listItem("•", indent: 0), .listItem("2.", indent: 0), .code("swift"), .quote, .divider])
    #expect(parsed.blocks[4].text == "let value = \"**literal**\"")
}

@Test func inlineEmphasisDoesNotDisplayMarkdownMarkers() throws {
    let attributed = try AttributedString(markdown: "***Emphasis*** and **bold** and `code`", options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    #expect(String(attributed.characters) == "Emphasis and bold and code")
    #expect(attributed.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    #expect(attributed.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
}

@Test func unclosedFenceAndBlankMessagesAreHandled() {
    #expect(MessageMarkdown("").blocks.isEmpty)
    let parsed = MessageMarkdown("~~~text\n# This is code\n\n**literal**")
    #expect(parsed.blocks.count == 1)
    #expect(parsed.blocks[0].kind == .code("text"))
    #expect(parsed.blocks[0].text == "# This is code\n\n**literal**")
}

@Test func tablesSupportAlignmentAndInlineFormatting() throws {
    let parsed = MessageMarkdown("Before\n\n| Name | Count | Status |\n| :--- | ---: | :---: |\n| **First** | 12 | `ready` |\n| Second | 3 | done |\n\nAfter")
    #expect(parsed.blocks.count == 3)
    guard case .table(let table) = parsed.blocks[1].kind else { Issue.record("Missing table"); return }
    #expect(table.headers == ["Name", "Count", "Status"])
    #expect(table.alignments == [.left, .right, .center])
    #expect(table.rows == [["**First**", "12", "`ready`"], ["Second", "3", "done"]])
}

@Test func tablesWithoutOuterPipesPadShortRowsAndIgnoreExtraCells() {
    let parsed = MessageMarkdown("A | B\n--- | ---\nOne |\nTwo | Three | Four")
    guard case .table(let table) = parsed.blocks.first?.kind else { Issue.record("Missing table"); return }
    #expect(table.rows == [["One", ""], ["Two", "Three"]])
}

@Test func escapedPipesDoNotCreateColumns() {
    let parsed = MessageMarkdown(#"| A\|B | Code |"# + "\n| --- | --- |\n" + #"| x\|y | `a\|b` |"#)
    guard case .table(let table) = parsed.blocks.first?.kind else { Issue.record("Missing table"); return }
    #expect(table.headers == ["A|B", "Code"])
    #expect(table.rows == [["x|y", "`a|b`"]])
}

@Test func invalidTablesAndFencedPipesStayLiteral() {
    let invalid = MessageMarkdown("A | B\n--- | invalid\n1 | 2")
    #expect(invalid.blocks.allSatisfy { if case .table = $0.kind { false } else { true } })
    let code = MessageMarkdown("```\n| A | B |\n| --- | --- |\n```")
    #expect(code.blocks.count == 1)
    #expect(code.blocks.first?.kind == .code(""))
}
