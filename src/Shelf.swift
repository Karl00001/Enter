import SwiftUI

enum Cover: String, CaseIterable {
    case plain, blue, sage, clay, violet, ochre
    static func read(_ root: URL) -> Cover {
        let file = root.appendingPathComponent(".enter-color")
        guard Library.Stamp(file) != nil, let name = try? String(contentsOf: file, encoding: .utf8) else { return .plain }
        return Cover(rawValue: name) ?? .plain
    }
}
extension Book {
    func setCover(_ color: Cover) {
        guard !isPractice, library.available else { return }
        do {
            try Data(color.rawValue.utf8).write(to: library.root.appendingPathComponent(".enter-color"), options: .atomic)
            cover = color
        } catch { issue = error.localizedDescription }
    }
}

struct Shelf {
    let root: URL
    private let fm = FileManager.default
    static let last = "Enter.CurrentNotebook"
    init(_ location: URL) throws {
        root = location.standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard Library.Stamp(root) != nil, try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw Issue(tr("Enter 目录不能是替身。", "Use a real Enter directory.")) }
    }
    // Only notebooks created by Enter are selectable or eligible for removal.
    func contains(_ url: URL) -> Bool { visibilityKey(url) != nil }
    private func visibilityKey(_ url: URL) -> String? {
        let folder = url.standardizedFileURL
        guard folder.deletingLastPathComponent().path == root.path,
              Library.Stamp(root) != nil, Library.Stamp(folder) != nil,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        let marker = folder.appendingPathComponent(".enter-book")
        guard Library(root: folder).available, let stamp = Library.Stamp(marker), stamp.size == 36,
              let id = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        return UUID(uuidString: id) == nil ? nil : "HiddenNotebook." + id
    }
    func all() throws -> [URL] {
        try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter(contains).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func link(_ selected: URL, target: Int) throws -> URL {
        let source = selected.standardizedFileURL.resolvingSymlinksInPath()
        let ext = source.pathExtension.lowercased()
        guard Library.formats.contains(ext), let stamp = Library.Stamp(source),
              stamp.size <= 32 * 1024 * 1024, Library.canCopy(source), Library.readText(source) != nil else {
            throw Issue(tr("请选择可读取的 Markdown 或 TXT 文件（最大 32 MB）。", "Choose a readable Markdown or TXT file up to 32 MB."))
        }
        if let existing = try all().first(where: { Library(root: $0).linkedURL?.path == source.path }) { return existing }
        let marker = ext == "txt" ? Library.links[1] : Library.links[0]
        let note = Note(id: UUID(), textFile: marker, files: [], target: target, count: 0)
        return try create(uniqueName(source.deletingPathExtension()), initial: [note], link: source)
    }
    func linkFolder(_ selected: URL, target: Int) throws -> URL {
        let folder = selected.standardizedFileURL.resolvingSymlinksInPath()
        if contains(folder) { return folder }
        guard folder.path != root.resolvingSymlinksInPath().path,
              try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw Issue(tr("请选择一个笔记文件夹。", "Choose a notebook folder."))
        }
        if let existing = try all().first(where: { Library(root: $0).directory.path == folder.path }) { return existing }
        let files = try Library.candidates(folder)
        let notes = files.map { Note(id: UUID(), files: [$0.name], target: target, count: 0) }
        return try create(uniqueName(folder), initial: notes, folder: folder)
    }
    private func uniqueName(_ source: URL) -> String {
        let base = source.lastPathComponent.replacingOccurrences(of: ":", with: "–")
        return unusedName(base.hasPrefix(".") ? tr("笔记本", "Notebook") : base)
    }
    func create(_ proposed: String, initial: [Note] = [], link: URL? = nil, folder: URL? = nil) throws -> URL {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), name.rangeOfCharacter(from:
            CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil, Library.Stamp(root) != nil else {
            throw Issue(tr("请换一个笔记本名称。", "Choose a different notebook name."))
        }
        let url = root.appendingPathComponent(name, isDirectory: true)
        guard !fm.fileExists(atPath: url.path) else {
            throw Issue(tr("已有同名文件或笔记本。", "That name is already in use."))
        }
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        let marker = folder == nil ? initial.first?.textFile : ".enter-folder"
        if let path = (folder ?? link)?.path, let marker, marker == ".enter-folder" || Library.links.contains(marker) {
            try Data(path.utf8).write(to: url.appendingPathComponent(marker), options: .withoutOverwriting)
        }
        try JSONEncoder().encode(initial).write(to: Library(root: url).index, options: .withoutOverwriting)
        try Data(UUID().uuidString.utf8).write(to: url.appendingPathComponent(".enter-book"), options: .withoutOverwriting)
        return url
    }
    func isHidden(_ url: URL) -> Bool { visibilityKey(url).map(preferences.bool(forKey:)) ?? false }
    func hide(_ url: URL, _ hide: Bool) {
        guard let key = visibilityKey(url) else { return }
        preferences.set(hide ? true : nil, forKey: key)
    }
    func current() throws -> URL {
        let books = try all(), visible = books.filter { !isHidden($0) }
        let list = visible.isEmpty ? books : visible
        let last = preferences.string(forKey: Self.last)
        return try list.first { $0.lastPathComponent == last } ?? list.first ?? create(unusedName())
    }
    func unusedName(_ base: String = tr("笔记本", "Notebook")) -> String {
        var name = base, i = 1
        while fm.fileExists(atPath: root.appendingPathComponent(name).path) { i += 1; name = base + " " + String(i) }
        return name
    }
    func trash(_ url: URL, identity: Library.Stamp,
               move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        guard contains(url), let now = Library.Stamp(url), now.device == identity.device, now.inode == identity.inode else {
            throw Issue(tr("笔记本已更改，未删除。", "The notebook changed and was not deleted."))
        }
        try move(url)
    }
}
