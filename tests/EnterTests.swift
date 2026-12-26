#if TESTING
import AppKit
func testEnter(_ c: Controller) {
    let b = c.book!, shelf = c.shelf!, lib = b.library, fm = FileManager.default
    func check(_ value: Bool,_ description: String) {
        print(value ? "PASS" : "FAIL",description)
        if !value { exit(2) }
    }
    func shot(_ name: String) throws {
        RunLoop.current.run(until: Date().addingTimeInterval(0.14))
        let view = c.window.contentView!
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: shelf.root.deletingLastPathComponent().appendingPathComponent(name + ".png"))
    }
    do {
        check(lib.folderName == "笔记本" && b.notes.isEmpty && shelf.contains(lib.root), "blank notebook")
        check(PageLayout.border == 3 && c.window.titleVisibility == .hidden && Cover.allCases.map(\.title) == ["黑","蓝","绿","红","紫","黄"], "border and covers")
        var sample = Note(id: UUID(), text: "甲【乙】", files: [], target: 1, count: 0)
        check(RowMarker.marker(for: sample) == nil, "no cloze tint")
        let snapshot = sample
        let originalText = Highlights.cloze(sample, revealed: 0, dark: false)
        sample.marks = [NSRange(location: 0, length: 1)]
        check(Highlights.cloze(sample, revealed: 0, dark: false) != originalText, "highlight invalidation")
        sample.text = "替换"
        check(!sample.hasBlanks && snapshot.hasBlanks && Highlights.cloze(snapshot, revealed:0,dark:false) == originalText, "immutable text copies")
        let original = shelf.root.deletingLastPathComponent().appendingPathComponent("sample.pdf")
        try Data("test".utf8).write(to: original)
        let file = NSApp.mainMenu!.items.first { $0.title == "文件" }!.submenu!
        check(!file.items.contains { $0.keyEquivalent == "o" || $0.title == "打开文件" } && file.items.first { $0.keyEquivalent == "u" }?.title == "拷贝文件到Enter" && file.items.first { $0.title == "新建笔记本…" }?.keyEquivalent == "", "menus")
        check(!file.items.contains { $0.title.contains("最近") } && !NSApp.mainMenu!.items.contains { $0.title == "残渣" }, "old routes removed")
        let note = try lib.make("", target: 1, attachments: [.file(original)])
        try Data("updated".utf8).write(to: original)
        let copy = lib.file(note.files[0])
        let copyData = try Data(contentsOf: copy)
        check(copyData == Data("test".utf8),"independent copy")
        b.refresh(); b.choose(note.id); b.enter()
        let loaded = try lib.load()
        let inbox = try lib.untracked(in: loaded)
        check(b.rows.isEmpty && loaded.first?.remaining == 0 && inbox.isEmpty && fm.fileExists(atPath: copy.path), "zero hides without moving or reimport")
        b.find(); b.query = "sample"; b.adjustCurrent(1)
        check(b.rows.count == 1 && b.rows.first?.remaining == 1, "reactivate via search")
        b.closeFind(); b.choose(note.id); b.adjustCurrent(-1)
        check(b.rows.isEmpty, "minus to zero")
        b.undo(); check(b.rows.count == 1,"undo")
        let cards = Deck.natural("天文学\n地球绕【太阳】公转。\n\n月球绕什么公转？\n[地球]")!.cards
        let source = original.deletingLastPathComponent().appendingPathComponent("deck.txt")
        try Data("deck".utf8).write(to: source)
        let batch = try lib.importCards(cards, target: 2, source: .file(source))
        let read = try lib.load()
        check(read.last?.hasBlanks == true && read[1].hasBlanks, "both cloze formats")
        check(fm.fileExists(atPath: lib.root.appendingPathComponent("导入源文件/deck.txt").path), "deck copy")
        var anki = Deck()
        anki.accept(["{{c1::甲}}和{{c1::乙}}", "注释"], html:false)
        check(anki.cards.first == "【甲】和【乙】\n【注释】","multiple Anki blanks")
        let yellow = try lib.make("温故而知新。", target: 1, attachments: [])
        let pinned = try lib.make("今天想记住的事", target: 1, attachments: [])
        b.refresh(); b.choose(yellow.id); b.highlight()
        b.choose(pinned.id); b.togglePin()
        b.setCover(.sage)
        check(Cover.read(lib.root) == .sage && b.rows.first?.id == pinned.id, "color and pin")
        b.choose(batch[0].id); try shot("front"); b.enter(); try shot("filled")
        b.choose(batch[1].id); b.enter(); try shot("answer")
        let second = try shelf.create("英语")
        let duplicate = try? shelf.create("英语")
        let escape = try? shelf.create("../other")
        check(duplicate == nil && escape == nil && !shelf.contains(original.deletingLastPathComponent()),"reject duplicate and non-notebook")
        try c.openBook(second)
        check(c.book !== b && c.book.notes.isEmpty && c.book.cover == .plain,"isolated windows")
        try c.openBook(lib.root)
        check(c.book === b && c.window.title == lib.folderName, "switch back to named window")
        check(!Manual.chinese.blocks.contains(where: { $0.isEmpty }) && !Manual.englishGuide.blocks.contains(where: { $0.isEmpty }), "guides")
        let third = try shelf.create("测试删除")
        let stamp = Library.Stamp(third)!
        let trash = shelf.root.deletingLastPathComponent().appendingPathComponent("MockTrash")
        var refused = false
        do { try shelf.trash(second, identity: stamp) { _ in exit(4) } } catch { refused = true }
        check(refused, "reject wrong deletion identity")
        try shelf.trash(third, identity: stamp) { try fm.moveItem(at: $0, to: trash) }
        let after = try shelf.all()
        check(after.count == 2 && !after.contains(third) && shelf.contains(second) && shelf.contains(lib.root), "only selected notebook removed")
        let empty = Book(root: second)
        let zero = try empty.library.make("零次", target: 1, attachments: [])
        empty.refresh(); empty.choose(zero.id); empty.adjustCurrent(-1)
        let again = Book(root: second)
        check(again.rows.isEmpty && again.notes.first?.remaining == 0, "zero before first review survives restart")
        let body = "🌍【地球】绕[太阳]公转。\n[多行\n答案]"
        let item = try lib.make(body, target: 2, attachments: [])
        func rendered(_ reveal: Int) -> String {
            String(Highlights.cloze(item, revealed: reveal, dark: false).characters)
        }
        check(rendered(0) == "🌍_____绕_____公转。\n_____", "hide mixed blanks")
        check(rendered(1) == "🌍地球绕_____公转。\n_____", "first blank only")
        check(rendered(2) == "🌍地球绕太阳公转。\n_____", "second blank only")
        check(rendered(3) == "🌍地球绕太阳公转。\n多行\n答案", "inline multiline answers")
        check(Cloze.spans("--\t【】 [  ] [错】 【未完").isEmpty, "literal punctuation")
        check(Deck.natural("a[b]\r\n\r\n问\n【答】")?.cards.count == 2, "no header batch import")
        check(Deck.natural("普通段落\n\n问\n【答】") == nil, "no accidental batch")
        let fresh = Book(root: lib.root)
        check(fresh.notes.last?.text == body && fresh.notes.last?.hasBlanks == true, "TXT reload")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: lib.index)) as! [[String: Any]]
        check(json.allSatisfy { Set($0.keys).isDisjoint(with: ["flash","blanks","grouped","text","order"]) }, "metadata only")
        c.newNote()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard let editor = b.input else { check(false,"single editor"); return }
        c.window.makeFirstResponder(editor)
        editor.insertText("地球绕太阳公转。", replacementRange: NSRange(location:0,length:0))
        var selection = NSRange(location:3,length:2)
        func context(_ title: String) {
            editor.setSelectedRange(selection)
            let point = editor.convert(NSPoint(x:CGFloat(selection.location * 20 + 8),y:9),to:nil)
            let event = NSEvent.mouseEvent(with:.rightMouseDown,location:point,modifierFlags:[],timestamp:0,
                windowNumber:c.window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            let menu = editor.menu(for:event)!
            menu.update()
            guard let item = menu.item(withTitle:title) else { check(false,title); return }
            check(item.isEnabled && item.keyEquivalent.isEmpty, "context only " + title)
            menu.performActionForItem(at:menu.index(of:item))
            // Direct NSMenu calls have no physical mouse-up event.
            NSApp.postEvent(NSEvent.mouseEvent(with:.rightMouseUp,location:point,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:c.window.windowNumber,
                context:nil,eventNumber:1,clickCount:1,pressure:0)!, atStart:false)
        }
        try shot("input")
        let remaining = try Data(contentsOf: original)
        check(remaining == Data("updated".utf8), "original intact")
        // Allow AppKit to close each event's undo group, as it does between user clicks.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            context("设为填空")
            check(b.draft == "地球绕【太阳】公转。", "wrap via native context menu")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                selection = NSRange(location:4,length:2)
                context("取消填空")
                check(b.draft == "地球绕太阳公转。", "unwrap")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    editor.undoManager?.undo()
                    print("undo result", editor.string.debugDescription, b.draft.debugDescription)
                    check(b.draft == "地球绕【太阳】公转。", "native undo")
                    b.ask(); b.submit()
                    check(b.notes.last?.text == "地球绕【太阳】公转。", "save single input")
                    exit(0)
                }
            }
        }
    } catch { print(error); exit(3) }
}
#endif
