import Darwin
import Foundation

// Watch the directory, not individual documents. A second observation keeps
// copying files out of the review list until their size and dates settle.
struct InboxFile: Equatable {
    let name: String
    private let stamp: Library.Stamp
    init?(_ url: URL) {
        let name = url.lastPathComponent
        guard !name.hasPrefix("."), !name.hasPrefix("~$"), !name.hasSuffix("~"),
            !["part", "partial", "download", "crdownload", "tmp", "temp", "icloud", "swp"].contains(
                url.pathExtension.lowercased())
        else { return nil }
        guard let stamp = Library.Stamp(url), stamp.flags & UInt32(UF_HIDDEN) == 0,
            let values = try? url.resourceValues(forKeys: [.isHiddenKey, .isAliasFileKey, .isReadableKey]),
            values.isHidden != true, values.isAliasFile != true, values.isReadable == true,
            Library.canCopy(url)
        else { return nil }
        self.name = name
        self.stamp = stamp
    }
}

final class InboxMonitor {
    private weak var book: Book?
    private var source: DispatchSourceFileSystemObject?
    private var scheduled: DispatchWorkItem?
    private var previous = [String: InboxFile]()
    init(_ book: Book) {
        self.book = book
        recheck()
    }
    deinit {
        scheduled?.cancel()
        source?.cancel()
    }
    func recheck() {
        guard let book, !book.failed else { return }
        if source == nil {
            let folder = book.library.root
            let fd = open(folder.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
            guard fd >= 0 else { schedule(after: 5); return }
            let monitor = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke, .attrib], queue: .main)
            monitor.setCancelHandler { close(fd) }
            monitor.setEventHandler { [weak self] in
                guard let self, let current = self.source else { return }
                if !current.data.intersection([.rename, .delete, .revoke]).isEmpty {
                    current.cancel()
                    self.source = nil
                    self.previous.removeAll()
                }
                self.schedule(after: 0.3)
            }
            source = monitor
            monitor.resume()
        }
        schedule(after: 0.05)
    }
    private func schedule(after delay: Double) {
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func scan() {
        guard let book else { return }
        guard book.checkLocation(), !book.failed else {
            if book.disconnected { schedule(after: 2) }
            return
        }
        guard book.inbox === self else { return }
        if book.busy {
            schedule(after: 0.5)
            return
        }
        do {
            if source == nil {
                try book.library.prepare()
                recheck()
                if source == nil { schedule(after: 5) }
            }
            let current = try book.library.load(readText: false)
            book.applyChanges(current)
            var waiting = [String:InboxFile]()
            do {
                let candidates = try book.library.untracked(in: book.notes)
                let stable = candidates.filter { file in
                    let key = file.name
                    if previous[key] == file { return true }
                    waiting[key] = file
                    return false
                }
                if !stable.isEmpty {
                    let added = try book.library.register(stable, target: book.inboxTarget)
                    if !added.isEmpty { book.applyChanges(book.notes + added) }
                }
            }
            previous = waiting
            if !previous.isEmpty { schedule(after: 0.6) }
        } catch {
            previous.removeAll()
            if !book.checkLocation() { schedule(after: 2) }
            else if book.issue == nil { book.issue = error.localizedDescription }
        }
    }
}
