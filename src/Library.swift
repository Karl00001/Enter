import Foundation

#if TESTING
    let preferences = UserDefaults(suiteName: "Tests." + UUID().uuidString)!
#else
    let preferences = UserDefaults.standard
#endif
var english: Bool { preferences.string(forKey: "InterfaceLanguage") == "en" }
func tr(_ zh: String, _ en: String) -> String { english ? en : zh }
let appName = "Enter"

struct Note: Codable, Identifiable, Equatable {
    let id: UUID
    // The index holds metadata only. The TXT file is the source of the note.
    enum CodingKeys: String, CodingKey {
        case id, textFile, files, target, count, highlighted, pinnedAt, marks
    }
    @NoteText var text = ""
    var textFile: String?
    var files: [String]
    var target: Int
    var count: Int
    var highlighted: Bool?
    var pinnedAt: TimeInterval?
    var marks: [NSRange]?
    // Persist lifetime totals so existing notebooks and review history stay compatible.
    var remaining: Int {
        get { max(0, target - count) }
        set {
            guard (0...999999).contains(newValue), count <= Int.max - newValue else { return }
            target = count + newValue
        }
    }
    var completed: Bool { count >= target }
    var allFiles: [String] { [textFile].compactMap { $0 } + files }
}
struct Issue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
enum Attachment {
    case file(URL)
    case data(Data, String)
    static func image(_ bytes: Data) -> Self { .data(bytes, tr("粘贴的图片.png", "Pasted Image.png")) }
    var name: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .data(_, let name): return name
        }
    }
}
struct Library {
    // A background copy and a second window must never replace each other's index.
    private static let lock = NSRecursiveLock()
    // Guarded by the same lock as index updates. Content reads still reread text files.
    private final class Snapshot {
        var stamps = [Stamp]()
        var items = [Note]()
        var disk = Data()
        var decoded = [Note]()
        var encoded = [Data]()
        var texts = [UUID: (Stamp, String)]()
    }
    struct Stamp: Equatable {
        let device: dev_t, inode: ino_t, size: off_t, flags: UInt32
        let modified: Int, nanos: Int, changed: Int, changeNanos: Int
        init?(_ url: URL) {
            var s = stat()
            guard lstat(url.path, &s) == 0, (s.st_mode & S_IFMT) != S_IFLNK else { return nil }
            flags = s.st_flags
            device = s.st_dev
            inode = s.st_ino
            size = s.st_size
            modified = s.st_mtimespec.tv_sec
            nanos = s.st_mtimespec.tv_nsec
            changed = s.st_ctimespec.tv_sec
            changeNanos = s.st_ctimespec.tv_nsec
        }
    }
    private let snapshot = Snapshot()
    private func stamps() -> [Stamp] {
        [root, index].compactMap(Stamp.init)
    }
    var available: Bool { Stamp(root) != nil && Stamp(index) != nil }
    static let didWrite = Notification.Name("NotebookIndexDidChange")
    let root: URL
    private let fm = FileManager.default
    init(root: URL) { self.root = root.standardizedFileURL }
    var folderName: String { root.lastPathComponent }
    var index: URL { root.appendingPathComponent(".复习记录.json") }
    func file(_ name: String) -> URL { root.appendingPathComponent(name) }
    func prepare() throws {
        guard Self.Stamp(root) != nil,
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              !fm.fileExists(atPath: index.path) || Self.Stamp(index) != nil else {
            throw Issue(tr("笔记本不可用。", "Notebook unavailable."))
        }
    }
    static func canCopy(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey]) else { return false }
        if info.isRegularFile == true { return true }
        return info.isPackage == true
            && ["pages", "key", "numbers", "rtfd"].contains(url.pathExtension.lowercased())
    }
    private func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".." && name != index.lastPathComponent
    }
    private func commit(_ items: [Note]) throws {
        // Preserve the original JSON array and atomic writes. Reuse unchanged records.
        let encoder = JSONEncoder()
        var data = Data(capacity: snapshot.disk.count)
        var records = [Data]()
        records.reserveCapacity(items.count)
        data.append(0x5b)
        for i in items.indices {
            if i > 0 { data.append(0x2c) }
            let reuse = snapshot.encoded.indices.contains(i) && snapshot.decoded[i] == items[i]
            let record = try reuse ? snapshot.encoded[i] : encoder.encode(items[i])
            records.append(record)
            data.append(record)
        }
        data.append(0x5d)
        try data.write(to: index, options: .atomic)
        snapshot.disk = data
        snapshot.decoded = items
        snapshot.encoded = records
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didWrite, object: self.root.path) }
    }
    static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let utf16 = data.starts(with: [0xff,0xfe]) || data.starts(with: [0xfe,0xff])
        guard var text = String(data: data, encoding: utf16 ? .utf16 : .utf8), !text.utf8.contains(0) else { return nil }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        return text
    }
    // Keep the copied file, identity and review counts. No rewrite of the user's TXT.
    private func inlineText(_ note: Note) -> Note {
        guard note.textFile == nil, note.text.isEmpty, note.files.count == 1, let name = note.files.first,
              file(name).pathExtension.lowercased() == "txt", let stamp = Stamp(file(name)), stamp.size <= 32 * 1024 * 1024,
              let text = readNote(note, name), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return note }
        var result = note
        (result.textFile, result.text, result.files) = (name, text, [])
        return result
    }
    // Earlier versions saved a Finder selection as one row. Expand once, in the
    // original order, retaining its first identity and the progress of the group.
    private func expand(_ note: Note) -> [Note] {
        guard note.textFile == nil, note.text.isEmpty, !note.files.isEmpty,
              note.files.allSatisfy({ ($0 as NSString).pathExtension.lowercased() == "txt" }) else { return [note] }
        if note.files.count == 1 { return [inlineText(note)] }
        return note.files.enumerated().map { index, name in
            inlineText(Note(id: index == 0 ? note.id : UUID(), files: [name], target: note.target,
                            count: note.count, highlighted: note.highlighted, pinnedAt: note.pinnedAt))
        }
    }
    private func readNote(_ note: Note, _ name: String) -> String? {
        let url = file(name)
        let stamp = Stamp(url)
        if let (saved, text) = snapshot.texts[note.id], saved == stamp { return text }
        guard stamp != nil else { return nil }
        let text = Self.readText(url)
        if let stamp, let text { snapshot.texts[note.id] = (stamp, text) }
        return text
    }
    // A failed enumeration is an error, never an empty folder. Keep a note
    // until the last of its text and attachment files disappears.
    private func reconcile(_ items: [Note], readText: Bool) throws -> [Note] {
        let present = Set(try fm.contentsOfDirectory(atPath: root.path))
        let retained = items.compactMap { n -> Note? in
            var result = n
            result.files = n.files.filter { present.contains($0) }
            if let name = n.textFile {
                if !present.contains(name) {
                    result.textFile = nil
                    result.text = ""
                    result.marks = nil
                } else if readText,
                    let text = readNote(n, name), text != n.text,
                    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    result.marks = Highlights.remap(n.marks, from: n.text, to: text)
                    result.text = text
                }
            }
            return result.allFiles.isEmpty && !n.allFiles.isEmpty ? nil : result
        }
        let current = retained.flatMap(expand)
        if current != items { try commit(current) }
        if snapshot.texts.count > current.count {
            let ids = Set(current.map(\.id))
            snapshot.texts = snapshot.texts.filter { ids.contains($0.key) }
        }
        return current
    }
    private func readIndex() throws -> [Note] {
        let data = try Data(contentsOf: index)
        if !data.isEmpty && data == snapshot.disk { return snapshot.decoded }
        var items = try JSONDecoder().decode([Note].self, from: data)
        guard Set(items.map(\.id)).count == items.count,
            items.allSatisfy({ $0.target >= 0 && $0.count >= 0 && $0.allFiles.allSatisfy(valid) })
        else {
            throw Issue(tr("无法读取复习记录，文件已保留。", "The review history could not be read. Your files are intact."))
        }
        for i in items.indices {
            if let name = items[i].textFile { items[i].text = readNote(items[i], name) ?? "" }
        }
        snapshot.disk = data
        snapshot.decoded = items
        snapshot.encoded.removeAll()
        return items
    }
    func load(readText: Bool = true) throws -> [Note] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let before = stamps()
        if !readText, before.count == 2, before == snapshot.stamps { return snapshot.items }
        try prepare()
        let items = try readIndex()
        let result = try reconcile(items, readText: readText)
        if before.count == 2 && before == stamps() {
            snapshot.items = result
            snapshot.stamps = before
        } else { snapshot.stamps = [] }
        return result
    }
    func untracked(in items: [Note]) throws -> [InboxFile] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let folderURL = root
        guard try folderURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Issue(tr("资料目录不能是替身。", "Use real folders for the notebook."))
        }
        let known = Set(items.lazy.flatMap(\.allFiles))
        let files = try fm.contentsOfDirectory(
            at: folderURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return files.compactMap { known.contains($0.lastPathComponent) ? nil : InboxFile($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func register(_ candidates: [InboxFile], target: Int) throws -> [Note] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        try prepare()
        let items = try readIndex()
        var known = Set(items.lazy.flatMap(\.allFiles))
        var additions = [Note]()
        for candidate in candidates {
            let name = candidate.name
            guard valid(name), known.insert(name).inserted else { continue }
            guard InboxFile(file(name)) == candidate else { continue }
            additions.append(inlineText(Note(id: UUID(), files: [name], target: target, count: 0)))
        }
        if !additions.isEmpty { try commit(items + additions) }
        return additions
    }
    private func insert(_ bodies: [String], target: Int, attachments: [Attachment],
                        marks: [NSRange]? = nil) throws -> [Note] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let items = try load()
        let reserved = Set(items.flatMap(\.allFiles).map { $0.lowercased() })
        var created = [URL]()
        var next = [String:Int]()
        func fresh(_ name: String) throws -> URL {
            guard valid(name) else { throw Issue(tr("文件名无效", "Invalid filename.")) }
            let base = (name.hasPrefix(".") ? tr("资料", "File") + name : name) as NSString
            let ext = base.pathExtension
            var i = next[name] ?? 1
            while true {
                let candidate = i == 1 ? base as String :
                    base.deletingPathExtension + " (\(i))" + (ext.isEmpty ? "" : "." + ext)
                i += 1
                let url = file(candidate)
                if !reserved.contains(candidate.lowercased()), !fm.fileExists(atPath: url.path) {
                    next[name] = i
                    return url
                }
            }
        }
        func store(_ item: Attachment) throws -> String {
            let name = item.name
            let dest = try fresh(name)
            switch item {
            case .file(let source):
                let url = source.standardizedFileURL.resolvingSymlinksInPath()
                guard Self.canCopy(url) else {
                    throw Issue(tr("无法读取「\(name)」，请添加图片或文档。", "Cannot read “\(name)”. Choose an image or document."))
                }
                try fm.copyItem(at: url, to: dest)
            case .data(let data, _):
                try data.write(to: dest, options: .withoutOverwriting)
            }
            created.append(dest)
            return dest.lastPathComponent
        }
        do {
            let added = try bodies.flatMap { body -> [Note] in
                let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard target > 0, !text.isEmpty || !attachments.isEmpty else {
                    throw Issue(tr("请写下内容或添加附件。", "Write a note or add a file."))
                }
                var note = Note(id: UUID(), text: body, files: [], target: target, count: 0, marks: marks)
                if let line = text.split(separator: "\n", maxSplits: 1).first {
                    let title = String(line.unicodeScalars.prefix(48))
                        .components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: "-")
                    note.textFile = try store(.data(Data(body.utf8), title + ".txt"))
                }
                note.files = try attachments.map(store)
                return expand(note)
            }
            try commit(items + added)
            return added
        } catch {
            for url in created { try? fm.removeItem(at: url) }
            throw error
        }
    }
    func addNotes(_ body: String, target: Int, attachments: [Attachment], marks: [NSRange]? = nil) throws -> [Note] {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return try insert([text], target: target, attachments: attachments,
                          marks: Highlights.trim(marks, to: (body as NSString).range(of: text)))
    }
    func make(_ body: String, target: Int, attachments: [Attachment], marks: [NSRange]? = nil) throws -> Note {
        try addNotes(body, target: target, attachments: attachments, marks: marks)[0]
    }
    func importCards(_ batch: [String], target: Int, source: Attachment? = nil) throws -> [Note] {
        guard !batch.isEmpty else { throw Issue(tr("没有可导入的闪卡。", "No flashcards to import.")) }
        // Keep one source copy per deck, separate from the individual review files.
        var stored: URL?
        if case .file(let original) = source {
            let dir = root.appendingPathComponent("导入源文件", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard Self.Stamp(dir) != nil else { throw Issue(tr("无法复制源文件。", "Cannot copy the source file.")) }
            let sourceURL = original.resolvingSymlinksInPath()
            var dest = dir.appendingPathComponent(original.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                dest = dir.appendingPathComponent(UUID().uuidString + "." + original.pathExtension)
            }
            try fm.copyItem(at: sourceURL, to: dest)
            stored = dest
        }
        do { return try insert(batch, target: target, attachments: []) }
        catch {
            if let stored { try? fm.removeItem(at: stored) }
            throw error
        }
    }
    func update(_ changes: [(Note, Note)]) throws -> [Note] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var items = try readIndex()
        let positions = Dictionary(uniqueKeysWithValues: items.indices.map { (items[$0].id, $0) })
        for (old, new) in changes {
            guard let i = positions[old.id], items[i] == old, old.id == new.id,
                  new.target >= 0, new.count >= 0 else {
                throw Issue(tr("记录已更改，请重新打开笔记本。", "Records changed. Reopen the notebook."))
            }
            items[i] = new
        }
        try commit(items)
        return items
    }
}
