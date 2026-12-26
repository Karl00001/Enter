import AppKit
import SwiftUI

struct CardPrompt: Codable, Identifiable {
    let id: UUID
    var name: String
    var body: String

    static var general: String {
        tr("""
           将材料整理成用于主动回忆的填空式闪卡。
           改正材料中的错误。
           尽量把关键词挖空，保留足够的线索，便于回忆答案。
           补充必要的上下文。
           """, """
           Turn the material into cloze flashcards for active recall.
           Correct any errors in the material.
           Hide keywords wherever possible, leaving enough context to recall the answers.
           Add context where needed.
           """)
    }
    static var format: String {
        tr("用方括号括起答案，如[这样]。只输出纯文本，每行一条，不加项目符号、序号或说明。", "Put the answers in square brackets [like this]. Output plain text only, one card per line, without bullets, numbering, or commentary.")
    }
    init() {
        id = UUID()
        name = ""
        body = Self.general
    }
    var complete: String { body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" + Self.format }
    private static let key = "FlashcardPrompts.v1"
    static var saved: [CardPrompt] {
        guard let data = preferences.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    func store(remove: Bool = false) throws {
        var all = try preferences.data(forKey: Self.key).map { try JSONDecoder().decode([Self].self, from: $0) } ?? []
        if remove { all.removeAll { $0.id == id } }
        else if let i = all.firstIndex(where: { $0.id == id }) { all[i] = self }
        else { all.append(self) }
        preferences.set(try JSONEncoder().encode(all), forKey: Self.key)
    }
    func copy(to board: NSPasteboard) -> Bool {
        board.clearContents()
        return board.setString(complete, forType: .string)
    }
}

final class PromptText: NSTextView {
    var changed: ((String) -> Void)?
    override func didChangeText() {
        super.didChangeText()
        if isEditable && !hasMarkedText() { changed?(string) }
    }
    static let ruleColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(srgbRed: dark ? 0.65 : 0.43, green: dark ? 0.65 : 0.43, blue: dark ? 0.65 : 0.43, alpha: 1)
    }
}

private struct PromptPage: NSViewRepresentable {
    @Binding var bodyText: String
    let readOnly: Bool
    var rules = false
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let t = PromptText(frame: NSRect(x: 0, y: 0, width: 500, height: 100))
        t.isRichText = false
        t.isEditable = !readOnly && !rules
        t.isSelectable = true
        t.allowsUndo = t.isEditable
        t.drawsBackground = false
        t.isVerticallyResizable = true
        t.isHorizontallyResizable = false
        t.autoresizingMask = [.width]
        t.minSize = .zero
        t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        t.textContainer?.containerSize = NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude)
        t.textContainer?.widthTracksTextView = true
        t.textContainer?.lineFragmentPadding = 0
        t.insertionPointColor = .labelColor
        t.isAutomaticSpellingCorrectionEnabled = false
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        let attributes: [NSAttributedString.Key: Any] = [.font: PageType.font(22), .foregroundColor: rules ? PromptText.ruleColor : NSColor.textColor, .paragraphStyle: style]
        t.defaultParagraphStyle = style
        t.textStorage?.setAttributedString(NSAttributedString(string: bodyText, attributes: attributes))
        t.typingAttributes = attributes
        if t.isEditable { t.changed = { bodyText = $0 } }
        t.setAccessibilityLabel(rules ? tr("输出格式", "Output format") : tr("提示词正文", "Prompt body"))
        scroll.documentView = t
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

private struct PromptEditor: View {
    @Local var prompt: CardPrompt
    let editing: Bool
    let readOnly: Bool
    let finish: (Bool) -> Void
    @Local private var deleting = false
    @Local private var error = ""
    @Environment(\.colorScheme) private var scheme
    private var name: String { prompt.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        ["通用提示词", "General Prompt"].contains(name) ||
            CardPrompt.saved.contains { $0.id != prompt.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }
    private var canSave: Bool {
        !readOnly && !name.isEmpty && !duplicate && !prompt.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private func save(remove: Bool = false) {
        guard !readOnly, remove || canSave else { return }
        do {
            prompt.name = name
            try prompt.store(remove: remove)
            finish(true)
        } catch { self.error = error.localizedDescription }
    }
    private var rule: Color { scheme == .dark ? Color.white.opacity(0.24) : Color.black.opacity(0.115) }
    private func section(_ text: Binding<String>, rules: Bool = false) -> some View {
        PromptPage(bodyText: text, readOnly: readOnly || rules, rules: rules)
            .padding(.horizontal, 18)
            .padding(.vertical, PageLayout.rowPadding)
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(rule, lineWidth: 1).allowsHitTesting(false))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: PageLayout.inset) {
            Group {
                if readOnly { Text(tr("通用提示词", "General Prompt")) }
                else {
                    TextField(tr("提示词名称", "Prompt name"), text: $prompt.name)
                        .textFieldStyle(.plain).onSubmit { if canSave { save() } }
                }
            }.font(Font(PageType.font(24)))
                .padding(.horizontal, 18).padding(.vertical, PageLayout.rowPadding)
            section($prompt.body)
            section(.constant(CardPrompt.format), rules: true).frame(height: 160)
            HStack(spacing: 18) {
                if editing {
                    Button(tr("删除", "Delete"), role: .destructive) { deleting = true }
                        .alert(tr("删除这条提示词？", "Delete this prompt?"), isPresented: $deleting) {
                            Button(tr("删除", "Delete"), role: .destructive) { save(remove: true) }
                            Button(tr("取消", "Cancel"), role: .cancel) {}
                        }
                }
                if !readOnly && duplicate { Text(tr("名称已使用", "Name already in use")).foregroundStyle(.secondary) }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                Spacer()
                Button(readOnly ? tr("关闭", "Close") : tr("取消", "Cancel")) { finish(false) }
                    .keyboardShortcut(.cancelAction).foregroundStyle(.secondary)
                if !readOnly {
                    Button(tr("保存", "Save")) { save() }.keyboardShortcut(.defaultAction).disabled(!canSave)
                }
            }.buttonStyle(.plain).font(Font(PageType.font(19)))
                .padding(.horizontal, 18).padding(.vertical, 8)
        }
        .padding(PageLayout.inset)
        .overlay(Rectangle().strokeBorder(scheme == .dark ? Color.white : Color.black,
                                         lineWidth: PageLayout.border).allowsHitTesting(false))
        .padding(.horizontal, PageLayout.side)
        .padding(.top, PageLayout.top).padding(.bottom, PageLayout.bottom)
        .tint(ink)
        .frame(minWidth: 440, minHeight: 400)
        .background(scheme == .dark ? Color.black : PageLayout.paper)
    }
}

// Keep the menu tracking until a second click has had time to arrive.
final class PromptMenuRow: NSView {
    weak var owner: Controller?
    private var pending: Timer?
    private var dismiss: Timer?
    private(set) var copied = false
    init(owner: Controller, title: String) {
        self.owner = owner
        let width = (title as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width
        super.init(frame: NSRect(x: 0, y: 0, width: min(430, max(205, ceil(width) + 55)), height: 26))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        guard let item = enclosingMenuItem else { return }
        if item.isHighlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 5, yRadius: 5).fill()
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = copied ? tr("已复制", "Copied") : item.title
        let font = NSFont.menuFont(ofSize: 0)
        let height = ceil(font.ascender - font.descender + font.leading)
        (text as NSString).draw(in: NSRect(x: 20, y: floor((bounds.height-height)/2), width: bounds.width-32, height: height+2),
            withAttributes: [.font: font, .foregroundColor: item.isHighlighted ? NSColor.selectedMenuItemTextColor : NSColor.labelColor,
                             .paragraphStyle: style])
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        activate(clicks: event.clickCount)
    }
    func activate(clicks: Int) {
        guard let item = enclosingMenuItem, let owner else { return }
        dismiss?.invalidate()
        if clicks >= 2 || pending != nil {
            pending?.invalidate()
            pending = nil
            item.menu?.cancelTracking()
            DispatchQueue.main.async { owner.openPrompt(item.representedObject as? CardPrompt, readOnly: item.representedObject == nil) }
            return
        }
        let timer = Timer(timeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self, weak item] _ in
            guard let self, let item else { return }
            self.pending = nil
            self.owner?.copyCardPrompt(item)
        }
        pending = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func showCopied() {
        copied = true
        needsDisplay = true
        dismiss?.invalidate()
        let timer = Timer(timeInterval: 0.72, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.copied = false
            self.needsDisplay = true
            if self.enclosingMenuItem?.isHighlighted == true { self.enclosingMenuItem?.menu?.cancelTracking() }
        }
        dismiss = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

extension Controller {
    @objc func copyCardPrompt(_ sender: NSMenuItem) {
        let prompt = sender.representedObject as? CardPrompt ?? CardPrompt()
        guard prompt.copy(to: promptBoard) else { NSSound.beep(); return }
        if let row = sender.view as? PromptMenuRow, row.window?.isVisible == true {
            row.showCopied()
        } else if let host = window?.contentView {
            let label = NSTextField(labelWithString: tr("已复制", "Copied"))
            label.font = PageType.font(17)
            label.alignment = .center
            label.textColor = .textBackgroundColor
            label.wantsLayer = true
            label.layer?.cornerRadius = 10
            label.layer?.backgroundColor = NSColor.labelColor.cgColor
            label.frame = NSRect(x: host.bounds.midX - 50, y: host.bounds.maxY - 72, width: 100, height: 24)
            label.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
            host.addSubview(label)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { label.removeFromSuperview() }
        }
    }
    @objc func editCardPrompt(_ sender: NSMenuItem) {
        openPrompt(sender.representedObject as? CardPrompt, readOnly: false)
    }
    func openPrompt(_ prior: CardPrompt?, readOnly: Bool) {
        guard let parent = window, parent.attachedSheet == nil else { return }
        let screen = parent.screen?.visibleFrame.size ?? NSSize(width: 1024, height: 850)
        let size = NSSize(width: min(600, screen.width - 64), height: min(560, screen.height - 100))
        let sheet = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        let editor = PromptEditor(prompt: prior ?? CardPrompt(), editing: prior != nil, readOnly: readOnly) { [weak sheet, weak self] changed in
            if let sheet { sheet.sheetParent?.endSheet(sheet) }
            if changed { self?.menu() }
        }
        let host = NSHostingView(rootView: editor)
        host.sizingOptions = []
        sheet.contentView = host
        sheet.minSize = NSSize(width: 460, height: 420)
        parent.beginSheet(sheet)
    }
}
