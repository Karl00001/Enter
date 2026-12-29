import SwiftUI

// Style a copy after masking, so source offsets and review colors stay intact.
enum Markdown {
    // Single-line plain text is already in its final form.
    static func needsStyling(_ text: String) -> Bool {
        var bracket = false
        for byte in text.utf8 {
            switch byte {
            // Include markup inside answers, even before it is revealed.
            // C2 and E2 may introduce Unicode newlines.
            case 10...13, 35, 36, 61, 124, 42, 43, 45, 62, 96, 0xc2, 0xe2: return true
            case 40 where bracket: return true
            default: break
            }
            bracket = byte == 93
        }
        return false
    }
    static let math = try! NSRegularExpression(pattern: #"(?<!\\)\$\$([\s\S]+?)\$\$|(?<![\\$])\$(?![\s$])([^\n$]+?)(?<!\s)\$(?!\$)"#)
    private static let protected = try! NSRegularExpression(pattern: #"(?m)```[\s\S]*?(?:```|\z)|`[^`\r\n]+`|!?\[[^\]\n]*\]\([^\n)]*\)|^\s*[-+*]\s+\[[ xX]\]|\\\[[^\]\n]*\]"#)
    static func excludingMarkup(_ spans: [NSRange], in text: String) -> [NSRange] {
        guard !spans.isEmpty else { return [] }
        let all = NSRange(location: 0, length: text.utf16.count)
        var ignored = protected.matches(in: text, range: all)
        if text.contains("$") { ignored += math.matches(in: text, range: all); ignored.sort { $0.range.location < $1.range.location } }
        var i = 0
        return spans.filter { span in
            while i < ignored.count && NSMaxRange(ignored[i].range) <= span.location { i += 1 }
            return i == ignored.count || ignored[i].range.location > span.location
        }
    }
    private static let inline = try! NSRegularExpression(pattern: #"`([^`]+)`|!?\[([^\]]+)\]\(([^)]+)\)|\*\*(.+?)\*\*|\*([^*]+)\*|==(.+?)==|(\$\$[^\n]+?\$\$|\$[^$\n]+?\$)"#)
    // Keep all source characters and UTF-16 positions intact for editing and undo.
    static func decorate(_ storage: NSTextStorage, base: NSFont, edit: NSRange? = nil) {
        let text = storage.string
        let raw = text as NSString
        guard raw.length > 0 else { return }
        let all = edit.map { raw.lineRange(for: $0) } ?? NSRange(location: 0, length: raw.length)
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes([.font: base, .foregroundColor: NSColor.labelColor], range: all)
        guard needsStyling(raw.substring(with: all)) else { return }
        let bold = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
        let italic = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        let code = NSFont.monospacedSystemFont(ofSize: base.pointSize * 0.89, weight: .regular)
        func dim(_ range: NSRange) {
            if range.length > 0 { storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range) }
        }
        var cursor = all.location, fenced = false
        while cursor < NSMaxRange(all) {
            var end = 0, bodyEnd = 0
            raw.getLineStart(nil, end: &end, contentsEnd: &bodyEnd, for: NSRange(location: cursor, length: 0))
            var line = NSRange(location: cursor, length: bodyEnd - cursor)
            cursor = end
            let s = raw.substring(with: line)
            if s.hasPrefix("```") { dim(line); fenced.toggle(); continue }
            if fenced { storage.addAttribute(.font, value: code, range: line); continue }
            if s == "---" || s == "***" { dim(line); continue }
            let hashes = s.prefix(while: { $0 == "#" }).count
            let heading = (1...6).contains(hashes) && s.dropFirst(hashes).first == " "
            let quote = s.hasPrefix("> ")
            let skip = heading ? hashes + 1 : (quote || ["* ","- ","+ "].contains(String(s.prefix(2))) ? 2 : 0)
            if skip > 0 {
                dim(NSRange(location: line.location, length: skip))
                line.location += skip
                line.length -= skip
            }
            if heading || quote { storage.addAttribute(.font, value: heading ? bold : italic, range: line) }
            guard needsStyling(s) else { continue }
            for m in inline.matches(in: text, range: line) {
                guard let i = [1,2,4,5,6,7].first(where: { m.range(at: $0).location != NSNotFound }) else { continue }
                let body = m.range(at: i)
                dim(NSRange(location: m.range.location, length: body.location - m.range.location))
                dim(NSRange(location: NSMaxRange(body), length: NSMaxRange(m.range) - NSMaxRange(body)))
                if i == 7 { continue }
                if i == 6 { storage.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.32), range: body) }
                else if i == 2 { storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: body) }
                else { storage.addAttribute(.font, value: i == 1 ? code : (i == 4 ? bold : italic), range: body) }
            }
        }
    }
    private static func styled(_ line: AttributedString) -> AttributedString {
        let raw = String(line.characters)
        guard needsStyling(raw) else { return line }
        let matches = inline.matches(in: raw, range: NSRange(location: 0, length: raw.utf16.count))
        guard !matches.isEmpty else { return line }
        var result = AttributedString(), start = line.startIndex
        for m in matches {
            guard let i = [1,2,4,5,6,7].first(where: { m.range(at: $0).location != NSNotFound }),
                  let whole = Range(m.range, in: raw).flatMap({ Range($0, in: line) }),
                  let part = Range(m.range(at: i), in: raw).flatMap({ Range($0, in: line) }) else { continue }
            result += AttributedString(line[start..<whole.lowerBound])
            var label = AttributedString(line[part])
            switch i {
            case 1: label.inlinePresentationIntent = .code
            case 2:
                if let url = URL(string: (raw as NSString).substring(with: m.range(at: 3))),
                   ["http","https"].contains(url.scheme?.lowercased()) { label.link = url }
            case 7: break
            case 6:
                for run in label.runs where run.foregroundColor == nil {
                    label[run.range].backgroundColor = Color.yellow.opacity(0.33)
                }
            case 4: label.inlinePresentationIntent = .stronglyEmphasized
            default: label.inlinePresentationIntent = .emphasized
            }
            result += label
            start = whole.upperBound
        }
        result += AttributedString(line[start...])
        return result
    }
    static func render(_ original: AttributedString) -> AttributedString {
        var value = original
        if original.characters.contains("$") {
            let raw = String(original.characters)
            for match in math.matches(in: raw, range: NSRange(location: 0, length: raw.utf16.count)).reversed() where match.range(at: 1).location != NSNotFound {
                guard let r = Range(match.range, in: raw), raw[r].contains(where: { $0.isNewline }),
                      let span = Range(r, in: value) else { continue }
                value.replaceSubrange(span, with: AttributedString(raw[r].split(whereSeparator: { $0.isNewline }).joined(separator: " ")))
            }
        }
        var output = AttributedString(), fenced = false
        for part in value.characters.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }) {
            let text = String(part)
            if text.hasPrefix("```") { fenced.toggle(); continue }
            if text.isEmpty && !fenced { continue }
            if !output.characters.isEmpty { output += AttributedString("\n") }
            var line = AttributedString(value[part.startIndex..<part.endIndex])
            if fenced { line.inlinePresentationIntent = .code; output += line; continue }
            let hashes = text.prefix(while: { $0 == "#" }).count
            let heading = (1...6).contains(hashes) && text.dropFirst(hashes).first == " "
            let bullet = ["- ","* ","+ "].contains(String(text.prefix(2)))
            let quote = text.hasPrefix("> ")
            let skip = heading ? hashes + 1 : (bullet || quote ? 2 : 0)
            if skip > 0 { line.characters.removeFirst(skip) }
            if bullet { output += AttributedString("•  ") }
            if quote { output += AttributedString( "│ ") }
            line = text == "---" || text == "***" ? AttributedString("---") : styled(line)
            if heading { line.inlinePresentationIntent = .stronglyEmphasized }
            if quote { line.inlinePresentationIntent = .emphasized }
            output += line
        }
        return output
    }
}
