import AppKit
import Testing
@testable import Typeflux

@Suite("Ask Markdown tables", .serialized, .exclusiveUIState)
@MainActor struct AskMarkdownTableTests {
    private let sample = """
    ## 方案成本

    | 步骤 | 时间 | 大致成本 |
    | :--- | :---: | ---: |
    | **ICP 经营许可证** | 1–2 个月 | 几千到几万元（看地区） |
    | 文网文（网络文化经营许可证） | 1–3 个月 | 几千到几万 |
    | 软件登记 | 1–2 个月 | 几百到几千 |
    | 游戏内容自审、出具合规报告 | 视情况 | 几千 |
    | 提交版号申请 | 排队 1–3 年 | 几乎免费，但时间成本巨大 |
    | 服务器租赁、备案等 | 持续 | 月费 |

    整体下来 **5–15 万 + 1–3 年等待**。
    """

    private func block(_ value: NSAttributedString, at text: String) throws -> NSTextTableBlock {
        let range = (value.string as NSString).range(of: text)
        try #require(range.location != NSNotFound)
        let style = try #require(value.attribute(
            .paragraphStyle,
            at: range.location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        return try #require(style.textBlocks.first as? NSTextTableBlock)
    }

    @Test func `cells have shared table borders header and column alignment`() throws {
        let value = AskMarkdownText.render(sample)
        let header = try block(value, at: "步骤")
        let body = try block(value, at: "ICP")
        let time = try block(value, at: "1–2 个月")
        let cost = try block(value, at: "几千到几万元")
        #expect(header.table === body.table)
        #expect(header.table.numberOfColumns == 3)
        #expect(header.startingRow == 0 && body.startingRow == 1)
        #expect(time.startingColumn == 1 && cost.startingColumn == 2)
        #expect(header.backgroundColor != nil && body.backgroundColor == nil)
        // The rounded frame and row rules are drawn by the cells, not as block borders.
        #expect(body.width(for: .border, edge: .minX) == 0)
        #expect(body.width(for: .padding, edge: .minX) == AskMarkdownTable.horizontalPadding)
        #expect(body.verticalAlignment.rawValue == 0)
        let edges = try #require(header as? AskTableCellBlock).edges
        #expect(edges == .init(top: true, bottom: false, left: true, right: false))
        let lastCost = try #require(block(value, at: "月费") as? AskTableCellBlock).edges
        #expect(lastCost == .init(top: false, bottom: true, left: false, right: true))
        for (text, alignment) in [("步骤", NSTextAlignment.left), ("时间", .center), ("大致成本", .right)] {
            let range = (value.string as NSString).range(of: text)
            let style = try #require(value.attribute(
                .paragraphStyle,
                at: range.location,
                effectiveRange: nil
            ) as? NSParagraphStyle)
            #expect(style.alignment == alignment)
        }
        let after = (value.string as NSString).range(of: "整体下来")
        let style = try #require(value.attribute(
            .paragraphStyle,
            at: after.location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        #expect(style.textBlocks.isEmpty)
    }

    @Test func `inline formatting empty cells and trailing table remain intact`() throws {
        let value = AskMarkdownText
            .render("| Name | Value |\n| --- | --- |\n| **bold** | [link](https://example.com) |\n| | `a\\|b` |")
        #expect(value.string == "Name\nValue\nbold\nlink\n\na|b\n")
        let bold = (value.string as NSString).range(of: "bold")
        let font = try #require(value.attribute(.font, at: bold.location, effectiveRange: nil) as? NSFont)
        #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        let link = (value.string as NSString).range(of: "link")
        #expect(value
            .attribute(.link, at: link.location, effectiveRange: nil) as? URL == URL(string: "https://example.com"))
        let empty = (value.string as NSString).range(of: "\n\na|b").location + 1
        let style = try #require(value.attribute(.paragraphStyle, at: empty, effectiveRange: nil) as? NSParagraphStyle)
        let cell = try #require(style.textBlocks.first as? NSTextTableBlock)
        #expect(cell.startingRow == 2 && cell.startingColumn == 0)
        #expect(try block(value, at: "a|b").startingColumn == 1)
    }

    @Test func `independent tables header only and plain text`() throws {
        let value = AskMarkdownText.render("| First |\n| --- |\n\nBetween\n\n| Second |\n| --- |\n| Row |")
        let first = try block(value, at: "First")
        let second = try block(value, at: "Second")
        #expect(first.table !== second.table)
        #expect(try second.table === block(value, at: "Row").table)
        #expect(first.table.numberOfColumns == 1)
        let plain = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        #expect(AskMarkdownText.render(plain, markdown: false).string == plain)
        #expect(AskMarkdownText.render("").length == 0)
        #expect(AskMarkdownText.render("partial | table").string == "partial | table")
    }

    @Test func `uneven rows become complete table cells`() throws {
        let value = AskMarkdownText.render("| A | B |\n| --- | --- |\n| short |\n| left | right | ignored |")
        #expect(value.string == "A\nB\nshort\n\nleft\nright\n")
        let right = try block(value, at: "right")
        #expect(right.startingRow == 2 && right.startingColumn == 1)
    }
}
