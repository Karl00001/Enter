import Darwin
import CoreServices
import Foundation

// Require two identical observations before registering an incoming file.
struct InboxFile: Equatable {
    let name: String
    private let stamp: Library.Stamp
    init?(_ url: URL) {
        let name = url.lastPathComponent
        let partial = ["part", "partial", "download", "crdownload", "tmp", "temp", "icloud", "swp"]
        guard !name.hasPrefix("."), !name.hasPrefix("~$"), !name.hasSuffix("~"), !partial.contains(url.pathExtension.lowercased()),
            let stamp = Library.Stamp(url), stamp.flags & UInt32(UF_HIDDEN) == 0,
            let values = try? url.resourceValues(forKeys: [.isHiddenKey, .isAliasFileKey, .isReadableKey]),
            values.isHidden != true, values.isAliasFile != true, values.isReadable == true,
            Library.canCopy(url) else { return nil }
        (self.name, self.stamp) = (name, stamp)
    }
}

// One stream follows paths across atomic saves, moves and reconnections.
// Ignore events in unrelated siblings and nested folders.
final class InboxMonitor {
    private weak var book: Book?
    private var stream: FSEventStreamRef?
    private var scheduled: DispatchWorkItem?
    private var waiting = [String: InboxFile]()
    private let folder: String, file: String?
    init(_ book: Book) {
        self.book = book
        folder = book.library.directory.resolvingSymlinksInPath().path
        file = book.library.linkedURL?.resolvingSymlinksInPath().path
        watch()
        recheck()
    }
    deinit {
        scheduled?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
    func recheck() { schedule(0.05) }
    private func watch() {
        let paths = [folder, file.map { ($0 as NSString).deletingLastPathComponent }].compactMap { $0 }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                          retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes
        guard let events = FSEventStreamCreate(nil, { _, info, count, data, flags, _ in
            guard let info else { return }
            let monitor = Unmanaged<InboxMonitor>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<NSArray>.fromOpaque(data).takeUnretainedValue()
            for i in 0..<count {
                let path = paths[i] as! String
                if flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 || path == monitor.file ||
                   path == monitor.folder || (path as NSString).deletingLastPathComponent == monitor.folder {
                    return monitor.schedule(0.08)
                }
            }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.06, UInt32(flags))
        else { return }
        FSEventStreamSetDispatchQueue(events, .main)
        if FSEventStreamStart(events) { stream = events }
        else { FSEventStreamInvalidate(events); FSEventStreamRelease(events) }
    }
    private func schedule(_ delay: Double) {
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func scan() {
        guard let book, book.checkLocation(), !book.failed, book.inbox === self else {
            if book?.disconnected == true { schedule(2) }
            return
        }
        if book.busy { schedule(0.5); return }
        if stream == nil { watch(); schedule(5) }
        do {
            book.applyChanges(try book.library.load(readText: file != nil || book.library.linkedFolder))
            let files = try book.library.untracked(in: book.notes)
            let stable = files.filter { waiting[$0.name] == $0 }
            waiting = Dictionary(files.lazy.map { ($0.name, $0) }, uniquingKeysWith: { _, latest in latest })
            for file in stable { waiting[file.name] = nil }
            if !waiting.isEmpty { schedule(0.6) }
            if !stable.isEmpty { book.applyChanges(book.notes + (try book.library.register(stable, target: book.inboxTarget))) }
        } catch {
            waiting.removeAll()
            if !book.checkLocation() || (book.library.linkedFolder && Library.Stamp(book.library.directory) == nil) {
                schedule(2)
            } else if book.issue == nil { book.issue = error.localizedDescription }
        }
    }
}
