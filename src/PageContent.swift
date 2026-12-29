import SwiftUI
import SwiftMath

enum Formula {
    private final class Glyph: NSObject {
        let image: NSImage
        let descent: CGFloat
        init(_ image: NSImage, _ descent: CGFloat) { self.image = image; self.descent = descent }
    }
    private static let images: NSCache<NSString, Glyph> = {
        let cache = NSCache<NSString, Glyph>()
        cache.countLimit = 96
        cache.totalCostLimit = 8_000_000
        return cache
    }()
    static func typeset(_ expression: String, size: CGFloat, display: Bool, color: NSColor) -> Text? {
        let key = "\(size):\(display):\(color):\(expression)" as NSString
        var glyph = images.object(forKey: key)
        if glyph == nil {
            guard !expression.isEmpty, expression.utf8.count < 4096 else { return nil }
            var math = MathImage(latex: expression, fontSize: size, textColor: color, labelMode: display ? .display : .text)
            let (_, image, info) = math.asImage()
            guard let image, let info, image.size.width > 0, image.size.height > 0,
                  image.size.width < 8192, image.size.height < 2048 else { return nil }
            glyph = Glyph(image, info.descent)
            images.setObject(glyph!, forKey: key, cost: Int(image.size.width * image.size.height * 16))
        }
        guard let glyph else { return nil }
        return Text(Image(nsImage: glyph.image)).baselineOffset(-glyph.descent).accessibilityLabel(Text(expression))
    }
    static func line(_ value: AttributedString, size: CGFloat, dark: Bool) -> Text {
        guard value.characters.contains("$") else { return Text(value) }
        let s = String(value.characters)
        var start = value.startIndex, result = Text("")
        for m in Markdown.math.matches(in: s, range: NSRange(location: 0, length: s.utf16.count)) {
            guard let raw = Range(m.range, in: s), let r = Range(raw, in: value),
                  value[r].inlinePresentationIntent != .code else { continue }
            let display = m.range(at: 1).location != NSNotFound
            let expression = (s as NSString).substring(with: m.range(at: display ? 1 : 2))
            let color: NSColor = value[r].foregroundColor == nil ? (dark ? .white : .black) : .red
            guard let symbol = typeset(expression, size: size, display: display, color: color) else { continue }
            let before = Text(AttributedString(value[start..<r.lowerBound]))
            result = Text("\(result)\(before)\(symbol)")
            start = r.upperBound
        }
        let tail = Text(AttributedString(value[start...]))
        return Text("\(result)\(tail)")
    }
}

// Preserve text attributes, including the exact positions of blanks and answers.
struct PageBlock: Equatable {
    var text: AttributedString
    var rows: [[AttributedString]] = []
    var align: [Alignment] = []
    static func cells(_ line: AttributedString) -> [AttributedString] {
        var part = line.characters[...]
        while part.first?.isWhitespace == true { part = part.dropFirst() }
        while part.last?.isWhitespace == true { part = part.dropLast() }
        if part.first == "|" { part = part.dropFirst() }
        if part.last == "|" { part = part.dropLast() }
        return part.split(separator: "|", omittingEmptySubsequences: false).map { slice in
            var cell = slice
            while cell.first?.isWhitespace == true { cell = cell.dropFirst() }
            while cell.last?.isWhitespace == true { cell = cell.dropLast() }
            return AttributedString(line[cell.startIndex..<cell.endIndex])
        }
    }
    static func table(_ lines: [AttributedString], at i: Int) -> PageBlock? {
        guard i+1 < lines.count, lines[i].characters.contains("|"), lines[i+1].characters.contains("|"),
              lines[i].inlinePresentationIntent != .code else { return nil }
        let spec = cells(lines[i+1]).map { String($0.characters) }
        let header = cells(lines[i])
        guard !spec.isEmpty, spec.count == header.count, spec.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#,options:.regularExpression) != nil }) else { return nil }
        var table = PageBlock(text: lines[i], rows: [header])
        table.align = spec.map { $0.last == ":" ? ($0.first == ":" ? .center : .trailing) : .leading }
        for body in lines.dropFirst(i+2) {
            guard body.characters.contains("|") else { break }
            let row = cells(body)
            guard row.count == header.count else { break }
            table.rows.append(row)
        }
        return table
    }
    static func split(_ text: AttributedString, markdown: Bool) -> [PageBlock] {
        let lines = text.characters.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
            .map { AttributedString(text[$0.startIndex..<$0.endIndex]) }
        var blocks = [PageBlock](), i = 0
        while i < lines.count {
            if markdown, let table = table(lines, at: i) {
                blocks.append(table)
                i += table.rows.count + 1
            } else { blocks.append(PageBlock(text: lines[i])); i += 1 }
        }
        return blocks
    }
}

struct PageLine: View, Equatable {
    let block: PageBlock
    let size: CGFloat
    let dark: Bool
    let markdown: Bool
    private func text(_ line: AttributedString) -> Text {
        markdown ? Formula.line(line, size: size, dark: dark) : Text(line)
    }
    @ViewBuilder var content: some View {
        if !block.rows.isEmpty {
            ScrollView(.horizontal) {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(block.rows.indices, id: \.self) { i in
                        GridRow {
                            ForEach(block.align.indices, id: \.self) { j in
                                text(block.rows[i][j]).bold(i == 0).fixedSize(horizontal: false, vertical: true)
                                    .frame(minWidth: 56, maxWidth: 260, alignment: block.align[j]).padding(9)
                            }
                        }
                        if i+1 < block.rows.count { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
            }
        } else if markdown, block.text.inlinePresentationIntent != .code, block.text.characters.elementsEqual("---") {
            Capsule().fill(.secondary.opacity(0.42)).frame(width: size * 4.8, height: 1)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
        } else if markdown, block.text.characters.starts(with: "│ ") {
            text(AttributedString(block.text[block.text.characters.dropFirst(2).startIndex...]))
                .padding(.leading, 15).padding(.vertical, 3)
                .overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.50)).frame(width: 2) }
        } else if markdown, block.text.characters.starts(with: "$$"), block.text.characters.last == "$" {
            ScrollView(.horizontal) { text(block.text).fixedSize().padding(.vertical, 6) }
        } else { text(block.text) }
    }
    var body: some View {
        content.font(Font(PageType.font(size))).lineSpacing(size * 0.35)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: PageLayout.minimumLine, alignment: .leading)
    }
}

extension PageBlock {
    private func target(_ answer: Bool) -> Range<AttributedString.Index>? {
        if answer { return text.runs.last { $0.foregroundColor != nil && $0.foregroundColor != .gray }?.range }
        return text.runs.first { $0.foregroundColor == .gray }?.range
    }
    var containsBlank: Bool { target(false) != nil || rows.joined().contains { PageBlock(text: $0).containsBlank } }
    var containsAnswer: Bool { target(true) != nil || rows.joined().contains { PageBlock(text: $0).containsAnswer } }
    func prefix(answer: Bool) -> PageBlock {
        guard rows.isEmpty, let range = target(answer) else { return self }
        return PageBlock(text: AttributedString(text[..<range.upperBound]))
    }
}
