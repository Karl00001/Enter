#if TESTING
import AppKit
import SwiftUI
func runTests(_ c: Controller) {
    let real = c.book!
    let root = real.library.root
    @Sendable func check(_ ok: Bool, _ what: String) {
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
        if CommandLine.arguments.contains("--test-syntax") {
            let help = NSApp.mainMenu!.item(withTitle:"帮助")!.submenu!
            let item = help.item(withTitle:"常用 Markdown 语法")!
            help.performActionForItem(at: help.index(of:item))
            wait(0.45)
            let win = c.syntaxWindow!
            check(win.isVisible && item.keyEquivalent.isEmpty, "Help opens syntax reference")
            for lang in ["zh-Hans","en"] {
                let language = NSMenuItem()
                language.representedObject = lang
                c.changeLanguage(language)
                wait(0.3)
                check(win.title == (lang == "en" ? "Markdown Quick Reference" : "常用 Markdown 语法"), "localized title")
                let view = win.contentView!
                let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: image)
                let output = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(lang + ".png")
                try! image.representation(using: .png, properties: [:])!.write(to: output)
            }
            c.markdownHelp()
            check(win === c.syntaxWindow, "reuse syntax window")
            win.close()
            Task { @MainActor in
                real.bringForward()
                let body = String(repeating: "练习 [test] 😀\n", count: 75) + "末尾"
                let n = try! real.library.make(body, target: 1, attachments: [])
                real.refresh()
                real.editMarkdown(n)
                try? await Task.sleep(for: .milliseconds(600))
                guard let editor = real.activeEditor else { fatalError("missing editor") }
                check(editor.selectedRange() == NSRange(location: body.utf16.count, length: 0), "long note ends in UTF-16 position")
                check(editor.visibleRect.minY > 0 && editor.visibleRect.maxY >= editor.bounds.maxY - 8, "caret visible at end")
                editor.setSelectedRange(NSRange(location: 2, length: 0))
                real.zoom(1)
                try? await Task.sleep(for: .milliseconds(250))
                check(editor.selectedRange().location == 2, "zoom preserves manually placed caret")
                exit(0)
            }
            return
        }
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
        if CommandLine.arguments.contains("--test-write-return") {
            let w = c.window!, board = NSPasteboard.withUniqueName()
            let sample = try! real.library.importCards((1...60).map { "Item \($0) [one] 【two】" },target:4)
            let old = sample[19]
            real.bringForward()
            real.refresh()
            real.choose(old.id)
            real.enter()
            Task { @MainActor in
                func settle() async { try? await Task.sleep(for:.milliseconds(400)) }
                @MainActor func newNote() {
                    let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,
                        characters:"n",charactersIgnoringModifiers:"n",isARepeat:false,keyCode:45)!
                    check(c.key(event) == nil && real.writing, "Command-N starts editing")
                }
                func paste(_ body:String) {
                    board.clearContents()
                    board.setString(body,forType:.string)
                    real.paste(board)
                }
                await settle()
                guard let scroll = real.reviewScroll else { check(false,"scroll view");return }
                let clip = scroll.contentView
                @MainActor func back(_ text:String, _ y:CGFloat) async {
                    await settle()
                    check(real.current?.text == text && real.canReturnToReview && clip.bounds.minY > y + 800,"selected and scrolled to " + text)
                    let point = NSPoint(x:w.contentView!.bounds.width-47,y:42)
                    for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                        NSApp.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                            windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                    }
                    await settle()
                    check(real.current?.id == old.id && real.shown(old)==1 && !real.canReturnToReview,"button restores selection and partially revealed answer")
                    check(abs(clip.bounds.minY-y)<2 && real.seen.isEmpty,"original scroll offset, no review counted")
                }
                newNote()
                await settle()
                real.blur()
                await settle()
                check(!real.canReturnToReview && real.notes.count==60,"cancel empty note")
                paste("A [short] note.\nA [long] note.")
                check(real.staged != nil && !real.canReturnToReview,"paste preview only")
                real.cancel()
                await settle()
                check(!real.canReturnToReview && real.current?.id==old.id,"cancel pasted deck")
                clip.scroll(to:NSPoint(x:0,y:905))
                scroll.reflectScrolledClipView(clip)
                let y = clip.bounds.minY
                newNote()
                await settle()
                guard let editor = real.input else { check(false,"editor");return }
                w.makeFirstResponder(editor)
                editor.insertText("New note",replacementRange:NSRange(location:0,length:0))
                check(!real.canReturnToReview,"no return button before save")
                editor.saveNote()
                await back("New note",y)
                paste("Pasted text")
                await settle()
                real.ask()
                real.submit()
                await back("Pasted text",y)
                paste("A [short] note.\nA [long] note.")
                real.submit()
                await back("A [short] note.",y)
                check(real.notes.count == 64 && real.notes.last?.text == "A [long] note.", "all notes saved once")
                board.releaseGlobally()
                exit(0)
            }
            return
        }
        if CommandLine.arguments.contains("--test-import-return") {
            let w = c.window!
            let base = root.deletingLastPathComponent().deletingLastPathComponent()
            let file = base.appendingPathComponent("drop.txt")
            try! Data("Dropped document".utf8).write(to:file)
            let cards = base.appendingPathComponent("U.tsv")
            try! Data("First\tAnswer\nSecond\tAnswer".utf8).write(to:cards)
            let ids = try! real.library.importCards((1...54).map { "Review \($0) [one] 【two】" },target:3)
            real.refresh()
            real.choose(ids[19].id)
            real.enter()
            func after(_ next: @escaping @MainActor () -> Void) {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.55,execute:next)
            }
            func upload(_ key: String, _ files: [URL]) {
                if NSApp.keyWindow !== w { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); wait(0.25) }
                print("key window",NSApp.keyWindow === w,"issue",real.issue ?? "none")
                real.testFileSelection = files
                let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:w.windowNumber,context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:key=="u" ? 32 : 31)!
                check(c.key(e) == nil && (files.isEmpty || real.busy || real.confirming), "Command-" + key + " routed to import")
            }
            func clickBack() {
                let p = NSPoint(x:w.contentView!.bounds.width-47,y:42)
                for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                }
            }
            real.bringForward()
            after {
                let scroll = real.reviewScroll!, clip = scroll.contentView
                clip.scroll(to:NSPoint(x:0,y:920))
                scroll.reflectScrolledClipView(clip)
                let y = clip.bounds.minY
                func restored() {
                    check(real.current?.id == ids[19].id && real.shown(ids[19]) == 1 && !real.canReturnToReview,"return restores partial cloze")
                    print("scroll",y,clip.bounds.minY)
                    check(abs(clip.bounds.minY-y)<2 && real.seen.isEmpty,"position restored, no review counted")
                }
                upload("u",[])
                restored()
                check(real.dropFiles([file]),"drop TXT")
                after {
                    check(real.confirming && !real.canReturnToReview,"no jump during confirmation")
                    real.submit()
                    after {
                        check(real.canReturnToReview && real.current?.text == "Dropped document","jump to dropped note")
                        shot("arrow",settle:false)
                        clickBack()
                        after {
                            restored()
                            upload("u",[cards])
                            after {
                                check(real.staged != nil && real.confirming,"deck preview")
                                real.submit()
                                after {
                                    check(real.canReturnToReview && real.notes.count == 57 && real.current?.text.hasPrefix("First") == true,"Command-U selects first imported card")
                                    clickBack()
                                    after {
                                        restored()
                                        var opened: URL?
                                        c.testOpenFile = { opened = $0 }
                                        let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                                            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,
                                            context:nil,characters:"o",charactersIgnoringModifiers:"o",isARepeat:false,keyCode:31)!
                                        check(c.key(event) == nil && opened == real.library.file(ids[19].textFile!) &&
                                              !real.confirming && real.notes.count == 57, "Command-O opens the selected file without importing")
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
        if CommandLine.arguments.contains("--test-quick") {
            let w = c.window!, pb = NSPasteboard.withUniqueName()
            let list = (1...60).map { "Note \($0) [one] 【two】" }
            let ids = try! real.library.importCards(list, target: 3)
            real.refresh()
            real.choose(ids[19].id)
            real.enter()
            preferences.set(true,forKey:Notebook.progressKey)
            func after(_ next: @escaping @MainActor () -> Void) {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.55,execute:next)
            }
            @MainActor func add(_ text: String) {
                pb.clearContents()
                pb.setString(text, forType:.string)
                var err: NSString?
                c.addToEnter(pb,userData:nil,error:&err)
                check(err == nil && real.current?.text == text,"selected new note")
            }
            after {
                guard let scroll = real.reviewScroll else { check(false,"review scroll view"); return }
                let clip = scroll.contentView
                clip.scroll(to: NSPoint(x: 0,y:970))
                scroll.reflectScrolledClipView(clip)
                let start = clip.bounds.minY
                check(start > 0 && real.shown(ids[19]) == 1 && !real.canReturnToReview, "start mid-page with a partial answer")
                shot("original",settle:false)
                add("First quick addition")
                after {
                    shot("jump",settle:false)
                    check(real.canReturnToReview && clip.bounds.minY > start + 1200, "jump down a long list")
                    add("Second quick addition")
                    after {
                        let point = NSPoint(x:w.contentView!.bounds.width-51,y:49)
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            NSApp.sendEvent(NSEvent.mouseEvent(with:type, location:point, modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                        }
                        after {
                            shot("returned",settle:false)
                            check(real.current?.id == ids[19].id && real.shown(ids[19]) == 1 && !real.canReturnToReview,"button restores selection and answer")
                            print("position",start,clip.bounds.minY)
                            check(abs(clip.bounds.minY-start)<2 && real.notes.count == 62 && real.seen.isEmpty,"scroll position restored, no count change")
                            real.draft = "unsaved draft"
                            real.find(); real.query = "Note"
                            add("After search")
                            check(!real.finding && real.draft == "unsaved draft","draft preserved")
                            real.returnToReview()
                            let file = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Quick.txt")
                            try! Data("File quick addition".utf8).write(to:file)
                            pb.clearContents();pb.writeObjects([file as NSURL])
                            var err: NSString?
                            c.addToEnter(pb,userData:nil,error:&err)
                            check(err == nil && real.current?.text == "File quick addition" && real.canReturnToReview,"file quick add")
                            pb.releaseGlobally()
                            exit(0)
                        }
                    }
                }
            }
            return
        }
        if CommandLine.arguments.contains("--test-complete") {
            let w = c.window!
            let source = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("keep.pdf")
            let bytes = Data("test".utf8)
            try! bytes.write(to: source)
            let first = try! real.library.make("Keep [this] 【note】", target: 7, attachments: [.file(source)])
            _ = try! real.library.make("Next", target: 3, attachments: [])
            real.refresh()
            real.choose(first.id)
            func send(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false) {
                NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:flags, timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:w.windowNumber,context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:repeated,keyCode:code)!)
                wait(0.08)
            }
            if NSApp.keyWindow !== w { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); wait(0.25) }
            send(36, "\r")
            check(real.shown(first) == 1, "partial cloze")
            send(51, "\u{7f}")
            send(51, "\u{7f}", repeated:true)
            check(real.progress == "1/2" && real.current?.text == "Next", "Delete finishes once, held key leaves next note alone")
            let loaded = try! Library(root: root).load()
            let stored = loaded.first { $0.id == first.id }!
            check(loaded.count == 2 && stored.remaining == 0 && stored.count == 0 && stored.text == first.text, "persistent completion, no extra reviews")
            check((try? Data(contentsOf: real.library.file(first.files[0]))) == bytes && (try? Data(contentsOf:source)) == bytes, "original and copied files intact")
            send(6,"z",.command)
            check(real.current?.remaining == 7 && real.progress == "0/2","Command-Z restores count")
            real.selectAllRows()
            send(117,"\u{f728}")
            check(real.progress == "2/2" && real.notes.allSatisfy(\.completed), "forward Delete and multiselect")
            real.undo()
            check(real.rows.count == 2 && real.progress == "0/2","undo multiselect")
            real.choose(first.id)
            send(51,"\u{7f}")
            real.find(); real.query = "Keep"
            check(real.matches.first?.completed == true, "completed item searchable")
            real.adjustCurrent(1)
            check(real.rows.count == 2 && real.progress == "0/2","search and plus reactivate")
            real.closeFind()
            real.focus(); wait(0.2)
            guard let editor = real.input, w.makeFirstResponder(editor) else { check(false, "focus editor"); return }
            editor.insertText("abc",replacementRange:NSRange(location:NSNotFound,length:0))
            send(51,"\u{7f}")
            check(real.draft == "ab" && real.rows.count == 2, "Delete edits text normally")
            exit(0)
        }
        if CommandLine.arguments.contains("--test-drop") {
            let target = c.window!
            let base = root.deletingLastPathComponent().deletingLastPathComponent()
            let source = base.appendingPathComponent("drop-test.txt")
            try! Data("A quick [test].".utf8).write(to: source)
            let board = NSPasteboard.withUniqueName()
            board.writeObjects([source as NSURL])
            let other = try! c.shelf.create("Second")
            try! c.openBook(other)
            wait(0.3)
            let front = c.window!
            check(front !== target && front.isKeyWindow, "second notebook active")
            real.targetFile(board)
            real.targetFile(nil)
            wait(0.5)
            check(front.isKeyWindow && NSApp.orderedWindows.first === front, "passing over a window does not raise it")
            real.targetFile(board)
            wait(0.55)
            check(NSApp.orderedWindows.first === target && front.isKeyWindow, "hover orders target forward without taking keys")
            let helper = Process()
            if let path = ProcessInfo.processInfo.environment["ENTER_DROP_SOURCE"] {
                helper.executableURL = URL(fileURLWithPath:path)
                try! helper.run()
                wait(0.6)
                if let app = NSRunningApplication(processIdentifier:helper.processIdentifier) {
                    NSApp.yieldActivation(to:app)
                    _ = app.activate(options:[])
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.9) {
                if helper.isRunning {
                    check(!NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == helper.processIdentifier, "another app is in front")
                }
                check(!real.dropFiles([URL(string:"https://example.com")!]), "ignore web link")
                check(real.dropFiles([source]), "drop accepted by background notebook")
                DispatchQueue.main.asyncAfter(deadline:.now()+1.0) {
                    print("front", NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,"self",getpid(),"active",NSApp.isActive,"key",target.isKeyWindow,"book",c.book === real,"ordered",NSApp.orderedWindows.first === target)
                    check(NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() &&
                          target.isKeyWindow && c.book === real, "activate Enter and correct window")
                    check(real.confirming && real.ready && !real.dropFiles([source]), "import ready and duplicate blocked")
                    check(real.notes.isEmpty && FileManager.default.fileExists(atPath:source.path), "no implicit save or move")
                    board.releaseGlobally()
                    if helper.isRunning { helper.terminate() }
                    NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:target.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.8) {
                        check(real.notes.count == 1 && !real.confirming, "Return saves to target notebook")
                        exit(0)
                    }
                }
            }
            return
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
                check(zh.contains("每行一条，不加项目符号、序号或说明") && en.contains("without bullets, numbering") && en.contains("active recall") && zh.split(separator:"\n").count == 5 && en.contains("[like this]") && en.contains("cloze flashcards") && zh.contains("[这样]") && en.allSatisfy(\.isASCII) && !en.contains("`"),"localized plain prompts")
            } catch { print(error); exit(2) }
            return
        }
        if CommandLine.arguments.contains("--test-page") {
            Task { @MainActor in
                do {
                    let sample = #"""
                    ## 学习笔记
                    > 复习时，先试着自己回忆。
                    抛物线的顶点是 ==重要概念==，区间 $x \in [0,1]$。
                    ---
                    | 量 | 表达式 |
                    | :--- | ---: |
                    | 面积 | $S=\pi r^2$ |
                    | 周长 | [答案] |
                    $$
                    \int_0^1 x^2\,dx=\frac{1}{3}
                    $$
                    """#
                    let n = try real.library.make(sample,target:3,attachments:[])
                    let v = Highlights.cloze(n,revealed:0,dark:false)
                    let blocks = PageBlock.split(v,markdown:true)
                    check(n.answerCount == 1 && blocks.contains { $0.rows.count == 3 && $0.containsBlank },"table, formula and cloze")
                    check(!String(v.characters).contains("==") && v.runs.contains { $0.backgroundColor != nil },"highlight")
                    check(Formula.typeset(#"\frac{1}{3}"#,size:20,display:true,color:.black) != nil,"local math font")
                    real.refresh(); real.choose(n.id)
                    try await Task.sleep(for:.milliseconds(450))
                    shot("page",settle:false)
                    real.enter()
                    check(real.shown(n) == 1 && real.current?.count == 0,"table reveal")
                    real.editMarkdown(n)
                    try await Task.sleep(for:.milliseconds(350))
                    shot("editor",settle:false)
                    check(real.activeEditor != nil && c.window.attachedSheet == nil,"inline editor")
                    let url = real.library.file(n.textFile!)
                    real.draft += " local"
                    try Data("outside".utf8).write(to:url,options:.atomic)
                    real.refresh()
                    real.endEdit(save:true)
                    let disk = try String(contentsOf:url,encoding:.utf8)
                    check(real.issue != nil && real.draft.hasSuffix("local") && disk == "outside","external conflict retained")
                    exit(0)
                } catch { print(error); exit(3) }
            }
            return
        }
        if CommandLine.arguments.contains("--test-simple") {
            Task { @MainActor in
                do {
                    preferences.set(7, forKey:"goal")
                    preferences.set(22, forKey:"serviceGoal")
                    real.focus()
                    try await Task.sleep(for:.milliseconds(400))
                    let editor = real.input!, window = c.window!
                    window.makeFirstResponder(editor)
                    @MainActor func type(_ value:String) {
                        editor.insertText(value, replacementRange: NSRange(location:NSNotFound,length:0))
                    }
                    @MainActor func enter(_ flags:NSEvent.ModifierFlags) {
                        NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!)
                    }
                    for token in ["[", "【", "(", "（", "**", "=="] {
                        for symbol in token { type(String(symbol)) }
                        check(editor.string == token, "literal input " + token)
                        for _ in token { editor.deleteBackward(nil) }
                    }
                    type("[]")
                    editor.setSelectedRange(NSRange(location:1,length:0))
                    type("]")
                    check(editor.string == "[]]", "closing bracket inserted literally")
                    editor.deleteBackward(nil)
                    editor.deleteBackward(nil)
                    check(editor.string == "]", "backspace only removes preceding character")
                    editor.setSelectedRange(NSRange(location:1,length:0))
                    editor.deleteBackward(nil)
                    type("【"); type("词"); type("】")
                    check(editor.string == "【词】" && editor.selectedRange().location == 3,"manual brackets")
                    enter(.shift)
                    check(editor.string == "【词】\n" && real.notes.isEmpty,"new note newline")
                    type("*"); type("*"); type("bold"); type("*"); type("*")
                    check(editor.string == "【词】\n**bold**","manual bold")
                    type(" test")
                    editor.setSelectedRange(NSRange(location:13,length:4))
                    type("[")
                    check(editor.string.hasSuffix("[test]"),"wrap selection")
                    editor.setSelectedRange(NSRange(location:0,length:3))
                    type("="); type("=")
                    check(editor.string.hasPrefix("==【词】=="),"wrap with double equals")
                    check(editor.textStorage!.attribute(.foregroundColor, at:2,effectiveRange:nil) as? NSColor == NSColor.labelColor,"visible brackets")
                    let expected = editor.string
                    enter([])
                    try await Task.sleep(for:.milliseconds(350))
                    check(!real.confirming && !real.writing && real.notes.count == 1 && real.notes[0].remaining == 7,"return directly saves with global goal")
                    let stored = try String(contentsOf:real.library.file(real.notes[0].textFile!),encoding:.utf8)
                    check(stored == expected, "manual syntax stored on disk")
                    let pb = NSPasteboard.withUniqueName()
                    pb.setString("Quick note",forType:.string)
                    try real.capture(pb)
                    pb.releaseGlobally()
                    check(real.notes.last?.remaining == 7,"quick add ignores legacy setting")
                    let other = try c.shelf.create("Temporary")
                    c.menu()
                    let menu = NSApp.mainMenu!.item(withTitle:"笔记本")!.submenu!
                    let item = menu.item(withTitle:"Temporary")!
                    let row = item.view as! NotebookMenuRow
                    let click: @MainActor @Sendable () -> Void = {
                            guard let w = row.window else { menu.cancelTracking(); return }
                            let point = row.convert(NSPoint(x:row.bounds.maxX-22,y:12), to:nil)
                            check(item.isHighlighted,"hover highlights notebook")
                            row.mouseUp(with:NSEvent.mouseEvent(with:.leftMouseUp,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                            menu.cancelTracking()
                    }
                    let timer = Timer(timeInterval:0.25,repeats:false) { _ in MainActor.assumeIsolated { click() } }
                    RunLoop.main.add(timer,forMode:.eventTracking)
                    menu.popUp(positioning:item,at:NSPoint(x:20,y:150),in:window.contentView)
                    try await Task.sleep(for:.milliseconds(300))
                    check(c.shelf.isHidden(other) && c.shelf.contains(other),"hide notebook without deleting")
                    let hidden = NSApp.mainMenu!.item(withTitle:"笔记本")!.submenu!.item(withTitle:"已隐藏")!.submenu!
                    c.switchBook(hidden.item(withTitle:"Temporary")!)
                    check(!c.shelf.isHidden(other) && c.book.library.root == other,"restore notebook")
                    exit(0)
                } catch { print(error); exit(3) }
            }
            return
        }
        if CommandLine.arguments.contains("--test-folder") {
            Task { @MainActor in
                do {
                    let fm = FileManager.default
                    let source = c.shelf.root.deletingLastPathComponent().appendingPathComponent("Articles", isDirectory:true)
                    try fm.createDirectory(at: source.appendingPathComponent("nested"), withIntermediateDirectories:true)
                    let a = source.appendingPathComponent("a.md"), b = source.appendingPathComponent("b.txt")
                    try Data("**One** [A]".utf8).write(to:a)
                    try Data("Two".utf8).write(to:b)
                    try Data("Ignore".utf8).write(to:source.appendingPathComponent("nested/other.md"))
                    let folder = try c.shelf.linkFolder(source,target:3)
                    let again = try c.shelf.linkFolder(source,target:3)
                    let linked = Book(root:folder), lib = linked.library
                    check(folder == again && linked.notes.map(\.text) == ["**One** [A]","Two"],"folder persisted, one entry per top-level file")
                    let n = linked.notes[0]
                    var reviewed = n
                    reviewed.count = 1
                    linked.applyChanges(try lib.update([(n,reviewed)]))
                    try lib.edit(reviewed, at:lib.contentURL("a.md"), body:"[Updated]")
                    try await Task.sleep(for:.milliseconds(800))
                    check(linked.notes[0].text == "[Updated]" && linked.notes[0].count == 1,"edit linked MD and retain history")
                    try Data("In place".utf8).write(to:b)
                    try await Task.sleep(for:.milliseconds(1200))
                    check(linked.notes[1].text == "In place","external in-place update")
                    try Data("New".utf8).write(to:source.appendingPathComponent("c.md"))
                    try await Task.sleep(for:.milliseconds(1800))
                    check(linked.notes.count == 3,"external addition")
                    let added = try lib.make("Created",target:3,attachments:[])
                    check(fm.fileExists(atPath:source.appendingPathComponent(added.textFile!).path),"new MD saved to original")
                    let contents = try fm.contentsOfDirectory(atPath:source.path)
                    check(contents.count == 5 && !contents.contains(where: { $0.hasPrefix(".") }),"no metadata in source")
                    try c.shelf.trash(folder, identity: Library.Stamp(folder)!) { url in
                        try fm.moveItem(at:url,to:source.deletingLastPathComponent().appendingPathComponent("removed"))
                    }
                    check(fm.fileExists(atPath:a.path),"unlink retains original")
                    exit(0)
                } catch { print(error); exit(3) }
            }
            return
        }
        if CommandLine.arguments.contains("--test-edit") {
            Task { @MainActor in
                do {
                    let cards = try real.library.importCards(["First [a]", "Second [b]", "Third [c]"],target:3)
                    real.refresh()
                    real.choose(cards[0].id)
                    real.draft = "unsaved"
                    real.focus()
                    try await Task.sleep(for:.milliseconds(500))
                    let w = c.window!
                    let view = NSApp.mainMenu!.item(withTitle:"显示")!.submenu!
                    @MainActor func flipShuffle() {
                        view.update()
                        let toggle = view.item(withTitle:"打乱闪卡")!
                        let before = real.shuffleEnabled
                        check(toggle.isEnabled, "shuffle enabled")
                        view.performActionForItem(at:view.index(of:toggle))
                        check(real.shuffleEnabled != before && toggle.state == (before ? .off : .on), "menu toggled")
                    }
                    let draftEditor = real.activeEditor!
                    for _ in 0..<4 { flipShuffle() }
                    check(real.activeEditor === draftEditor && draftEditor.string == "unsaved", "shuffle preserves input focus")
                    let clip = real.reviewScroll!.contentView
                    @MainActor func clickSecond() async throws {
                        let row = real.rowFrames[cards[1].id]!
                        let point = clip.convert(NSPoint(x: 68, y: clip.bounds.minY + row.midY),to:nil)
                        for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                            NSApp.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                        }
                        try await Task.sleep(for:.milliseconds(85))
                    }
                    @MainActor func escape() {
                        NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                            windowNumber:w.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!)
                    }
                    try await clickSecond()
                    check(real.current?.id == cards[0].id && real.activeEditor === draftEditor, "click cannot interrupt drafting")
                    real.step(1); real.adjustCurrent(1); real.completeReview(); real.finishSession(); real.find()
                    check(real.notes == cards && !real.isTurning && !real.finding && real.current?.id == cards[0].id, "review paused")
                    escape()
                    try await Task.sleep(for:.milliseconds(350))
                    check(!real.writing && real.hasUnsaved && real.draft.isEmpty, "escape parks new draft")
                    try await clickSecond()
                    check(real.current?.id == cards[1].id && real.shown(cards[1]) == 0, "mouse selects within 85 ms")
                    let menu = NSApp.mainMenu!.item(withTitle:"显示")!.submenu!
                    menu.update()
                    let item = menu.item(withTitle:"打乱闪卡")!
                    check(item.isEnabled && c.validateMenuItem(item),"shuffle enabled after mouse click")
                    menu.performActionForItem(at:menu.index(of:item))
                    check(real.shuffleEnabled && real.rows != cards && real.hasUnsaved && real.current?.id == cards[1].id,"shuffle preserves draft and selected note")
                    try await Task.sleep(for:.milliseconds(350))
                    let y = real.rowFrames[cards[1].id]!.midY
                    let location = clip.convert(NSPoint(x: 46, y: clip.bounds.minY + y),to:nil)
                    for count in 1...2 {
                        for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                            NSApp.sendEvent(NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:count,pressure:1)!)
                        }
                        try await Task.sleep(for:.milliseconds(55))
                    }
                    try await Task.sleep(for:.milliseconds(400))
                    guard let editor = w.firstResponder as? DraftText else { check(false,"shared editor"); return }
                    check(editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0), "editing starts at end")
                    flipShuffle()
                    flipShuffle()
                    check(real.activeEditor === editor && real.editing?.id == cards[1].id, "shuffle preserves edit focus")
                    editor.insertText("# Heading",replacementRange:NSRange(location:0,length:editor.string.utf16.count))
                    let font = editor.textStorage!.attribute(.font,at:3,effectiveRange:nil) as! NSFont
                    check(NSFontManager.shared.traits(of:font).contains(.boldFontMask),"live heading")
                    @MainActor func enter(_ flags: NSEvent.ModifierFlags) {
                        NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,
                            windowNumber:w.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!)
                    }
                    enter(.shift)
                    editor.insertText("**Bold** [answer]",replacementRange:editor.selectedRange())
                    check(editor.string == "# Heading\n**Bold** [answer]", "return newline keeps syntax")
                    enter([])
                    try await Task.sleep(for:.milliseconds(500))
                    check(w.attachedSheet == nil && real.notes[1].text == "# Heading\n**Bold** [answer]" && real.notes[1].count == 0,"return saves without review")
                    check(real.activeEditor == nil && !real.writing && real.hasUnsaved, "save resumes review")
                    real.choose(cards[0].id)
                    enter([])
                    check(real.shown(cards[0]) == 1 && real.hasUnsaved && real.notes.count == 3, "review leaves parked draft alone")
                    real.find()
                    real.query = "First"
                    flipShuffle()
                    flipShuffle()
                    check(real.finding && real.query == "First", "shuffle preserves search")
                    real.closeFind()
                    real.editMarkdown(cards[0])
                    enter([])
                    check(real.editing == nil && real.notes[0].count == 0 && real.hasUnsaved, "immediate Return saves without reviewing")
                    try await Task.sleep(for:.milliseconds(300))
                    real.editMarkdown(cards[0])
                    try await Task.sleep(for:.milliseconds(350))
                    real.activeEditor?.insertText("changed", replacementRange:NSRange(location:0,length:1))
                    try await clickSecond()
                    check(real.editing?.id == cards[0].id && real.current?.id == cards[0].id,"existing note stays in editor")
                    escape()
                    try await Task.sleep(for:.milliseconds(300))
                    check(!real.writing && real.notes[0] == cards[0], "cancel keeps original")
                    let board = NSPasteboard.withUniqueName()
                    board.setString("Another draft", forType: .string)
                    real.paste(board)
                    board.releaseGlobally()
                    try await Task.sleep(for:.milliseconds(300))
                    escape()
                    try await Task.sleep(for:.milliseconds(300))
                    c.newNote()
                    try await Task.sleep(for:.milliseconds(300))
                    check(real.activeEditor?.string == "Another draft", "resume most recent paste")
                    enter([])
                    try await Task.sleep(for:.milliseconds(300))
                    c.newNote()
                    try await Task.sleep(for:.milliseconds(300))
                    check(real.activeEditor?.string == "unsaved", "Command N resumes parked draft")
                    exit(0)
                } catch { print(error); exit(3) }
            }
            return
        }
        if CommandLine.arguments.contains("--test-markdown") {
            Task { @MainActor in
                do {
                    let samples = ["[---]", "[- item]", "[A][BB]【中文】 [one two] [36]", "【北大】[a] [2026年] [a-b]",
                        "# **[learn]**\n\n- [one] two [three]\n> [练习] *[example]*",
                        "`[code]` [link](https://example.org) [one] [two]",
                        "甲【答案】乙[hello world] [a,b] [😃] [1.25] [Item3] [a*b*]",
                        "```\n[not an answer]\n```\n[yes] [ok]"]
                    for sample in samples + [String(repeating: "[One two] and 【三】.\n",count:18),
                                             "[one]\n[Two words]\n\n【中文】", "a [line\nbreak] here\nNext [answer]"] {
                        for marks: [NSRange]? in [nil, [NSRange(location: 0, length: 2)]] {
                        for hints in [true,false] {
                            for dark in [true,false] {
                                let n = Note(id: UUID(), text: sample, textFile: "test.md", files: [], target: 1, count: 0, marks: marks)
                                let count = hints ? n.$text.ends.last! : n.$text.spans.count
                                for step in Array(0...count) + [0,count,0] {
                                    let actual = Highlights.passage(n, revealed: step, dark: dark, hints: hints)
                                    let expected = PageBlock.split(Highlights.cloze(n, revealed: step, dark: dark, hints: hints), markdown: true)
                                    if actual != expected { print("FAIL render",sample,hints,step,actual,expected); exit(2) }
                                }
                            }
                        }
                    }
                    }
                    check(true, "incremental rendering matches full text and attributes")
                    let menu = NSApp.mainMenu!.item(withTitle: "笔记本")!.submenu!
                    check(menu.items.prefix(2).map(\.title) == ["新建笔记本…","打开笔记本…"], "notebook menu")
                    let source = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sample.md")
                    let body = "# 标题\n\n- **重点** [答案]\n> *Tip* [link](https://example.com) `[code]`\n第二个【空】"
                    let local = try real.library.make(body, target: 3, attachments: [])
                    check(local.markdown && local.$text.spans.count == 2, "new MD and cloze syntax")
                    let front = Highlights.cloze(local, revealed: 0, dark: false)
                    check(String(front.characters) == "标题\n•  重点 ____\n│ Tip link [code]\n第二个____", "render markdown with masks")
                    check(front.runs.contains { $0.link != nil } && front.runs.contains { $0.foregroundColor == .gray }, "link and blank attributes")
                    try Data(body.utf8).write(to: source)
                    let url = try c.shelf!.link(source, target: 4)
                    let again = try c.shelf!.link(source, target: 4)
                    check(again == url, "reuse notebook")
                    let book = Book(root: url), lib = book.library
                    book.watchInbox()
                    check(book.notes.count == 1 && book.notes[0].text == body, "one document")
                    var n = book.notes[0]
                    n.count = 1
                    book.applyChanges(try lib.update([(book.notes[0], n)]))
                    let original = try String(contentsOf: source, encoding: .utf8)
                    check(original == body, "review never changes source")
                    try lib.edit(n, at: lib.contentURL(n.textFile!), body: "# Changed [A]")
                    book.refresh()
                    let saved = try String(contentsOf: source, encoding: .utf8)
                    check(saved == "# Changed [A]" && book.notes[0].text == saved, "write back")
                    let stale = book.notes[0]
                    try Data("External [B]".utf8).write(to: source, options: .atomic)
                    do { try lib.edit(stale, at: lib.contentURL(n.textFile!), body: "Oops"); check(false,"stale edit") }
                    catch { check(true,"conflict stopped") }
                    try await Task.sleep(for: .milliseconds(1800))
                    check(book.notes.first?.text == "External [B]", "external atomic save")
                    let moved = source.appendingPathExtension("away")
                    try FileManager.default.moveItem(at: source, to: moved)
                    try await Task.sleep(for: .milliseconds(300))
                    check(book.notes.first?.text == "原文件暂不可用", "temporarily missing")
                    try FileManager.default.moveItem(at: moved, to: source)
                    try await Task.sleep(for: .milliseconds(400))
                    check(book.notes.first?.text == "External [B]", "reconnect after source returns")
                    try Data("New text".utf8).write(to: source)
                    try await Task.sleep(for: .milliseconds(400))
                    check(book.notes.first?.text == "New text", "in-place write after replacement")
                    try Data("External [B]".utf8).write(to: source, options: .atomic)
                    try await Task.sleep(for: .milliseconds(400))
                    let reopened = try Library(root: url).load()
                    check(reopened.count == 1 && reopened[0].id == n.id && reopened[0].remaining == 3 && reopened[0].text == "External [B]", "persistent progress")
                    real.refresh()
                    check(Deck.natural("One [A]\\\nPlain\\\nTwo [B]")?.cards == ["One [A]","Plain","Two [B]"], "mixed paste")
                    real.editMarkdown(local)
                    try await Task.sleep(for: .milliseconds(450))
                    check(c.window.firstResponder is DraftText, "editor focused")
                    let localURL = real.library.file(local.textFile!)
                    try Data("Updated".utf8).write(to: localURL, options: .atomic)
                    real.refresh()
                    try await Task.sleep(for: .milliseconds(300))
                    guard let sheet = c.window, let editor = sheet.firstResponder as? DraftText else { exit(4) }
                    check(editor.string == "Updated", "clean editor refresh")
                    editor.insertText("Edited [OK]", replacementRange: NSRange(location: 0, length: 7))
                    NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                        timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "s",
                        charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)!)
                    try await Task.sleep(for: .milliseconds(500))
                    check(real.notes.first?.text == "Edited [OK]" && c.window.attachedSheet == nil, "keyboard save")
                    exit(0)
                } catch { print(error); exit(3) }
            }
            return
        }
        if CommandLine.arguments.contains("--test-shuffle") {
            let source = (0..<300).map { Note(id: UUID(), text: "item \($0) [answer]", files: [], target: 3, count: 0) }
            let long = Book(practice: source)
            long.choose(source[174].id)
            long.step(1)
            check(long.current?.id == source[175].id, "indexed step")
            long.applyChanges(Array(source.reversed()))
            check(long.current?.id == source[175].id, "index follows identity on reorder")
            long.step(1)
            check(long.current?.id == source[174].id, "next row follows new order")
            long.seen.insert(source[175].id)
            check(long.current?.id == source[174].id, "index rebuilt on review")
            long.applyChanges(Array(source.prefix(128)))
            check(long.rows.contains { $0.id == long.current?.id }, "return to short list")
            let cards = try! real.library.importCards(["Pin [A]", "Seen [B]", "Card [C] [D]", "Plain note",
                                                     "Card [E]", "Card [F]", "Card [G]"], target: 3)
            real.refresh()
            real.choose(cards[0].id)
            real.togglePin()
            real.choose(cards[1].id)
            real.enter()
            real.enter()
            real.choose(cards[2].id)
            real.enter()
            real.bringForward()
            wait(0.35)
            func item() -> NSMenuItem {
                NSApp.mainMenu!.items.first { $0.title == "显示" }!.submenu!.item(withTitle:"打乱闪卡")!
            }
            let original = real.rows
            let saved = real.notes
            check(item().state == .off && item().keyEquivalent.isEmpty && c.validateMenuItem(item()), "default off and no shortcut")
            c.toggleShuffle(item())
            let mixed = real.rows
            check(item().state == .on && mixed != original && Set(mixed.map(\.id)) == Set(original.map(\.id)), "shuffle remaining cards")
            check(mixed[0] == original[0] && mixed[2] == original[2], "pin and plain note stay put")
            check(real.progress == "1/7" && real.shown(cards[2]) == 1, "progress and partial answer preserved")
            check(try! real.library.load() == saved, "no on-disk reordering")
            real.refresh()
            check(real.rows == mixed, "refresh preserves order")
            real.enter()
            real.enter()
            check(real.rows == mixed.filter { $0.id != cards[2].id }, "review keeps remaining order")
            real.undo()
            check(real.rows == mixed && real.progress == "1/7", "undo restores position")
            let reopened = Book(root: root)
            check(reopened.shuffleEnabled && !Book().shuffleEnabled, "setting belongs to this notebook")
            let first = reopened.rows
            reopened.finishSession()
            check(first != reopened.rows && reopened.progress == "0/7", "new round reshuffles")
            c.toggleShuffle(item())
            check(item().state == .off && real.rows == original && real.progress == "1/7", "restore original order")
            preferences.set("en",forKey:"InterfaceLanguage")
            c.menu()
            check(NSApp.mainMenu!.items.first { $0.title == "View" }?.submenu?.item(withTitle:"Shuffle Flashcards")?.keyEquivalent == "", "English menu")
            exit(0)
        }
        if CommandLine.arguments.contains("--test-arrows") {
            let cards = try! real.library.importCards(["[New York] and 【北京】", "Plain"], target: 3)
            let card = cards[0]
            real.refresh()
            real.choose(card.id)
            real.bringForward()
            preferences.set(false,forKey:Highlights.wordHintsKey)
            Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(400))
                @MainActor func send(_ code: UInt16, repeated: Bool = false) {
                    let text = code == 36 ? "\r" : code == 123 ? "\u{f702}" : "\u{f703}"
                    NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:code == 36 ? [] : [.numericPad,.function],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:c.window.windowNumber,context:nil,
                        characters:text,charactersIgnoringModifiers:text,isARepeat:repeated,keyCode:code)!)
                }
                send(123)
                check(real.shown(card) == 0 && real.progress == "0/2", "left stops at start")
                send(124); send(124,repeated:true)
                check(real.shown(card) == 1, "right opens one blank")
                send(36); send(124)
                check(real.shown(card) == 2 && real.progress == "0/2", "right stops at end")
                send(123)
                check(real.shown(card) == 1, "left hides one")
                send(123); send(123)
                check(real.shown(card) == 0 && real.current?.id == card.id, "all hidden")
                preferences.set(true,forKey:Highlights.wordHintsKey)
                send(124); send(124); send(124); send(123)
                check(real.shown(card) == 2 && card.answerCount == 4, "arrows respect answer length")
                real.select(card, flags: [])
                send(123)
                check(real.shown(card) == 3, "left after click to reveal all")
                real.editMarkdown(card)
                try? await Task.sleep(for:.milliseconds(450))
                guard let editor = real.activeEditor else { fatalError("editor missing") }
                let end = editor.selectedRange().location
                send(123)
                check(editor.selectedRange().location == end-1 && real.shown(card) == 0, "left edits")
                send(124)
                check(editor.selectedRange().location == end && real.shown(card) == 0, "right edits")
                real.endEdit(save:false)
                try? await Task.sleep(for:.milliseconds(350))
                for _ in 0..<6 { send(124) }
                check(real.shown(card) == 4 && real.seen.isEmpty, "arrows never count")
                send(36); send(124); send(123)
                check(real.current?.id == cards[1].id && real.progress == "1/2", "Return counts once, plain note untouched")
                exit(0)
            }
            return
        }
        if CommandLine.arguments.contains("--test-reading") {
            preferences.set(true,forKey: Highlights.wordHintsKey)
            let body = "Our [green campus] project starts today.\nWe [plant] trees.\n" +
                String(repeating: "Students take care of plants around the school. ", count: 32) +
                "The garden is [beautiful].\n" +
                String(repeating: "Check the leaves and water the roses.\n",count:20) +
                "The last [flower] bloomed."
            let card = try! real.library.make(body,target:2,attachments:[])
            real.refresh()
            real.choose(card.id)
            real.bringForward()
            for dark in [false,true] {
                let value = Highlights.cloze(card, revealed: 1, dark: dark, hints:true)
                let colors = value.runs.compactMap { $0.foregroundColor }
                check(colors.count == 5 && colors.dropFirst().allSatisfy { $0 == .gray }, "current and future blanks")
            }
            Task { @MainActor in
                func settle() async { try? await Task.sleep(for:.milliseconds(500)) }
                await settle()
                let clip = real.reviewScroll!.contentView
                @MainActor func y() -> CGFloat { clip.bounds.minY }
                let initial = y()
                @MainActor func advance() { Notebook.navigate(real,real.enter) }
                check(Book.readingShift(answer: 220, next: 390, height: 600, size: 20) == 0, "hold at 65 percent")
                check(Book.readingShift(answer: 350, next: 420, height: 600, size: 20) == 240, "move to 30 percent")
                let shift = Book.readingShift(answer: 150, next: 440, height: 600, size: 20)
                check(150-shift >= 36 && 440-shift <= 564, "both lines fit")
                advance()
                await settle()
                print("first line offset",initial,y(),real.shown(card))
                check(abs(y()-initial)<2, "stay on same line")
                advance()
                await settle()
                check(abs(y()-initial)<2, "nearby paragraph stays put")
                shot("near",settle:false)
                advance()
                try? await Task.sleep(for:.milliseconds(210))
                check(abs(y()-initial)<2,"distant blank waits for previous answer")
                await settle()
                await settle()
                print("after distant reveal",y())
                check(y() > initial + 100 && real.readingTimer == nil, "finish distant scroll")
                shot("second",settle:false)
                let second = y()
                real.scrollReading(from:second,shift:240,pause:false,reduceMotion:false)
                try? await Task.sleep(for:.milliseconds(115))
                let halfway = y()
                print("mid-animation",halfway-second)
                check(halfway > second + 1 && halfway < second + 239,"smooth scroll")
                NotificationCenter.default.post(name: Notebook.scrolled, object:c.window!)
                await settle()
                check(abs(y()-halfway)<2 && real.readingTimer == nil, "manual scroll takes over")
                real.scrollReading(from:y(),shift:100,pause:false,reduceMotion:false)
                real.scrollReading(from:y(),shift:second-y(),pause:false,reduceMotion:false)
                await settle()
                check(abs(y()-second)<2,"last scroll replaces earlier one")
                advance()
                await settle()
                await settle()
                check(y() > second + 100 && real.seen.isEmpty, "follow next paragraph without review")
                advance()
                await settle()
                check(real.shown(card) == 5 && real.seen.isEmpty, "last answer still visible")
                for _ in 0..<5 {
                    Notebook.navigate(real) { real.moveBlank(backward: true) }
                    await settle()
                }
                // Initial selection scrolls past the page header. Reverse scrolling
                // may show that margin again, so check the actual first line.
                let top = real.rowFrames[card.id]?.minY ?? -.infinity
                check(real.shown(card) == 0 && top >= -2 && top < clip.bounds.height * 0.30 && real.seen.isEmpty, "reverse scroll to first blank")
                advance()
                await settle()
                real.scrollReading(from:y(),shift:second-y(),pause:false,reduceMotion:true)
                await settle()
                check(y() > initial + 100, "first line outside viewport")
                Notebook.navigate(real) { real.moveBlank(backward: true) }
                await settle()
                check(real.shown(card) == 0 && y() <= initial + 2, "left follows the first blank with no answers visible")
                for _ in 0..<5 { advance() }
                advance()
                check(real.seen.contains(card.id), "review finishes once")
                exit(0)
            }
            return
        }
        if CommandLine.arguments.contains("--test-word-hints") {
            let card = try! real.library.make("[New York]【你好】[don't panic] [日本語] [été déjà] [中AI文]",target:2,attachments:[])
            real.refresh()
            real.choose(card.id)
            func menuItem() -> NSMenuItem {
                NSApp.mainMenu!.items.first { $0.title == "显示" }!.submenu!.item(withTitle:"显示答案长度")!
            }
            func rendered() -> String {
                String(Highlights.cloze(card, revealed: real.shown(card), dark: false,
                    hints: preferences.bool(forKey: Highlights.wordHintsKey)).characters)
            }
            wait(0.35)
            check(menuItem().state == .off && rendered() == "____________ ____ ____ ____","default single blank")
            shot("default")
            c.toggleWordHints(menuItem())
            c.menu()
            check(menuItem().state == .on && rendered() == "____ ____ __ __ ____'____ ____ __ __ __ ____ ____ __ ____ __","multilingual hints and menu state")
            var numbers = card
            numbers.text = "[1949] [3.14] [100%] [2026年] [12:30] [42 km] 【你好，世界！】 [−1,234.50] [１２３]"
            func mask(_ count: Int, _ hints: Bool) -> String {
                String(Highlights.cloze(numbers, revealed: count, dark: false, hints: hints).characters)
            }
            check(mask(0,true) == "____ _.__ ___% ____ __ __:__ __ ____ __ __，__ __！ −_,___.__ ___", "digits and punctuation")
            check(mask(0,false) == Array(repeating:"____", count:9).joined(separator:" "), "default after toggling")
            check(mask(2,true).hasPrefix("1949 3.__ ___%"), "digits reveal in runs")
            shot("hints")
            real.enter()
            check(rendered().hasPrefix("New ____ __ __") && real.shown(card) == 1,"one word per Return")
            real.enter()
            check(rendered().hasPrefix("New York__ __"),"next word")
            real.enter()
            check(rendered().hasPrefix("New York你 __") && real.seen.isEmpty,"one character per Return")
            c.toggleWordHints(menuItem())
            check(rendered().hasPrefix("New York________") && real.shown(card) == 1,"toggle while reviewing")
            c.toggleWordHints(menuItem())
            real.select(card, flags: [])
            check(real.shown(card) == card.answerCount && rendered().hasPrefix("New York你好don't panic"),"click reveals all")
            real.select(card, flags: [])
            check(real.shown(card) == 0,"click hides all")
            for _ in 0..<card.answerCount { real.enter() }
            check(real.seen.isEmpty && rendered().hasSuffix("中AI文"),"last part is still a reveal")
            real.enter()
            check(real.seen.contains(card.id),"review only after last part")
            exit(0)
        }
        if CommandLine.arguments.contains("--test-center") {
            let sample = try! real.library.importCards((1...60).map {
                "Line \($0) [answer]" + String(repeating:"\nMore text", count:$0 % 4)
            },target:3)
            real.refresh()
            real.choose(sample[24].id)
            real.bringForward()
            Task { @MainActor in
                func settle() async { try? await Task.sleep(for:.milliseconds(300)) }
                await settle()
                let scroll = real.reviewScroll!, clip = scroll.contentView
                func top() -> CGFloat { real.rowFrames[real.current!.id]?.minY ?? -1000 }
                for y: CGFloat in [40, 520, 130, 294] {
                    clip.scroll(to: NSPoint(x:0,y:clip.bounds.minY+top()-y))
                    scroll.reflectScrolledClipView(clip)
                    await settle()
                    print("Start",top(),clip.bounds.minY)
                    check(abs(top()-y)<2,"manual position")
                    for direction in [1,1,1,-1,-1,-1] {
                        real.step(direction)
                        try? await Task.sleep(for:.milliseconds(65))
                        print("Row",top(),clip.bounds.minY)
                        if y == 294 && direction == 1 {
                            shot("step-\(real.current!.text.prefix(7))",settle:false)
                        }
                        await settle()
                        check(abs(top()-y)<2,"selection stays put across different heights")
                    }
                }
                for _ in 0..<8 {
                    real.step(1)
                    try? await Task.sleep(for:.milliseconds(45))
                }
                await settle()
                check(abs(top()-294)<2,"held arrow")
                for (index, delta) in [(0,-1),(59,1)] {
                    real.choose(sample[index].id)
                    await settle()
                    real.step(delta)
                    await settle()
                    check(real.current?.id == sample[index].id && real.stepAnchor == nil, "stop at edge")
                }
                exit(0)
            }
            return
        }
        if CommandLine.arguments.contains("--test-progress") {
            let w = c.window!
            let a = try! real.library.make("After [that talk], I found a 【new habit】.",target:1,attachments:[])
            _ = try! real.library.make("Earth orbits the [Sun].",target:2,attachments:[])
            real.refresh()
            real.choose(a.id)
            func progressItem() -> NSMenuItem {
                NSApp.mainMenu!.items.first { $0.title == "显示" }!.submenu!.item(withTitle:"本轮复习进度")!
            }
            func press() {
                NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:w.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!)
                wait(0.09)
            }
            func click() {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with:type, location:NSPoint(x:140,y:w.contentView!.bounds.height-104),
                        modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,
                        context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                }
                wait(0.43)
            }
            check(progressItem().state == .off && real.progress == "0/2","default off, initial round")
            let second = real.rows[1]
            real.select(second, flags: [])
            check(real.current?.id == second.id && real.shown(second) == 0, "select without revealing")
            real.select(second, flags: [])
            check(real.shown(second) == 1, "click selected card to reveal")
            real.select(a, flags: [])
            check(real.shown(a) == 0 && real.progress == "0/2", "switching cards does not count")
            let other = try! c.shelf.create("词汇")
            c.menu()
            func notebooks() -> NSMenu {
                let menu = NSApp.mainMenu!.item(withTitle: "笔记本")!.submenu!
                let stop = Timer(timeInterval: 0.12, repeats: false) { _ in menu.cancelTracking() }
                RunLoop.main.add(stop, forMode: .eventTracking)
                menu.popUp(positioning:nil, at:NSPoint(x:30,y:50), in:w.contentView)
                print(menu.items.map(\.title))
                return menu
            }
            check(notebooks().item(withTitle:"词汇（0 条）") != nil, "empty notebook count")
            _ = try! Library(root:other).make("一条 [笔记]", target: 1, attachments: [])
            check(notebooks().item(withTitle:"词汇（1 条）") != nil, "closed notebook count refresh")
            shot("off")
            c.toggleProgress(progressItem())
            c.menu()
            check(progressItem().state == .on && preferences.bool(forKey:Notebook.progressKey),"menu restores progress")
            shot("hidden")
            press()
            check(real.shown(a) == 1 && real.progress == "0/2","first Return")
            shot("partial")
            click()
            check(real.shown(a) == 2 && real.current?.count == 0,"click reveals all from partial")
            shot("all")
            click()
            check(real.shown(a) == 0,"click hides all")
            press(); press()
            check(real.shown(a) == 2 && real.progress == "0/2" && real.current?.count == 0,"second Return reveals last")
            press()
            check(real.progress == "1/2" && real.seen.contains(a.id),"third Return counts once")
            shot("reviewed")
            real.undo()
            check(real.shown(a) == 0 && real.progress == "0/2","undo resets card and progress")
            press(); press(); press(); press(); press()
            check(real.progress == "2/2","round complete")
            real.finishSession()
            DispatchQueue.main.asyncAfter(deadline:.now()+1.5) {
                check(real.progress == "0/1","new round excludes completed notes")
                check(notebooks().item(withTitle:"笔记本（2 条）")?.state == .on, "notebook total includes completed items")
                let entry = notebooks().item(withTitle:"词汇（1 条）")!
                c.switchBook(entry)
                check(c.book.library.root.path == other.path && c.book.notes.count == 1, "switch by URL with count")
                c.toggleProgress(progressItem())
                check(progressItem().state == .off && !preferences.bool(forKey:Notebook.progressKey),"disable")
                exit(0)
            }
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
                                after(0.65) { shot("arrowClear",settle:false) }
                                after(1.85) { shot("arrowHeld",settle:false) }
                                after(3.5) { shot("arrowHalfway",settle:false) }
                                after(5.35) {
                                    shot("arrowRestored",settle:false)
                                    press(36)
                                    after(0.05) {
                                        shot("enter",settle:false)
                                        check(real.current?.text == "示例笔记 1" && real.notes[1].remaining == 1,"return after arrow navigation")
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
        check(file.items.contains { $0.title == "开始下一轮" } && file.items.contains { $0.title == "默认重复次数…" }, "menu labels")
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

extension Library {
    func make(_ body: String, target: Int, attachments: [Attachment], marks: [NSRange]? = nil) throws -> Note {
        try addNotes(body, target: target, attachments: attachments, marks: marks)[0]
    }
}
