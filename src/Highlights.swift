import AppKit
import SwiftUI

enum Highlights {
    static func valid(_ ranges: [NSRange]?, in text: String) -> [NSRange] {
        let limit = text.utf16.count
        return (ranges ?? []).filter {
            $0.location >= 0 && $0.location < limit && $0.length > 0 && $0.length <= limit - $0.location
                && Range($0, in: text) != nil
        }
    }
    static func trim(_ ranges: [NSRange]?, to part: NSRange) -> [NSRange]? {
        guard part.location != NSNotFound, part.length > 0 else { return nil }
        let output = (ranges ?? []).compactMap { r -> NSRange? in
            let overlap = NSIntersectionRange(r, part)
            return overlap.length == 0
                ? nil : NSRange(location: overlap.location - part.location, length: overlap.length)
        }
        return output.isEmpty ? nil : output
    }
    static func toggle(_ ranges: [NSRange]?, selection: NSRange, text: String) -> [NSRange]? {
        var all = IndexSet()
        for r in valid(ranges, in: text) { all.insert(integersIn: r.location..<NSMaxRange(r)) }
        let part = selection.location..<NSMaxRange(selection)
        if all.contains(integersIn: part) { all.remove(integersIn: part) } else { all.insert(integersIn: part) }
        return all.isEmpty ? nil : all.rangeView.map(NSRange.init)
    }
    // Keep ranges anchored to the unchanged prefix and suffix of an edit.
    static func remap(_ ranges: [NSRange]?, from old: String, to new: String) -> [NSRange]? {
        guard ranges != nil, !new.isEmpty else { return nil }
        if old.utf16.elementsEqual(new.utf16) { return ranges }
        let a = Array(old.utf16)
        let b = Array(new.utf16)
        let limit = min(a.count, b.count)
        let delta = b.count - a.count
        var start = 0
        var tail = 0
        while start < limit && a[start] == b[start] { start += 1 }
        while tail < limit - start && a[a.count - tail - 1] == b[b.count - tail - 1] { tail += 1 }
        var output = [NSRange]()
        for r in valid(ranges, in: old) {
            let lo = r.location
            let hi = NSMaxRange(r)
            if hi <= start {
                output.append(r)
            } else if lo >= a.count - tail {
                output.append(NSRange(location: lo + delta, length: r.length))
            } else {
                let left = min(start, lo)
                let right = max(b.count - tail, hi + delta)
                if lo < start && hi > a.count - tail {
                    output.append(NSRange(location: left, length: right - left))
                } else if lo < start {
                    output.append(NSRange(location: lo, length: start - lo))
                } else if hi > a.count - tail {
                    output.append(NSRange(location: b.count - tail, length: hi - a.count + tail))
                }
            }
        }
        let result = valid(output, in: new)
        return result.isEmpty ? nil : result
    }
    static let wordHintsKey = "ShowClozeWordHints"
    private final class Rendered {
        let marks: [NSRange]?
        let dark: Bool, hints: Bool
        var front: AttributedString?
        var last: (count: Int, text: AttributedString)?
        init(_ note: Note, _ dark: Bool, _ hints: Bool) {
            marks = note.marks
            self.dark = dark
            self.hints = hints
        }
    }
    private static let pages: NSCache<NoteText.Source, Rendered> = {
        let cache = NSCache<NoteText.Source, Rendered>()
        cache.countLimit = 128
        cache.totalCostLimit = 2_000_000
        return cache
    }()
    static func cloze(_ note: Note, revealed: Int, dark: Bool, hints: Bool = false) -> AttributedString {
        if !note.hasBlanks && note.marks == nil { return AttributedString(note.text) }
        let page: Rendered
        if let hit = pages.object(forKey: note.$text), hit.dark == dark, hit.hints == hints, hit.marks == note.marks {
            if revealed == 0, let front = hit.front { return front }
            if let last = hit.last, last.count == revealed { return last.text }
            page = hit
        } else {
            page = Rendered(note, dark, hints)
            pages.setObject(page, forKey: note.$text, cost: note.text.utf8.count)
        }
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
        var output = AttributedString()
        var cursor = 0
        var remaining = revealed
        for (index, span) in note.$text.spans.enumerated() {
            let before = NSRange(location: cursor, length: span.location - cursor)
            output += slice(before)
            let inside = NSRange(location: span.location + 1, length: span.length - 2)
            let parts = hints ? note.$text.parts[index] : [Cloze.Part(range: inside, mask: "____")]
            if hints && remaining < 0 && before.length == 0 {
                output += AttributedString(" ")
            }
            var start = inside.location
            for part in parts {
                if part.range.location > start {
                    output += AttributedString(raw.substring(with: NSRange(location: start, length: part.range.location - start)))
                } else if start != inside.location && remaining <= 0 {
                    output += AttributedString(" ")
                }
                if remaining > 0 {
                    var answer = AttributedString(raw.substring(with: part.range))
                    answer.foregroundColor = Color(.sRGB, red: 1, green: 0, blue: 0)
                    output += answer
                } else {
                    var blank = AttributedString(part.mask)
                    blank.foregroundColor = .gray
                    output += blank
                }
                remaining -= 1
                start = NSMaxRange(part.range)
            }
            if start < NSMaxRange(inside) {
                output += AttributedString(raw.substring(with: NSRange(location: start, length: NSMaxRange(inside) - start)))
            }
            cursor = NSMaxRange(span)
        }
        output += slice(NSRange(location: cursor, length: raw.length - cursor))
        if revealed > 0 { page.last = (revealed, output) } else { page.front = output }
        return output
    }
}
