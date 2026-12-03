import Network
import XCTest
@testable import NexPdf

/// MOB-15 against a real (local) server that says hello and then goes silent, as a connection
/// does when the network dies without a FIN: the client must notice within `idleTimeout`, show
/// `offline` and connect again, over SSE and over WebSocket (whose pings get no pong).
final class NexPdfSyncLivenessTests: XCTestCase {
    /// Accepts connections, sends `hello` and then nothing at all.
    final class SilentServer {
        let listener: NWListener
        private let queue = DispatchQueue(label: "silent-server")
        private let lock = NSLock()
        private var count = 0
        private var open: [NWConnection] = []

        var connections: Int { lock.lock(); defer { lock.unlock() }; return count }

        init(websocket: Bool) throws {
            let params = NWParameters.tcp
            if websocket {
                let ws = NWProtocolWebSocket.Options()
                // Pings go unanswered: the socket is "dead" for the client.
                ws.autoReplyPing = false
                ws.setClientRequestHandler(DispatchQueue(label: "silent-server.ws")) { subprotocols, _ in
                    NWProtocolWebSocket.Response(status: .accept, subprotocol: subprotocols.first)
                }
                params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            }
            listener = try NWListener(using: params, on: .any)
            listener.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                self.lock.lock()
                self.count += 1
                self.open.append(conn)
                self.lock.unlock()
                conn.start(queue: self.queue)
                if websocket {
                    let meta = NWProtocolWebSocket.Metadata(opcode: .text)
                    let ctx = NWConnection.ContentContext(identifier: "hello", metadata: [meta])
                    conn.send(content: Data(#"{"event":"hello","data":{}}"#.utf8), contentContext: ctx, isComplete: true, completion: .idempotent)
                    Self.drain(conn)
                } else {
                    // Read the request head, answer with the stream's headers and a hello, then stay quiet.
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\r\nevent: hello\ndata: {}\n\n"
                        conn.send(content: Data(head.utf8), completion: .idempotent)
                        Self.drain(conn)
                    }
                }
            }
        }

        private static func drain(_ conn: NWConnection) {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, done, err in
                if !done && err == nil { drain(conn) }
            }
        }

        func start() async throws -> UInt16 {
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
                throw XCTSkip("could not listen on a local port")
            }
            return port
        }

        func stop() {
            listener.cancel()
            lock.lock()
            open.forEach { $0.cancel() }
            lock.unlock()
        }
    }

    private final class NoEngine: NexPdfSyncEngine {
        func syncSetClientId(clientId: String?) throws -> Int32 { 1 }
        func syncExportLocalJson(sinceVersion: UInt64) throws -> String { "{\"changes\":[]}" }
        func syncApplyJson(changesJson: String?) throws -> String { "{}" }
    }

    private func run(_ transport: NexPdfSyncTransport, websocket: Bool) async throws {
        let server = try SilentServer(websocket: websocket)
        let port = try await server.start()
        defer { server.stop() }
        let queue = DispatchQueue(label: "sync-liveness")
        let lock = NSLock()
        var statuses: [NexPdfSyncStatus] = []
        var errors: [String] = []
        let sync = try queue.sync {
            try NexPdfSync(engine: NoEngine(), options: .init(
                url: URL(string: "http://127.0.0.1:\(port)")!, clientId: "me", flushInterval: 0, reconnectDelay: 0.1,
                queue: queue, transport: transport, idleTimeout: 0.8, pingInterval: 0.2, pushTimeout: 1))
        }
        queue.sync {
            sync.onStatus = { s in lock.lock(); statuses.append(s); lock.unlock() }
            sync.onError = { e in lock.lock(); errors.append("\(e)"); lock.unlock() }
            sync.connect()
        }
        defer { sync.close() }
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            let seen = lock.withLock { statuses }
            if server.connections >= 3, seen.filter({ $0 == .online }).count >= 2, seen.contains(.offline) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let seen = lock.withLock { statuses }
        let errs = lock.withLock { errors }
        XCTAssertGreaterThanOrEqual(server.connections, 3, "the silent connection is dropped and opened again (\(seen), \(errs))")
        XCTAssertTrue(seen.contains(.offline), "a dead link does not stay online: \(seen)")
        XCTAssertGreaterThanOrEqual(seen.filter { $0 == .online }.count, 2, "\(seen)")
        XCTAssertFalse(errs.isEmpty, "the drop is reported")
    }

    func testSilentSseStreamIsDroppedAndReconnected() async throws {
        try await run(.sse, websocket: false)
    }

    func testWebSocketWithoutPongsIsDroppedAndReconnected() async throws {
        try await run(.websocket, websocket: true)
    }
}
