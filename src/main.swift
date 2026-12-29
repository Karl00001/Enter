import AppKit
import UniformTypeIdentifiers
import SwiftUI

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    var tour: Onboarding?
    private var books = [NSWindow: Book]()
    private(set) var shelf: Shelf!
    private var drafts = [Book]()
    @objc func newWindow() {
        do {
            let root = try shelf.current()
            if let draft = drafts.last {
                try draft.connect(Library(root: root))
                drafts.removeLast()
                createWindow(draft)
                window.makeKeyAndOrderFront(nil)
            } else { try openBook(root) }
        } catch { report(error) }
    }
    func report(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }
    func windowDidBecomeKey(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let b = books[w] else { return }
        window = w
        book = b
        b.refresh()
        guard !b.folderRemoved else { return }
        if !b.failed { preferences.set(b.library.folderName, forKey: Shelf.last) }
        menu()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard books.count > 1, let b = books[sender] else { return true }
        return canClose(b)
    }
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let closed = books[w],
              books.count > 1 || closed.folderRemoved else { return }
        books.removeValue(forKey: w)
        closed.inbox = nil
        if closed.folderRemoved {
            closed.window = nil
            if closed.hasUnsaved { drafts.append(closed) }
        }
        if w === window {
            let remaining = NSApp.orderedWindows.filter { books[$0] != nil }
            let sibling = books.first { $0.value.library.root == closed.library.root }?.key
            guard let next = sibling ?? remaining.first(where: { $0.isKeyWindow })
                ?? remaining.first ?? books.keys.first else { return }
            window = next
            book = books[next]
            menu()
        }
    }
    @objc func syncWindows(_ notification: Notification) {
        guard books.count > 1, let path = notification.object as? String else { return }
        for b in books.values where b.library.root.path == path && !b.busy && b.checkLocation() && !b.failed {
            do { try b.applyChanges(b.library.load(readText: false)) } catch {
                b.issue = error.localizedDescription
            }
        }
    }
    var book: Book!
    var window: NSWindow!
    var monitor: Any?
    var guideWindow: NSWindow?, syntaxWindow: NSWindow?
    private var syntaxTitle: String { tr("常用 Markdown 语法", "Markdown Quick Reference") }
    #if TESTING
    let promptBoard = NSPasteboard.withUniqueName()
    #else
    let promptBoard = NSPasteboard.general
    #endif
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if TESTING
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let firstRun = CommandLine.arguments.contains("--test-tour")
        #else
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Enter", isDirectory: true)
        let firstRun = Onboarding.shouldStart(root: folder) && !CommandLine.arguments.contains("--blank")
        #endif
        do {
            shelf = try Shelf(folder)
            book = Book(root: try shelf.current())
        } catch {
            report(error)
            NSApp.terminate(nil)
            return
        }
        menu()
        #if !TESTING
            NSApp.servicesProvider = self
            NSUpdateDynamicServices()
        #endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncWindows(_:)), name: Library.didWrite, object: nil)
        createWindow(book)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, [36, 76, 1].contains(event.keyCode),
               event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
               let editor = (event.window ?? NSApp.keyWindow)?.firstResponder as? DraftText {
                if editor.hasMarkedText() { return event }
                if !event.isARepeat { editor.saveNote() }
                return nil
            }
            if event.type == .scrollWheel {
                if let w = event.window, self.books[w] != nil {
                    NotificationCenter.default.post(name: Notebook.scrolled, object: w)
                }
                return event
            }
            if let tour = self.tour, event.type == .keyDown, (event.window ?? NSApp.keyWindow) === tour.window {
                return tour.handle(event)
            }
            if event.window === self.window, self.book.isTurning, !event.modifierFlags.contains(.command) {
                return nil
            }
            if event.type == .leftMouseDown {
                if event.window === self.window, !self.book.confirming {
                    self.book.clickFlags = event.modifierFlags
                    if self.book.finding, let panel = self.book.findPanel,
                       let content = self.window.contentView,
                       content.bounds.contains(content.convert(event.locationInWindow, from: nil)),
                       !panel.bounds.contains(panel.convert(event.locationInWindow, from: nil)) {
                        self.book.closeFind()
                        return nil
                    }
                    if self.book.finding, let field = self.book.findField,
                       field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
                        self.book.stopMatchAdjustment()
                    }
                    if let inside = self.book.input, inside.window === self.window,
                       let scroll = inside.enclosingScrollView,
                       scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
                        if self.window.firstResponder !== inside { self.book.focus() }
                    } else if self.book.writing, let list = self.book.reviewScroll,
                              list.bounds.contains(list.convert(event.locationInWindow, from: nil)) {
                        self.book.attachEditor()
                        return nil
                    }
                }
                return event
            }
            return self.key(event)
        }
        if (firstRun && book.notes.isEmpty || CommandLine.arguments.contains("--guided-review")) && !book.failed && book.issue == nil {
            startTour()
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        book.blur()
        NSApp.activate(ignoringOtherApps: true)
        #if TESTING
            runTests(self)
        #endif
    }
    private func createWindow(_ model: Book) {
        let previous = window
        book = model
        let size = NSSize(width: 525, height: min(749, NSScreen.main?.visibleFrame.height ?? 749))
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .miniaturizable, .closable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.title = book.library.folderName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 510, height: 460)
        window.isMovableByWindowBackground = true
        book.window = window
        window.tabbingMode = .disallowed
        let host = NSHostingView(rootView: Notebook(book: book).ignoresSafeArea())
        host.sizingOptions = []
        host.wantsLayer = true
        window.contentView = host
        window.setContentSize(size)
        window.center()
        #if !TESTING
            if books.isEmpty { window.setFrameAutosaveName("NotebookFrame") }
        #endif
        if let previous, !books.isEmpty { window.setFrame(previous.frame.offsetBy(dx: 25, dy: -25), display: false) }
        books[window] = book
        window.delegate = self
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func showWindow() {
        if books.isEmpty { newWindow(); return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if book.writing && !book.confirming { book.attachEditor() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let tour { tour.window.makeKeyAndOrderFront(nil) } else { showWindow() }
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard book != nil else { return .terminateNow }
        while let draft = drafts.last {
            if !canClose(draft) { newWindow(); return .terminateCancel }
            drafts.removeLast()
        }
        for (w, b) in books where b.busy || b.hasUnsaved {
            w.makeKeyAndOrderFront(nil)
            if !canClose(b) { return .terminateCancel }
        }
        return .terminateNow
    }
    @MainActor @objc(addToEnter:userData:error:)
    func addToEnter(
        _ pb: NSPasteboard, userData: String?, error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        if books.isEmpty { newWindow() }
        do {
            guard let target = book else { throw Issue(tr("笔记本不可用。", "Notebook unavailable.")) }
            try target.capture(pb)
            target.bringForward()
        } catch { errorPointer.pointee = error.localizedDescription as NSString }
    }
    func canClose(_ book: Book) -> Bool {
        if book.busy {
            NSSound.beep()
            return false
        }
        if !book.hasUnsaved { return true }
        let a = NSAlert()
        a.messageText = tr("有一条内容还没添加", "You have an unsaved draft")
        a.informativeText = tr("关闭后将丢弃未保存和暂存的草稿。", "Closing this window will discard all drafts, including those set aside.")
        a.addButton(withTitle: tr("继续编辑", "Keep Editing"))
        a.addButton(withTitle: tr("丢弃并关闭", "Discard and Close"))
        return a.runModal() == .alertSecondButtonReturn
    }
    func key(_ event: NSEvent) -> NSEvent? {
        guard NSApp.keyWindow === window, window.attachedSheet == nil, book.issue == nil, NSApp.modalWindow == nil
        else { return event }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Let the input method consume Return and arrows throughout composition,
        // including while the text view is regaining focus.
        if !flags.contains(.command), book.writing, book.input?.hasMarkedText() == true {
            return event
        }
        func once(_ action: () -> Void) -> NSEvent? {
            if !event.isARepeat { action() }
            return nil
        }
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "f" {
            return once(findItems)
        }
        if flags == [.command], let key = event.charactersIgnoringModifiers?.lowercased(), key == "u" || key == "o" {
            return key == "u" ? once(upload) : once(openFile)
        }
        if book.finding {
            if book.preview != nil || (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            if book.navigatingMatches, flags == [.command], event.keyCode == 0 {
                return once(book.selectAllRows)
            }
            if flags == [.shift], [125, 126].contains(event.keyCode) {
                book.step(event.keyCode == 125 ? 1 : -1, extending: true)
                return nil
            }
            if book.navigatingMatches, flags == [.command], event.keyCode == 6 {
                return once(book.undo)
            }
            if book.navigatingMatches, flags.isSubset(of: .shift), event.countStep != 0 {
                return once { book.adjustCurrent(event.countStep) }
            }
            if flags.isEmpty {
                if book.matchCounter != nil, let digit = event.countDigit {
                    return once { book.typeTarget(digit, at: event.timestamp) }
                }
                switch event.keyCode {
                case 51, 117:
                    if book.matchCounter != nil { return once { book.typeTarget(nil, at: event.timestamp) } }
                    return event
                case 53: return once {
                    if book.matchCounter != nil { book.matchCounter = nil }
                    else { book.closeFind() }
                }
                case 36, 76: return once {
                    if book.matchCounter != nil { book.matchCounter = nil }
                    else { book.locate(book.match) }
                }
                case 125: book.step(1); return nil
                case 126: book.step(-1); return nil
                default: break
                }
            }
            return event
        }
        // During editor creation Return must never fall through to review.
        if book.writing, book.activeEditor == nil,
           !book.confirming, !(window.firstResponder is NSTextView) {
            book.focused = true
            book.attachEditor()
            if book.activeEditor != nil { return event }
            if event.keyCode == 53 { return once { book.endEdit(save: false) } }
            if [36, 76].contains(event.keyCode), flags.isEmpty || flags == [.command] {
                return once { if book.available && book.ready { book.ask() } }
            }
            return nil
        }
        if flags == [.command] {
            if [36, 76].contains(event.keyCode) {
                if book.confirming { return once(book.submit) }
                if let editor = book.activeEditor { return once(editor.saveNote) }
                return once(finishRound)
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "h": return once(highlight)
            case "p": return once(togglePin)
            case "n": return once(newNote)
            case "w": return once { window.performClose(nil) }
            default: break
            }
        }
        let sign = flags.isSubset(of: [.command, .shift]) ? event.countStep : 0
        if flags.contains(.command) {
            if sign != 0 { book.zoom(sign); return nil }
            if flags.isSubset(of: [.command, .shift]), event.charactersIgnoringModifiers == "0" { book.zoom(0); return nil }
        }
        if book.busy { return nil }
        if book.confirming {
            switch event.keyCode {
            case 36, 76: if !event.isARepeat { book.submit() }
            case 53: book.cancel()
            default: return event
            }
            return nil
        }
        if window.firstResponder is NSTextView { return event }
        if flags.isEmpty, book.counter != nil, !book.writing, let digit = event.countDigit {
            return once { book.typeTarget(digit, at: event.timestamp) }
        }
        if sign != 0, book.current != nil { return once { book.adjustCurrent(sign) } }
        if flags == [.command] {
            switch event.keyCode {
            case 0: book.selectAllRows()
            case 6: book.undo()
            case 9: book.paste(.general)
            default: return event
            }
            return nil
        }
        guard flags.isSubset(of: [.shift]) else { return event }
        switch event.keyCode {
        case 51, 117:
            if book.counter != nil { return once { book.typeTarget(nil, at: event.timestamp) } }
            guard flags.isEmpty, !book.focused, !book.writing, book.preview == nil else { return event }
            return once { Notebook.navigate(book, book.completeReview) }
        case 49: return flags.isEmpty ? once { book.previewSelection() } : nil
        case 36, 76: return once { Notebook.navigate(book, book.enter) }
        case 123, 124:
            guard flags.isEmpty, !book.writing, book.preview == nil, book.counter == nil else { return event }
            return once { Notebook.navigate(book) { book.moveBlank(backward: event.keyCode == 123) } }
        case 125, 126:
            NotificationCenter.default.post(name: Notebook.scrolled, object: window)
            book.step(event.keyCode == 125 ? 1 : -1, extending: flags.contains(.shift))
        case 53 where book.counter != nil: book.counter = nil
        default: return event
        }
        return nil
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        guard let book, !book.busy else { return }
        book.refresh()
        if !book.failed { book.watchInbox() }
    }
    @objc func findItems() {
        guard NSApp.keyWindow === window, window.attachedSheet == nil else { return }
        book.find()
    }
    @objc func highlight() {
        guard NSApp.keyWindow === window, window.attachedSheet == nil else { return }
        book.highlight()
    }
    @objc func newNote() {
        if let tour, NSApp.keyWindow === tour.window { tour.write(); return }
        showWindow()
        book.closeFind()
        if !book.confirming { book.focus() }
    }
    private var fileSelection: (Note, String)? {
        guard book.available, !book.writing, !book.ready, !book.isTurning,
              let note = book.finding ? book.match : book.current,
              let name = note.files.first ?? note.textFile else { return nil }
        return (note, name)
    }
    private func openFile() {
        guard let (note, name) = fileSelection else { return }
        #if TESTING
        if let capture = testOpenFile { capture(book.library.contentURL(name)); return }
        #endif
        if book.finding {
            if !NSWorkspace.shared.open(book.library.contentURL(name)) { book.issue = tr("无法打开文件。", "Could not open file.") }
        } else { book.open(note, name) }
    }
    #if TESTING
    var testOpenFile: ((URL) -> Void)?
    #endif
    @objc func upload() {
        showWindow()
        book.closeFind()
        book.pick()
    }
    @objc func reopen() { showWindow() }
    private var defaultTargetTitle: String {
        tr("默认重复次数…", "Default Review Count…")
    }
    @objc func editDefaultTarget() {
        if let n = askCount(
            defaultTargetTitle,
            tr(
                "适用于所有笔记本的新条目，包括快速添加。已有条目不变。",
                "Applies to all new entries, including Quick Add. Existing notes keep their counts."),
            book.inboxTarget)
        {
            preferences.set(n, forKey: "goal")
            menu()
        }
    }
    func askCount(_ title: String, _ detail: String, _ value: Int) -> Int? {
        let panel = NSAlert()
        panel.messageText = title
        panel.informativeText = detail
        let field = NSTextField(string: String(value))
        field.frame = NSRect(x: 0, y: 0, width: 250, height: 24)
        panel.accessoryView = field
        panel.addButton(withTitle: tr("保存", "Save"))
        panel.addButton(withTitle: tr("取消", "Cancel"))
        panel.window.initialFirstResponder = field
        while panel.runModal() == .alertFirstButtonReturn {
            if let n = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                (1...999999).contains(n)
            {
                return n
            }
            panel.informativeText = tr("请输入 1 到 999999 之间的整数。", "Enter a whole number from 1 to 999999.")
        }
        return nil
    }
    @objc func openAsNotebook() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder] + Library.formats.compactMap { UTType(filenameExtension: $0) }
        panel.message = tr("选择文件夹或 Markdown、TXT 文件。编辑会同步到原件。", "Choose a folder or a Markdown or TXT file. Edits update the original.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let folder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            let destination = try folder ? shelf.linkFolder(url, target: book.inboxTarget) : shelf.link(url, target: book.inboxTarget)
            try openBook(destination)
        } catch { report(error) }
    }
    @objc func createFolder() {
        let ask = NSAlert()
        ask.messageText = tr("新建笔记本", "New Notebook")
        let field = NSTextField(string: shelf.unusedName())
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 25)
        ask.accessoryView = field
        ask.window.initialFirstResponder = field
        ask.addButton(withTitle: tr("创建", "Create"))
        ask.addButton(withTitle: tr("取消", "Cancel"))
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        do { try openBook(shelf.create(field.stringValue)) } catch { report(error) }
    }
    func openBook(_ url: URL) throws {
        guard shelf.contains(url) else { throw Issue(tr("找不到笔记本。", "Notebook not found.")) }
        if shelf.isHidden(url) { shelf.hide(url, false); menu() }
        if let existing = books.first(where: { $0.value.library.root.path == url.path })?.key {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let next = Book(root: url)
        createWindow(next)
        window.makeKeyAndOrderFront(nil)
        menu()
    }
    // Count records without opening other notebooks or reading their attachments.
    private struct IndexCount: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws { value = try decoder.unkeyedContainer().count }
    }
    private var totals = [String: (stamp: Library.Stamp, count: Int)]()
    private func noteCount(at url: URL) -> Int? {
        if let open = books.values.first(where: { $0.library.root.path == url.path && !$0.failed && !$0.disconnected }) {
            return open.notes.count
        }
        let index = Library(root: url).index
        guard shelf.contains(url), let stamp = Library.Stamp(index) else { return nil }
        if let cached = totals[url.path], cached.stamp == stamp { return cached.count }
        guard let data = try? Data(contentsOf: index, options: .mappedIfSafe),
              let count = try? JSONDecoder().decode(IndexCount.self, from: data).value else { return nil }
        totals[url.path] = (stamp, count)
        return count
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.action == #selector(switchBook(_:)) {
            guard let url = item.representedObject as? URL else { continue }
            let suffix = noteCount(at: url).map { count in
                tr("（\(count) 条）", count == 1 ? " (1 note)" : " (\(count) notes)")
            } ?? ""
            item.title = url.lastPathComponent + suffix
            item.view?.setAccessibilityLabel(item.title)
            item.view?.needsDisplay = true
        }
    }
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for row in menu.items { row.view?.needsDisplay = true }
    }
    @objc func switchBook(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        do { try openBook(url) } catch { report(error); menu() }
    }
    @objc func chooseCover(_ item: NSMenuItem) {
        guard let color = item.representedObject as? Cover else { return }
        book.setCover(color)
        menu()
    }
    @objc func deleteNotebook() {
        let old = book!, oldWindow = window!, url = old.library.root
        guard !old.busy, !old.isTurning, !old.confirming, !old.hasUnsaved,
              shelf.contains(url), let identity = Library.Stamp(url) else { return }
        let alert = NSAlert()
        alert.messageText = tr("删除「\(old.library.folderName)」？", "Delete “\(old.library.folderName)”?")
        alert.informativeText = tr("整本笔记及其中的文件副本将移到废纸篓。导入前的原件不受影响。",
                                  "The notebook and its copies will move to the Trash. Imported originals are unaffected.")
        alert.addButton(withTitle: tr("取消", "Cancel"))
        if old.library.linkedFolder {
            alert.informativeText = tr("只移除关联和复习记录，原文件夹和内容保留。", "Only the link and review history will be removed. Your folder and files stay in place.")
        }
        alert.addButton(withTitle: tr("移到废纸篓", "Move to Trash")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, !old.hasUnsaved, !old.busy else { return }
        do {
            try shelf.trash(url, identity: identity)
            old.inbox = nil
            books.removeValue(forKey: oldWindow)
            oldWindow.delegate = nil
            oldWindow.close()
            if let next = books.keys.first {
                window = next
                book = books[next]
                next.makeKeyAndOrderFront(nil)
            } else { try openBook(shelf.current()) }
            menu()
        } catch { report(error) }
    }
    private var canFinish: Bool {
        NSApp.keyWindow === window && window.attachedSheet == nil && NSApp.modalWindow == nil
            && book.issue == nil && !book.busy && !book.confirming && !book.isTurning
            && book.input?.hasMarkedText() != true
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let tour, NSApp.keyWindow === tour.window {
            if item.action == #selector(finishRound) { return !tour.finished && !tour.book.isTurning }
            return [#selector(manual), #selector(markdownHelp), #selector(newNote), #selector(endTour),
                    #selector(toggleFocusMode(_:))].contains(item.action)
        }
        if item.action == #selector(editCardPrompt(_:)) { return NSApp.keyWindow === window && window.attachedSheet == nil }
        if item.action == #selector(toggleShuffle(_:)) {
            item.state = book.shuffleEnabled ? .on : .off
            return window.isVisible && window.attachedSheet == nil && NSApp.modalWindow == nil && book.canShuffle
        }
        if item.action == #selector(deleteNotebook) {
            return canFinish && !book.hasUnsaved && !book.writing && !book.finding && !book.failed
        }
        if item.action == #selector(findItems) {
            return NSApp.keyWindow === window && !book.writing && !book.confirming && !book.busy && !book.isTurning && book.preview == nil
        }
        if book.finding && [#selector(togglePin), #selector(finishRound), #selector(highlight)].contains(item.action) { return false }
        if item.action == #selector(togglePin) {
            let unpin = canPin && book.targets.allSatisfy { $0.pinnedAt != nil }
            item.title = unpin ? tr("取消置顶", "Unpin Selection") : tr("置顶所选条目", "Pin Selection")
            return canPin
        }
        return item.action != #selector(finishRound) || (canFinish && !book.writing && book.activeEditor == nil)
    }
    private var canPin: Bool {
        guard let window, NSApp.keyWindow === window, window.attachedSheet == nil,
              NSApp.modalWindow == nil, book.issue == nil else { return false }
        return book.canPin
    }
    @objc func togglePin() {
        if canPin { book.togglePin() }
    }
    @objc func toggleFocusMode(_ item: NSMenuItem) {
        let enabled = !preferences.bool(forKey: Notebook.focusKey)
        preferences.set(enabled, forKey: Notebook.focusKey)
        item.state = enabled ? .on : .off
    }
    @objc func toggleShuffle(_ item: NSMenuItem) {
        guard validateMenuItem(item) else { return }
        book.toggleShuffle()
        item.state = book.shuffleEnabled ? .on : .off
    }
    @objc func toggleWordHints(_ item: NSMenuItem) {
        let enabled = !preferences.bool(forKey: Highlights.wordHintsKey)
        preferences.set(enabled, forKey: Highlights.wordHintsKey)
        item.state = enabled ? .on : .off
    }
    @objc func toggleProgress(_ item: NSMenuItem) {
        let enabled = !preferences.bool(forKey: Notebook.progressKey)
        preferences.set(enabled, forKey: Notebook.progressKey)
        item.state = enabled ? .on : .off
    }
    @objc func finishRound() {
        if let tour, NSApp.keyWindow === tour.window {
            if !tour.finished { tour.book.finishSession() }
            return
        }
        if canFinish { book.finishSession() }
    }
    @objc func showLibrary() {
        if let source = book.library.linkedURL { NSWorkspace.shared.activateFileViewerSelecting([source]) }
        else { NSWorkspace.shared.open(book.library.directory) }
    }
    @objc func undo(_ sender: Any?) {
        if let tour, NSApp.keyWindow === tour.window { tour.book.undo() } else { book.undo() }
    }
    private func helpWindow<Content: View>(_ size: NSSize, content: Content) -> NSWindow {
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        win.contentView = host
        win.minSize = NSSize(width: 420, height: 380)
        win.center()
        return win
    }
    @objc func markdownHelp() {
        if syntaxWindow == nil {
            syntaxWindow = helpWindow(NSSize(width: 510, height: 680), content: MarkdownReference())
        }
        syntaxWindow?.title = syntaxTitle
        syntaxWindow?.makeKeyAndOrderFront(nil)
    }
    @objc func manual() {
        if guideWindow == nil {
            guideWindow = helpWindow(NSSize(width: 660, height: 760), content: Guide(book: book))
        }
        guideWindow?.title = tr("用户手册", "User Guide")
        guideWindow?.makeKeyAndOrderFront(nil)
    }
    @objc func changeLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        preferences.set(code, forKey: "InterfaceLanguage")
        for b in books.values { b.objectWillChange.send() }
        syntaxWindow?.title = syntaxTitle
        guideWindow?.title = tr("用户手册", "User Guide")
        menu()
    }
    func menu() {
        let bar = NSMenu()
        func group(_ title: String, in parent: NSMenu? = nil) -> NSMenu {
            let menu = NSMenu(title: title)
            (parent ?? bar).addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        @discardableResult func command(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }
        let app = group(appName)
        app.addItem(withTitle: tr("关于 Enter", "About Enter"),
                    action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        command(app, tr("用户手册", "User Guide"), #selector(manual))
        let language = group("语言 / Language", in: app)
        for (code, label) in [("zh", "简体中文"), ("en", "English")] {
            let choice = command(language, label, #selector(changeLanguage(_:)))
            choice.representedObject = code
            choice.state = (english == (code == "en")) ? .on : .off
        }
        app.addItem(.separator())
        app.addItem(
            withTitle: tr("隐藏 Enter", "Hide Enter"), action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "")
        app.addItem(
            withTitle: tr("退出 Enter", "Quit Enter"),
            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = group(tr("文件", "File"))
        command(file, tr("拷贝文件到Enter", "Copy Files to Enter"), #selector(upload), "u")
        command(file, tr("新建笔记", "New Note"), #selector(newNote), "n")
        file.addItem(.separator())
        command(file, tr("开始下一轮", "Start Next Round"), #selector(finishRound), "\r")
        command(file, defaultTargetTitle, #selector(editDefaultTarget))
        file.addItem(.separator())
        let notebooks = group(tr("笔记本", "Notebooks"))
        notebooks.delegate = self
        command(notebooks, tr("新建笔记本…", "New Notebook…"), #selector(createFolder))
        command(notebooks, tr("打开笔记本…", "Open Notebook…"), #selector(openAsNotebook))
        let allBooks = (try? shelf.all()) ?? []
        let hidden = allBooks.filter(shelf.isHidden)
        if !hidden.isEmpty {
            let restore = group(tr("已隐藏", "Hidden"), in: notebooks)
            for url in hidden {
                command(restore, url.lastPathComponent, #selector(switchBook(_:))).representedObject = url
            }
        }
        notebooks.addItem(.separator())
        let hiddenSet = Set(hidden)
        for url in allBooks where !hiddenSet.contains(url) {
            let entry = command(notebooks, url.lastPathComponent, #selector(switchBook(_:)))
            entry.representedObject = url
            entry.image = Cover.read(url).swatch
            entry.view = NotebookMenuRow(owner: self, title: entry.title)
            entry.state = url.path == book.library.root.path ? .on : .off
        }
        notebooks.addItem(.separator())
        let colors = group(tr("笔记本颜色", "Notebook Color"), in: notebooks)
        for color in Cover.allCases {
            let item = command(colors, color.title, #selector(chooseCover(_:)))
            item.representedObject = color
            item.image = color.swatch
            item.state = book.cover == color ? .on : .off
        }
        command(notebooks, tr("删除当前笔记本…", "Delete Current Notebook…"), #selector(deleteNotebook))
        command(file, tr("在访达中显示当前文件夹", "Show Current Folder in Finder"), #selector(showLibrary))
        file.addItem(.separator())
        file.addItem(withTitle: tr("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = group(tr("编辑", "Edit"))
        for (t, s, k) in [
            (tr("撤销", "Undo"), "undo:", "z"), (tr("重做", "Redo"), "redo:", "Z"), (tr("剪切", "Cut"), "cut:", "x"),
            (tr("复制", "Copy"), "copy:", "c"), (tr("粘贴", "Paste"), "paste:", "v"),
            (tr("全选", "Select All"), "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: t, action: Selector(s), keyEquivalent: k)
        }
        edit.addItem(.separator())
        command(edit, tr("搜索条目…", "Find Items…"), #selector(findItems), "f")
        command(edit, tr("切换高亮", "Toggle Highlight"), #selector(highlight), "h")
        command(edit, tr("置顶所选条目", "Pin Selection"), #selector(togglePin), "p")
        let view = group(tr("显示", "View"))
        let focusItem = command(view, tr("专注模式", "Focus Mode"), #selector(toggleFocusMode(_:)))
        focusItem.state = preferences.bool(forKey: Notebook.focusKey) ? .on : .off
        let shuffle = command(view, tr("打乱闪卡", "Shuffle Flashcards"), #selector(toggleShuffle(_:)))
        shuffle.state = book.shuffleEnabled ? .on : .off
        let progressItem = command(view, tr("本轮复习进度", "Current Round Progress"), #selector(toggleProgress(_:)))
        progressItem.state = preferences.bool(forKey: Notebook.progressKey) ? .on : .off
        let hints = command(view, tr("显示答案长度", "Show Answer Length"), #selector(toggleWordHints(_:)))
        hints.state = preferences.bool(forKey: Highlights.wordHintsKey) ? .on : .off
        let prompts = group(tr("AI制卡提示词", "AI Flashcard Prompts"))
        func addPrompt(_ title: String, _ prompt: CardPrompt? = nil) {
            let item = command(prompts, title, #selector(copyCardPrompt(_:)))
            item.representedObject = prompt
            item.view = PromptMenuRow(owner: self, title: title)
        }
        addPrompt(tr("通用提示词", "General Prompt"))
        for prompt in CardPrompt.saved { addPrompt(prompt.name, prompt) }
        prompts.addItem(.separator())
        command(prompts, tr("新建提示词…", "New Prompt…"), #selector(editCardPrompt(_:)))
        let windows = group(tr("窗口", "Window"))
        command(windows, tr("显示笔记本", "Show Notebook"), #selector(reopen))
        windows.addItem(
            withTitle: tr("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m")
        let help = group(tr("帮助", "Help"))
        if let tour, NSApp.keyWindow === tour.window {
            command(help, tr("退出导览", "Leave Tour"), #selector(endTour))
        } else {
            command(help, tr("体验首次复习", "Try a Guided Review"), #selector(startTour))
        }
        command(help, tr("用户手册", "User Guide"), #selector(manual))
        command(help, syntaxTitle, #selector(markdownHelp))
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
        bar.items.first?.title = appName
        app.title = appName
    }
}
extension NSEvent {
    var countDigit: Int? {
        guard let key = characters, key.count == 1, let n = key.first?.wholeNumberValue, n < 10 else { return nil }
        return n
    }
    var countStep: Int {
        let zoom = modifierFlags.contains(.command)
        switch zoom ? charactersIgnoringModifiers : characters {
        case "+", "＋", "=", "＝": return 1
        case "-", "−", "－": return -1
        case "_" where zoom: return -1
        default: return zoom ? 0 : [24,69].contains(keyCode) ? 1 : [27,78].contains(keyCode) ? -1 : 0
        }
    }
}
let app = NSApplication.shared
let delegate = Controller()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

extension NSPasteboard {
    private var fileURLs: [URL] {
        readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    var attachments: [Attachment]? {
        let files = fileURLs
        if !files.isEmpty { return files.map(Attachment.file) }
        let image = data(forType: .png) ?? data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        return image.map { [.image($0)] }
    }
    var serviceFiles: [URL] {
        let files = fileURLs
        guard files.isEmpty, let paths = propertyList(forType: .init("NSFilenamesPboardType")) as? [String] else { return files }
        return paths.map { URL(fileURLWithPath: $0) }
    }
    var serviceText: String {
        if let text = string(forType: .string), !text.isEmpty { return text }
        return data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil)?.string } ?? ""
    }
}
