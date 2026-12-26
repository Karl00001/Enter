#if TESTING
import AppKit
func runTests(_ c: Controller) {
    let real = c.book!
    let root = real.library.root
    func check(_ ok: Bool, _ what: String) {
        print(ok ? "PASS" : "FAIL", what)
        if !ok { exit(2) }
    }
    func wait(_ seconds: Double = 0.1) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    func shot(_ name: String, settle: Bool = true) {
        if settle { wait() }
        let view = (c.tour?.window ?? c.window!).contentView!
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        try! image.representation(using: .png, properties: [:])!.write(to: root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(name + ".png"))
    }
    func key(_ code: UInt16 = 36, _ s: String = "\r", _ flags: NSEvent.ModifierFlags = []) {
        let w = c.tour!.window
        if NSApp.keyWindow !== w { print("Restoring key", code); w.makeKeyAndOrderFront(nil) }
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s,
            isARepeat: false, keyCode: code)!)
        wait(0.04)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) {
        if CommandLine.arguments.contains("--test-copy") {
            do {
                var expanded = 0
                for url in try c.shelf!.all() {
                    let lib = Library(root: url)
                    let items = try lib.load()
                    let files = items.filter { $0.textFile != nil && $0.files.isEmpty && !$0.text.isEmpty && $0.remaining == 1 }
                    expanded += files.count
                    check(try! Library(root: url).load() == items, "reload is stable")
                }
                print("Inline TXT with one review left",expanded)
                check(expanded >= 128,"existing group keeps progress")
                exit(0)
            } catch { print("FAIL load"); exit(1) }
        }
        if CommandLine.arguments.contains("--test-files") {
            do {
                let base = root.deletingLastPathComponent().deletingLastPathComponent()
                let lib = real.library
                let a = base.appendingPathComponent("first.txt"), b = base.appendingPathComponent("second.TXT")
                try Data("This [works].".utf8).write(to:a)
                try "第二份".data(using:.utf16)!.write(to:b)
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                board.writeObjects([a as NSURL,b as NSURL])
                real.paste(board)
                check(real.confirming && real.attachments.count == 2,"paste two TXT")
                real.submit()
                DispatchQueue.main.asyncAfter(deadline:.now()+0.65) {
                    check(!real.busy && real.notes.map(\.text) == ["This [works].","第二份"],"UTF-8 and UTF-16")
                    check(real.rows.count == 2 && real.current?.hasBlanks == true, "one row per TXT")
                    check(real.notes.allSatisfy { $0.files.isEmpty && $0.textFile != nil }, "no filename tiles")
                    let file = lib.file("inbox.txt")
                    try! Data("直接复制".utf8).write(to:file)
                    let more = try! lib.register([InboxFile(file)!], target:3)
                    check(more.first?.text == "直接复制", "Finder copy")
                    let invalid = lib.file("binary.txt")
                    try! Data([0,1,0]).write(to:invalid)
                    check(try! lib.register([InboxFile(invalid)!], target:1).first?.files == ["binary.txt"],"binary fallback")
                    check(try! Library(root:root).load().count == 4,"stable file count")
                    real.refresh()
                    shot("txt")
                    exit(0)
                }
                check(Deck.natural("They [predominate].\nIt can [facilitate] learning.")?.cards.count == 2, "line prompts")
                check(Deck.natural("front\tback\nA\tB\nC\tD")?.cards == ["A\n【B】","C\n【D】"], "table paste")
                check(Deck.natural("A {{c1::test}}")?.cards == ["A 【test】"], "Anki plain text")
                check(Deck.table("front,back\nA,B",ext:"csv")?.cards == ["A\n【B】"],"CSV")
                for name in ["collection.anki2","collection.anki21","collection.anki21b"] {
                    let deck = try Deck.anki(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("fixtures/"+name+".apkg"))
                    check(deck.cards.count == 3 && deck.omitted == 1,name)
                }
                let zh = CardPrompt().complete
                preferences.set("en",forKey:"InterfaceLanguage")
                let en = CardPrompt().complete
                preferences.set("zh",forKey:"InterfaceLanguage")
                check(zh.contains("每行一条，不加项目符号、序号或额外说明") && en.contains("without bullets, numbering") && en.contains("key ideas") && en.contains("[]") && en.allSatisfy(\.isASCII) && !en.contains("`"),"localized plain prompts")
            } catch { print(error); exit(2) }
            return
        }
        if CommandLine.arguments.contains("--test-focus") {
            let file = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("example.pdf")
            try! Data("example".utf8).write(to: file)
            _ = try! real.library.make("正在复习", target: 2, attachments: [])
            _ = try! real.library.make("接下来的一条", target: 2, attachments: [.file(file)])
            for i in 1...16 { _ = try! real.library.make("示例笔记 \(i)", target: 2, attachments: []) }
            real.refresh()
            real.choose(real.notes[0].id)
            let w = c.window!
            func scrolls(_ view: NSView) -> [NSScrollView] {
                ([view as? NSScrollView].compactMap { $0 }) + view.subviews.flatMap(scrolls)
            }
            func after(_ t: Double, _ work: @escaping () -> Void) {
                DispatchQueue.main.asyncAfter(deadline: .now()+t, execute: work)
            }
            func press(_ code: UInt16) {
                if NSApp.keyWindow !== w { w.makeKeyAndOrderFront(nil) }
                let chars = code == 36 ? "\r" : (code == 125 ? "\u{f701}" : "\u{f700}")
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
                NSApp.sendEvent(e)
            }
            func clickRow() {
                let point = NSPoint(x: 150, y: w.contentView!.bounds.height-170)
                for type: NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                }
            }
            preferences.set(true, forKey: Notebook.focusKey)
            after(1.15) {
                let bars = scrolls(w.contentView!).compactMap(\.verticalScroller)
                check(bars.contains { abs($0.alphaValue - 0.55) < 0.01 }, "native review scroller at 55 percent opacity")
                shot("start",settle:false)
                clickRow()
                after(0.65) { shot("clear",settle:false) }
                after(1.85) { shot("held",settle:false) }
                after(3.5) { shot("halfway",settle:false) }
                after(5.3) {
                    shot("restored",settle:false)
                    check(real.current?.text == "接下来的一条","mouse selected file")
                    NotificationCenter.default.post(name: Notebook.scrolled, object: w)
                    after(0.6) { shot("scroll",settle:false) }
                    after(3.25) {
                        shot("beforeUp",settle:false)
                        press(126)
                        after(0.04) {
                            shot("up",settle:false)
                            check(real.current?.text == "正在复习","up during fade")
                            press(125)
                            after(0.04) {
                                shot("down",settle:false)
                                check(real.current?.text == "接下来的一条","down")
                                NotificationCenter.default.post(name: Notebook.scrolled, object: w)
                                after(0.6) {
                                    press(36)
                                    after(0.05) {
                                        shot("enter",settle:false)
                                        check(real.current?.text == "示例笔记 1" && real.notes[1].remaining == 1,"return during peek")
                                        exit(0)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return
        }
        if CommandLine.arguments.contains("--test-tour") {
            check(c.tour?.window.isVisible == true && !c.window.isVisible, "launch directly into practice")
            shot("focused")
            let w = c.tour!.window
            let bounds = w.contentView!.bounds
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: bounds.midX, y: bounds.height - 268),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            wait()
            check(c.tour?.book.rows.count == 1, "review button")
            c.endTour()
            check(c.window.isVisible && !Onboarding.shouldStart(root: root), "skip to real window")
            exit(0)
        }
        check(!Onboarding.shouldStart(root: root), "existing library")
        if CommandLine.arguments.contains("--test-enter") { testEnter(c); return }
        let fresh = root.appendingPathComponent("fresh")
        check(Onboarding.shouldStart(root: fresh), "new user")
        c.startTour()
        wait()
        let t = c.tour!, b = t.book
        check(b.rows.map(\.remaining) == [2,1], "sample counts")
        let file = NSApp.mainMenu!.items.first { $0.title == "文件" }!.submenu!
        check(file.items.contains { $0.title == "开始下一轮" } && file.items.contains { $0.title == "快速添加次数" }, "menu labels")
        shot("first")
        key()
        check(b.rows.count == 1, "hide")
        key(6,"z",.command)
        check(b.rows.count == 2, "undo")
        key(); shot("blank"); key()
        check(b.revealed != nil && b.current?.remaining == 1, "reveal without review")
        shot("card")
        key()
        check(b.rows.isEmpty && b.pending.count == 1, "round end")
        key(36,"\r",.command); check(b.isTurning || b.round == 1, "turn started")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
        check(b.round == 1 && b.rows.map(\.remaining) == [1], "next round")
        shot("second")
        key(20,"3")
        check(b.current?.remaining == 1 && b.counter == nil, "digits require counter")
        key(24,"+",.shift)

        check(b.current?.remaining == 2, "increase")
        key(20,"3")
        check(b.current?.remaining == 3, "digits in counter")
        key(19,"2")
        key(6,"z",.command)
        check(b.current?.remaining == 2, "undo typed digits")
        key(27,"-"); key()
        check(b.current?.remaining == 1 && b.rows.count == 1 && b.counter == nil, "confirm without counting")
        key(27,"-")
        check(b.rows.isEmpty && b.pending.isEmpty, "decrease to zero")
        key(6,"z",.command)
        check(b.rows.count == 1 && b.current?.remaining == 1, "undo zero")
        key()
        check(t.finished && b.notes.allSatisfy(\.completed), "complete")
        shot("done")
        c.manual(); wait()
        check(c.guideWindow?.isVisible == true && !Manual.chinese.blocks.isEmpty, "manual")
        c.guideWindow?.close(); t.window.makeKeyAndOrderFront(nil); wait()
        key(45,"n",.command)
        check(real.writing && c.tour == nil && real.notes.isEmpty, "compose real note")
        check(!FileManager.default.fileExists(atPath: b.library.root.path) && !Onboarding.shouldStart(root: fresh), "isolated and completed")
        real.draft = "草稿"
        c.startTour(); wait()
        key(53,"\u{1b}")
        check(c.tour == nil && real.draft == "草稿" && !Onboarding.shouldStart(root: fresh), "replay and skip with draft")
        exit(0)
        }
    }
}
#endif
