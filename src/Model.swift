import SwiftUI

extension Note {
    func searchSource(_ term: String) -> String? {
        if text.localizedStandardContains(term) { return text }
        let plain = hasBlanks ? text.components(separatedBy: Cloze.delimiters).joined() : ""
        return plain.localizedStandardContains(term) ? plain : allFiles.first { $0.localizedStandardContains(term) }
    }
}

// Each list owns its cursor. Selection follows identities, not positions after sorting.
struct Cursor {
    var id: UUID?, anchor: UUID?, ids = Set<UUID>()
    func shows(_ id: UUID, counter: UUID?) -> Bool { counter == id || (counter != nil && ids.contains(id)) }
    func index(_ list: [Note]) -> Int { list.firstIndex { $0.id == id } ?? 0 }
    func item(_ list: [Note]) -> Note? { list.isEmpty ? nil : list[index(list)] }
    func targets(_ list: [Note]) -> [Note] { ids.isEmpty ? item(list).map { [$0] } ?? [] : list.filter { ids.contains($0.id) } }
    func picking(_ key: UUID, in list: [Note], flags: NSEvent.ModifierFlags = []) -> Cursor {
        let shift = flags.contains(.shift), command = flags.contains(.command)
        guard shift || command else { return Cursor(id: key, anchor: key) }
        let start = anchor ?? item(list)?.id ?? key
        var group = ids.isEmpty ? Set(targets(list).map(\.id)) : ids
        if shift, let a = list.firstIndex(where: { $0.id == start }), let b = list.firstIndex(where: { $0.id == key }) {
            if !command { group.removeAll() }
            group.formUnion(list[min(a,b)...max(a,b)].map(\.id))
        } else if !group.insert(key).inserted && group.count > 1 { group.remove(key) }
        let active = group.contains(key) ? key : list.first { group.contains($0.id) }?.id
        return Cursor(id: active, anchor: shift ? start : active, ids: group)
    }
    mutating func reconcile(_ list: [Note], fallback: Int = 0) {
        let available = Set(list.map(\.id))
        ids.formIntersection(available)
        if let anchor, !available.contains(anchor) { self.anchor = nil }
        if let id, available.contains(id) { return }
        id = list.first { ids.contains($0.id) }?.id ?? (list.isEmpty ? nil : list[min(fallback, list.count-1)].id)
        anchor = id
    }
}

final class Book: ObservableObject {
    typealias Digits = (value: Int, time: TimeInterval, saved: Bool)
    private var digits: Digits?, session: UUID?, moved = false
    private var history: [(notes: [Note], seen: Set<UUID>, origin: UUID?)] = []
    // Positions are valid only for this exact ordering, never across a filter or shuffle.
    private var positions = [UUID:Int]()
    private var visible: [Note]? { didSet { positions = [:] } }
    private var results: [Note]?
    private func position(_ list: [Note]) -> Int {
        guard list.count > 128 else { return review.index(list) }
        if positions.isEmpty { positions = Dictionary(uniqueKeysWithValues: list.indices.map { (list[$0].id, $0) }) }
        return review.id.flatMap { positions[$0] } ?? 0
    }
    @Published var notes = [Note]() { didSet { (visible, results) = (nil, nil) } }
    @Published var seen = Set<UUID>() { didSet { visible = nil } }
    var review: Cursor { get { turn.cursor } set { turn.cursor = newValue } }
    @Published var search = Cursor()
    @Published var query = "" { didSet { (results, search) = (nil, Cursor()); stopMatchAdjustment() } }
    @Published var counter: UUID? { didSet { (digits, moved) = (nil, false) } }
    @Published var matchCounter: UUID? { didSet { digits = nil } }
    @Published var locatedResult: UUID?
    weak var reviewScroll: NSScrollView?
    private typealias ReviewOrigin = (cursor: Cursor, revealed: Reveal?, offset: CGFloat?, width: CGFloat?, size: CGFloat)
    @Published private var returnOrigin: ReviewOrigin?
    private var pendingOrigin: ReviewOrigin?
    // Remember the view before an editor or confirmation panel changes its height.
    private func beginAddition() { if !writing && !ready { pendingOrigin = reviewPosition() } }
    private func reviewPosition() -> ReviewOrigin? {
        guard let id = current?.id else { return nil }
        let cursor = Cursor(id: id, anchor: review.anchor, ids: review.ids)
        return (cursor, revealed, finding ? nil : reviewScroll?.contentView.bounds.minY, reviewScroll?.contentSize.width, typeSize)
    }
    private func showAdded(_ added: [Note], from origin: ReviewOrigin?) {
        guard let first = added.first else { return }
        if !canReturnToReview { returnOrigin = origin }
        (notes, preview) = (notes + added, nil)
        closeFind()
        choose(first.id)
        locatedResult = first.id
    }
    var canReturnToReview: Bool {
        returnOrigin?.cursor.id.map { id in id != current?.id && rows.contains { $0.id == id } } ?? false
    }
    var restoreOffset: (id: UUID, y: CGFloat)?
    func returnToReview() {
        guard !writing else { return }
        guard available, !isTurning, let origin = returnOrigin, let id = origin.cursor.id, canReturnToReview else { return }
        var cursor = origin.cursor
        returnOrigin = nil
        closeFind()
        cursor.reconcile(rows)
        if let y = origin.offset, origin.width == reviewScroll?.contentSize.width, origin.size == typeSize {
            restoreOffset = (id, y)
        }
        choose(cursor, revealing: origin.revealed)
    }
    typealias Reveal = (id: UUID, count: Int, hints: Bool)
    @Observable final class Turn {
        var cursor = Cursor()
        var answer: Reveal?
    }
    private let turn = Turn()
    private(set) var revealed: Reveal? { get { turn.answer } set { turn.answer = newValue } }
    func shown(_ note: Note) -> Int {
        guard let revealed, revealed.id == note.id else { return 0 }
        let hints = preferences.bool(forKey: Highlights.wordHintsKey)
        if hints == revealed.hints { return revealed.count }
        // A mode change never exposes an unfinished answer.
        let ends = note.$text.ends
        return hints ? ends.prefix(revealed.count).last ?? 0 : ends.prefix { $0 <= revealed.count }.count
    }
    var progress: String { "\(seen.count)/\(rows.count + seen.count)" }
    @Published var preview: URL?
    @Published var round = 0
    var navigatingMatches = false, previewFiles = [URL](), clickFlags: NSEvent.ModifierFlags = []
    var dragHover: Timer?
    weak var findField: NSTextField?, findPanel: NSView?, window: NSWindow?, input: DraftText?
    var finding: Bool { session != nil }
    var keyword: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var pending: [Note] { notes.filter { !$0.completed } }
    var rows: [Note] { visible ?? ordered(nil) }
    var matches: [Note] { results ?? ordered(keyword) }
    var current: Note? { let list = rows; return list.isEmpty ? nil : list[position(list)] }
    var match: Note? { search.item(matches) }
    var targets: [Note] { review.targets(rows) }
    private var shuffleKey: String { "ShuffleFlashcards." + library.root.standardizedFileURL.path }
    @Published private(set) var shuffleEnabled = false
    private var cardOrder = [UUID]()
    private func dealCards() {
        let ids = pending.filter { $0.hasBlanks && $0.pinnedAt == nil && !seen.contains($0.id) }.map(\.id)
        let previous = cardOrder.isEmpty ? ids : cardOrder
        (cardOrder, visible) = (ids.shuffled(), nil)
        if ids.count > 1 && cardOrder == previous { cardOrder.swapAt(0, 1) }
    }
    var canShuffle: Bool { !failed && !isPractice }
    func toggleShuffle() {
        guard canShuffle else { return }
        shuffleEnabled.toggle()
        preferences.set(shuffleEnabled, forKey: shuffleKey)
        if shuffleEnabled { dealCards() } else { (cardOrder, visible) = ([], nil) }
        stopReadingScroll()
        // Reordering must not select a row or resign the text responder.
        review.reconcile(rows)
    }
    private func reviewRows() -> [Note] {
        var ordered = notes
        if shuffleEnabled {
            if cardOrder.count < 2 { dealCards() }
            // Fill only flashcard slots. Filter reviewed cards afterwards so other rows never jump.
            let members = Set(cardOrder)
            let slots = ordered.indices.filter { ordered[$0].pinnedAt == nil && ordered[$0].hasBlanks && members.contains(ordered[$0].id) }
            let cards = Dictionary(uniqueKeysWithValues: slots.map { (ordered[$0].id, ordered[$0]) })
            for (index, card) in zip(slots, cardOrder.compactMap({ cards[$0] })) { ordered[index] = card }
        }
        return ordered.filter { !$0.completed && !seen.contains($0.id) }
    }
    private func ordered(_ term: String?) -> [Note] {
        if term == "" { return [] }
        let list = term.map { word in notes.filter { $0.searchSource(word) != nil } }
        var active = list?.filter { !$0.completed } ?? reviewRows()
        if active.contains(where: { $0.pinnedAt != nil }) { active.sort { ($0.pinnedAt ?? 0) > ($1.pinnedAt ?? 0) } }
        if let list { active += list.reversed().filter(\.completed); results = active } else { visible = active }
        return active
    }
    func choose(_ id: UUID?) { choose(Cursor(id: id, anchor: id)) }
    private func choose(_ cursor: Cursor, revealing: Reveal? = nil) {
        if focused || writing || activeEditor != nil { blur() }
        stopReadingScroll()
        stepAnchor = nil
        review = cursor
        if revealing != nil || revealed != nil { revealed = revealing }
        if counter != nil || moved || digits != nil { counter = nil }
    }
    func select(_ n: Note, flags: NSEvent.ModifierFlags, flip: Bool = true, all: Bool = false) {
        guard !writing else { return }
        let list = finding ? matches : rows
        var next = (finding ? search : review).picking(n.id, in: list, flags: flags)
        if all { next.ids = Set(list.map(\.id)) }
        if finding { (search, navigatingMatches, matchCounter) = (next, true, nil) }
        else {
            let flipOne = flip && current?.id == n.id && review.ids.isEmpty && next.ids.isEmpty
            let total = flipOne ? n.answerCount : 0
            choose(next, revealing: total > 0 && shown(n) < total ? (n.id, total, preferences.bool(forKey: Highlights.wordHintsKey)) : nil)
        }
    }
    func selectAllRows() { if let n = finding ? match : current { select(n, flags: [], all: true) } }
    // Keep the top of the selection at its previous viewport position, even for wrapped text.
    var followBlank: (id: UUID, token: UUID, offset: CGFloat, backward: Bool)?
    var readingTimer: Timer?
    func stopReadingScroll() {
        readingTimer?.invalidate()
        (followBlank, readingTimer) = (nil, nil)
    }
    var rowFrames: [UUID: CGRect] = [:]
    var stepAnchor: (id: UUID, y: CGFloat)?
    func step(_ delta: Int, extending: Bool = false) {
        guard !writing else { return }
        let list = finding ? matches : rows
        guard !list.isEmpty else { return }
        let i = (finding ? search.index(list) : position(list)) + delta
        let next = list[finding && !extending ? (i + list.count) % list.count : min(max(i, 0), list.count-1)]
        let keep = finding && !extending && matchCounter != nil, previous = review.id
        let y = stepAnchor?.y ?? previous.flatMap { rowFrames[$0]?.minY }
        select(next, flags: extending ? .shift : [], flip: false)
        if !finding, !isPractice, previous != next.id, let y, let scroll = reviewScroll,
           y >= 0, y < scroll.contentSize.height - PageLayout.minimumLine {
            stepAnchor = (next.id, y)
        }
        if keep { matchCounter = next.id }
    }
    func stopMatchAdjustment() { (navigatingMatches, matchCounter) = (false, nil) }
    func find() {
        guard !writing else { return }
        guard available, !isTurning, preview == nil else { return }
        if finding { stopMatchAdjustment(); findField?.selectText(nil); return }
        (session, locatedResult) = (UUID(), nil)
    }
    func closeFind() {
        guard finding else { return }
        window?.makeFirstResponder(nil)
        (session, query) = (nil, "")
    }
    func locate(_ n: Note?) {
        guard finding, let n, notes.contains(where: { $0.id == n.id }) else { return }
        if n.completed || seen.contains(n.id) { previewSelection(n.allFiles); return }
        closeFind()
        choose(n.id)
        locatedResult = n.id
    }
    private func commit(_ items: [Note], _ edit: (inout Note) -> Void) -> [(Note, Note)]? {
        guard available, !items.isEmpty else { return nil }
        var updated = items
        for i in updated.indices { edit(&updated[i]) }
        let changes = zip(items, updated).filter { $0 != $1 }
        guard !changes.isEmpty else { return [] }
        do {
            if isPractice {
                let patch = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
                notes = notes.map { patch[$0.id] ?? $0 }
            } else { notes = try library.update(changes) }
            return changes
        } catch { issue = error.localizedDescription; return nil }
    }
    private func reconcile(_ fallback: Int = 0) {
        let previous = review.id
        review.reconcile(rows, fallback: fallback)
        if previous != nil && review.id != previous { (counter, revealed) = (counter != nil && !review.ids.isEmpty ? review.id : nil, nil) }
        guard let hit = search.id else { return }
        search.reconcile(matches)
        if search.id != hit { stopMatchAdjustment() }
    }
    private func apply(counting: Bool = false, number: Digits? = nil, _ change: (inout Note) -> Void) {
        guard !writing else { return }
        let items = finding ? search.targets(matches) : targets, index = Cursor(id: items.first?.id).index(rows)
        digits = nil
        guard let changes = commit(items, change) else { return }
        guard !changes.isEmpty else { digits = number; return }
        if number?.saved != true { history.append((number == nil ? changes.map { $0.0 } : items, seen, session)) }
        if history.count > 100 { history.removeFirst() }
        if let number { digits = (number.value, number.time, true) }
        if finding {
            seen.subtract(changes.compactMap { $0.0.completed && !$0.1.completed ? $0.0.id : nil })
            reconcile()
        } else if counting || changes.contains(where: { $0.1.completed }) {
            if counting { seen.formUnion(items.map(\.id)) }
            let adjusted = counter != nil && !counting
            review.id = nil
            review.reconcile(rows, fallback: index)
            if review.ids.isEmpty { choose(review.id); moved = adjusted } else if adjusted { counter = review.id }
        }
    }
    func undo() {
        guard !writing else { return }
        guard let last = history.last, !finding || (session == last.origin && navigatingMatches) else { return }
        let prior = Dictionary(uniqueKeysWithValues: last.notes.map { ($0.id, $0) })
        let now = notes.filter { prior[$0.id] != nil }
        guard now.count == prior.count, commit(now, { n in
            guard let old = prior[n.id] else { return }
            (n.count, n.target, n.highlighted, n.pinnedAt) = (old.count, old.target, old.highlighted, old.pinnedAt)
        }) != nil else { return }
        history.removeLast()
        let ids = Set(prior.keys), group = ids.count > 1 ? ids : [], first = last.notes.first?.id
        if finding {
            seen = seen.subtracting(ids).union(last.seen.intersection(ids))
            matchCounter = matchCounter.flatMap { ids.contains($0) ? $0 : nil } ?? first
            search = Cursor(id: matchCounter, anchor: matchCounter, ids: group)
            reconcile()
        } else {
            seen = last.seen.intersection(notes.map(\.id))
            if last.origin == nil { choose(first); review.ids = group }
            else if rows.contains(where: { $0.id == first }) { choose(first) }
            else if !rows.contains(where: { $0.id == review.id }) { choose(rows.first?.id) }
        }
    }
    func adjustCurrent(_ delta: Int) {
        guard !writing else { return }
        guard available, let n = finding ? match : current else { return }
        if finding && !search.ids.contains(n.id) { select(n, flags: []) }
        if finding { (navigatingMatches, matchCounter) = (true, n.id) } else { counter = n.id }
        apply { $0.remaining += delta }
    }
    func typeTarget(_ digit: Int?, at time: TimeInterval) {
        guard finding ? matchCounter != nil && matchCounter == match?.id : counter != nil && !writing else { return }
        let prior = digits.flatMap { digit == nil || (0..<1.5).contains(time - $0.time) ? $0 : nil }
        let prefix = prior?.value ?? 0, value = digit.map { prefix * 10 + $0 } ?? prefix / 10
        if (1...999999).contains(value) { apply(number: (value, time, prior?.saved == true)) { $0.remaining = value } }
        else if digit == nil { digits = nil }
    }
    var canPin: Bool { available && !focused && !writing && !isTurning && current != nil }
    func togglePin() {
        if canPin { apply { [pin = targets.contains { $0.pinnedAt == nil } ? Date.timeIntervalSinceReferenceDate : nil] in $0.pinnedAt = pin } }
    }
    func highlight() {
        guard available else { return }
        if let editor = activeEditor {
            let range = editor.selectedRange()
            guard !editor.hasMarkedText(), range.length > 0, Range(range, in: draft) != nil else { return }
            editor.toggleHighlight(range)
        } else { apply { [mark = targets.contains { $0.highlighted != true }] in $0.highlighted = mark ? true : nil } }
    }
    func completeReview() {
        if available, !finding, !isTurning, current != nil { apply(counting: true) { $0.remaining = 0 } }
    }
    func enter() {
        guard !failed, !busy else { return }
        if confirming { submit() }
        else if counter != nil || moved { counter = nil }
        else if writing || activeEditor != nil {
            if ready && input?.hasMarkedText() != true { ask() }
        }
        else if !moveBlank(backward: false) {
            stopReadingScroll()
            apply(counting: true) { $0.count += 1 }
        }
    }

    // Arrows only move the reveal boundary. Only Return can count a review.
    @discardableResult func moveBlank(backward: Bool) -> Bool {
        guard available, !writing, !finding, !isTurning, review.ids.count < 2, let n = current else { return false }
        let count = shown(n) + (backward ? -1 : 1)
        guard count >= 0, count <= n.answerCount else { return false }
        stopReadingScroll()
        stepAnchor = nil
        if review.id != n.id || !review.ids.isEmpty { review = Cursor(id: n.id, anchor: n.id) }
        followBlank = (n.id, UUID(), reviewScroll?.contentView.bounds.minY ?? 0, backward)
        revealed = count == 0 ? nil : (n.id, count, preferences.bool(forKey: Highlights.wordHintsKey))
        return true
    }

    var library: Library, inbox: InboxMonitor?, disconnected = false, folderRemoved = false
    var isPractice = false, isTurning = false
    @Published var cover: Cover = .plain
    @Published var issue: String?
    @Published var failed = false
    @Published var busy = false
    @Published var typeSize = CGFloat(min(48, max(12, preferences.object(forKey: "PageSize") as? Int ?? 20)))
    var available: Bool { !busy && !failed && !confirming }
    init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), practice: [Note]? = nil) {
        library = Library(root: root)
        if let practice { (isPractice, notes, review.id) = (true, practice, practice.first?.id); return }
        do { try connect(library) } catch { (failed, issue) = (true, error.localizedDescription) }
    }
    func connect(_ next: Library) throws {
        notes = try next.load()
        (inbox, returnOrigin, pendingOrigin) = (nil, nil, nil)
        (library, cover) = (next, Cover.read(next.root))
        (folderRemoved, disconnected, failed, history, seen) = (false, false, false, [], [])
        shuffleEnabled = preferences.bool(forKey: shuffleKey)
        cardOrder.removeAll()
        choose(rows.first?.id)
        watchInbox()
    }
    func watchInbox() { if let inbox { inbox.recheck() } else if !folderRemoved { inbox = InboxMonitor(self) } }
    func checkLocation() -> Bool {
        guard !folderRemoved else { return false }
        if library.available {
            if disconnected { (disconnected, failed, inbox) = (false, false, nil); watchInbox() }
            return true
        }
        var statInfo = stat()
        if window != nil, !busy, lstat(library.root.path, &statInfo) != 0, errno == ENOENT || errno == ENOTDIR {
            (folderRemoved, failed, preview, inbox) = (true, true, nil, nil)
            DispatchQueue.main.async { [weak self] in if self?.folderRemoved == true { self?.window?.close() } }
        } else if !failed && !disconnected {
            (disconnected, failed, preview) = (true, true, nil)
            issue = tr("笔记本不可用。恢复到原位置后会自动重连。", "Notebook unavailable. Restore it to reconnect.")
        }
        return false
    }
    func refresh() {
        guard !busy, checkLocation(), !failed else { return }
        do { try applyChanges(library.load()) } catch { if checkLocation() { issue = error.localizedDescription } }
    }
    func applyChanges(_ list: [Note]) {
        guard list != notes else { return }
        let index = position(rows), incoming = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        if let id = revealed?.id, notes.first(where: { $0.id == id })?.text != incoming[id]?.text { revealed = nil }
        if let original = editing, let next = incoming[original.id], next.text != original.text,
           draft == original.text, input?.hasMarkedText() != true {
            (editing, entry) = (next, Entry(text: next.text, marks: next.marks))
        }
        let changed = Set(notes.filter { n in
            incoming[n.id].map { ($0.target,$0.count,$0.highlighted) != (n.target,n.count,n.highlighted) } ?? true
        }.map(\.id))
        let invalid = changed.union(notes.filter { incoming[$0.id]?.pinnedAt != $0.pinnedAt }.map(\.id))
        history.removeAll { $0.notes.contains { invalid.contains($0.id) } }
        (digits, seen, notes) = (nil, seen.subtracting(changed), list)
        reconcile(index)
    }
    func finishSession() {
        guard !writing else { return }
        guard !isTurning, !busy, !confirming else { return }
        func next() {
            (returnOrigin, pendingOrigin) = (nil, nil)
            (isTurning, seen, history, round) = (false, [], [], round + 1)
            if shuffleEnabled { dealCards() }
            choose(rows.first?.id)
            if ready { focus() }
        }
        if let window, window.isVisible { isTurning = true; PageTurn.play(window, completion: next) } else { next() }
    }
    struct Entry {
        var text = "" { didSet { marks = Highlights.remap(marks, from: oldValue, to: text) } }
        var marks: [NSRange]?, height: CGFloat = 24
    }
    // The native text view already displays keystrokes. Only publish layout
    // and placeholder changes, or a replacement initiated outside the editor.
    var entry = Entry() {
        didSet {
            if entry.height != oldValue.height || entry.text.isEmpty != oldValue.text.isEmpty ||
                input?.string != entry.text || entry.marks != oldValue.marks { objectWillChange.send() }
        }
    }
    private(set) var editing: Note?
    private var suspended: [(Entry, [Attachment])] = []
    var hasUnsaved: Bool { ready || !suspended.isEmpty }
    func editMarkdown(_ note: Note) {
        guard available, !writing, !isTurning, !finding, !isPractice, note.markdown, !ready else { return }
        choose(note.id)
        (editing, entry) = (note, Entry(text: note.text, marks: note.marks))
        focus()
    }
    func endEdit(save: Bool) {
        guard let note = editing, let file = note.textFile else {
            if !save && writing {
                if ready { suspended.append((entry, attachments)) }
                (entry, attachments) = (Entry(), [])
            }
            blur()
            return
        }
        do { if save { try library.edit(note, at: library.contentURL(file), body: draft) } }
        catch { issue = error.localizedDescription; return }
        (editing, entry, writing) = (nil, Entry(), false)
        blur()
        refresh()
    }
    @Published var attachments = [Attachment]()
    @Published var staged: (value: Deck, file: Attachment?, paste: String?)?
    @Published var confirming = false
    @Published var focused = false
    @Published var writing = false
    var draft: String { get { entry.text } set { entry.text = newValue } }
    var activeEditor: DraftText? { window?.firstResponder as? DraftText }
    var ready: Bool { editing != nil || staged != nil || !attachments.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var inboxTarget: Int { min(999999, max(1, preferences.object(forKey: "goal") as? Int ?? 3)) }
    func focus() {
        guard available, !isTurning, !finding else { return }
        beginAddition()
        if !writing && !ready, let saved = suspended.popLast() {
            (entry, attachments) = saved
        }
        stopReadingScroll()
        (writing, focused, counter) = (true, true, nil)
        DispatchQueue.main.async { self.attachEditor() }
    }
    func attachEditor() {
        // A pending focus request may outlive this editor.
        guard focused, writing, !confirming, !finding, let input, input.window === window,
              input.loadedNote == editing?.id, activeEditor !== input else { return }
        window?.makeFirstResponder(input)
    }
    func blur() {
        window?.makeFirstResponder(nil)
        focused = false
        if editing == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { (entry, writing) = (Entry(), false) }
    }
    func ask(_ cards: Deck? = nil, source: Attachment? = nil, paste: String? = nil) {
        if editing != nil { endEdit(save: true); return }
        guard (ready || cards != nil), !busy, !failed else { return }
        if cards == nil && attachments.isEmpty { submit(); return }
        blur()
        (staged, counter, confirming) = (cards.map { ($0, source, paste) }, nil, true)
    }
    func cancel() { confirming = false; if staged == nil { focus() } else { staged = nil } }
    func asOriginal() {
        guard let original = staged else { return }
        cancel()
        if let file = original.file { attachments = [file]; ask() } else if let text = original.paste { draft = text; focus() }
    }
    private func perform<T>(async: Bool = true, _ work: @escaping () throws -> T, then: @escaping (T) -> Void) {
        guard async else { do { then(try work()) } catch { issue = error.localizedDescription }; return }
        busy = true
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { Result(catching: work) }.value
            busy = false
            do { then(try result.get()) } catch { issue = error.localizedDescription }
        }
    }
    func submit() {
        guard ready, !busy, !failed, confirming || (staged == nil && attachments.isEmpty) else { return }
        let origin = pendingOrigin ?? reviewPosition()
        if staged == nil { confirming = false; blur() }
        perform(async: staged != nil || !attachments.isEmpty) { [library, entry, attachments, target = inboxTarget, staged] in
            if let staged { return try library.importCards(staged.value.cards, target: target, source: staged.file) }
            return try library.addNotes(entry.text, target: target, attachments: attachments, marks: entry.marks)
        } then: { [self] added in
            (confirming, staged, entry, attachments) = (false, nil, Entry(), [])
            pendingOrigin = nil
            showAdded(added, from: origin)
        }
    }
    func add(_ items: [Attachment]) {
        guard available, editing == nil, !items.isEmpty else { return }
        beginAddition()
        if !ready, items.count == 1, case .file(let url) = items[0], Library.canCopy(url),
           ["apkg","txt","tsv","csv"].contains(url.pathExtension.lowercased()) {
            return perform { try Deck.read(url) } then: { [self] cards in
                if cards == nil { attachments = items }
                ask(cards, source: items[0])
            }
        }
        let valid = items.filter { if case .file(let url) = $0 { return Library.canCopy(url.resolvingSymlinksInPath()) }; return true }
        attachments += valid
        if valid.count < items.count { issue = tr("请拖入图片或文档，不支持文件夹。", "Drop images or documents here. Folders are not supported.") }
        else if issue == nil { ask() }
    }
    #if TESTING
    var testFileSelection: [URL]?
    #endif
    func pasteFiles(_ pb: NSPasteboard) -> Bool {
        guard editing == nil, let items = pb.attachments else { return false }
        add(items)
        return true
    }
    func paste(_ pb: NSPasteboard) {
        guard available, !pasteFiles(pb), let text = pb.string(forType: .string), !text.isEmpty else { return }
        beginAddition()
        if !ready, let cards = Deck.natural(text) { ask(cards, paste: text) } else { draft += text; focus() }
    }
    func capture(_ pb: NSPasteboard) throws {
        guard !failed, !busy else { throw Issue(tr("请稍后重试。", "Please try again shortly.")) }
        let items = pb.serviceFiles
        let text = items.isEmpty ? pb.serviceText : ""
        if items.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Issue(tr("请先选择文字或文件。", "Select text or files first.")) }
        let added = try library.addNotes(text, target: inboxTarget, attachments: items.map(Attachment.file))
        if writing { notes += added } else { showAdded(added, from: reviewPosition()) }
    }
}
