import AppKit
import SwiftUI

enum Highlights {
    static func valid(_ ranges: [NSRange]?, in text: String) -> [NSRange] {
        let limit = text.utf16.count
        return (ranges ?? []).filter { r in
            r.location >= 0 && r.length > 0 && r.length <= limit - r.location && Range(r, in: text) != nil
        }
    }
    static func trim(_ ranges: [NSRange]?, to part: NSRange) -> [NSRange]? {
        guard part.location != NSNotFound, part.length > 0 else { return nil }
        let output = (ranges ?? []).compactMap { r -> NSRange? in
            let overlap = NSIntersectionRange(r, part)
            return overlap.length == 0 ? nil : NSRange(location: overlap.location - part.location, length: overlap.length)
        }
        return output.isEmpty ? nil : output
    }
    // Keep ranges anchored to the unchanged prefix and suffix of an edit.
    static func remap(_ ranges: [NSRange]?, from old: String, to new: String) -> [NSRange]? {
        guard ranges != nil, !new.isEmpty else { return nil }
        if old.utf16.elementsEqual(new.utf16) { return ranges }
        let a = old.utf16, b = new.utf16
        let prefix = zip(a, b).prefix(while: ==).count
        let tail = zip(a.dropFirst(prefix).reversed(), b.dropFirst(prefix).reversed()).prefix(while: ==).count
        let end = a.count - tail, delta = b.count - a.count
        let output = valid(ranges, in: old).compactMap { range -> NSRange? in
            let lo = range.location, hi = NSMaxRange(range)
            if hi <= prefix { return range }
            if lo >= end { return NSRange(location: lo + delta, length: range.length) }
            // The surviving edges determine whether replacement text is marked.
            let start = lo < prefix ? lo : end + delta
            let stop = hi > end ? hi + delta : prefix
            return stop > start ? NSRange(location: start, length: stop - start) : nil
        }
        let result = valid(output, in: new)
        return result.isEmpty ? nil : result
    }
    static let wordHintsKey = "ShowClozeWordHints"
    // Ordinary paragraphs can be laid out independently. Keep one canonical
    // renderer for both a whole document and a single changed paragraph.
    private struct Layout {
        let marks: [NSRange]?, dark: Bool, hints: Bool, markdown: Bool
        var blocks: [PageBlock], count: Int
        let lines: [(note: Note, start: Int, end: Int)]
    }
    private static let pages: NSCache<NoteText.Source, Box> = {
        let cache = NSCache<NoteText.Source, Box>()
        cache.countLimit = 128
        cache.totalCostLimit = 2_000_000
        return cache
    }()
    private final class Box {
        var layout: Layout
        init(_ value: Layout) { layout = value }
    }
    static func passage(_ note: Note, revealed: Int, dark: Bool, hints: Bool) -> [PageBlock] {
        func render(_ n: Note, _ count: Int) -> [PageBlock] {
            PageBlock.split(cloze(n, revealed: count, dark: dark, hints: hints), markdown: n.markdown)
        }
        if let box = pages.object(forKey: note.$text), box.layout.marks == note.marks,
           box.layout.markdown == note.markdown, box.layout.dark == dark, box.layout.hints == hints {
            let previous = box.layout.count
            if previous == revealed { return box.layout.blocks }
            if !box.layout.lines.isEmpty {
                let changed = min(previous,revealed)..<max(previous,revealed)
                for (i,line) in box.layout.lines.enumerated() where changed.overlaps(line.start..<line.end) {
                    let update = render(line.note, max(0, revealed - line.start))
                    guard update.count == 1 else { pages.removeObject(forKey: note.$text); return render(note, revealed) }
                    box.layout.blocks[i] = update[0]
                }
                box.layout.count = revealed
                return box.layout.blocks
            }
        }
        let blocks = render(note, revealed)
        var lines = [(Note,Int,Int)](), start = 0
        if note.hasBlanks, blocks.count > 1, note.marks == nil,
           !note.text.contains("|"), !note.text.contains("```"), !note.text.contains("$") {
            for line in note.text.split(omittingEmptySubsequences: note.markdown, whereSeparator: \.isNewline) {
                var part = note
                part.text = String(line)
                let end = start + (hints ? part.$text.ends.last ?? 0 : part.$text.spans.count)
                lines.append((part,start,end))
                start = end
            }
            if lines.count != blocks.count || lines.flatMap({ $0.0.$text.spans }).count != note.$text.spans.count { lines = [] }
        }
        let layout = Layout(marks: note.marks, dark: dark, hints: hints, markdown: note.markdown, blocks: blocks, count: revealed, lines: lines)
        pages.setObject(Box(layout), forKey: note.$text, cost: note.text.utf8.count)
        return blocks
    }
    static func cloze(_ note: Note, revealed: Int, dark: Bool, hints: Bool = false) -> AttributedString {
        let style = note.markdown && Markdown.needsStyling(note.text)
        if !style && !note.hasBlanks && note.marks == nil { return AttributedString(note.text) }
        let raw = note.text as NSString
        func slice(_ range: NSRange) -> AttributedString {
            let text = raw.substring(with: range)
            var value = AttributedString(text)
            for r in valid(trim(note.marks, to: range), in: text) {
                if let s = Range(r, in: text), let span = Range(s, in: value) {
                    value[span].backgroundColor = highlightInk.opacity(dark ? 0.38 : 0.30)
                }
            }
            return value
        }
        var output = AttributedString(), cursor = 0, remaining = revealed
        func copy(to end: Int) {
            if cursor < end { output += slice(NSRange(location: cursor, length: end - cursor)) }
            cursor = end
        }
        for (index, span) in note.$text.spans.enumerated() {
            if hints && remaining < 0 && cursor == span.location { output += AttributedString(" ") }
            copy(to: span.location)
            cursor += 1
            let inside = NSRange(location: cursor, length: span.length - 2)
            let parts = hints ? note.$text.parts[index] : [(range: inside, mask: "____")]
            for part in parts {
                if cursor > inside.location && cursor == part.range.location && remaining <= 0 { output += AttributedString(" ") }
                copy(to: part.range.location)
                var token = AttributedString(remaining > 0 ? raw.substring(with: part.range) : part.mask)
                token.foregroundColor = remaining > 0 ? Color(.sRGB, red: 1, green: 0, blue: 0) : .gray
                output += token
                remaining -= 1
                cursor = NSMaxRange(part.range)
            }
            copy(to: NSMaxRange(inside))
            cursor += 1
        }
        copy(to: raw.length)
        return style ? Markdown.render(output) : output
    }
}
