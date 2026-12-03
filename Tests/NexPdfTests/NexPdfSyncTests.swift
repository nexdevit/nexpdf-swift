import XCTest
@testable import NexPdf

/// Client logic of `NexPdfSync` with a stub engine (no server needed).
final class NexPdfSyncTests: XCTestCase {
    final class StubEngine: NexPdfSyncEngine {
        var clientId: String?
        var applied: [[String: Any]] = []
        var pending: [[String: Any]] = []
        var clock: UInt64 = 0
        /// Fails the next `syncApplyJson` calls.
        var failures = 0

        func syncSetClientId(clientId: String?) throws -> Int32 {
            self.clientId = clientId
            return 1
        }

        func syncExportLocalJson(sinceVersion: UInt64) throws -> String {
            let changes = pending.filter { (($0["version"] as? [String: Any])?["lamport"] as? UInt64 ?? 0) > sinceVersion }
            let set: [String: Any] = ["format": "nexpdf-sync/1", "client": clientId ?? "", "clock": clock, "changes": changes]
            return String(decoding: try JSONSerialization.data(withJSONObject: set), as: UTF8.self)
        }

        func syncApplyJson(changesJson: String?) throws -> String {
            if failures > 0 {
                failures -= 1
                throw NexPdfError(message: "apply failed")
            }
            let set = try JSONSerialization.jsonObject(with: Data((changesJson ?? "").utf8)) as! [String: Any]
            applied.append(set)
            let ids = (set["changes"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            return "{\"ok\":true,\"applied\":\(String(decoding: try JSONSerialization.data(withJSONObject: ids), as: UTF8.self)),\"conflicts\":[]}"
        }
    }

    func testSseParserSplitsEvents() {
        var got: [[String]] = []
        let p = SseParser { got.append([$0, $1]) }
        for b in Array("event: changes\r\ndata: {\"a\":1}\r\n\r\n: ping\n\ndata: l1\ndata: l2\n\n".utf8) { p.feed(b) }
        XCTAssertEqual(got, [["changes", "{\"a\":1}"], ["message", "l1\nl2"]])
    }

    func testRemoteChangesSkipOwnEchoesAndAdvanceSeq() throws {
        let engine = StubEngine()
        let sync = try NexPdfSync(engine: engine, options: .init(url: URL(string: "http://127.0.0.1:1")!, clientId: "me", flushInterval: 0))
        XCTAssertEqual(engine.clientId, "me")
        var reports = 0
        sync.onRemote = { _ in reports += 1 }
        let change = { (id: String, client: String) -> [String: Any] in
            ["id": id, "type": "annotation", "version": ["lamport": 3, "client": client], "deleted": false, "data": ["page": 0]]
        }
        let batch: [String: Any] = ["client": "bob", "seq": 7, "changes": [change("a", "bob"), change("b", "me")]]
        sync.handleEvent("changes", String(decoding: try JSONSerialization.data(withJSONObject: batch), as: UTF8.self))
        XCTAssertEqual(reports, 1)
        XCTAssertEqual((engine.applied[0]["changes"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["a"])
        XCTAssertEqual(sync.seq, 7)

        sync.handleEvent("presence", "{\"peers\":[{\"client\":\"me\"},{\"client\":\"bob\",\"name\":\"Bob\",\"page\":2,\"cursor\":{\"x\":1,\"y\":2}}]}")
        XCTAssertEqual(sync.peers.map(\.client), ["bob"])
        XCTAssertEqual(sync.peers.first?.cursor?.y, 2)
    }

    private func json(_ o: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self) }

    private func batch(_ seq: Int, _ id: String) -> [String: Any] {
        ["client": "bob", "seq": seq, "changes": [["id": id, "type": "annotation", "version": ["lamport": seq, "client": "bob"], "deleted": false, "data": ["page": 0]]]]
    }

    func testAFailedBatchIsNeverSkipped() throws {
        let engine = StubEngine()
        let sync = try NexPdfSync(engine: engine, options: .init(url: URL(string: "http://127.0.0.1:1")!, clientId: "me", flushInterval: 0, queue: .main))
        var errors = 0
        sync.onError = { _ in errors += 1 }
        sync.handleEvent("hello", "{}")
        sync.handleEvent("changes", try json(batch(5, "a")))
        XCTAssertEqual(sync.seq, 5)

        engine.failures = 1
        sync.handleEvent("changes", try json(batch(6, "b")))
        XCTAssertEqual(sync.seq, 5, "the failed batch does not advance seq")
        XCTAssertTrue(sync.resyncing)
        // A later batch on the same connection would move seq past the failed one: ignored.
        sync.handleEvent("changes", try json(batch(7, "c")))
        XCTAssertEqual(sync.seq, 5)
        XCTAssertEqual(engine.applied.count, 1)
        XCTAssertGreaterThan(sync.backoff(1), 1, "reconnects after a failed batch back off")

        // The new connection replays from seq 5: 6 and 7 are applied in order.
        sync.handleEvent("hello", "{}")
        XCTAssertFalse(sync.resyncing)
        sync.handleEvent("changes", try json(batch(6, "b")))
        sync.handleEvent("changes", try json(batch(7, "c")))
        XCTAssertEqual(sync.seq, 7)
        XCTAssertEqual(engine.applied.compactMap { ($0["changes"] as? [[String: Any]])?.first?["id"] as? String }, ["a", "b", "c"])
        XCTAssertEqual(sync.backoff(1), 1, "a batch applied resets the back-off")

        let reported = expectation(description: "error reported")
        DispatchQueue.main.async { reported.fulfill() }
        wait(for: [reported], timeout: 2)
        XCTAssertEqual(errors, 1)
    }

    func testWatchdogTimingAndLinkClock() {
        XCTAssertEqual(NexPdfSync.tick(idle: 45, ping: 15), 5)
        XCTAssertEqual(NexPdfSync.tick(idle: 0.3, ping: 0), 0.1, accuracy: 1e-9)
        XCTAssertEqual(NexPdfSync.tick(idle: 0.01, ping: 0), 0.05)
        let link = SyncLink()
        link.start()
        XCTAssertLessThan(link.silence, 1)
        link.drop(.idle)
        XCTAssertEqual(link.takeDropReason(), .idle)
        XCTAssertNil(link.takeDropReason())
        link.applyFailed()
        link.applyFailed()
        XCTAssertEqual(link.applyFailures, 2)
        link.applySucceeded()
        XCTAssertEqual(link.applyFailures, 0)
    }

    func testSseParserReportsCommentLinesAsActivity() {
        var lines = 0, events = 0
        let p = SseParser(onLine: { lines += 1 }) { _, _ in events += 1 }
        for b in Array(": ping\n\n: ping\n\n".utf8) { p.feed(b) }
        XCTAssertEqual(lines, 4)
        XCTAssertEqual(events, 0)
    }

    func testDefaultOptionsDetectSilenceWithinAMinute() {
        let o = NexPdfSync.Options(url: URL(string: "http://127.0.0.1:1")!)
        XCTAssertEqual(o.idleTimeout, 45)
        XCTAssertEqual(o.pingInterval, 15)
        XCTAssertEqual(o.pushTimeout, 30)
    }
}
