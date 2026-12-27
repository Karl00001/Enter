import Foundation
import SQLite3

// Brackets are the only cloze representation, including on disk.
enum Cloze {
    static let delimiters = CharacterSet(charactersIn: "【】[]")
    static func spans(_ text: String) -> [NSRange] {
        guard text.contains("【") || text.contains("[") else { return [] }
        var depth = 0, first = 0, nested = false, hasText = false
        var end: Unicode.Scalar = "】"
        var result = [NSRange]()
        var offset = 0
        for ch in text.unicodeScalars {
            switch ch {
            case "【", "[":
                if depth == 0 { end = ch == "[" ? "]" : "】" }
                if depth == 0 { first = offset; nested = false; hasText = false } else { nested = true }
                depth += 1
            case "】", "]":
                if depth > 0 {
                    depth -= 1
                    if depth == 0 && ch == end && hasText && !nested {
                        result.append(NSRange(location: first, length: offset - first + 1))
                    }
                }
            default:
                if depth > 0 && !ch.properties.isWhitespace { hasText = true }
            }
            offset += ch.utf16.count
        }
        return result
    }
    struct Part {
        var range: NSRange
        var mask: String
    }
    static func parts(_ raw: NSString, span: NSRange) -> [Part] {
        enum Kind { case word, character, digit }
        let inside = NSRange(location: span.location + 1, length: span.length - 2)
        var offset = inside.location
        var result = [Part]()
        var previous: Kind?
        for ch in raw.substring(with: inside) {
            let length = ch.utf16.count
            defer { offset += length }
            let scalar = ch.unicodeScalars.first!
            let kind: Kind
            if scalar.properties.numericType == .decimal {
                kind = .digit
            } else if scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value)
                        || (0xAC00...0xD7A3).contains(scalar.value) {
                kind = .character
            } else if ch.isPunctuation || ch.isWhitespace || scalar.properties.generalCategory == .mathSymbol
                        || scalar.properties.generalCategory == .currencySymbol {
                previous = nil
                continue
            } else { kind = .word }
            if previous == kind && kind != .character {
                result[result.count - 1].range.length += length
                if kind == .digit { result[result.count - 1].mask += "_" }
            } else {
                let mask = kind == .digit ? "_" : kind == .character ? "__" : "_____"
                result.append(Part(range: NSRange(location: offset, length: length), mask: mask))
            }
            previous = kind
        }
        return result.isEmpty ? [Part(range: inside, mask: "_____")] : result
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
        init(_ text: String) {
            self.text = text
            spans = Cloze.spans(text)
        }
    }
    private(set) var projectedValue: Source
    init(wrappedValue: String) { projectedValue = Source(wrappedValue) }
    var wrappedValue: String {
        get { projectedValue.text }
        set { projectedValue = Source(newValue) }
    }
    static func == (a: Self, b: Self) -> Bool { a.wrappedValue == b.wrappedValue }
}
extension Note {
    var answerCount: Int {
        preferences.bool(forKey: Highlights.wordHintsKey) ? ($text.ends.last ?? 0) : $text.spans.count
    }
    var hasBlanks: Bool { !$text.spans.isEmpty }
}

struct Deck {
    var cards = [String]()
    var omitted = 0
    var simplified = false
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
            v = breaks.stringByReplacingMatches(
                in: v, range: NSRange(location: 0, length: v.utf16.count), withTemplate: "\n")
            v = tags.stringByReplacingMatches(
                in: v, range: NSRange(location: 0, length: v.utf16.count), withTemplate: "")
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
        if html
            && fields.contains(where: { $0.localizedCaseInsensitiveContains("<img") || $0.contains("[sound:") })
        {
            simplified = true
        }
        let a = Self.clean(fields.first ?? "", html: html)
        let b = Self.clean(fields.count > 1 ? fields[1] : "", html: html)
        let hits = Self.blanks.matches(in: a, range: NSRange(location: 0, length: a.utf16.count))
        if !hits.isEmpty {
            let ns = a as NSString
            let groups = Set(hits.map { ns.substring(with: $0.range(at: 1)) })
            guard groups.count < 100 else {
                omitted += 1
                return
            }
            for group in groups.sorted() {
                var line = ns
                for hit in hits.reversed() {
                    let content = ns.substring(with: hit.range(at: 2))
                    let value = ns.substring(with: hit.range(at: 1)) == group ? "【" + content + "】" : content
                    line = line.replacingCharacters(in: hit.range, with: value) as NSString
                }
                let body = (line as String) + (b.isEmpty ? "" : "\n【" + b + "】")
                if Cloze.validCard(body) { cards.append(body) } else { omitted += 1 }
            }
        } else if !a.isEmpty && !b.isEmpty {
            let body = a + "\n【" + b + "】"
            if Cloze.validCard(body) { cards.append(body) } else { omitted += 1 }
        } else {
            omitted += 1
        }
    }
    static func table(_ value: String, ext: String) -> Deck? {
        var s = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if s.first == "\u{FEFF}" { s.removeFirst() }
        var meta = [String: String]()
        while s.first == "#", let end = s.firstIndex(of: "\n"), let colon = s[..<end].firstIndex(of: ":") {
            let k = String(s[s.index(after: s.startIndex)..<colon]).lowercased()
            guard
                [
                    "separator", "html", "tags", "notetype", "deck", "columns", "guid column", "notetype column",
                    "deck column", "tags column",
                ].contains(k)
            else { break }
            meta[k] = String(s[s.index(after: colon)..<end]).trimmingCharacters(in: .whitespaces)
            s.removeSubrange(...end)
        }
        let top = String(s.prefix(while: { $0 != "\n" }))
        let separators: [String: Character] = [
            "tab": "\t", "comma": ",", "semicolon": ";", "pipe": "|", "colon": ":", "space": " ",
        ]
        let delim: Character
        if let forced = separators[meta["separator"]?.lowercased() ?? ""] {
            delim = forced
        } else if top.contains("\t") {
            delim = "\t"
        } else if ext == "csv" {
            delim = top.contains(",") ? "," : ";"
        } else {
            return nil
        }
        let skip = Set(meta.filter { $0.key.hasSuffix(" column") }.compactMap { Int($0.value) })
        var deck = Deck()
        var row = [String]()
        var field = ""
        var quoted = false
        var first = true
        func finish() {
            row.append(field)
            field = ""
            let columns = row.enumerated().filter { !skip.contains($0.offset + 1) }.map { $0.element }
            row = []
            if columns.allSatisfy({ $0.isEmpty }) { return }
            defer { first = false }
            if first, columns.count >= 2,
                ["front", "question", "term", "prompt", "正面", "问题", "提示", "术语"].contains(columns[0].lowercased()),
                ["back", "answer", "definition", "背面", "答案", "定义"].contains(columns[1].lowercased())
            {
                return
            }
            if columns.count > 2 { deck.simplified = true }
            deck.accept(columns, html: meta["html"]?.lowercased() == "true")
        }
        var it = s.makeIterator()
        while let ch = it.next() {
            if ch == "\"" && (quoted || field.isEmpty) {
                if quoted {
                    var peek = it
                    if peek.next() == "\"" {
                        field.append(ch)
                        it = peek
                    } else {
                        quoted = false
                    }
                } else {
                    quoted = true
                }
            } else if !quoted && ch == delim {
                row.append(field)
                field = ""
            } else if !quoted && ch == "\n" {
                finish()
            } else {
                field.append(ch)
            }
        }
        guard !quoted else { return nil }
        if !row.isEmpty || !field.isEmpty { finish() }
        return deck.cards.isEmpty ? nil : deck
    }
    static func read(_ url: URL) throws -> Deck? {
        let ext = url.pathExtension.lowercased()
        if ext == "apkg" { return try anki(url) }
        guard ["csv", "tsv", "txt"].contains(ext),
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024,
            let s = Library.readText(url)
        else { return nil }
        if ext == "txt", let deck = natural(s) { return deck }
        return table(s, ext: ext)
    }
    static func extract(_ url: URL, _ name: String) throws -> Data? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        task.arguments = ["-p", url.path, name]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()
        let handle = pipe.fileHandleForReading
        defer { try? handle.close() }
        var bytes = Data()
        while let block = try handle.read(upToCount: 512 * 1024), !block.isEmpty {
            guard bytes.count + block.count <= 512 * 1024 * 1024 else {
                task.terminate()
                throw bad
            }
            bytes.append(block)
        }
        task.waitUntilExit()
        if task.terminationStatus == 11 && bytes.isEmpty { return nil }
        guard task.terminationStatus == 0 else { throw bad }
        if bytes.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) {
            var out: UnsafeMutableRawPointer?
            let n = bytes.withUnsafeBytes { notebookDecompress($0.baseAddress, $0.count, &out) }
            guard let out, n > 0 else { throw bad }
            return Data(bytesNoCopy: out, count: n, deallocator: .free)
        }
        return bytes
    }
    static func anki(_ url: URL) throws -> Deck {
        var raw: Data?
        for file in ["collection.anki21b", "collection.anki21", "collection.anki2"] {
            if let contents = try extract(url, file) {
                raw = contents
                break
            }
        }
        guard let data = raw, data.starts(with: Data("SQLite format 3\u{0}".utf8)) else { throw bad }
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        try data.write(to: dbURL, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: dbURL) }
        var db: OpaquePointer?
        var query: OpaquePointer?
        defer {
            sqlite3_finalize(query)
            sqlite3_close(db)
        }
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw bad }
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024)
        guard sqlite3_prepare_v2(db, "SELECT flds FROM notes ORDER BY id", -1, &query, nil) == SQLITE_OK else {
            throw bad
        }
        var deck = Deck()
        while true {
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW, let text = sqlite3_column_text(query, 0) else { throw bad }
            let fields = String(cString: text).components(separatedBy: "\u{1f}")
            if fields.count > 2 { deck.simplified = true }
            deck.accept(fields, html: true)
        }
        guard !deck.cards.isEmpty else { throw bad }
        return deck
    }
}

// Unmarked prose stays intact. A complete bracketed sentence can stand on its own.
extension Deck {
    private static func ankiText(_ text: String) -> Deck? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        var deck = Deck()
        for line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            guard blanks.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil else { return nil }
            deck.accept([line], html: false)
        }
        return deck.cards.isEmpty || deck.omitted > 0 ? nil : deck
    }
    static func natural(_ text: String) -> Deck? {
        if text.contains("\t") || text.hasPrefix("#separator:") {
            if let deck = table(text, ext: "tsv"), deck.omitted == 0 { return deck }
        }
        if text.contains("{{c"), let deck = ankiText(text) { return deck }
        guard text.contains("【") || text.contains("[") else { return nil }
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        let content = text.trimmingCharacters(in: trim)
        var lines = content.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })[...]
        let fence = String(repeating: "`", count: 3)
        if lines.first?.hasPrefix(fence) == true {
            guard lines.last == Substring(fence), lines.count > 2 else { return nil }
            lines = lines.dropFirst().dropLast()
        }
        let blocks = lines.split { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        let singleLines = lines.map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if singleLines.count > 1 && singleLines.allSatisfy(Cloze.validCard) { return Deck(cards: singleLines) }
        let notes = blocks.map { $0.joined(separator: "\n") }
        guard !notes.isEmpty, notes.allSatisfy(Cloze.validCard) else { return nil }
        return Deck(cards: notes)
    }
}
