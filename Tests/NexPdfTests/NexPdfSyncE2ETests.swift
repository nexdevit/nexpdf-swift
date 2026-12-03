import XCTest
@testable import NexPdf

/// `NexPdfSync` with the real engine against a running NexPDF WebViewer server: WebSocket and
/// SSE clients, annotation and page changes, presence. Run by `scripts/sync-e2e.sh swift`, which
/// builds the host core, starts the server and sets `NEXPDF_SYNC_E2E_URL` (skipped otherwise).
final class NexPdfSyncE2ETests: XCTestCase {
    let queue = DispatchQueue(label: "nexpdf.sync.e2e")

    struct Client {
        let doc: NexPdfDocument
        let sync: NexPdfSync
    }

    func client(_ base: URL, _ id: String, transport: NexPdfSyncTransport = .auto) async throws -> Client {
        let probe = try queue.sync { try NexPdfSync(engine: StubDoc(), options: .init(url: base, clientId: id + "-dl", flushInterval: 0, queue: queue)) }
        let pdf = try await probe.downloadDocument()
        let seq = queue.sync { probe.seq }
        return try queue.sync {
            let doc = try NexPdfDocument.open(data: pdf)
            let sync = try NexPdfSync(
                engine: doc,
                options: .init(url: base, clientId: id, name: id.capitalized, color: "#2563EB", since: seq, flushInterval: 0, reconnectDelay: 0.2, queue: queue, transport: transport))
            sync.onError = { print("sync \(id): \($0)") }
            sync.connect()
            return Client(doc: doc, sync: sync)
        }
    }

    /// Polls `cond` on the sync queue.
    func until(_ what: String, timeout: TimeInterval = 20, _ cond: @escaping () throws -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if try queue.sync(execute: cond) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)")
        throw NexPdfError(message: "timeout: \(what)")
    }

    func annotations(_ doc: NexPdfDocument, _ page: Int) throws -> [[String: Any]] {
        let json = try doc.annotationsJson(pageIndex: page)
        return (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]) ?? []
    }

    func rotation(_ doc: NexPdfDocument, _ page: Int) throws -> Int {
        let v = try JSONSerialization.jsonObject(with: Data(try doc.pageViewJson(pageIndex: page).utf8)) as? [String: Any]
        return (v?["rotation"] as? NSNumber)?.intValue ?? -1
    }

    func testTwoClientsAndAnSseClientSyncThroughTheServer() async throws {
        guard let url = ProcessInfo.processInfo.environment["NEXPDF_SYNC_E2E_URL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("set NEXPDF_SYNC_E2E_URL (scripts/sync-e2e.sh swift)")
        }
        if let path = ProcessInfo.processInfo.environment["NEXPDF_SYNC_E2E_LICENSE"] {
            try NexPdf.activateLicense(try String(contentsOfFile: path, encoding: .utf8), appId: "nexpdf-webviewer", platform: "server")
        }
        let alice = try await client(url, "alice")
        let bob = try await client(url, "bob")
        try await until("both online over WebSocket") {
            alice.sync.transport == .websocket && bob.sync.transport == .websocket && alice.sync.status == .online && bob.sync.status == .online
        }
        let pages0 = try queue.sync { Int(try alice.doc.pageCount()) }

        // Alice annotates, rotates page 0 and adds a page: Bob gets all three.
        try queue.sync {
            _ = try alice.doc.addAnnotation(pageIndex: 0, kind: "Square", colorHex: "#FF0000", opacity: 1, contents: "from alice", llx: 50, lly: 50, urx: 150, ury: 120)
            _ = try alice.doc.rotatePage(pageIndex: 0, degrees: 90)
            _ = try alice.doc.addBlankPage()
        }
        let pushed = try await alice.sync.flush()
        XCTAssertEqual((pushed?["errors"] as? [Any])?.count, 0, "\(pushed ?? [:])")
        try await until("Bob has Alice's edits") {
            try Int(bob.doc.pageCount()) == pages0 + 1 && self.rotation(bob.doc, 0) == 90
                && self.annotations(bob.doc, 0).contains { $0["contents"] as? String == "from alice" }
        }

        // Bob deletes the new page and moves the annotation's text: Alice follows.
        try queue.sync { _ = try bob.doc.deletePage(pageIndex: pages0) }
        try await bob.sync.flush()
        try await until("Alice lost the page") { try Int(alice.doc.pageCount()) == pages0 }

        // Presence over the socket.
        try await bob.sync.setPresence(page: 0, cursor: (x: 10, y: 20))
        try await until("Alice sees Bob") { alice.sync.peers.contains { $0.client == "bob" && $0.cursor?.y == 20 } }

        // A client on Server-Sent Events catches up and pushes over POST.
        let carol = try await client(url, "carol", transport: .sse)
        try await until("Carol online over SSE") { carol.sync.transport == .sse && carol.sync.status == .online }
        try await until("Carol caught up") {
            try Int(carol.doc.pageCount()) == pages0 && self.rotation(carol.doc, 0) == 90
                && self.annotations(carol.doc, 0).contains { $0["contents"] as? String == "from alice" }
        }
        try queue.sync { _ = try carol.doc.rotatePage(pageIndex: 0, degrees: 180) }
        try await carol.sync.flush()
        try await until("the rotation reached both socket clients") {
            try self.rotation(alice.doc, 0) == 270 && self.rotation(bob.doc, 0) == 270
        }

        // Every copy ends with the same records and versions.
        let state = { (d: NexPdfDocument) throws -> [String] in
            let set = try JSONSerialization.jsonObject(with: Data(try d.syncSnapshotJson().utf8)) as? [String: Any]
            return ((set?["changes"] as? [[String: Any]]) ?? []).map { c in
                let v = c["version"] as? [String: Any] ?? [:]
                return "\(c["id"] ?? "") \(v["lamport"] ?? "")@\(v["client"] ?? "") \(c["deleted"] ?? "") \(c["hash"] ?? "")"
            }.sorted()
        }
        try queue.sync {
            XCTAssertEqual(try state(alice.doc), try state(bob.doc))
            XCTAssertEqual(try state(alice.doc), try state(carol.doc))
        }
        for c in [alice, bob, carol] { c.sync.close() }
    }
}

/// An engine for the download-only probe client.
private final class StubDoc: NexPdfSyncEngine {
    func syncSetClientId(clientId: String?) throws -> Int32 { 1 }
    func syncExportLocalJson(sinceVersion: UInt64) throws -> String { "{\"changes\":[]}" }
    func syncApplyJson(changesJson: String?) throws -> String { "{}" }
}
