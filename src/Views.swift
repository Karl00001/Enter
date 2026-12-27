import AppKit
import CoreText
import ImageIO
import SwiftUI
import QuickLook
import UniformTypeIdentifiers

enum PageType {
    static let kai: String = {
        let names = ["STKaitiSC-Regular", "STKaiti", "KaitiSC-Regular", "Kaiti"]
        func available() -> String? { names.first { NSFont(name: $0, size: 19) != nil } }
        if let found = available() { return found }
        let fm = FileManager.default
        let assets = URL(fileURLWithPath: "/System/Library/AssetsV2")
        for root in (try? fm.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)) ?? []
        where root.lastPathComponent.hasPrefix("com_apple_MobileAsset_Font") {
            for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                for font in ["Kaiti.ttc", "Kai.ttf"] {
                    let file = dir.appendingPathComponent("AssetData/" + font)
                    guard fm.fileExists(atPath: file.path) else { continue }
                    CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
                    if let found = available() { return found }
                }
            }
        }
        return "STSongti-SC-Regular"
    }()
    private static var fonts = [CGFloat: NSFont]()
    static func font(_ size: CGFloat) -> NSFont {
        if let font = fonts[size] { return font }
        let desc = NSFontDescriptor(name: "Georgia", size: size).addingAttributes([
            .cascadeList: [NSFontDescriptor(name: kai, size: size)]
        ])
        let font = NSFont(descriptor: desc, size: size) ?? .systemFont(ofSize: size)
        fonts[size] = font
        return font
    }
}
typealias Local<T> = SwiftUI.State<T>

let ink = Color(nsColor: .labelColor)
let highlightInk = Color(red: 0.91, green: 0.72, blue: 0.22)
@MainActor
extension Book {
    var acceptsDrop: Bool {
        available && !isPractice && !finding && !isTurning && issue == nil && window?.attachedSheet == nil
    }

    // Let a file pass across other notebooks without changing keyboard focus.
    func targetFile(_ board: NSPasteboard?) {
        dragHover?.invalidate()
        dragHover = nil
        guard acceptsDrop, board?.availableType(from: [.fileURL]) != nil else { return }
        let raise: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.acceptsDrop, let w = self.window, w.isVisible else { return }
            w.orderFrontRegardless()
        }
        let timer = Timer(timeInterval: 0.35, repeats: false) { _ in
            MainActor.assumeIsolated { raise() }
        }
        dragHover = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func bringForward() {
        guard let w = window, w.attachedSheet == nil else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.orderFrontRegardless()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func finishDrop() {
        targetFile(nil)
        // Let the source finish its drag before requesting keyboard focus.
        DispatchQueue.main.async { [weak self] in
            guard self?.window?.isVisible == true else { return }
            self?.bringForward()
        }
    }

    func dropFiles(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard acceptsDrop, !files.isEmpty else { return false }
        finishDrop()
        add(files.map(Attachment.file))
        return true
    }
}

final class DraftText: NSTextView {
    weak var book: Book?
    private let draftUndo = UndoManager()
    override var undoManager: UndoManager? { draftUndo }
    private(set) var spellingRanges = [NSRange]()
    private var spellGeneration = 0
    private var checkLater: DispatchWorkItem?
    private let spellLanguage = "en_US"

    func scheduleSpelling() {
        spellGeneration += 1
        let generation = spellGeneration
        checkLater?.cancel()
        spellingRanges.removeAll()
        let all = NSRange(location: 0, length: string.utf16.count)
        for key in [NSAttributedString.Key.underlineStyle, .underlineColor] {
            layoutManager?.removeTemporaryAttribute(key, forCharacterRange: all)
        }
        guard !string.isEmpty, !hasMarkedText(), string.rangeOfCharacter(from: .init(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")) != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.spellGeneration == generation, !self.hasMarkedText() else { return }
            let text = self.string
            NSSpellChecker.shared.requestChecking(of: text, range: all, types: NSTextCheckingResult.CheckingType.spelling.rawValue,
                options: [.orthography: NSOrthography.defaultOrthography(forLanguage: "en-US")],
                inSpellDocumentWithTag: self.spellCheckerDocumentTag) { [weak self] _, results, _, _ in
                DispatchQueue.main.async {
                    guard let self, self.spellGeneration == generation, !self.hasMarkedText(), self.string == text else { return }
                    for result in results where result.resultType == .spelling {
                        let r = result.range
                        guard let range = Range(r, in: text), text[range].contains(where: { $0.isASCII && $0.isLetter }) else { continue }
                        self.spellingRanges.append(r)
                        self.layoutManager?.addTemporaryAttributes([
                            .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
                            .underlineColor: NSColor.systemRed
                        ], forCharacterRange: r)
                    }
                }
            }
        }
        checkLater = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func suggestions(for range: NSRange) -> [String] {
        NSSpellChecker.shared.guesses(forWordRange: range, in: string, language: spellLanguage,
                                      inSpellDocumentWithTag: spellCheckerDocumentTag) ?? []
    }
    // One NSTextView replacement is one native undo step, including both brackets.
    struct BlankEdit {
        let range: NSRange
        let answer: String
        let remove: Bool
    }
    func blankEdit(_ selection: NSRange) -> BlankEdit? {
        guard isEditable, !hasMarkedText(), Range(selection, in: string) != nil else { return nil }
        let raw = string as NSString
        for span in Cloze.spans(string) {
            if selection == span || (selection.location > span.location && NSMaxRange(selection) < NSMaxRange(span)) {
                let inside = NSRange(location: span.location + 1, length: span.length - 2)
                return BlankEdit(range: span, answer: raw.substring(with: inside), remove: true)
            }
            if NSIntersectionRange(selection, span).length > 0 { return nil }
        }
        let text = raw.substring(with: selection)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.rangeOfCharacter(from: Cloze.delimiters) == nil else { return nil }
        return BlankEdit(range: selection, answer: text, remove: false)
    }
    @objc func toggleBlank(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? NSValue,
              let edit = blankEdit(value.rangeValue) else { return }
        let replacement = edit.remove ? edit.answer : "【" + edit.answer + "】"
        breakUndoCoalescing()
        guard shouldChangeText(in: edit.range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: replacement)
        didChangeText()
        breakUndoCoalescing()
        setSelectedRange(NSRange(location: edit.range.location + (edit.remove ? 0 : 1), length: edit.answer.utf16.count))
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let prior = selectedRange()
        let menu = super.menu(for: event) ?? NSMenu()
        let selection = prior.length > 0 && index >= prior.location && index <= NSMaxRange(prior)
            ? prior : selectedRange()
        if let edit = blankEdit(selection) {
            if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
            let title = edit.remove ? tr("取消填空", "Remove Blank") : tr("设为填空", "Make Blank")
            let item = menu.insertItem(withTitle: title, action: #selector(toggleBlank(_:)), keyEquivalent: "", at: 0)
            item.target = self
            item.representedObject = NSValue(range: selection)
        }
        guard isEditable, !hasMarkedText(),
              let range = spellingRanges.first(where: { NSLocationInRange(index, $0) || index == NSMaxRange($0) }) else { return menu }
        let guesses = suggestions(for: range).prefix(5)
        guard !guesses.isEmpty else { return menu }
        menu.insertItem(.separator(), at: 0)
        for guess in guesses.reversed() {
            let item = menu.insertItem(withTitle: guess, action: #selector(correctSpelling(_:)), keyEquivalent: "", at: 0)
            item.target = self
            item.representedObject = NSValue(range: range)
        }
        return menu
    }
    @objc func correctSpelling(_ item: NSMenuItem) {
        guard isEditable, !hasMarkedText(), let range = (item.representedObject as? NSValue)?.rangeValue,
              spellingRanges.contains(range) else { return }
        insertText(item.title, replacementRange: range)
    }
    override func becomeFirstResponder() -> Bool {
        let yes = super.becomeFirstResponder()
        if yes {
            DispatchQueue.main.async { [weak self] in
                if let self, self.window?.firstResponder === self { self.book?.focused = true }
            }
        }
        return yes
    }
    override func resignFirstResponder() -> Bool {
        let yes = super.resignFirstResponder()
        if yes {
            DispatchQueue.main.async { [weak self] in
                if let self, self.book?.activeEditor == nil { self.book?.focused = false }
            }
        }
        return yes
    }
    override func didChangeText() {
        super.didChangeText()
        book?.entry.text = string
        scheduleSpelling()
        paint()
        resizeEditor()
    }
    func paint() {
        guard let lm = layoutManager, !hasMarkedText() else { return }
        let all = NSRange(location: 0, length: string.utf16.count)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let marker = NSColor(srgbRed: 0.91, green: 0.72, blue: 0.22, alpha: dark ? 0.38 : 0.30)
        for r in Highlights.valid(book?.entry.marks, in: string) {
            lm.addTemporaryAttribute(.backgroundColor, value: marker, forCharacterRange: r)
        }
        var selection = NSColor.labelColor.withAlphaComponent(dark ? 0.29 : 0.16)
        let selected = selectedRange()
        if selected.length > 0,
            book?.entry.marks?.contains(where: { NSIntersectionRange($0, selected).length == selected.length })
                == true
        {
            selection = marker.withAlphaComponent(dark ? 0.73 : 0.39)
        }
        if !(selectedTextAttributes[.backgroundColor] as? NSColor == selection) {
            selectedTextAttributes = [.backgroundColor: selection]
        }
    }
    @objc func selectionChanged(_ notification: Notification) {
        paint()
    }
    func resizeEditor() {
        guard let lm = layoutManager, let tc = textContainer else { return }
        lm.ensureLayout(for: tc)
        let h = max(
            24, min(142, max(ceil(lm.usedRect(for: tc).height), ceil(lm.defaultLineHeight(for: font!))) + 5))
        if let book, h != book.entry.height {
            DispatchQueue.main.async { [weak self] in
                guard let self, let book = self.book else { return }
                book.entry.height = h
            }
        }
    }
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            if event.keyCode == 36 || event.keyCode == 76 {
                if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
                    insertNewline(nil)
                } else if !event.isARepeat {
                    if book?.ready == true { book?.ask() } else { book?.blur() }
                }
                return
            }
            if event.keyCode == 53 {
                book?.blur()
                return
            }
        }
        super.keyDown(with: event)
    }
    override func paste(_ sender: Any?) {
        if let book, !book.ready, string.isEmpty,
           let text = NSPasteboard.general.string(forType: .string), let cards = Deck.natural(text), cards.cards.count > 1 {
            book.ask(cards, paste: text)
        } else if book?.pasteFiles(.general) != true { pasteAsPlainText(sender) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        if !operation.isEmpty { book?.targetFile(sender.draggingPasteboard) }
        return operation
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        book?.targetFile(nil)
        super.draggingExited(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        book?.targetFile(nil)
        if let book, book.acceptsDrop, book.pasteFiles(sender.draggingPasteboard) {
            book.finishDrop()
            return true
        }
        return super.performDragOperation(sender)
    }
}
// Configure only the enclosing notebook scroll view, without changing system preferences.
struct Input: NSViewRepresentable {
    @ObservedObject var book: Book
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let t = DraftText(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        t.book = book
        book.input = t
        NotificationCenter.default.addObserver(
            t, selector: #selector(DraftText.selectionChanged(_:)),
            name: NSTextView.didChangeSelectionNotification, object: t)
        t.isRichText = false
        t.isVerticallyResizable = true
        t.isHorizontallyResizable = false
        t.autoresizingMask = [.width]
        t.minSize = NSSize(width: 0, height: 24)
        t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        t.textContainer?.containerSize = NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude)
        t.textContainer?.widthTracksTextView = true
        t.textContainer?.lineFragmentPadding = 0
        t.textContainerInset = NSSize(width: 0, height: 2)
        t.drawsBackground = false
        t.font = PageType.font(book.typeSize)
        t.textColor = .labelColor
        t.insertionPointColor = .labelColor
        t.allowsUndo = true
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        t.isContinuousSpellCheckingEnabled = false
        t.isAutomaticSpellingCorrectionEnabled = false
        t.selectedTextAttributes = [.backgroundColor: NSColor.labelColor.withAlphaComponent(0.18)]
        scroll.documentView = t
        t.resizeEditor()
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let t = view.documentView as? DraftText else { return }
        t.setAccessibilityLabel(tr("笔记正文", "Note text"))
        if !t.hasMarkedText(), t.font?.pointSize != book.typeSize {
            let selection = t.selectedRange()
            t.font = PageType.font(book.typeSize)
            t.setSelectedRange(selection)
            t.resizeEditor()
        }
        t.isEditable = !book.busy && !book.confirming && !book.failed
        if !t.hasMarkedText(), t.string != book.entry.text {
            t.string = book.entry.text
            t.scheduleSpelling()
            t.undoManager?.removeAllActions()
            t.resizeEditor()
            t.setSelectedRange(NSRange(location: t.string.utf16.count, length: 0))
        }
        t.paint()
    }
}

struct Compose: View {
    @ObservedObject var book: Book
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if book.writing || !book.draft.isEmpty {
                Input(book: book)
                    .frame(height: max(32, book.entry.height))
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .topLeading) {
                        if book.draft.isEmpty {
                            Text(tr("写下笔记，用【】或 [] 标出答案", "Wrap answers in [] or 【】."))
                                .font(Font(PageType.font(book.typeSize))).foregroundStyle(.tertiary)
                                .padding(.top, 2).allowsHitTesting(false)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .onAppear { book.attachEditor() }
                Divider()
            }
            if let deck = book.staged?.value {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(tr("导入 \(deck.cards.count) 条笔记", "Import \(deck.cards.count) notes")).font(
                            .system(size: 15, weight: .medium))
                        Spacer()
                        Button {
                            book.asOriginal()
                        } label: {
                            Text(
                                book.staged?.file == nil
                                    ? tr("作为文字粘贴", "Paste as text") : tr("保留原文件", "Keep original file"))
                        }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    if let first = deck.cards.first {
                        Text(first).font(Font(PageType.font(16))).lineLimit(2)
                    }
                    if deck.simplified || deck.omitted > 0 {
                        Text(
                            tr(
                                "仅导入前两列文字，跳过 \(deck.omitted) 条。媒体和模板不导入。",
                                "First two text fields only. Skipped \(deck.omitted). Media and templates are excluded."
                            )
                        )
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 12).padding(.vertical, 6)
            }
            if !book.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(book.attachments.enumerated()), id: \.offset) { i, f in
                            HStack(spacing: 6) {
                                Text(f.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 188)
                                Button {
                                    guard book.attachments.indices.contains(i) else { return }
                                    book.attachments.remove(at: i)
                                    if !book.ready {
                                        book.confirming = false
                                        book.blur()
                                    }
                                } label: {
                                    Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                                }
                                .buttonStyle(.plain).help(tr("移除附件", "Remove attachment"))
                            }.font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6).background(
                                ink.opacity(0.055), in: Capsule())
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            if book.confirming {
                HStack(spacing: 12) {
                    Button {
                        book.cancel()
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 24, height: 24)
                    }.help(tr("返回编辑  Esc", "Back to editing  Esc"))
                    Spacer()
                    Text(tr("重复", "Repeat"))
                    Button {
                        book.adjust(book.target - 1)
                    } label: {
                        Image(systemName: "minus").frame(width: 20, height: 22)
                    }.help(tr("减少次数", "Decrease repetitions")).disabled(book.target <= 1)
                    Text(String(book.target)).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                        .frame(minWidth: 22).padding(.horizontal, 5).padding(.vertical, 3).background(
                            ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 6)
                        )
                        .help(tr("直接输入数字修改次数", "Type a number to set the review target"))
                    Button {
                        book.adjust(book.target + 1)
                    } label: {
                        Image(systemName: "plus").frame(width: 20, height: 22)
                    }.help(tr("增加次数", "Increase repetitions"))
                    Text(tr("次", book.target == 1 ? "time" : "times"))
                    Button {
                        book.submit()
                    } label: {
                        Image(systemName: "return").font(.system(size: 13, weight: .semibold)).foregroundStyle(
                            Color(nsColor: .textBackgroundColor)
                        )
                        .frame(width: 40, height: 27).background(ink, in: Capsule())
                    }.help(tr("确认添加  ↩", "Add note  ↩")).accessibilityLabel(tr("确认添加", "Add note"))
                }.buttonStyle(.plain).font(.system(size: 13)).padding(.horizontal, 4).padding(.top, 2)
            }
            if book.busy { ProgressView().controlSize(.small) }
        }.disabled(book.busy || book.failed)
    }
}
struct Resource: View {
    let typeSize: CGFloat
    let url: URL
    @Local private var thumb: NSImage?
    var body: some View {
        Group {
            if let thumb {
                Image(nsImage: thumb).resizable().scaledToFit()
                    .frame(maxWidth: min(thumb.size.width, 500), maxHeight: 280, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "doc").font(.system(size: 16))
                    Text(url.lastPathComponent).font(Font(PageType.font(max(12, typeSize - 2)))).lineLimit(2)
                        .truncationMode(.middle)
                }.padding(.horizontal, 10).padding(.vertical, 6).background(
                    ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
        }.task(id: url) {
            guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return }
            let result = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(
                    src, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1100,
                    ] as CFDictionary)
            }.value
            if let cg = result { thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
        }
    }
}

// Points on a 525 × 749 pt notebook. Keep the paper and its turn in the same bounds.
enum PageLayout {
    static let side: CGFloat = 20
    static let top: CGFloat = 30
    static let bottom: CGFloat = 18
    static let border: CGFloat = 3
    static let inset: CGFloat = 9
    static let minimumLine: CGFloat = 26
    static let rowPadding: CGFloat = 13
    static let ruleGap: CGFloat = 4.5
    static let ruleWeight: CGFloat = 0.5
    static let paper = Color(red: 0.991, green: 0.982, blue: 0.977)
    static func pitch(_ size: CGFloat) -> CGFloat {
        max(minimumLine, size * 1.2) + 2 * (rowPadding + ruleGap)
    }
}

// Keyboard input is routed by Controller.key so the search field keeps its query
// and one edit can update all selected targets, including rows outside the viewport.
private struct RemainingField: View {
    let remaining: Int
    var body: some View {
        Text(String(remaining))
            .font(.system(size: 15, weight: .medium)).monospacedDigit()
            .fixedSize().padding(.horizontal, 7).frame(minWidth: 36, minHeight: 26)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ink.opacity(0.42), lineWidth: 1))
            .accessibilityLabel(tr("待重复次数", "Reviews remaining"))
            .accessibilityValue(String(remaining))
            .allowsHitTesting(false)
    }
}

enum RowMarker {
    case pin, highlight

    static func marker(for note: Note) -> RowMarker? {
        if note.pinnedAt != nil && !note.completed { return .pin }
        return note.highlighted == true ? .highlight : nil
    }
    var color: Color { self == .pin ? Color(red: 0.79, green: 0.39, blue: 0.37) : highlightInk }
    func fill(dark: Bool) -> Color { color.opacity(dark ? 0.23 : self == .pin ? 0.13 : 0.17) }
}

private struct ReadingTarget: Equatable {
    let id: UUID
    let count: Int
    let answer: Bool
    let y: CGFloat
}
private struct ReadingPosition: PreferenceKey {
    static let defaultValue: [ReadingTarget] = []
    static func reduce(value: inout [ReadingTarget], nextValue: () -> [ReadingTarget]) {
        value.append(contentsOf: nextValue())
    }
}

extension Book {
    // Both measurements use the new layout, since revealing a word may reflow several lines.
    static func readingShift(answer: CGFloat, next: CGFloat?, height: CGFloat, size: CGFloat) -> CGFloat {
        let margin = min(height * 0.12, size * 1.8)
        guard let next else {
            return answer >= margin && answer <= height - margin ? 0 : answer - height * 0.30
        }
        if next < margin { return next - height * 0.30 }
        if next <= height * 0.65 { return 0 }
        let ideal = next - height * 0.30
        let limit = answer - margin
        // Reduce travel if the previous answer would disappear above the viewport.
        if next - limit <= height - margin { return max(0, min(ideal, limit)) }
        return ideal
    }

    @MainActor func scrollReading(from start: CGFloat, shift: CGFloat, pause: Bool, reduceMotion: Bool) {
        guard let scroll = reviewScroll else { return }
        stopReadingScroll()
        let clip = scroll.contentView
        func move(_ y: CGFloat) {
            var bounds = clip.bounds
            bounds.origin.y = y
            let point = clip.constrainBoundsRect(bounds).origin
            if abs(point.y - clip.bounds.minY) > 0.25 {
                clip.scroll(to: point)
                scroll.reflectScrolledClipView(clip)
            }
        }
        move(start)
        var destination = clip.bounds
        destination.origin.y = start + shift
        let end = clip.constrainBoundsRect(destination).origin.y
        guard abs(end - clip.bounds.minY) > 0.5 else { return }
        let begin = CACurrentMediaTime() + (pause ? 0.45 : 0)
        let tick: @MainActor @Sendable (Timer) -> Void = { [weak self] timer in
            guard let self, self.readingTimer === timer, scroll.window != nil else { timer.invalidate(); return }
            let t = reduceMotion ? 1 : min(1, max(0, (CACurrentMediaTime() - begin) / 0.25))
            move(start + (end - start) * t * t * (3 - 2 * t))
            if t >= 1 { self.stopReadingScroll() }
        }
        let timer = Timer(fire: Date(timeIntervalSinceNow: pause ? 0.45 : 0), interval: 1.0 / 120, repeats: true) { timer in
            MainActor.assumeIsolated { tick(timer) }
        }
        readingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

struct NoteRow: View {
    @AppStorage(Highlights.wordHintsKey, store: preferences) private var wordHints = false
    @ObservedObject var book: Book
    let note: Note
    let active: Bool
    @Environment(\.colorScheme) private var scheme
    private func line(_ text: AttributedString) -> some View {
        Text(text).font(Font(PageType.font(book.typeSize))).lineSpacing(book.typeSize * 0.35)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: PageLayout.minimumLine, alignment: .leading)
    }
    private var passage: some View {
        let count = book.shown(note)
        let current = active && book.review.ids.count < 2
        let dark = scheme == .dark
        let text = Highlights.cloze(note, revealed: count, dark: dark, hints: wordHints)
        let paragraphs = text.characters.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        let measuring = current && note.hasBlanks && count > 0
        let next = measuring ? text.runs.first { $0.foregroundColor == .gray }?.range : nil
        let answer = measuring ? text.runs.last { $0.foregroundColor != nil && $0.foregroundColor != .gray }?.range : nil
        return VStack(alignment: .leading, spacing: 28) {
            ForEach(paragraphs.indices, id: \.self) { i in
                let part = paragraphs[i]
                line(AttributedString(text[part.startIndex..<part.endIndex]))
                    .background(alignment: .topLeading) {
                        ForEach([false,true], id: \.self) { isAnswer in
                            if let target = isAnswer ? answer : next,
                               target.lowerBound >= part.startIndex, target.lowerBound < part.endIndex {
                                line(AttributedString(text[part.startIndex..<min(target.upperBound,part.endIndex)]))
                                    .hidden().accessibilityHidden(true)
                                    .overlay {
                                        GeometryReader { proxy in
                                            Color.clear.preference(key: ReadingPosition.self, value: [ReadingTarget(
                                                id: note.id, count: count, answer: isAnswer, y: proxy.frame(in: .scrollView).maxY)])
                                        }
                                    }
                            }
                        }
                    }
            }
        }
    }
    private func selectRow() {
        book.select(note, flags: book.clickFlags)
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                if !note.text.isEmpty {
                    passage
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { if let name = note.textFile { book.open(note, name) } }
                        .help(note.hasBlanks ? tr("按回车逐个揭晓，点按已选条目全部显示或隐藏", "Press Return to reveal one answer at a time. Click the selected note to show or hide all.") : "")
                }
                ForEach(note.files, id: \.self) { name in
                    Resource(typeSize: book.typeSize, url: book.library.file(name))
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { book.open(note, name) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle()).onTapGesture {
                    selectRow()
                }
            if book.review.shows(note.id, counter: book.counter) {
                RemainingField(remaining: note.remaining)
            }
        }
        .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, PageLayout.rowPadding)
        .background {
            let dark = scheme == .dark
            let marker = RowMarker.marker(for: note)
            let fill = marker?.fill(dark: dark) ?? Color.clear
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            shape.fill(fill)
                .overlay(
                    shape.fill(
                        (dark ? Color.white : Color.black).opacity(
                            active ? (dark ? 0.23 : book.review.ids.count > 1 ? 0.12 : 0.045) : 0))
                )
                .overlay(
                    shape.strokeBorder(active && dark ? Color.white.opacity(0.48) : Color.clear, lineWidth: 1)
                )
                .overlay(alignment: .leading) {
                    if let marker { Capsule().fill(marker.color).frame(width: 3).padding(.vertical, 13).padding(.leading, 4) }
                }
        }
        .contentShape(Rectangle())
    }
}
private struct Rules: View {
    let spacing: CGFloat
    let shade: Color
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            var y = spacing
            while y < size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }
            ctx.stroke(path, with: .color(shade), lineWidth: PageLayout.ruleWeight)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
private struct FindBounds: NSViewRepresentable {
    let book: Book
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        book.findPanel = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct FindInput: NSViewRepresentable {
    let book: Book
    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let book = (delegate as? Delegate)?.book,
                      book.finding, book.findField === self else { return }
                window?.makeFirstResponder(self)
            }
        }
    }
    final class Delegate: NSObject, NSTextFieldDelegate {
        let book: Book
        init(_ book: Book) { self.book = book }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { book.query = field.stringValue }
        }
    }
    func makeCoordinator() -> Delegate { Delegate(book) }
    func makeNSView(context: Context) -> NSTextField {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.stringValue = book.query
        book.findField = field
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        field.setAccessibilityLabel(tr("搜索条目", "Find items"))
    }
}

private struct FindResults: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var book: Book
    private func snippet(_ note: Note) -> Text {
        let word = book.keyword
        let raw = note.searchSource(word) ?? note.text
        let text = raw.replacingOccurrences(of: "\n", with: " ")
        guard let range = text.localizedStandardRange(of: word) else { return Text(text) }
        let start = text.index(range.lowerBound, offsetBy: -9, limitedBy: text.startIndex) ?? text.startIndex
        let prefix = (start == text.startIndex ? "" : "…") + text[start..<range.lowerBound]
        let hit = Text(String(text[range])).bold().underline()
        return Text("\(prefix)\(hit)\(text[range.upperBound...].prefix(90))")
    }
    var body: some View {
        let matches = book.matches
        let target = book.match?.id
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if matches.isEmpty {
                        Text(tr("未找到条目", "No matches")).foregroundStyle(.secondary).padding(.top, 10)
                    }
                    ForEach(matches) { note in
                        HStack(spacing: 6) {
                            Button {
                                book.select(note, flags: book.clickFlags)
                            } label: {
                                HStack(spacing: 8) {
                                    snippet(note).font(Font(PageType.font(min(21, book.typeSize)))).lineLimit(1)
                                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                    if note.completed {
                                        Text(tr("已完成", "Completed")).font(.caption).foregroundStyle(.secondary)
                                    } else if book.seen.contains(note.id) {
                                        Text(tr("本轮已复习", "Reviewed")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.leading, 14).padding(.trailing, book.search.shows(note.id, counter: book.matchCounter) ? 0 : 14).frame(height: 44)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).focusable(false)
                            if book.search.shows(note.id, counter: book.matchCounter) {
                                RemainingField(remaining: note.remaining)
                                    .padding(.trailing, 8)
                            }
                        }
                        .background(ink.opacity(target == note.id || book.search.ids.contains(note.id) ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
                        .background {
                            if let marker = RowMarker.marker(for: note) {
                                RoundedRectangle(cornerRadius: 7).fill(marker.fill(dark: scheme == .dark))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(marker.color).frame(width: 3).padding(.vertical, 10).padding(.leading, 4)
                                    }
                            }
                        }
                        .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
                        .id(note.id)
                    }
                }
            }
            .onChange(of: target) { _, id in if let id { proxy.scrollTo(id) } }
            .onChange(of: target) { _, _ in if let target { proxy.scrollTo(target) } }
        }
    }
}

// Preserve AppKit's track, thumb geometry and hit testing.
private struct QuietScroller: NSViewRepresentable {
    let book: Book
    final class Anchor: NSView {
        weak var book: Book?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = self.enclosingScrollView else { return }
                self.book?.reviewScroll = scroll
                scroll.verticalScroller?.alphaValue = 0.55
            }
        }
    }
    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.book = book
        return anchor
    }
    func updateNSView(_ view: Anchor, context: Context) {}
}

// Keyboard navigation can interrupt an in-flight fade, even for rows whose
// active state did not change.
private struct ReviewFocus: AnimatableModifier {
    var strength: Double
    let immediate: Bool
    let target: Double
    var animatableData: Double {
        get { strength }
        set { strength = newValue }
    }
    func body(content: Content) -> some View {
        let amount = immediate ? target : strength
        content.blur(radius: 3.6 * amount).opacity(1 - 0.62 * amount)
    }
}

private struct RowFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct Notebook: View {
    static let focusKey = "ReviewFocusMode"
    static let progressKey = "ShowRoundProgress"
    @AppStorage(Notebook.progressKey, store: preferences) private var showProgress = false
    @AppStorage(Notebook.focusKey, store: preferences) private var focusMode = false
    @ObservedObject var book: Book
    var practice: Onboarding? = nil
    @Local private var drop = false
    static let scrolled = Notification.Name("Enter.reviewScrolled")
    static let navigated = Notification.Name("Enter.reviewNavigation")
    static func navigate(_ book: Book, _ action: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            NotificationCenter.default.post(name: navigated, object: book)
            action()
        }
    }
    @Local private var immediate = false
    @Local private var peekTimer: Timer?
    private func peek() {
        let seconds: TimeInterval = 2
        guard reviewing, practice == nil else { return }
        immediate = false
        if let peekTimer { peekTimer.fireDate = Date().addingTimeInterval(seconds); return }
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 3)) { peekTimer = nil }
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.36)) { peekTimer = timer }
        RunLoop.main.add(timer, forMode: .common)
    }
    private func endPeek() {
        peekTimer?.invalidate()
        peekTimer = nil
    }
    private var reviewing: Bool {
        (practice != nil || focusMode) && !book.finding && !book.writing && !book.ready && !book.confirming && !book.busy
    }
    @Local private var settled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    var rule: Color { scheme == .dark ? Color.white.opacity(0.24) : Color.black.opacity(0.115) }
    var list: some View {
        let rows = book.rows
        let focusing = settled && reviewing
        let soften = focusing && peekTimer == nil
        let selected = book.review.id ?? rows.first?.id
        return ScrollViewReader { reader in
            GeometryReader { page in
                let pitch = PageLayout.pitch(book.typeSize)
                let editing = book.writing || book.ready || book.confirming || book.busy
                let header: CGFloat = editing || book.finding ? 0 : min(36, page.size.height * 0.055)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { n in
                            let active = !book.focused && (selected == n.id || book.review.ids.contains(n.id))
                            let amount = soften && !active ? 1.0 : 0.0
                            NoteRow(book: book, note: n, active: active)
                                .modifier(ReviewFocus(strength: amount, immediate: immediate, target: amount))
                                .animation(reduceMotion || book.stepAnchor != nil ? nil : .easeInOut(duration: 0.36), value: active)
                                .background {
                                    GeometryReader { row in
                                        Color.clear.preference(key: RowFrames.self, value: [n.id: row.frame(in: .scrollView)])
                                    }
                                }
                                .animation(reduceMotion ? nil : .easeInOut(duration: focusing ? 0.85 : 0.36),
                                           value: focusing)
                                .padding(.vertical, PageLayout.ruleGap)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(rule).frame(height: PageLayout.ruleWeight)
                                        .allowsHitTesting(false)
                                }
                                .id(n.id)
                        }
                        if let practice {
                            PracticeHint(book: book, session: practice)
                                .padding(.vertical, min(42, page.size.height * 0.075))
                                .frame(maxWidth: .infinity)
                                .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: PageLayout.ruleWeight) }
                        }
                    }.frame(maxWidth: .infinity)
                        .overlay(alignment: .bottom) {
                            Rules(spacing: pitch, shade: rule)
                                .frame(width: page.size.width, height: page.size.height)
                                .offset(y: page.size.height)
                        }
                        .background(QuietScroller(book: book).frame(width: 0, height: 0))
                        .padding(.top, header)
                        .frame(minHeight: max(0, page.size.height - pitch / 2), alignment: .top)
                        .clipped()
                }
            }
            .onPreferenceChange(ReadingPosition.self) { positions in
                guard let request = book.followBlank, let scroll = book.reviewScroll,
                      let note = book.current, note.id == request.id,
                      let answer = positions.first(where: { $0.answer && $0.id == request.id && $0.count == book.shown(note) })
                else { return }
                let clip = scroll.contentView.bounds
                let delta = clip.minY - request.offset
                let last = answer.y + delta
                let next = positions.first { !$0.answer && $0.id == answer.id && $0.count == answer.count }.map { $0.y + delta }
                let shift = Book.readingShift(answer: last, next: next, height: clip.height, size: book.typeSize)
                let pause = last > 0 && last <= clip.height && last - shift < 0
                DispatchQueue.main.async {
                    guard book.followBlank?.token == request.token, book.current?.id == request.id else { return }
                    book.scrollReading(from: request.offset, shift: shift, pause: pause, reduceMotion: reduceMotion)
                }
            }
            .onPreferenceChange(RowFrames.self) { frames in
                book.rowFrames = frames
            }
            .onChange(of: book.shuffleEnabled) { _, _ in
                if let id = selected { DispatchQueue.main.async { reader.scrollTo(id, anchor: .top) } }
            }
            .onChange(of: book.locatedResult) { _, id in
                if let id { DispatchQueue.main.async { reader.scrollTo(id) } }
            }
            .onChange(of: book.current?.pinnedAt) { _, _ in
                if book.stepAnchor == nil, let id = selected { DispatchQueue.main.async { reader.scrollTo(id) } }
            }
            .onChange(of: selected) { _, id in
                let position = book.restoreOffset
                book.restoreOffset = nil
                guard let id else { return }
                if book.stepAnchor?.id == id, position == nil {
                    if book.rowFrames[id] == nil { reader.scrollTo(id) }
                    else { book.alignStep(id) }
                    DispatchQueue.main.async {
                        guard book.stepAnchor?.id == id else { return }
                        if book.rowFrames[id] != nil { book.alignStep(id) }
                        book.stepAnchor = nil
                    }
                    return
                }
                DispatchQueue.main.async {
                    guard book.current?.id == id else { return }
                    reader.scrollTo(id)
                    guard let position, position.id == id else { return }
                    DispatchQueue.main.async {
                        guard book.current?.id == id, let scroll = book.reviewScroll else { return }
                        let clip = scroll.contentView
                        var bounds = clip.bounds
                        bounds.origin.y = position.y
                        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                        scroll.reflectScrolledClipView(clip)
                    }
                }
            }
        }
    }
    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                if book.finding {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium))
                            FindInput(book: book).frame(height: 21)
                            if !book.keyword.isEmpty {
                                Text(String(book.matches.count)).font(.system(size: 13)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 14).frame(height: 39)
                        .background(scheme == .dark ? Color(white: 0.12) : Color.white)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            book.stopMatchAdjustment()
                            if let field = book.findField, field.currentEditor() == nil { book.window?.makeFirstResponder(field) }
                        }
                        if !book.keyword.isEmpty {
                            Divider()
                            // Share the available height between results and review, in whole rows.
                            let available = proxy.size.height - PageLayout.top - PageLayout.bottom - 2 * PageLayout.inset - 60
                            let capacity = max(1, Int((available / 88).rounded()))
                            FindResults(book: book)
                                .frame(height: CGFloat(max(1, min(book.matches.count, capacity))) * 44)
                        }
                    }
                    .background(scheme == .dark ? Color(white: 0.21) : Color(white: 0.91))
                    .background(FindBounds(book: book).allowsHitTesting(false))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ink.opacity(0.65), lineWidth: 1).allowsHitTesting(false))
                    .padding(.bottom, 20)
                } else if book.writing || book.ready || book.confirming || book.busy {
                    Compose(book: book).padding(.bottom, 15)
                }
                if let practice, book.rows.isEmpty {
                    PracticeHint(book: book, session: practice)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list.id(book.round).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .disabled(book.confirming || book.busy)
                    if book.canReturnToReview {
                        Button {
                            Self.navigate(book, book.returnToReview)
                        } label: {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                                .frame(width: 36, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).focusable(false)
                        .accessibilityLabel(tr("返回原处", "Return to previous position"))
                        .disabled(!book.available || book.isTurning)
                        .help(tr("返回添加前的位置", "Return to where you left off"))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, max(PageLayout.inset, (proxy.size.width - 960) / 2))
            .padding(.vertical, PageLayout.inset)
            .overlay {
                Rectangle().strokeBorder(Color(nsColor: book.cover.ink), lineWidth: PageLayout.border)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(.horizontal, PageLayout.side)
            .padding(.top, PageLayout.top).padding(.bottom, PageLayout.bottom)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture().onEnded { _ in
                peek()
            })
        }
        .task {
            try? await Task.sleep(for: .milliseconds(80))
            settled = true
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.scrolled)) { event in
            if let w = event.object as? NSWindow, w === book.window { book.stopReadingScroll(); peek() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { event in
            if let scroll = event.object as? NSScrollView, scroll.window === book.window { book.stopReadingScroll(); peek() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.navigated, object: book)) { _ in
            guard reviewing else { return }
            immediate = true
            endPeek()
        }
        .onChange(of: reviewing) { _, _ in immediate = false; endPeek() }
        .onDisappear { book.stopReadingScroll(); endPeek(); book.targetFile(nil) }
        .background(scheme == .dark ? Color.black : PageLayout.paper)
        .tint(ink)
        .overlay {
            if drop {
                RoundedRectangle(cornerRadius: 20).strokeBorder(ink, lineWidth: 2).padding(6).allowsHitTesting(
                    false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let practice {
                Button(practice.finished ? tr("返回笔记本", "Back to notebook") : tr("跳过导览", "Skip tour")) {
                    practice.window.close()
                }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, PageLayout.side)
                    .frame(height: PageLayout.top)
            } else if showProgress {
                Text(verbatim: book.progress)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, PageLayout.side)
                    .frame(height: PageLayout.top)
                    .accessibilityLabel(tr("本轮剩余条目与总数", "Remaining and total this round"))
                    .accessibilityValue(book.progress)
                    .allowsHitTesting(false)
            }
        }
        .quickLookPreview($book.preview, in: book.previewFiles)
        .dropDestination(for: URL.self) { urls, _ in
            book.dropFiles(urls)
        } isTargeted: { targeted in
            drop = targeted && book.acceptsDrop
            book.targetFile(drop ? NSPasteboard(name: .drag) : nil)
        }
        .alert(appName, isPresented: Binding(get: { book.issue != nil }, set: { if !$0 { book.issue = nil } })) {
            Button(tr("好", "OK")) { book.issue = nil }
        } message: {
            Text(book.issue ?? "")
        }
    }
}
