import SwiftUI

// The in-app manual and the editable text downloads use the same resources.
// Blank lines separate sections. A tab separates a command from its keys.
struct Manual {
    struct Line {
        let label: String
        let keys: String?
        init(_ text: Substring) {
            let columns = text.split(separator: "\t", maxSplits: 1)
            label = String(columns[0])
            keys = columns.count == 2 ? String(columns[1]) : nil
        }
    }
    let blocks: [[Line]]
    init(language: String) {
        #if TESTING
            let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("Guides")
        #else
            let folder = Bundle.main.resourceURL!.appendingPathComponent("Guides")
        #endif
        let file = folder.appendingPathComponent(language + ".txt")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        blocks = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n").map { $0.split(separator: "\n").map(Line.init) }
    }
    static let chinese = Manual(language: "zh-Hans")
    static let englishGuide = Manual(language: "en")
}

struct Guide: View {
    @ObservedObject var book: Book
    private func row(_ line: Manual.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(line.label).fixedSize(horizontal: false, vertical: true)
            if let keys = line.keys {
                Spacer(minLength: 0)
                Text(keys).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary.opacity(0.75))
                    .fixedSize()
            }
        }
    }
    private func heading(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 17, weight: .semibold))
            Divider()
        }
    }
    private func section(_ lines: [Manual.Line]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            row(lines[0]).font(.system(size: 14, weight: .semibold))
            ForEach(1..<lines.count, id: \.self) { i in row(lines[i]) }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }
    var body: some View {
        let data = (english ? Manual.englishGuide : Manual.chinese).blocks
        ScrollView {
            if !data.isEmpty && data[0].count == 2 && data.allSatisfy({ !$0.isEmpty }) {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(data[0][0].label).font(Font(PageType.font(30)))
                        Text(data[0][1].label).foregroundStyle(.secondary)
                    }
                    ForEach(1..<data.count, id: \.self) { i in
                        if data[i].count == 1 { heading(data[i][0].label) }
                        else { section(data[i]) }
                    }
                }.font(.system(size: 14)).lineSpacing(4).frame(maxWidth: 620, alignment: .leading).padding(.horizontal, 30).padding(.vertical, 24)
            } else {
                Text(tr("手册无法读取。", "The guide is unavailable."))
            }
        }.background(Color(nsColor: .textBackgroundColor))
    }
}

// Literal examples can be selected and pasted directly into a note.
struct MarkdownReference: View {
    @AppStorage("InterfaceLanguage", store: preferences) private var language = "zh-Hans"
    var body: some View {
        let en = language == "en"
        let word = en ? "text" : "文字"
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                group(en ? "Text" : "文字", [
                    (en ? "Bold" : "粗体", "**\(word)**"),
                    (en ? "Italic" : "斜体", "*\(word)*"),
                    (en ? "Highlight" : "高亮", "==\(word)=="),
                    (en ? "Inline code" : "行内代码", "`code`"),
                    (en ? "Link" : "链接", en ? "[Site](https://example.org)" : "[网站](https://example.org)")
                ])
                group(en ? "Paragraphs" : "段落", [
                    (en ? "Heading" : "标题", en ? "# Heading" : "# 标题"),
                    (en ? "List" : "列表", en ? "- Item" : "- 项目"),
                    (en ? "Quote" : "引用", "> \(word)"),
                    (en ? "Divider" : "分隔线", "---"),
                    (en ? "Code block" : "代码块", "```\ncode\n```")
                ])
                group(en ? "Math & tables" : "公式与表格", [
                    (en ? "Inline math" : "行内公式", "$x^2$"),
                    (en ? "Display math" : "独立公式", "$$E=mc^2$$"),
                    (en ? "Table" : "表格", "| A | B |\n|---|---|\n| 1 | 2 |")
                ])
                group(en ? "Enter flashcards" : "Enter 闪卡", [
                    (en ? "Blank" : "填空", en ? "[answer]   【answer】" : "[答案]   【答案】")
                ])
            }
            .padding(.horizontal, 28).padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.background(Color(nsColor: .textBackgroundColor))
    }
    private func group(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Divider()
            ForEach(rows.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(verbatim: rows[index].0).foregroundStyle(.secondary)
                        .frame(width: 106, alignment: .leading)
                    Text(verbatim: rows[index].1).font(.system(size: 14, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }.font(.system(size: 14))
    }
}
