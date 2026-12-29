import Foundation
import SQLite3

// Brackets are the only cloze representation, including on disk.
enum Cloze {
    static let delimiters = CharacterSet(charactersIn: "【】[]")
    static func spans(_ text: String) -> [NSRange] {
        guard text.contains("【") || text.contains("[") else { return [] }
        var depth = 0, start = 0, offset = 0, valid = false, hasText = false, close: Unicode.Scalar = "]"
        var result = [NSRange]()
        for scalar in text.unicodeScalars {
            defer { offset += scalar.utf16.count }
            if scalar == "[" || scalar == "【" {
                valid = depth == 0
                if valid { (start, hasText) = (offset, false) }
                close = scalar == "[" ? "]" : "】"
                depth += 1
            } else if depth > 0 && (scalar == "]" || scalar == "】") {
                depth -= 1
                if valid && depth == 0 && scalar == close && hasText {
                    result.append(NSRange(location: start, length: offset - start + 1))
                }
            } else if depth > 0 && !scalar.properties.isWhitespace { hasText = true }
        }
        return Markdown.excludingMarkup(result, in: text)
    }
    typealias Part = (range: NSRange, mask: String)
    static func parts(_ raw: NSString, span: NSRange) -> [Part] {
        func mask(_ ch: Character) -> String? {
            let s = ch.unicodeScalars.first!
            if s.properties.numericType == .decimal { return "_" }
            if s.properties.isIdeographic || (0x3040...0x30FF).contains(s.value) || (0xAC00...0xD7A3).contains(s.value) { return "__" }
            return ch.isPunctuation || ch.isWhitespace || [.mathSymbol,.currencySymbol].contains(s.properties.generalCategory) ? nil : "____"
        }
        let inside = NSRange(location: span.location + 1, length: span.length - 2)
        let answer = raw.substring(with: inside)
        if answer.hasPrefix("$"), answer.hasSuffix("$") { return [Part(range: inside, mask: "____")] }
        var offset = inside.location, result = [Part](), previous: String?
        for ch in answer {
            let length = ch.utf16.count, current = mask(ch)
            defer { (offset, previous) = (offset + length, current) }
            guard let current else { continue }
            if current == previous && current != "__" {
                result[result.count - 1].range.length += length
                if current == "_" { result[result.count - 1].mask += "_" }
            } else { result.append((NSRange(location: offset, length: length), current)) }
        }
        return result.isEmpty ? [Part(range: inside, mask: "____")] : result
    }

    static func validCard(_ text: String) -> Bool {
        let ranges = spans(text)
        return !ranges.isEmpty && text.unicodeScalars.filter { delimiters.contains($0) }.count == 2 * ranges.count
    }
}
// Copies share a parsed value until the text changes. The index still stores metadata only.
@propertyWrapper struct NoteText: Equatable {
    final class Source: NSObject {
        let text: String
        let spans: [NSRange]
        lazy var parts = spans.map { Cloze.parts(text as NSString, span: $0) }
        lazy var ends: [Int] = {
            var total = 0
            return parts.map { total += $0.count; return total }
        }()
        init(_ text: String) { (self.text, spans) = (text, Cloze.spans(text)) }
    }
    private(set) var projectedValue: Source
    init(wrappedValue: String) { projectedValue = Source(wrappedValue) }
    var wrappedValue: String { get { projectedValue.text } set { projectedValue = Source(newValue) } }
    static func == (a: Self, b: Self) -> Bool { a.wrappedValue == b.wrappedValue }
}
extension Note {
    var answerCount: Int {
        preferences.bool(forKey: Highlights.wordHintsKey) ? ($text.ends.last ?? 0) : $text.spans.count
    }
    var hasBlanks: Bool { !$text.spans.isEmpty }
}

struct Deck {
    var cards = [String](), omitted = 0, simplified = false
    static var bad: Issue {
        Issue(tr("没有读到可用的文字闪卡。请尝试导出为两列 UTF-8 文本。", "No readable text cards. Try a two-column UTF-8 text export."))
    }
    static let tags = try! NSRegularExpression(
        pattern: "(?is)<(script|style)\\b[^>]*>.*?</\\1>|</?[a-z][^>]*>|\\[sound:[^\\]]+\\]")
    static let breaks = try! NSRegularExpression(pattern: "(?i)<(?:br\\s*/?|/p|/div|/li)>")
    static let blanks = try! NSRegularExpression(pattern: "(?s)\\{\\{c(\\d+)::(.*?)(?:::(.*?))?\\}\\}")
    static func clean(_ s: String, html: Bool) -> String {
        var v = s
        if html {
            for (pattern, replacement) in [(breaks, "\n"), (tags, "")] {
                v = pattern.stringByReplacingMatches(in: v, range: NSRange(location: 0, length: v.utf16.count), withTemplate: replacement)
            }
            for (a, b) in [
                ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                ("&amp;", "&"),
            ] {
                v = v.replacingOccurrences(of: a, with: b)
            }
        }
        return v.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    mutating func accept(_ fields: [String], html: Bool) {
        if fields.count > 2 || html && fields.contains(where: { $0.localizedCaseInsensitiveContains("<img") || $0.contains("[sound:") }) {
            simplified = true
        }
        let a = Self.clean(fields.first ?? "", html: html)
        let b = Self.clean(fields.dropFirst().first ?? "", html: html)
        let ns = a as NSString
        let hits = Self.blanks.matches(in: a, range: NSRange(location: 0, length: ns.length))
        let groups = Set(hits.map { ns.substring(with: $0.range(at: 1)) })
        guard !a.isEmpty, !b.isEmpty || !groups.isEmpty, groups.count < 100 else { omitted += 1; return }
        let suffix = b.isEmpty ? "" : "\n【" + b + "】"
        for group in groups.isEmpty ? [""] : groups.sorted() {
            let line = NSMutableString(string: a)
            for hit in hits.reversed() {
                let content = ns.substring(with: hit.range(at: 2))
                let cloze = ns.substring(with: hit.range(at: 1)) == group
                line.replaceCharacters(in: hit.range, with: cloze ? "【" + content + "】" : content)
            }
            let body = (line as String) + suffix
            if Cloze.validCard(body) { cards.append(body) } else { omitted += 1 }
        }
    }
    static func table(_ value: String, ext: String) -> Deck? {
        var s = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if s.first == "\u{FEFF}" { s.removeFirst() }
        var meta = [String: String]()
        let keys = ["separator", "html", "tags", "notetype", "deck", "columns",
                    "guid column", "notetype column", "deck column", "tags column"]
        while s.first == "#", let end = s.firstIndex(of: "\n"), let colon = s[..<end].firstIndex(of: ":") {
            let key = s[..<colon].dropFirst().lowercased()
            guard keys.contains(key) else { break }
            meta[key] = s[colon..<end].dropFirst().trimmingCharacters(in: .whitespaces)
            s.removeSubrange(...end)
        }
        let top = s.prefix { $0 != "\n" }
        let separators: [String: Character] = ["tab":"\t", "comma":",", "semicolon":";", "pipe":"|", "colon":":", "space":" "]
        let fallback: Character? = top.contains("\t") ? "\t" : ext == "csv" ? (top.contains(",") ? "," : ";") : nil
        guard let delim = separators[meta["separator"]?.lowercased() ?? ""] ?? fallback else { return nil }
        let skip = Set(meta.filter { $0.key.hasSuffix(" column") }.compactMap { Int($0.value) })
        var deck = Deck(), row = [String](), field = "", quoted = false, first = true
        let front = ["front","question","term","prompt","正面","问题","提示","术语"]
        let back = ["back","answer","definition","背面","答案","定义"]
        func finish() {
            defer { (row, field) = ([], "") }
            let columns = (row + [field]).enumerated().compactMap { skip.contains($0.offset + 1) ? nil : $0.element }
            guard columns.contains(where: { !$0.isEmpty }) else { return }
            defer { first = false }
            if first, columns.count >= 2, front.contains(columns[0].lowercased()), back.contains(columns[1].lowercased()) { return }
            deck.accept(columns, html: meta["html"]?.lowercased() == "true")
        }
        var it = s.makeIterator()
        while let ch = it.next() {
            switch ch {
            case "\"" where quoted || field.isEmpty:
                var peek = it
                if quoted, peek.next() == "\"" { field.append(ch); it = peek }
                else { quoted.toggle() }
            case delim where !quoted: row.append(field); field = ""
            case "\n" where !quoted: finish()
            default: field.append(ch)
            }
        }
        guard !quoted else { return nil }
        if !row.isEmpty || !field.isEmpty { finish() }
        return deck.cards.isEmpty ? nil : deck
    }
    static func read(_ url: URL) throws -> Deck? {
        let ext = url.pathExtension.lowercased()
        if ext == "apkg" { return try anki(url) }
        guard ["csv","tsv","txt"].contains(ext), let info = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = info.fileSize, size <= 32 * 1024 * 1024, let s = Library.readText(url) else { return nil }
        if ext == "txt", let deck = natural(s) { return deck }
        return table(s, ext: ext)
    }
    static func extract(_ url: URL, _ name: String) throws -> Data? {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        task.arguments = ["-p", url.path, name]
        (task.standardInput, task.standardOutput, task.standardError) = (FileHandle.nullDevice, pipe, FileHandle.nullDevice)
        try task.run()
        let handle = pipe.fileHandleForReading
        defer { try? handle.close() }
        var bytes = Data()
        while let block = try handle.read(upToCount: 512 * 1024), !block.isEmpty {
            guard bytes.count + block.count <= 512 * 1024 * 1024 else { task.terminate(); throw bad }
            bytes.append(block)
        }
        task.waitUntilExit()
        if task.terminationStatus == 11 && bytes.isEmpty { return nil }
        guard task.terminationStatus == 0 else { throw bad }
        guard bytes.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) else { return bytes }
        var out: UnsafeMutableRawPointer?
        let n = bytes.withUnsafeBytes { notebookDecompress($0.baseAddress, $0.count, &out) }
        guard let out, n > 0 else { throw bad }
        return Data(bytesNoCopy: out, count: n, deallocator: .free)
    }
    static func anki(_ url: URL) throws -> Deck {
        let names = ["collection.anki21b", "collection.anki21", "collection.anki2"]
        var raw: Data?
        for name in names where raw == nil { raw = try extract(url, name) }
        guard let data = raw, data.starts(with: Data("SQLite format 3\u{0}".utf8)) else { throw bad }
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        try data.write(to: dbURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: dbURL) }
        var db: OpaquePointer?, query: OpaquePointer?
        defer { sqlite3_finalize(query); sqlite3_close(db) }
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw bad }
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024)
        guard sqlite3_prepare_v2(db, "SELECT flds FROM notes ORDER BY id", -1, &query, nil) == SQLITE_OK else { throw bad }
        var deck = Deck()
        var status = sqlite3_step(query)
        while status == SQLITE_ROW {
            guard let text = sqlite3_column_text(query, 0) else { throw bad }
            deck.accept(String(cString: text).components(separatedBy: "\u{1f}"), html: true)
            status = sqlite3_step(query)
        }
        guard status == SQLITE_DONE, !deck.cards.isEmpty else { throw bad }
        return deck
    }
}

// Unmarked prose stays intact. A complete bracketed sentence can stand on its own.
extension Deck {
    private static func ankiText(_ text: String) -> Deck? {
        var deck = Deck()
        for line in text.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            deck.accept([String(line)], html: false)
        }
        return deck.cards.isEmpty || deck.omitted > 0 ? nil : deck
    }
    static func natural(_ text: String) -> Deck? {
        if text.contains("|"), text.range(of: #"(?m)^ *\|? *:?-{3,}:? *\|"#, options: .regularExpression) != nil { return nil }
        if text.contains("\t") || text.hasPrefix("#separator:"), let deck = table(text, ext: "tsv"), deck.omitted == 0 { return deck }
        if text.contains("{{c"), let deck = ankiText(text) { return deck }
        guard text.contains("【") || text.contains("[") else { return nil }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        var lines = content.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })[...]
        let fence = String(repeating: "`", count: 3)
        if lines.first?.hasPrefix(fence) == true {
            guard lines.last == Substring(fence), lines.count > 2 else { return nil }
            lines = lines.dropFirst().dropLast()
        }
        let blocks = lines.split { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        let singleLines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map {
            $0.hasSuffix("\\") ? String($0.dropLast()) : String($0)
        }
        if singleLines.count > 1 {
            let cards = singleLines.filter(Cloze.validCard).count
            if cards == singleLines.count || (blocks.count == 1 && cards >= 2 && cards * 2 >= singleLines.count
                && singleLines.allSatisfy({ !$0.hasPrefix("#") && !$0.hasPrefix("> ") && !$0.hasPrefix("- ") })) {
                return Deck(cards: singleLines)
            }
        }
        let notes = blocks.map { $0.joined(separator: "\n") }
        guard !notes.isEmpty, notes.allSatisfy(Cloze.validCard) else { return nil }
        return Deck(cards: notes)
    }
}
