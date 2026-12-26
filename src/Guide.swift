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
