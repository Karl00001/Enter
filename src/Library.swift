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
    // The index holds metadata only. The text file is the source of the note.
    enum CodingKeys: String, CodingKey { case id, textFile, files, target, count, highlighted, pinnedAt, marks }
    @NoteText var text = ""
    var textFile: String? = nil, files: [String], target: Int, count: Int
    var highlighted: Bool? = nil, pinnedAt: TimeInterval? = nil, marks: [NSRange]? = nil
    // Persist lifetime totals so existing notebooks and review history stay compatible.
    var remaining: Int {
        get { max(0, target - count) }
        set {
            guard (0...999999).contains(newValue), count <= Int.max - newValue else { return }
            target = count + newValue
        }
    }
    var markdown: Bool { ["md","markdown"].contains(((textFile ?? "") as NSString).pathExtension.lowercased()) }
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
        switch self { case .file(let url): return url.lastPathComponent; case .data(_, let name): return name }
    }
}
struct Library {
    // A background copy and a second window must never replace each other's index.
    private static let lock = NSRecursiveLock()
    // Guarded by the same lock as index updates. Content reads still reread text files.
    private final class Snapshot {
        var stamps = [Stamp](), items = [Note]()
        var disk = Data(), decoded = [Note](), encoded = [Data]()
        var texts = [UUID: (Stamp, String)]()
    }
    struct Stamp: Equatable {
        let device: dev_t, inode: ino_t, size: off_t, flags: UInt32
        let modified: Int, nanos: Int, changed: Int, changeNanos: Int
        init?(_ url: URL) {
            var s = stat()
            guard lstat(url.path, &s) == 0, (s.st_mode & S_IFMT) != S_IFLNK else { return nil }
            (device, inode, size, flags) = (s.st_dev, s.st_ino, s.st_size, s.st_flags)
            (modified, nanos) = (s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec)
            (changed, changeNanos) = (s.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec)
        }
    }
    private let snapshot = Snapshot()
    private func stamps() -> [Stamp] { [root, index].compactMap(Stamp.init) }
    var available: Bool { Stamp(root) != nil && Stamp(index) != nil }
    static let didWrite = Notification.Name("NotebookIndexDidChange")
    let root: URL
    private let fm = FileManager.default
    let directory: URL
    var linkedFolder: Bool { directory.path != root.path }
    init(root: URL) {
        self.root = root.standardizedFileURL
        directory = Self.destination(root.appendingPathComponent(".enter-folder"), folder: true) ?? self.root
    }
    private static func destination(_ url: URL, folder: Bool = false) -> URL? {
        guard let stamp = Stamp(url), stamp.size <= 4096, let path = try? String(contentsOf: url, encoding: .utf8),
              path.hasPrefix("/"), folder || formats.contains((path as NSString).pathExtension.lowercased()) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: folder).standardizedFileURL
    }
    var folderName: String { root.lastPathComponent }
    var index: URL { root.appendingPathComponent(".复习记录.json") }
    func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
    static let formats = ["md", "markdown", "txt"]
    static let links = [".enter-source.md", ".enter-source.txt"]
    func contentURL(_ name: String) -> URL {
        linkedFolder || !Self.links.contains(name) ? file(name) : Self.destination(file(name)) ?? file(name)
    }
    var linkedURL: URL? { linkedFolder ? nil : Self.links.compactMap { Self.destination(file($0)) }.first }
    func edit(_ note: Note, at url: URL, body: String) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        try prepare()
        guard note.markdown, let name = note.textFile, valid(name), contentURL(name) == url,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Issue(tr("请保留笔记内容。", "Keep some text in the note."))
        }
        guard body != note.text else { return }
        var failure: Error?, coordination: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordination) { destination in
            do {
                guard let stamp = Stamp(destination), stamp.size <= 32 * 1024 * 1024,
                      let data = try? Data(contentsOf: destination),
                      Self.decodeText(data)?.utf8.elementsEqual(note.text.utf8) == true else {
                    throw Issue(tr("原文已更改，请先复制你的修改，再重新打开。", "The file changed. Copy your edits before reopening it."))
                }
                let header = data.prefix(3)
                var bytes = Data(body.utf8)
                if header.starts(with: [0xff,0xfe]) || header.starts(with: [0xfe,0xff]) {
                    let encoding: String.Encoding = header.first == 0xff ? .utf16LittleEndian : .utf16BigEndian
                    bytes = Data(header.prefix(2)) + body.data(using: encoding)!
                } else if header.starts(with: [0xef,0xbb,0xbf]) { bytes = Data(header) + bytes }
                guard Stamp(destination) == stamp, contentURL(name) == url else {
                    throw Issue(tr("保存时原文已更改，请先复制修改。", "The file changed while saving. Copy your edits first."))
                }
                try bytes.write(to: destination, options: .atomic)
            } catch { failure = error }
        }
        if let error = failure ?? coordination { throw error }
    }
    func prepare() throws {
        guard Self.Stamp(root) != nil,
              !linkedFolder || (Stamp(directory) != nil && directory.resolvingSymlinksInPath().path == directory.path),
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              !fm.fileExists(atPath: index.path) || Self.Stamp(index) != nil else {
            throw Issue(tr("笔记本不可用。", "Notebook unavailable."))
        }
    }
    static func canCopy(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey]) else { return false }
        return info.isRegularFile == true || (info.isPackage == true && ["pages","key","numbers","rtfd"].contains(url.pathExtension.lowercased()))
    }
    private func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".." && name != index.lastPathComponent
    }
    private func commit(_ items: [Note]) throws {
        // Preserve the original JSON array and atomic writes. Reuse unchanged records.
        let encoder = JSONEncoder()
        let records = try items.enumerated().map { i, item in
            if snapshot.encoded.indices.contains(i), snapshot.decoded[i] == item { return snapshot.encoded[i] }
            return try encoder.encode(item)
        }
        var data = Data(capacity: snapshot.disk.count)
        data.append(0x5b)
        for (i,record) in records.enumerated() {
            if i > 0 { data.append(0x2c) }
            data.append(record)
        }
        data.append(0x5d)
        try data.write(to: index, options: .atomic)
        (snapshot.disk, snapshot.decoded, snapshot.encoded) = (data, items, records)
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didWrite, object: self.root.path) }
    }
    static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return decodeText(data)
    }
    private static func decodeText(_ data: Data) -> String? {
        let utf16 = data.starts(with: [0xff,0xfe]) || data.starts(with: [0xfe,0xff])
        guard var text = String(data: data, encoding: utf16 ? .utf16 : .utf8), !text.utf8.contains(0) else { return nil }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        return text
    }
    // Keep the copied file, identity and review counts. No rewrite of the user's TXT.
    private func inlineText(_ note: Note) -> Note {
        guard note.textFile == nil, note.text.isEmpty, note.files.count == 1, let name = note.files.first,
              Self.formats.contains(file(name).pathExtension.lowercased()), let stamp = Stamp(file(name)), stamp.size <= 32 * 1024 * 1024,
              let text = readNote(note, name), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return note }
        var result = note
        (result.textFile, result.text, result.files) = (name, text, [])
        return result
    }
    // Earlier versions saved a Finder selection as one row. Expand once, in the
    // original order, retaining its first identity and the progress of the group.
    private func expand(_ note: Note) -> [Note] {
        guard note.textFile == nil, note.text.isEmpty, !note.files.isEmpty,
              note.files.allSatisfy({ Self.formats.contains(($0 as NSString).pathExtension.lowercased()) }) else { return [note] }
        if note.files.count == 1 { return [inlineText(note)] }
        return note.files.enumerated().map { index, name in
            inlineText(Note(id: index == 0 ? note.id : UUID(), files: [name], target: note.target,
                            count: note.count, highlighted: note.highlighted, pinnedAt: note.pinnedAt))
        }
    }
    private func readNote(_ note: Note, _ name: String) -> String? {
        let url = contentURL(name), external = linkedFolder || Self.links.contains(name)
        let stamp = Stamp(url)
        if external {
            guard let stamp, stamp.size <= 32 * 1024 * 1024,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                return tr("原文件暂不可用", "Source file unavailable")
            }
        }
        if let (saved, text) = snapshot.texts[note.id], saved == stamp { return text }
        guard stamp != nil else { return nil }
        let text = Self.readText(url)
        if external, text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            return tr("原文件为空或无法读取", "Source file empty or unreadable")
        }
        if let stamp, let text { snapshot.texts[note.id] = (stamp, text) }
        return text
    }
    // A failed enumeration is an error, never an empty folder. Keep a note
    // until the last of its text and attachment files disappears.
    private func reconcile(_ items: [Note], readText: Bool) throws -> [Note] {
        let present = Set(try fm.contentsOfDirectory(atPath: directory.path))
        // A disconnected drive must never be treated as an emptied notebook.
        if linkedFolder { try prepare() }
        let retained = items.compactMap { n -> Note? in
            var result = n
            result.files = n.files.filter(present.contains)
            if let name = n.textFile {
                if !present.contains(name) { (result.textFile, result.text, result.marks) = (nil, "", nil) }
                else if readText, let text = readNote(n, name), text != n.text,
                        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
        (snapshot.disk, snapshot.decoded, snapshot.encoded) = (data, items, [])
        return items
    }
    func load(readText: Bool = true) throws -> [Note] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let before = stamps()
        if !readText, before.count == 2, before == snapshot.stamps { return snapshot.items }
        try prepare()
        let result = try reconcile(readIndex(), readText: readText)
        snapshot.stamps = before.count == 2 && before == stamps() ? before : []
        snapshot.items = result
        return result
    }
    func untracked(in items: [Note]) throws -> [InboxFile] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try Self.candidates(directory, excluding: Set(items.lazy.flatMap(\.allFiles)))
    }
    static func candidates(_ folderURL: URL, excluding known: Set<String> = []) throws -> [InboxFile] {
        guard try folderURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Issue(tr("资料目录不能是替身。", "Use real folders for the notebook."))
        }
        let files = try FileManager.default.contentsOfDirectory(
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
        let additions = candidates.compactMap { candidate -> Note? in
            let name = candidate.name
            guard valid(name), known.insert(name).inserted, InboxFile(file(name)) == candidate else { return nil }
            return inlineText(Note(id: UUID(), files: [name], target: target, count: 0))
        }
        if !additions.isEmpty { try commit(items + additions) }
        return additions
    }
    private func insert(_ bodies: [String], target: Int, attachments: [Attachment],
                        marks: [NSRange]? = nil, source: Attachment? = nil) throws -> [Note] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let items = try load()
        let reserved = Set(items.flatMap(\.allFiles).map { $0.lowercased() })
        var created = [URL](), next = [String:Int]()
        func store(_ item: Attachment) throws -> String {
            let name = item.name
            guard valid(name) else { throw Issue(tr("文件名无效", "Invalid filename.")) }
            let base = (name.hasPrefix(".") ? tr("资料", "File") + name : name) as NSString
            let ext = base.pathExtension.isEmpty ? "" : "." + base.pathExtension
            var i = next[name] ?? 1, dest: URL
            repeat {
                dest = file(i == 1 ? base as String : base.deletingPathExtension + " (\(i))" + ext)
                i += 1
            } while reserved.contains(dest.lastPathComponent.lowercased()) || fm.fileExists(atPath: dest.path)
            next[name] = i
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
            if case .file(let original) = source {
                let dir = root.appendingPathComponent("导入源文件", isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                guard Self.Stamp(dir) != nil else { throw Issue(tr("无法复制源文件。", "Cannot copy the source file.")) }
                var dest = dir.appendingPathComponent(original.lastPathComponent)
                if fm.fileExists(atPath: dest.path) { dest = dir.appendingPathComponent(UUID().uuidString + "." + original.pathExtension) }
                try fm.copyItem(at: original.resolvingSymlinksInPath(), to: dest)
                created.append(dest)
            }
            let added = try bodies.flatMap { body -> [Note] in
                let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard target > 0, !text.isEmpty || !attachments.isEmpty else {
                    throw Issue(tr("请写下内容或添加附件。", "Write a note or add a file."))
                }
                var note = Note(id: UUID(), text: body, files: [], target: target, count: 0, marks: marks)
                if let line = text.split(separator: "\n", maxSplits: 1).first {
                    let title = String(line.unicodeScalars.prefix(48))
                        .components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: "-")
                    note.textFile = try store(.data(Data(body.utf8), title + ".md"))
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
    func importCards(_ batch: [String], target: Int, source: Attachment? = nil) throws -> [Note] {
        guard !batch.isEmpty else { throw Issue(tr("没有可导入的闪卡。", "No flashcards to import.")) }
        return try insert(batch, target: target, attachments: [], source: source)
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
