import AppKit
import SwiftUI

extension Controller {
    @objc func startTour() {
        if let tour { tour.window.makeKeyAndOrderFront(nil); return }
        let session = Onboarding(self)
        tour = session
        session.window.makeKeyAndOrderFront(nil)
    }
    @objc func endTour() { tour?.window.close() }
}

final class Onboarding: NSObject, NSWindowDelegate {
    static let key = "GuidedReview"
    static func shouldStart(root: URL) -> Bool {
        if let status = preferences.string(forKey: key) { return status == "started" }
        let fm = FileManager.default
        return !fm.fileExists(atPath: root.path)
    }

    weak var owner: Controller?
    let window: NSWindow
    let book: Book
    var finished: Bool { book.pending.isEmpty }
    init(_ controller: Controller) {
        owner = controller
        let texts = [tr("这条笔记，下一轮再见。", "You’ll see this note again next round."),
                     tr("地球绕【太阳】公转。", "Earth orbits the [Sun].")]
        book = Book(practice: texts.enumerated().map { i, text in
            Note(id: UUID(), text: text, files: [], target: i == 1 ? 1 : 2, count: 0)
        })
        window = NSWindow(contentRect: controller.window.frame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        if preferences.string(forKey: Self.key) == nil { preferences.set("started", forKey: Self.key) }
        window.isReleasedWhenClosed = false
        window.title = tr("首次复习", "Guided Review")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.delegate = self
        window.minSize = controller.window.minSize
        window.setFrame(controller.window.frame, display: false)
        book.window = window
        let host = NSHostingView(rootView: Notebook(book: book, practice: self).ignoresSafeArea())
        host.sizingOptions = []
        host.wantsLayer = true
        window.contentView = host
    }
    func windowDidBecomeKey(_ notification: Notification) { owner?.menu() }
    func windowWillClose(_ notification: Notification) {
        preferences.set(finished ? "completed" : "skipped", forKey: Self.key)
        guard let owner else { return }
        window.contentView = nil
        owner.tour = nil
        owner.menu()
        owner.showWindow()
    }
    func write() {
        guard !book.isTurning else { return }
        window.close()
        owner?.newNote()
    }
    func advance() {
        guard !book.isTurning else { return }
        if book.current != nil { book.enter() }
        else if !finished { book.finishSession() }
    }
    func adjust(_ amount: Int) {
        guard !book.isTurning, let note = book.current else { return }
        book.adjustCurrent(amount)
        if note.remaining == 1 && amount < 0 { book.counter = nil }
    }
    func handle(_ e: NSEvent) -> NSEvent? {
        let flags = e.modifierFlags.intersection([.shift, .option, .command, .control])
        if flags == .command && ["q","w"].contains(e.charactersIgnoringModifiers ?? "") { return e }
        guard !book.isTurning, !e.isARepeat else { return nil }
        if flags == .command {
            if [36,76].contains(e.keyCode), !finished { book.finishSession() }
            else if e.keyCode == 6 { book.undo() }
            else if e.keyCode == 45 { write() }
        } else if flags.isEmpty && e.keyCode == 53 {
            if book.counter != nil { book.counter = nil } else { window.close() }
        } else if flags.isEmpty && [36,76].contains(e.keyCode) {
            if book.current != nil { Notebook.navigate(book, advance) }
        } else if flags.isEmpty && [123,124].contains(e.keyCode) && book.counter == nil {
            Notebook.navigate(book) { book.moveBlank(backward: e.keyCode == 123) }
        } else if flags.isEmpty && [125,126].contains(e.keyCode) {
            Notebook.navigate(book) { book.step(e.keyCode == 125 ? 1 : -1) }
        } else if flags.isEmpty, book.counter != nil, [51,117].contains(e.keyCode) {
            book.typeTarget(nil, at: e.timestamp)
        } else if flags.isEmpty, book.counter != nil, let digit = e.countDigit {
            book.typeTarget(digit, at: e.timestamp)
        } else if flags.isSubset(of: .shift), e.countStep != 0 {
            adjust(e.countStep)
        } else { return e }
        return nil
    }
}

struct PracticeHint: View {
    @ObservedObject var book: Book
    let session: Onboarding
    @Environment(\.colorScheme) private var scheme

    private func prompt(_ keys: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(keys).font(.system(size: 20, weight: .semibold))
                    .padding(.horizontal, 11).frame(minWidth: 44, minHeight: 36)
                    .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                    .background(ink, in: RoundedRectangle(cornerRadius: 7))
                Text(title).font(.system(size: 20, weight: .semibold))
            }.padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 15) {
            if let item = book.current {
                if book.counter != nil || (book.round > 0 && book.seen.isEmpty) {
                    HStack(spacing: 28) {
                        Button(tr("+ 增加次数", "+ Add a review")) { session.adjust(1) }
                        Button(tr("− 减少次数", "− Remove a review")) { session.adjust(-1) }
                    }.buttonStyle(.plain).font(.system(size: 17, weight: .medium))
                }
                if book.counter != nil {
                    prompt("↩", tr("确认次数", "Confirm count"), action: session.advance)
                } else if item.hasBlanks {
                    let shown = book.shown(item) == item.answerCount
                    VStack(spacing: 8) {
                        Text(shown ? item.text :
                            tr("写笔记时，用【】或 [] 标出答案", "Wrap the answer in [ ] or 【】 as you write."))
                            .font(.system(size: 21, weight: .semibold))
                        if shown {
                            Text(tr("也可选中文字，右键「设为填空」", "Or select text and right-click → Make Blank"))
                                .font(.system(size: 16, weight: .medium))
                        }
                    }.multilineTextAlignment(.center).padding(.horizontal, 10)
                    prompt("↩", shown ? tr("复习一次", "Review once") : tr("查看答案", "Show answer"), action: session.advance)
                } else {
                    prompt("↩", tr("复习一次", "Review once"), action: session.advance)
                }
            } else if session.finished {
                Text(tr("全部复习完成", "All reviews complete")).font(Font(PageType.font(26)))
                Button(tr("更多功能参见用户手册 →", "Explore the User Guide →")) {
                    session.owner?.manual()
                }.buttonStyle(.plain).font(.system(size: 16)).padding(.bottom, 14)
                prompt("⌘ N", tr("写下你的第一条笔记", "Write your first note"), action: session.write)
            } else {
                prompt("⌘ ↩", tr("开始下一轮", "Start next round"), action: session.advance)
            }
        }.foregroundStyle(ink)
    }
}
