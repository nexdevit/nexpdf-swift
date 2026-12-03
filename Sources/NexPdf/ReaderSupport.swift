import Foundation

// Plumbing for the reader UI (NexPdfUI), kept here, free of UIKit, so it is unit-tested on every
// platform (the document state with the native library, the rest without). SPI:
// `@_spi(UI) import NexPdf`; not part of the public API.

// MARK: - Document queue

/// One serial queue for one document (the engine allows a single thread per handle) with two
/// lanes: `interactive` jobs (edits, form reloads, search, undo) run first, in order;
/// `background` jobs (page renders) run newest first and are dropped at dequeue when their
/// `isLive` check fails (a page scrolled away, a document replaced, a view gone). A tap therefore
/// waits for at most the one render already running, never for every queued render.
@_spi(UI) public final class NexPdfWorkQueue: @unchecked Sendable {
    public enum Lane { case interactive, background }

    private struct Job {
        let run: () -> Void
        let isLive: () -> Bool
    }

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var interactive: [Job] = []
    private var background: [Job] = []
    private let key = DispatchSpecificKey<UInt8>()

    public init(label: String, qos: DispatchQoS = .userInitiated) {
        queue = DispatchQueue(label: label, qos: qos)
        queue.setSpecific(key: key, value: 1)
    }

    /// True on the queue's own thread.
    public var isCurrent: Bool { DispatchQueue.getSpecific(key: key) != nil }

    /// Jobs waiting (not counting the one running).
    public var pending: (interactive: Int, background: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (interactive.count, background.count)
    }

    /// Queues `work`. `isLive` runs on the queue just before `work`; false drops the job.
    public func enqueue(_ lane: Lane, isLive: @escaping () -> Bool = { true }, _ work: @escaping () -> Void) {
        lock.lock()
        switch lane {
        case .interactive: interactive.append(Job(run: work, isLive: isLive))
        case .background: background.append(Job(run: work, isLive: isLive))
        }
        lock.unlock()
        // One drain per job: each takes the most urgent job waiting, whichever it is.
        queue.async { self.drainOne() }
    }

    private func drainOne() {
        lock.lock()
        let job: Job?
        if !interactive.isEmpty {
            job = interactive.removeFirst()
        } else {
            job = background.popLast()
        }
        lock.unlock()
        guard let job, job.isLive() else { return }
        job.run()
    }

    /// Runs `work` on the queue and returns its result.
    public func perform<T>(_ lane: Lane = .interactive, _ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            enqueue(lane) {
                do { cont.resume(returning: try work()) } catch { cont.resume(throwing: error) }
            }
        }
    }

    /// Non-throwing `perform`.
    public func run<T>(_ lane: Lane = .interactive, _ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            enqueue(lane) { cont.resume(returning: work()) }
        }
    }

    /// Blocks the caller until `work` has run (ahead of queued renders). Only for synchronous
    /// public API kept for compatibility; never call it from the queue itself.
    public func performSync<T>(_ work: @escaping () throws -> T) throws -> T {
        if isCurrent { return try work() }
        let done = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        enqueue(.interactive) {
            result = Result { try work() }
            done.signal()
        }
        done.wait()
        return try result.get()
    }
}

/// A cancellable request (a page render): cancelled from any thread, checked at dequeue.
@_spi(UI) public final class NexPdfTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    public init() {}
    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }
    public func cancel() {
        lock.lock()
        _cancelled = true
        lock.unlock()
    }
}

// MARK: - Undo history

/// Undo / redo snapshots bounded by bytes, not by count. The newest snapshots stay in memory up to
/// `memoryBudget`; older ones spill to files in `directory` (written with complete file
/// protection on iOS) up to `diskBudget`; beyond that, and beyond `maxUndo` / `maxRedo`
/// entries, the oldest are dropped. The defaults match the Android reader (25 steps, 192 MB on
/// disk), plus the newest 32 MB kept in memory. Thread-safe. `close()` deletes `directory`.
@_spi(UI) public final class NexPdfEditHistory: @unchecked Sendable {
    public struct Limits: Equatable {
        public var memoryBudget: Int
        public var diskBudget: Int
        public var maxUndo: Int
        public var maxRedo: Int
        public init(memoryBudget: Int = 32 << 20, diskBudget: Int = 192 << 20, maxUndo: Int = 25, maxRedo: Int = 25) {
            self.memoryBudget = memoryBudget
            self.diskBudget = diskBudget
            self.maxUndo = maxUndo
            self.maxRedo = maxRedo
        }
    }

    private final class Entry {
        var data: Data?
        var file: URL?
        let size: Int
        init(_ data: Data) {
            self.data = data
            size = data.count
        }
    }

    public let directory: URL
    public let limits: Limits
    private let lock = NSLock()
    private var undo: [Entry] = []
    private var redo: [Entry] = []
    private var fileCounter = 0

    public init(directory: URL, limits: Limits = Limits()) {
        self.directory = directory
        self.limits = limits
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    public var canUndo: Bool { withLock { !undo.isEmpty } }
    public var canRedo: Bool { withLock { !redo.isEmpty } }
    public var undoCount: Int { withLock { undo.count } }
    public var redoCount: Int { withLock { redo.count } }
    /// Bytes held in memory / in files.
    public var memoryBytes: Int { withLock { (undo + redo).filter { $0.data != nil }.reduce(0) { $0 + $1.size } } }
    public var diskBytes: Int { withLock { (undo + redo).filter { $0.file != nil }.reduce(0) { $0 + $1.size } } }

    /// Records the state before an edit. A new edit (`clearRedo`) forgets what could be redone.
    public func pushUndo(_ snapshot: Data, clearRedo: Bool = true) {
        withLock {
            if clearRedo { drop(&redo, all: true) }
            undo.append(Entry(snapshot))
            enforce()
        }
    }

    public func pushRedo(_ snapshot: Data) {
        withLock {
            redo.append(Entry(snapshot))
            enforce()
        }
    }

    /// The newest undo snapshot, removed from the history (nil when empty or unreadable).
    public func popUndo() -> Data? { withLock { take(&undo) } }
    public func popRedo() -> Data? { withLock { take(&redo) } }

    /// Forgets the newest undo snapshot (an edit that changed nothing).
    public func dropLastUndo() {
        withLock {
            guard let e = undo.popLast() else { return }
            discard(e)
        }
    }

    public func removeAll() {
        withLock {
            drop(&undo, all: true)
            drop(&redo, all: true)
        }
    }

    /// Removes every snapshot and the directory.
    public func close() {
        removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: internals (lock held)

    private func withLock<T>(_ f: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f()
    }

    private func take(_ stack: inout [Entry]) -> Data? {
        guard let e = stack.popLast() else { return nil }
        defer { discard(e) }
        if let d = e.data { return d }
        if let f = e.file { return try? Data(contentsOf: f) }
        return nil
    }

    private func discard(_ e: Entry) {
        if let f = e.file { try? FileManager.default.removeItem(at: f) }
        e.file = nil
        e.data = nil
    }

    private func drop(_ stack: inout [Entry], all: Bool) {
        stack.forEach(discard)
        stack.removeAll()
    }

    private func enforce() {
        while undo.count > limits.maxUndo { discard(undo.removeFirst()) }
        while redo.count > limits.maxRedo { discard(redo.removeFirst()) }
        // Memory: spill the entries furthest from the current state first (bottom of each stack).
        var mem = (undo + redo).filter { $0.data != nil }.reduce(0) { $0 + $1.size }
        if mem > limits.memoryBudget {
            for e in spillOrder() where mem > limits.memoryBudget && e.data != nil {
                // Room on disk first, by forgetting the oldest spilled snapshots (older than `e`).
                if e.size <= limits.diskBudget {
                    while diskBytesLocked + e.size > limits.diskBudget, let old = spillOrder().first(where: { $0.file != nil }) {
                        remove(old)
                    }
                }
                // Too big for the disk budget, or the write failed: forget it.
                if !spill(e) { remove(e) }
                mem -= e.size
            }
        }
        // Disk: drop the oldest spilled entries.
        var disk = diskBytesLocked
        while disk > limits.diskBudget, let e = spillOrder().first(where: { $0.file != nil }) {
            disk -= e.size
            remove(e)
        }
    }

    private var diskBytesLocked: Int { (undo + redo).filter { $0.file != nil }.reduce(0) { $0 + $1.size } }

    /// Oldest undo first, then furthest redo, interleaved from the bottoms of both stacks.
    private func spillOrder() -> [Entry] {
        var out: [Entry] = []
        var i = 0, j = 0
        while i < undo.count || j < redo.count {
            if i < undo.count { out.append(undo[i]); i += 1 }
            if j < redo.count { out.append(redo[j]); j += 1 }
        }
        return out
    }

    private func remove(_ e: Entry) {
        if let i = undo.firstIndex(where: { $0 === e }) { undo.remove(at: i) }
        if let i = redo.firstIndex(where: { $0 === e }) { redo.remove(at: i) }
        discard(e)
    }

    private func spill(_ e: Entry) -> Bool {
        guard let d = e.data else { return true }
        if diskBytesLocked + e.size > limits.diskBudget { return false }
        do {
            try NexPdfSafeFile.makeDirectory(directory)
            fileCounter += 1
            let url = directory.appendingPathComponent("snapshot-\(fileCounter).pdf")
            try d.write(to: url, options: NexPdfSafeFile.protectedWrite)
            e.file = url
            e.data = nil
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Document state

/// An error of the reader itself (not of the engine).
@_spi(UI) public enum NexPdfReaderError: Error { case noDocument }

/// What the reader's document queue owns: the open document, the password it was opened with and
/// the undo history. Only touched from jobs of that queue, one at a time.
@_spi(UI) public final class NexPdfDocState: @unchecked Sendable {
    public var doc: NexPdfDocument?
    /// The password the document was opened with, kept in memory (never written anywhere) for
    /// the document's whole life: `saveBytes()` keeps the encryption, so undo snapshots, private
    /// copies, OCR results and signed copies are reopened with it.
    public var password: String?
    /// Bumped whenever `doc` is replaced (open, undo, redo, a failed edit rolled back, OCR,
    /// signing); renders and results for an older one are dropped.
    public private(set) var generation = 0
    public let history: NexPdfEditHistory

    public init(history: NexPdfEditHistory) { self.history = history }

    public func install(_ d: NexPdfDocument?) {
        doc = d
        generation += 1
    }

    /// Opens saved bytes of this document (a snapshot, a copy) with the session password.
    public func reopen(_ data: Data) throws -> NexPdfDocument { try NexPdfDocument.reopen(data: data, password: password) }

    public var undoState: (canUndo: Bool, canRedo: Bool) { (history.canUndo, history.canRedo) }

    public enum EditOutcome {
        case applied(generation: Int, pages: Int)
        /// `restored`: the generation of the document put back from the snapshot.
        case failed(Error, restored: Int?)
    }

    /// Runs `op` as one undoable step: the snapshot is taken first, and if `op` throws (a
    /// multi-step edit failing midway, after changing some pages or fields) the document is put
    /// back as it was, so nothing changes without an undo step.
    public func apply(_ op: (NexPdfDocument) throws -> Void) -> EditOutcome {
        guard let d = doc else { return .failed(NexPdfReaderError.noDocument, restored: nil) }
        let before: Data
        do { before = try d.saveBytes() } catch { return .failed(error, restored: nil) }
        do {
            try op(d)
        } catch {
            if let back = try? reopen(before) {
                install(back)
                return .failed(error, restored: generation)
            }
            // Cannot happen short of running out of memory: keep the snapshot so the change can
            // still be undone.
            history.pushUndo(before)
            return .failed(error, restored: nil)
        }
        history.pushUndo(before)
        return .applied(generation: generation, pages: d.pages)
    }

    public enum StepOutcome { case nothing, failed(Error), done(generation: Int) }

    /// Undo (`back`) or redo: the current state goes to the other stack. On failure the snapshot
    /// is put back where it was.
    public func step(back: Bool) -> StepOutcome {
        guard let d = doc, let snapshot = back ? history.popUndo() : history.popRedo() else { return .nothing }
        let putBack = { back ? self.history.pushUndo(snapshot, clearRedo: false) : self.history.pushRedo(snapshot) }
        let now: Data, restored: NexPdfDocument
        do {
            now = try d.saveBytes()
            restored = try reopen(snapshot)
        } catch {
            putBack()
            return .failed(error)
        }
        if back { history.pushRedo(now) } else { history.pushUndo(now, clearRedo: false) }
        install(restored)
        return .done(generation: generation)
    }
}

// MARK: - Temporary files

/// File names that come from a document (attachment names, titles) turned into safe file names,
/// and per-use directories for files handed to the share sheet.
@_spi(UI) public enum NexPdfSafeFile {
    /// `.atomic`, plus complete file protection on iOS (unreadable while the device is locked).
    public static var protectedWrite: Data.WritingOptions {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        return [.atomic, .completeFileProtection]
        #else
        return [.atomic]
        #endif
    }

    /// `.atomic`, plus protection until the first unlock after a restart on iOS: for files
    /// written as the app goes to the background, when the device may lock meanwhile.
    public static var backgroundWrite: Data.WritingOptions {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    /// The last path component of `raw` with no separators, control characters, leading dots or
    /// spaces, at most `maxBytes` UTF-8 bytes (the extension kept when it fits); `fallback` when
    /// nothing usable is left.
    public static func sanitizedName(_ raw: String, fallback: String = "file", maxBytes: Int = 120) -> String {
        // Whatever follows the last separator of any platform.
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last.map(String.init) ?? ""
        var s = String(String.UnicodeScalarView(last.unicodeScalars.filter { c in
            !(c.properties.generalCategory == .control || c.properties.generalCategory == .format
              || c == "\u{2028}" || c == "\u{2029}" || ["<", ">", "\"", "|", "?", "*"].contains(c))
        }))
        while let f = s.first, f == "." || f == " " || f == "-" { s.removeFirst() }
        while let l = s.last, l == "." || l == " " { s.removeLast() }
        if s.utf8.count > maxBytes {
            let ext = (s as NSString).pathExtension
            let keepExt = !ext.isEmpty && ext.utf8.count <= 16
            var stem = keepExt ? (s as NSString).deletingPathExtension : s
            let budget = maxBytes - (keepExt ? ext.utf8.count + 1 : 0)
            while stem.utf8.count > budget { stem.removeLast() }
            while let l = stem.last, l == "." || l == " " { stem.removeLast() }
            s = keepExt && !stem.isEmpty ? stem + "." + ext : stem
        }
        if s.isEmpty || s == "." || s == ".." { return fallback }
        return s
    }

    /// Creates `dir` (and parents), protected on iOS.
    public static func makeDirectory(_ dir: URL) throws {
        var attrs: [FileAttributeKey: Any] = [:]
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        attrs[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: attrs)
    }

    /// A new, empty directory `root/<UUID>`.
    public static func makeUniqueDirectory(in root: URL) throws -> URL {
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try makeDirectory(dir)
        return dir
    }

    public enum Failure: Error { case outsideDirectory }

    /// `dir/<sanitised name>`, refused if it resolves anywhere but directly inside `dir`.
    public static func path(for name: String, in dir: URL, fallback: String = "file") throws -> URL {
        let base = dir.standardizedFileURL.resolvingSymlinksInPath()
        let url = base.appendingPathComponent(sanitizedName(name, fallback: fallback), isDirectory: false)
            .standardizedFileURL.resolvingSymlinksInPath()
        guard url.deletingLastPathComponent().path == base.path, url.lastPathComponent != ".", url.lastPathComponent != ".." else {
            throw Failure.outsideDirectory
        }
        return url
    }

    /// Writes `data` as `name` (sanitised) inside `dir`, protected on iOS.
    @discardableResult
    public static func write(_ data: Data, named name: String, in dir: URL, fallback: String = "file") throws -> URL {
        let url = try path(for: name, in: dir, fallback: fallback)
        try data.write(to: url, options: protectedWrite)
        return url
    }

    /// Deletes the subdirectories of `root` not in `keep` (left by an earlier run).
    public static func sweep(_ root: URL, keeping keep: Set<String>) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for u in items where !keep.contains(u.lastPathComponent) { try? fm.removeItem(at: u) }
    }

    /// Deletes the items of `root` last modified before `cutoff`.
    public static func sweep(_ root: URL, olderThan cutoff: Date) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for u in items {
            let modified = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: u) }
        }
    }
}
