import CoreServices
import Foundation

/// Which journals there are in one folder, and when each was last written.
///
/// Agents leave tens of thousands of files behind, so walking all of them every few
/// seconds was most of what LidAwake did. Now macOS says when files come and go. What is
/// known is only asked for its size and date: an open journal that grows is no news to
/// macOS before it is closed.
final class JournalIndex {
    struct Identity: Equatable { let device: dev_t, file: ino_t }

    struct Journal {
        let url: URL
        fileprivate(set) var size: UInt64
        fileprivate(set) var modified: Date
        fileprivate(set) var identity: Identity
    }

    /// Changes that macOS has reported and nobody has looked at yet.
    private final class Inbox {
        private let lock = NSLock()
        private var files = Set<String>(), folders = Set<String>(), all = false

        func add(file: String) { lock.withLock { _ = files.insert(file) } }
        func add(folder: String) { lock.withLock { _ = folders.insert(folder) } }
        func addAll() { lock.withLock { all = true } }
        func take() -> (files: Set<String>, folders: Set<String>, all: Bool) {
            lock.withLock {
                defer { (files, folders, all) = ([], [], false) }
                return (files, folders, all)
            }
        }
    }

    private let root: URL
    private let watches: Bool
    private let inbox = Inbox()
    private let queue = DispatchQueue(label: "local.lidawake.journals", qos: .utility)
    private var stream: FSEventStreamRef?
    private var journals: [String: Journal] = [:]
    private var rootIdentity: Identity?
    /// Without any links on the way, as macOS reports it. All paths here begin with it.
    private var realRoot = ""
    private var unreadable = false
    private var walkedAt = Date.distantPast
    private var oldCheckedAt = Date.distantPast

    /// Nothing depends on this. It only bounds how long a mistake could last.
    static let walkInterval: TimeInterval = 600
    /// For journals nobody has written to for a day.
    static let oldInterval: TimeInterval = 15

    /// - watches: false walks the folder each time.
    init(root: URL, watches: Bool) {
        self.root = root
        self.watches = watches
    }

    deinit { stopWatching() }

    /// Journals written to in the last `history` seconds. nil if the folder is no folder.
    /// An absent folder is an empty one.
    func recent(_ history: TimeInterval, now: Date) -> (journals: [Journal], isReadable: Bool)? {
        var info = stat()
        guard stat(root.path, &info) == 0 else {
            let isAbsent = errno == ENOENT
            stopWatching()
            (journals, rootIdentity, unreadable) = ([:], nil, !isAbsent)
            return isAbsent ? ([], true) : nil
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return nil }
        let identity = Identity(device: info.st_dev, file: info.st_ino)
        if identity != rootIdentity {
            stopWatching()
            rootIdentity = identity
            walkedAt = .distantPast
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard realpath(root.path, &buffer) != nil else { rootIdentity = nil; return nil }
            realRoot = String(cString: buffer)
            // Before the walk, so that nothing falls between the two.
            if watches { startWatching() }
        }

        if let stream {
            FSEventStreamFlushSync(stream)
            // The reports reach the queue a fraction of a millisecond later. One that
            // should ever take longer is there the next time.
            usleep(10_000)
            queue.sync {}
        }
        let changes = inbox.take(), age = now.timeIntervalSince(walkedAt)
        if stream == nil || changes.all || unreadable || age < 0 || age >= Self.walkInterval {
            journals = [:]
            unreadable = !walk(realRoot)
            (walkedAt, oldCheckedAt) = (now, now)
        } else {
            for folder in changes.folders { lookAgain(in: folder) }
            for file in changes.files { lookAgain(at: file) }
            let checksOld = now.timeIntervalSince(oldCheckedAt) >= Self.oldInterval
            if checksOld { oldCheckedAt = now }
            for (path, journal) in journals where checksOld || now.timeIntervalSince(journal.modified) <= history { refresh(path, journal) }
        }
        return (journals.values.filter { now.timeIntervalSince($0.modified) <= history }, !unreadable)
    }

    // MARK: Looking

    private static func look(_ path: String) -> (size: UInt64, modified: Date, identity: Identity)? {
        var info = stat()
        // A link is not a journal.
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0, info.st_flags & UInt32(UF_HIDDEN) == 0 else { return nil }
        let time = info.st_mtimespec
        return (UInt64(info.st_size), Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000),
                Identity(device: info.st_dev, file: info.st_ino))
    }

    private func refresh(_ path: String, _ journal: Journal) {
        guard let now = Self.look(path) else { journals[path] = nil; return }
        guard now.size != journal.size || now.modified != journal.modified || now.identity != journal.identity else { return }
        journals[path] = Journal(url: journal.url, size: now.size, modified: now.modified, identity: now.identity)
    }

    private func lookAgain(at path: String) {
        guard let found = Self.look(path) else { journals[path] = nil; return }
        journals[path] = Journal(url: journals[path]?.url ?? URL(fileURLWithPath: path), size: found.size, modified: found.modified, identity: found.identity)
    }

    /// A folder came, went or got another name, with everything in it.
    private func lookAgain(in folder: String) {
        let prefix = folder + "/"
        journals = journals.filter { !$0.key.hasPrefix(prefix) }
        var info = stat()
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
        if !walk(folder) { unreadable = true }
    }

    private func walk(_ folder: String) -> Bool {
        var isReadable = true
        guard let entries = FileManager.default.enumerator(
            at: URL(fileURLWithPath: folder, isDirectory: true), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles],
            errorHandler: { _, _ in isReadable = false; return true }
        ) else { return false }
        for case let url as URL in entries where url.pathExtension == "jsonl" {
            let path = url.path
            guard let found = Self.look(path) else { continue }
            journals[path] = Journal(url: url, size: found.size, modified: found.modified, identity: found.identity)
        }
        return isReadable
    }

    // MARK: Watching

    private func startWatching() {
        let real = realRoot, inbox = inbox
        final class Context {
            let report: (String, FSEventStreamEventFlags) -> Void
            init(_ report: @escaping (String, FSEventStreamEventFlags) -> Void) { self.report = report }
        }
        let context = Context { path, flags in
            func has(_ flag: Int) -> Bool { flags & FSEventStreamEventFlags(flag) != 0 }
            if has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagRootChanged) || has(kFSEventStreamEventFlagEventIdsWrapped) { return inbox.addAll() }
            guard path.hasPrefix(real + "/") else { return }
            let inside = path.dropFirst(real.count + 1)
            // Like everything that lists files: what begins with a dot is hidden.
            guard !inside.hasPrefix("."), !inside.contains("/.") else { return }
            if has(kFSEventStreamEventFlagItemIsDir) {
                if has(kFSEventStreamEventFlagItemCreated) || has(kFSEventStreamEventFlagItemRemoved) || has(kFSEventStreamEventFlagItemRenamed) { inbox.add(folder: path) }
            } else if inside.hasSuffix(".jsonl") { inbox.add(file: path) }
        }
        var info = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(context).toOpaque(),
                                        retain: { $0.map { UnsafeRawPointer(Unmanaged<AnyObject>.fromOpaque($0).retain().toOpaque()) } },
                                        release: { $0.map { Unmanaged<AnyObject>.fromOpaque($0).release() } }, copyDescription: nil)
        let heard: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let context = Unmanaged<Context>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(paths, to: CFArray.self) as? [String] ?? []
            for index in 0..<min(count, paths.count) { context.report(paths[index], flags[index]) }
        }
        let created = withExtendedLifetime(context) {
            // Whoever wants to know asks for it in time, so macOS may collect for long.
            FSEventStreamCreate(kCFAllocatorDefault, heard, &info, [real] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 30,
                                FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        }
        guard let created else { return }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return
        }
        stream = created
    }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
