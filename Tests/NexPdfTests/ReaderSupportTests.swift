import XCTest
@_spi(UI) @testable import NexPdf

/// The reader's plumbing (no native calls): safe file names, the byte-bounded undo history and
/// the document queue's lanes.
final class ReaderSupportTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nexpdf-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: file names

    func testSanitizedNameKeepsOnlyASafeLastComponent() {
        let s = NexPdfSafeFile.sanitizedName
        XCTAssertEqual(s("../Library/Preferences/x.plist", "file", 120), "x.plist")
        XCTAssertEqual(s("..\\..\\evil.exe", "file", 120), "evil.exe")
        XCTAssertEqual(s("C:boot.ini", "file", 120), "boot.ini")
        XCTAssertEqual(s("dir/sub/", "file", 120), "sub")
        XCTAssertEqual(s("..", "file", 120), "file")
        XCTAssertEqual(s("../..", "file", 120), "file")
        XCTAssertEqual(s("", "attachment", 120), "attachment")
        XCTAssertEqual(s("...hidden", "file", 120), "hidden")
        XCTAssertEqual(s(".profile", "file", 120), "profile")
        XCTAssertEqual(s("  report.pdf.  ", "file", 120), "report.pdf")
        XCTAssertEqual(s("in\u{0}voice\n.pdf", "file", 120), "invoice.pdf")
        XCTAssertEqual(s("a\u{202E}fdp.exe", "file", 120), "afdp.exe")
        XCTAssertEqual(s("relatório final.pdf", "file", 120), "relatório final.pdf")
    }

    func testSanitizedNameIsLengthLimitedAndKeepsTheExtension() {
        let long = String(repeating: "é", count: 300) + ".pdf"
        let out = NexPdfSafeFile.sanitizedName(long, fallback: "file", maxBytes: 120)
        XCTAssertLessThanOrEqual(out.utf8.count, 120)
        XCTAssertTrue(out.hasSuffix(".pdf"))
        XCTAssertTrue(out.hasPrefix("é"))
    }

    func testWriteStaysInsideItsDirectory() throws {
        let dir = try NexPdfSafeFile.makeUniqueDirectory(in: tmp)
        let url = try NexPdfSafeFile.write(Data("x".utf8), named: "../../escape.txt", in: dir)
        XCTAssertEqual(url.deletingLastPathComponent().resolvingSymlinksInPath().path, dir.resolvingSymlinksInPath().path)
        XCTAssertEqual(url.lastPathComponent, "escape.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("escape.txt").path))
        XCTAssertEqual(try Data(contentsOf: url), Data("x".utf8))
        let fallback = try NexPdfSafeFile.write(Data(), named: "/", in: dir, fallback: "document")
        XCTAssertEqual(fallback.lastPathComponent, "document")
    }

    func testSweepRemovesLeftoversOnly() throws {
        let keep = try NexPdfSafeFile.makeUniqueDirectory(in: tmp)
        let old = try NexPdfSafeFile.makeUniqueDirectory(in: tmp)
        NexPdfSafeFile.sweep(tmp, keeping: [keep.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    func testSweepByAgeKeepsRecentRecoveryCopies() throws {
        let fresh = tmp.appendingPathComponent("fresh.pdf"), stale = tmp.appendingPathComponent("stale.pdf")
        try Data("a".utf8).write(to: fresh)
        try Data("b".utf8).write(to: stale)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 24 * 3600)], ofItemAtPath: stale.path)
        NexPdfSafeFile.sweep(tmp, olderThan: Date().addingTimeInterval(-2 * 24 * 3600))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    // MARK: undo history

    private func blob(_ tag: UInt8, _ size: Int) -> Data { Data(repeating: tag, count: size) }

    func testHistorySpillsToDiskBeyondTheMemoryBudget() {
        let h = NexPdfEditHistory(directory: tmp.appendingPathComponent("h"), limits: .init(memoryBudget: 250, diskBudget: 10_000, maxUndo: 50, maxRedo: 25))
        for i in 0..<5 { h.pushUndo(blob(UInt8(i), 100)) }
        XCTAssertLessThanOrEqual(h.memoryBytes, 250)
        XCTAssertEqual(h.memoryBytes + h.diskBytes, 500)
        XCTAssertEqual(h.undoCount, 5)
        // Newest first, from memory or disk alike.
        for i in (0..<5).reversed() { XCTAssertEqual(h.popUndo(), blob(UInt8(i), 100)) }
        XCTAssertNil(h.popUndo())
        XCTAssertEqual(h.diskBytes, 0)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: h.directory.path)) ?? []
        XCTAssertTrue(files.isEmpty, "popped snapshots leave no files: \(files)")
    }

    func testHistoryDropsTheOldestBeyondTheDiskBudget() {
        let h = NexPdfEditHistory(directory: tmp.appendingPathComponent("h"), limits: .init(memoryBudget: 100, diskBudget: 200, maxUndo: 50, maxRedo: 25))
        for i in 0..<6 { h.pushUndo(blob(UInt8(i), 100)) }
        XCTAssertLessThanOrEqual(h.memoryBytes, 100)
        XCTAssertLessThanOrEqual(h.diskBytes, 200)
        XCTAssertEqual(h.undoCount, 3)
        XCTAssertEqual(h.popUndo(), blob(5, 100))
        XCTAssertEqual(h.popUndo(), blob(4, 100))
        XCTAssertEqual(h.popUndo(), blob(3, 100))
        XCTAssertFalse(h.canUndo)
    }

    func testHistoryCapsCountsAndANewEditClearsRedo() {
        let h = NexPdfEditHistory(directory: tmp.appendingPathComponent("h"), limits: .init(memoryBudget: 1 << 20, diskBudget: 1 << 20, maxUndo: 3, maxRedo: 2))
        for i in 0..<5 { h.pushUndo(blob(UInt8(i), 10)) }
        XCTAssertEqual(h.undoCount, 3)
        for i in 0..<4 { h.pushRedo(blob(UInt8(10 + i), 10)) }
        XCTAssertEqual(h.redoCount, 2)
        XCTAssertEqual(h.popRedo(), blob(13, 10))
        // Undo moving the current state over keeps redo; a new edit clears it.
        h.pushUndo(blob(20, 10), clearRedo: false)
        XCTAssertTrue(h.canRedo)
        h.pushUndo(blob(21, 10))
        XCTAssertFalse(h.canRedo)
        h.dropLastUndo()
        XCTAssertEqual(h.popUndo(), blob(20, 10))
    }

    func testHistoryCloseDeletesItsDirectory() {
        let h = NexPdfEditHistory(directory: tmp.appendingPathComponent("h"), limits: .init(memoryBudget: 0, diskBudget: 1000))
        h.pushUndo(blob(1, 10))
        XCTAssertEqual(h.diskBytes, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: h.directory.path))
        h.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.directory.path))
        XCTAssertFalse(h.canUndo)
    }

    // MARK: document queue

    func testInteractiveJobsGoAheadOfQueuedRendersAndStaleRendersAreDropped() {
        let q = NexPdfWorkQueue(label: "test")
        let lock = NSLock()
        var order: [String] = []
        func log(_ s: String) { lock.lock(); order.append(s); lock.unlock() }
        let gate = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0)
        // Holds the queue (a render already running) while the rest is queued.
        q.enqueue(.background) { started.signal(); gate.wait(); log("running render") }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        let stale = NexPdfTicket()
        for i in 0..<5 { q.enqueue(.background, isLive: { !stale.isCancelled }) { log("stale \(i)") } }
        q.enqueue(.background) { log("render A") }
        q.enqueue(.background) { log("render B") }
        q.enqueue(.interactive) { log("tap 1") }
        q.enqueue(.interactive) { log("tap 2") }
        stale.cancel()
        let done = expectation(description: "drained")
        gate.signal()
        q.enqueue(.background) { done.fulfill() }
        wait(for: [done], timeout: 5)
        // Interactive first (in order), then the newest render first; stale ones never ran.
        XCTAssertEqual(order, ["running render", "tap 1", "tap 2", "render B", "render A"])
    }

    func testPerformReturnsAndRethrows() async throws {
        let q = NexPdfWorkQueue(label: "test")
        let v = try await q.perform { 21 * 2 }
        XCTAssertEqual(v, 42)
        struct Boom: Error {}
        do {
            _ = try await q.perform { () throws -> Int in throw Boom() }
            XCTFail("expected a throw")
        } catch is Boom {}
        XCTAssertEqual(try q.performSync { "sync" }, "sync")
        let onQueue = await q.run { q.isCurrent }
        XCTAssertTrue(onQueue)
        XCTAssertFalse(q.isCurrent)
    }
}
