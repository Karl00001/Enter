import SwiftUI

enum Cover: String, CaseIterable {
    case plain, blue, sage, clay, violet, ochre
    var title: String {
        switch self {
        case .plain: return tr("原色", "Default")
        case .blue: return tr("蓝", "Blue")
        case .sage: return tr("绿", "Green")
        case .clay: return tr("红", "Red")
        case .violet: return tr("紫", "Purple")
        case .ochre: return tr("黄", "Yellow")
        }
    }
    var ink: NSColor {
        let rgb: (CGFloat,CGFloat,CGFloat)
        switch self {
        case .plain: return .labelColor
        case .blue: rgb = (0.32,0.52,0.73)
        case .sage: rgb = (0.36,0.59,0.49)
        case .clay: rgb = (0.76,0.43,0.39)
        case .violet: rgb = (0.58,0.49,0.73)
        case .ochre: rgb = (0.77,0.58,0.25)
        }
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }
    var swatch: NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            ink.setFill()
            NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 12, height: 12)).fill()
            return true
        }
    }
    static func read(_ root: URL) -> Cover {
        let file = root.appendingPathComponent(".enter-color")
        guard Library.Stamp(file) != nil, let name = try? String(contentsOf: file, encoding: .utf8)
        else { return .plain }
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
    func contains(_ url: URL) -> Bool {
        let folder = url.standardizedFileURL
        guard folder.deletingLastPathComponent().path == root.path,
              Library.Stamp(root) != nil, Library.Stamp(folder) != nil,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        let marker = folder.appendingPathComponent(".enter-book")
        guard Library(root: folder).available, let stamp = Library.Stamp(marker), stamp.size == 36,
              let id = try? String(contentsOf: marker, encoding: .utf8) else { return false }
        return UUID(uuidString: id) != nil
    }
    func all() throws -> [URL] {
        try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter(contains).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func create(_ proposed: String) throws -> URL {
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
        try Data("[]".utf8).write(to: Library(root: url).index, options: .withoutOverwriting)
        try Data(UUID().uuidString.utf8).write(to: url.appendingPathComponent(".enter-book"), options: .withoutOverwriting)
        return url
    }
    func current() throws -> URL {
        let list = try all()
        if let match = list.first(where: { $0.lastPathComponent == preferences.string(forKey: Self.last) }) { return match }
        if let first = list.first { return first }
        return try create(unusedName())
    }
    func unusedName() -> String {
        let base = tr("笔记本", "Notebook")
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
