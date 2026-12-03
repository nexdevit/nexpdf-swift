import Foundation

/// The engine calls `NexPdfSync` uses. `NexPdfDocument` provides them (generated from
/// `nexpdf_sync_set_client_id`, `nexpdf_sync_export_local_json` and `nexpdf_sync_apply_json`).
public protocol NexPdfSyncEngine: AnyObject {
    func syncSetClientId(clientId: String?) throws -> Int32
    func syncExportLocalJson(sinceVersion: UInt64) throws -> String
    func syncApplyJson(changesJson: String?) throws -> String
}

extension NexPdfDocument: NexPdfSyncEngine {}

/// Someone else with the document open.
public struct NexPdfSyncPeer: Equatable {
    public let client: String
    public let name: String
    public let color: String
    public let page: Int
    /// Cursor in PDF points on `page`, if shared.
    public let cursor: (x: Double, y: Double)?
    public let user: String

    public static func == (a: Self, b: Self) -> Bool {
        a.client == b.client && a.name == b.name && a.color == b.color && a.page == b.page && a.user == b.user
            && a.cursor?.x == b.cursor?.x && a.cursor?.y == b.cursor?.y
    }
}

public enum NexPdfSyncStatus: String {
    case connecting, online, offline, closed
}

/// How `NexPdfSync` talks to the server.
public enum NexPdfSyncTransport: String {
    /// WebSocket, else Server-Sent Events plus POST (when the socket cannot be opened).
    case auto
    case websocket
    case sse
}

/// Real-time collaboration with a NexPDF WebViewer server (`/api/sync/*`): annotation, comment,
/// form value, bookmark and page changes made in the document are pushed, and other people's
/// changes are applied as they arrive (NexPDF Sync JSON, last writer wins per property).
///
/// ```swift
/// let pdf = try await URLSession.shared.data(from: base.appendingPathComponent("api/sync/document")).0
/// let doc = try NexPdfDocument.open(data: pdf)
/// let sync = try NexPdfSync(engine: doc, options: .init(url: base, name: "Ana", token: token))
/// sync.onRemote = { _ in pagesView.reload() }
/// sync.onPresence = { peers in showCursors(peers) }
/// sync.connect()
/// // after a local edit (or let `flushInterval` do it):
/// try await sync.flush()
/// ```
///
/// The engine is only used on `options.queue` (the main queue by default), where every callback
/// runs too: edit the document on that queue. The connection is a `URLSessionWebSocketTask`
/// (`api/sync/ws`), or Server-Sent Events plus POST when the socket cannot be opened; it
/// reconnects by itself and resumes from the last `seq`.
///
/// Liveness: the server sends something at least every 15 s (an SSE `: ping` comment; on the
/// socket we ping it every `pingInterval`). A connection silent for `idleTimeout` is dropped and
/// reconnected (with back-off), so a dead network never shows `online`. Pushes give up after
/// `pushTimeout`. A batch of remote changes that fails to apply is never skipped: `seq` stays at
/// the last batch applied, the connection is dropped, and the next one replays from there.
public final class NexPdfSync {
    public struct Options {
        /// Server URL (local mode) or session URL `https://host/s/<id>`.
        public var url: URL
        /// Stable id of this device ([A-Za-z0-9-_.:@], at most 64).
        public var clientId: String
        public var name: String?
        /// `#RRGGBB`.
        public var color: String?
        /// Session token (`Authorization: Bearer`).
        public var token: String?
        /// Server sequence to catch up from (a previous `seq`); 0 = everything.
        public var since: UInt64
        /// Seconds between automatic pushes of local edits (0 = only `flush()`).
        public var flushInterval: TimeInterval
        /// First reconnect delay in seconds (doubles up to 30).
        public var reconnectDelay: TimeInterval
        public var session: URLSession
        /// Where the engine is used and callbacks run.
        public var queue: DispatchQueue
        public var transport: NexPdfSyncTransport
        /// Seconds without any frame from the server before the connection is treated as dead
        /// and reopened (the server sends one at least every 15 s).
        public var idleTimeout: TimeInterval
        /// Seconds between WebSocket pings sent to the server (its pongs count as frames).
        public var pingInterval: TimeInterval
        /// Seconds a push (socket or POST) may wait for the server's answer.
        public var pushTimeout: TimeInterval

        public init(
            url: URL, clientId: String = UUID().uuidString.lowercased(), name: String? = nil, color: String? = nil,
            token: String? = nil, since: UInt64 = 0, flushInterval: TimeInterval = 1, reconnectDelay: TimeInterval = 1,
            session: URLSession = .shared, queue: DispatchQueue = .main, transport: NexPdfSyncTransport = .auto,
            idleTimeout: TimeInterval = 45, pingInterval: TimeInterval = 15, pushTimeout: TimeInterval = 30
        ) {
            self.transport = transport
            self.idleTimeout = idleTimeout
            self.pingInterval = pingInterval
            self.pushTimeout = pushTimeout
            self.url = url
            self.clientId = clientId
            self.name = name
            self.color = color
            self.token = token
            self.since = since
            self.flushInterval = flushInterval
            self.reconnectDelay = reconnectDelay
            self.session = session
            self.queue = queue
        }
    }

    /// Remote changes were applied: the engine's report (`applied`, `ignored`, `conflicts`, `errors`).
    public var onRemote: (([String: Any]) -> Void)?
    /// Our push was stored by the server (`seq`, `applied`, `ignored`, `conflicts`).
    public var onPushed: (([String: Any]) -> Void)?
    /// Records where a local edit lost (or won) against a concurrent one.
    public var onConflict: (([[String: Any]]) -> Void)?
    public var onPresence: (([NexPdfSyncPeer]) -> Void)?
    public var onStatus: ((NexPdfSyncStatus) -> Void)?
    /// The server's document was replaced: download `api/sync/document` again and `attach` it.
    public var onReload: ((UInt64) -> Void)?
    public var onError: ((Error) -> Void)?

    public let clientId: String
    /// Last server sequence seen (pass as `since` to resume). Read on `options.queue`.
    public private(set) var seq: UInt64
    /// Lamport clock of the last successful push.
    public private(set) var pushedClock: UInt64 = 0
    public private(set) var status: NexPdfSyncStatus = .closed
    public private(set) var peers: [NexPdfSyncPeer] = []

    private var engine: NexPdfSyncEngine
    private let options: Options
    private var streamTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var closed = true
    private var flushing = false
    /// The transport of the current connection (`.websocket` or `.sse`), on `options.queue`.
    public private(set) var transport: NexPdfSyncTransport?
    private var socket: URLSessionWebSocketTask?
    /// The socket never reached `hello` (`.auto` then stays on SSE).
    private var socketFailed = false
    private var requests: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var nextRequest = 1
    /// Last frame time, apply failures and why the current connection was dropped (any thread).
    let link = SyncLink()
    /// Drops the current connection (so the stream loop reconnects); on `options.queue`.
    private var dropConnection: (() -> Void)?
    /// A remote batch failed to apply: ignore further batches until the next `hello`, whose
    /// stream starts again after the last batch applied. On `options.queue`.
    private(set) var resyncing = false

    /// Sets the engine's client id; call on `options.queue`.
    public init(engine: NexPdfSyncEngine, options: Options) throws {
        self.engine = engine
        self.options = options
        self.clientId = options.clientId
        self.seq = options.since
        _ = try engine.syncSetClientId(clientId: options.clientId)
    }

    deinit {
        streamTask?.cancel()
        flushTask?.cancel()
    }

    // MARK: connection

    /// Opens the change stream (reconnecting by itself) and starts the push timer.
    public func connect() {
        closed = false
        if streamTask == nil {
            streamTask = Task { [weak self] in await self?.runStream() }
        }
        if options.flushInterval > 0, flushTask == nil {
            let interval = options.flushInterval
            flushTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    guard let self, !self.closed else { return }
                    if await self.onQueue({ self.status }) == .online {
                        do { _ = try await self.flush() } catch { self.report(error) }
                    }
                }
            }
        }
    }

    /// Stops syncing. Local edits not yet pushed stay in the document (`flush()` first to send them).
    public func close() {
        closed = true
        streamTask?.cancel()
        flushTask?.cancel()
        streamTask = nil
        flushTask = nil
        options.queue.async {
            self.socket?.cancel(with: .normalClosure, reason: nil)
            self.socket = nil
            self.transport = nil
            self.setStatus(.closed)
        }
    }

    /// Switches to another document (e.g. reopened after `onReload`). Call on `options.queue`.
    public func attach(_ engine: NexPdfSyncEngine) throws {
        _ = try engine.syncSetClientId(clientId: clientId)
        self.engine = engine
        pushedClock = 0
    }

    private func streamQuery() async -> [URLQueryItem] {
        let since = await onQueue { self.seq }
        var q = [URLQueryItem(name: "since", value: String(since)), URLQueryItem(name: "client", value: clientId)]
        if let n = options.name { q.append(URLQueryItem(name: "name", value: n)) }
        if let c = options.color { q.append(URLQueryItem(name: "color", value: c)) }
        return q
    }

    /// One WebSocket connection; returns whether the server said hello.
    private func runSocket(delay: inout TimeInterval) async -> Bool {
        var c = URLComponents(url: options.url.appendingPathComponent("api/sync/ws"), resolvingAgainstBaseURL: false)!
        c.scheme = c.scheme == "https" ? "wss" : "ws"
        c.queryItems = await streamQuery()
        var req = URLRequest(url: c.url!)
        req.setValue(clientId, forHTTPHeaderField: "X-Client")
        if let t = options.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        req.setValue("nexpdf-sync", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = options.session.webSocketTask(with: req)
        await onQueue {
            self.socket = task
            self.dropConnection = { task.cancel(with: .goingAway, reason: nil) }
        }
        link.start()
        task.resume()
        // Pings the server and drops the socket when nothing has come back for `idleTimeout`.
        let (idle, every) = (options.idleTimeout, options.pingInterval)
        let health = link
        let watchdog = Task {
            var lastPing = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.tick(idle: idle, ping: every) * 1_000_000_000))
                if Task.isCancelled { return }
                if health.silence > idle {
                    health.drop(.idle)
                    task.cancel(with: .goingAway, reason: nil)
                    return
                }
                if every > 0, Date().timeIntervalSince(lastPing) >= every {
                    lastPing = Date()
                    // The pong handler may run more than once: it only refreshes the clock.
                    task.sendPing { err in if err == nil { health.touch() } }
                }
            }
        }
        defer { watchdog.cancel() }
        var hello = false
        do {
            while !closed && !Task.isCancelled {
                let text: String
                let frame = try await task.receive()
                link.touch()
                switch frame {
                case .string(let s): text = s
                case .data(let d): text = String(decoding: d, as: UTF8.self)
                @unknown default: continue
                }
                guard let v = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let event = v["event"] as? String
                else { continue }
                let data = v["data"] as? [String: Any] ?? [:]
                if event == "hello" {
                    hello = true
                    delay = backoff(options.reconnectDelay)
                }
                await onQueue {
                    if event == "hello" { self.transport = .websocket }
                    self.handle(event, data)
                }
            }
        } catch {
            if hello && !closed { reportDrop(error) }
        }
        task.cancel(with: .goingAway, reason: nil)
        await onQueue {
            self.dropConnection = nil
            if self.socket === task { self.socket = nil }
            self.transport = nil
            let waiting = self.requests
            self.requests = [:]
            for (_, cont) in waiting { cont.resume(throwing: NexPdfError(message: "sync socket closed")) }
        }
        return hello
    }

    private func runStream() async {
        var delay = options.reconnectDelay
        while !closed && !Task.isCancelled {
            await onQueue { self.setStatus(.connecting) }
            let useSocket = await onQueue {
                self.options.transport == .websocket || (self.options.transport == .auto && !self.socketFailed)
            }
            if useSocket {
                let hello = await runSocket(delay: &delay)
                if closed || Task.isCancelled { return }
                if !hello && options.transport == .auto {
                    // Upgrades blocked, or refused (the SSE request will say why): use SSE.
                    await onQueue { self.socketFailed = true }
                    continue
                }
                await onQueue { self.setStatus(.offline) }
                delay = max(delay, backoff(options.reconnectDelay))
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                delay = min(delay * 2, 30)
                continue
            }
            do {
                var req = request("api/sync/stream", query: await streamQuery())
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                // URLSession's request timeout is an idle timeout (it restarts with every packet),
                // so it also ends a stream that went silent; the watchdog below makes sure.
                req.timeoutInterval = options.idleTimeout
                link.start()
                let (bytes, response) = try await options.session.bytes(for: req)
                let dataTask = bytes.task
                await onQueue { self.dropConnection = { dataTask.cancel() } }
                let idle = options.idleTimeout
                let health = link
                let watchdog = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: UInt64(Self.tick(idle: idle, ping: 0) * 1_000_000_000))
                        if Task.isCancelled { return }
                        if health.silence > idle {
                            health.drop(.idle)
                            dataTask.cancel()
                            return
                        }
                    }
                }
                defer { watchdog.cancel() }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    let err = NexPdfError(message: "sync stream: HTTP \(code)")
                    if [401, 402, 403, 404].contains(code) {
                        // Bad token, read-only, unlicensed or no such session: retrying will not help.
                        report(err)
                        close()
                        return
                    }
                    throw err
                }
                let parser = SseParser(onLine: { health.touch() }) { [weak self] event, data in
                    guard let self else { return }
                    if event == "hello" { delay = self.backoff(self.options.reconnectDelay) }
                    self.options.queue.async {
                        if event == "hello" { self.transport = .sse }
                        self.handleEvent(event, data)
                    }
                }
                for try await byte in bytes {
                    parser.feed(byte)
                }
            } catch {
                if closed || Task.isCancelled { return }
                reportDrop(error)
            }
            if closed || Task.isCancelled { return }
            await onQueue {
                self.dropConnection = nil
                self.transport = nil
                self.setStatus(.offline)
            }
            delay = max(delay, backoff(options.reconnectDelay))
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            delay = min(delay * 2, 30)
        }
    }

    /// Handles one server event; runs on `options.queue` (exposed for custom transports).
    public func handleEvent(_ event: String, _ data: String) {
        guard let v = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { return }
        handle(event, v)
    }

    private func handle(_ event: String, _ v: [String: Any]) {
        switch event {
        case "hello":
            // A new stream: it starts after `seq`, the last batch applied.
            resyncing = false
            setStatus(.online)
        case "pushed":
            if let id = (v["id"] as? NSNumber)?.intValue, let cont = requests.removeValue(forKey: id) {
                cont.resume(returning: v)
            }
        case "error":
            onError?(NexPdfError(message: "sync server: \(v["error"] as? String ?? "error")"))
        case "changes":
            applyRemote(v)
        case "presence":
            peers = (v["peers"] as? [[String: Any]] ?? []).compactMap { p in
                guard let client = p["client"] as? String, client != clientId else { return nil }
                let cursor = (p["cursor"] as? [String: Any]).flatMap { c -> (x: Double, y: Double)? in
                    guard let x = (c["x"] as? NSNumber)?.doubleValue, let y = (c["y"] as? NSNumber)?.doubleValue else { return nil }
                    return (x, y)
                }
                return NexPdfSyncPeer(
                    client: client, name: p["name"] as? String ?? "", color: p["color"] as? String ?? "",
                    page: (p["page"] as? NSNumber)?.intValue ?? 0, cursor: cursor, user: p["user"] as? String ?? "")
            }
            onPresence?(peers)
        case "reload":
            seq = max(seq, (v["seq"] as? NSNumber)?.uint64Value ?? 0)
            onReload?(seq)
        default:
            break
        }
    }

    private func applyRemote(_ set: [String: Any]) {
        // After a failed batch every later one would skip it: wait for the replay.
        if resyncing { return }
        let all = set["changes"] as? [[String: Any]] ?? []
        let theirs = all.filter { (($0["version"] as? [String: Any])?["client"] as? String) != clientId }
        if !theirs.isEmpty {
            var batch = set
            batch["changes"] = theirs
            do {
                let json = String(decoding: try JSONSerialization.data(withJSONObject: batch), as: UTF8.self)
                let out = try engine.syncApplyJson(changesJson: json)
                let result = (try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any]) ?? [:]
                if let c = result["conflicts"] as? [[String: Any]], !c.isEmpty { onConflict?(c) }
                onRemote?(result)
            } catch {
                // Not applied: keep `seq`, ignore what follows on this connection and reconnect
                // (with back-off), so the stream replays from the last batch applied.
                resyncing = true
                link.applyFailed()
                link.drop(.resync)
                report(error)
                dropConnection?()
                return
            }
            link.applySucceeded()
        }
        if let s = (set["seq"] as? NSNumber)?.uint64Value { seq = max(seq, s) }
    }

    // MARK: push and presence

    /// Pushes local edits made since the last push; `nil` when there were none.
    @discardableResult
    public func flush() async throws -> [String: Any]? {
        let prepared: (body: Data, clock: UInt64)? = try await onQueueThrowing {
            if self.flushing { return nil }
            let out = try self.engine.syncExportLocalJson(sinceVersion: self.pushedClock)
            let set = (try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any]) ?? [:]
            let clock = (set["clock"] as? NSNumber)?.uint64Value ?? 0
            guard let changes = set["changes"] as? [Any], !changes.isEmpty else {
                self.pushedClock = max(self.pushedClock, clock)
                return nil
            }
            self.flushing = true
            return (Data(out.utf8), clock)
        }
        guard let prepared else { return nil }
        do {
            let code: Int
            let result: [String: Any]
            if let reply = try await pushOverSocket(prepared.body) {
                code = (reply["status"] as? NSNumber)?.intValue ?? 200
                result = reply
            } else {
                var req = request("api/sync/push")
                req.timeoutInterval = options.pushTimeout
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = prepared.body
                let (data, response) = try await options.session.data(for: req)
                code = (response as? HTTPURLResponse)?.statusCode ?? 0
                result = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            }
            guard code == 200, result["ok"] as? Bool == true else {
                throw NexPdfError(message: "sync push: HTTP \(code) \(result["error"] as? String ?? "")")
            }
            await onQueue {
                self.flushing = false
                self.pushedClock = max(self.pushedClock, prepared.clock)
                if let c = result["conflicts"] as? [[String: Any]], !c.isEmpty { self.onConflict?(c) }
                self.onPushed?(result)
            }
            return result
        } catch {
            await onQueue { self.flushing = false }
            throw error
        }
    }

    /// Sends a push on the open socket and waits for its `pushed` reply; `nil` without a socket.
    private func pushOverSocket(_ body: Data) async throws -> [String: Any]? {
        let set = try JSONSerialization.jsonObject(with: body)
        let target: (URLSessionWebSocketTask, Int)? = await onQueue {
            guard self.transport == .websocket, let ws = self.socket else { return nil }
            let id = self.nextRequest
            self.nextRequest += 1
            return (ws, id)
        }
        guard let (ws, id) = target else { return nil }
        let msg: [String: Any] = ["type": "push", "id": id, "changes": set]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: msg), as: UTF8.self)
        // The `pushed` reply with this id, the socket closing or `pushTimeout` resumes the waiter.
        let timeout = options.pushTimeout
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: Any], Error>) in
            options.queue.async {
                guard self.socket === ws else { return cont.resume(throwing: NexPdfError(message: "sync socket closed")) }
                self.requests[id] = cont
                ws.send(.string(text)) { err in
                    guard let err else { return }
                    self.options.queue.async { self.requests.removeValue(forKey: id)?.resume(throwing: err) }
                }
                self.options.queue.asyncAfter(deadline: .now() + timeout) {
                    guard let waiting = self.requests.removeValue(forKey: id) else { return }
                    waiting.resume(throwing: NexPdfError(message: "sync push: no answer in \(Int(timeout)) s"))
                    // The socket is probably dead: reconnect (the push is retried by the next flush).
                    if self.socket === ws {
                        self.link.drop(.idle)
                        self.dropConnection?()
                    }
                }
            }
        }
    }

    /// Shares the page this person is on and, optionally, a cursor in PDF points.
    public func setPresence(page: Int, cursor: (x: Double, y: Double)? = nil) async throws {
        var body: [String: Any] = ["client": clientId, "name": options.name ?? "", "color": options.color ?? "", "page": page]
        body["cursor"] = cursor.map { ["x": $0.x, "y": $0.y] } ?? NSNull()
        let socket: URLSessionWebSocketTask? = await onQueue { self.transport == .websocket ? self.socket : nil }
        if let socket {
            var msg = body
            msg["type"] = "presence"
            let text = String(decoding: try JSONSerialization.data(withJSONObject: msg), as: UTF8.self)
            try await Self.send(socket, text, timeout: options.pushTimeout)
            return
        }
        var req = request("api/sync/presence")
        req.timeoutInterval = options.pushTimeout
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await options.session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { throw NexPdfError(message: "sync presence: HTTP \(code)") }
    }

    /// The server's current document, to open (or reopen after `onReload`) and `attach`.
    public func downloadDocument() async throws -> Data {
        let (data, response) = try await options.session.data(for: request("api/sync/document"))
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200 else { throw NexPdfError(message: "sync document: HTTP \(http?.statusCode ?? 0)") }
        if let s = http?.value(forHTTPHeaderField: "X-Sync-Seq").flatMap(UInt64.init) {
            await onQueue { self.seq = s }
        }
        return data
    }

    // MARK: helpers

    private func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var c = URLComponents(url: options.url.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var req = URLRequest(url: c.url!)
        req.setValue(clientId, forHTTPHeaderField: "X-Client")
        if let t = options.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return req
    }

    /// Watchdog period: often enough to notice `idle` silence and send pings on time.
    static func tick(idle: TimeInterval, ping: TimeInterval) -> TimeInterval {
        var t = idle / 3
        if ping > 0 { t = min(t, ping) }
        return max(0.05, min(t, 5))
    }

    /// The reconnect delay after a connection that said hello: `base`, doubled for each batch
    /// in a row that failed to apply (so a batch that keeps failing does not reconnect hot).
    func backoff(_ base: TimeInterval) -> TimeInterval {
        let n = min(link.applyFailures, 6)
        return n == 0 ? base : min(base * pow(2, Double(n)), 30)
    }

    /// Reports why a connection ended: silence, a replay after a failed batch (already reported),
    /// or the transport's own error.
    private func reportDrop(_ error: Error) {
        switch link.takeDropReason() {
        case .idle?:
            report(NexPdfError(message: "sync connection silent for \(Int(options.idleTimeout)) s: reconnecting"))
        case .resync?:
            break
        case nil:
            report(error)
        }
    }

    /// Sends a socket message, failing after `timeout`.
    private static func send(_ socket: URLSessionWebSocketTask, _ text: String, timeout: TimeInterval) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            socket.send(.string(text)) { err in
                guard once.claim() else { return }
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard once.claim() else { return }
                cont.resume(throwing: NexPdfError(message: "sync: send timed out"))
            }
        }
    }

    private func setStatus(_ s: NexPdfSyncStatus) {
        guard s != status else { return }
        status = s
        onStatus?(s)
    }

    private func report(_ error: Error) {
        options.queue.async { self.onError?(error) }
    }

    private func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in options.queue.async { cont.resume(returning: work()) } }
    }

    private func onQueueThrowing<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            options.queue.async {
                do { cont.resume(returning: try work()) } catch { cont.resume(throwing: error) }
            }
        }
    }
}

/// Connection health shared by the stream task, its watchdog and `options.queue`.
final class SyncLink: @unchecked Sendable {
    enum DropReason { case idle, resync }
    private let lock = NSLock()
    private var last = Date()
    private var failures = 0
    private var reason: DropReason?

    /// A new connection: the silence clock starts now.
    func start() {
        lock.lock()
        last = Date()
        reason = nil
        lock.unlock()
    }

    /// Something arrived (a frame, an SSE line, a pong).
    func touch() {
        lock.lock()
        last = Date()
        lock.unlock()
    }

    /// Seconds since the last frame.
    var silence: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(last)
    }

    var applyFailures: Int {
        lock.lock()
        defer { lock.unlock() }
        return failures
    }

    func applyFailed() {
        lock.lock()
        failures += 1
        lock.unlock()
    }

    func applySucceeded() {
        lock.lock()
        failures = 0
        lock.unlock()
    }

    func drop(_ r: DropReason) {
        lock.lock()
        reason = r
        lock.unlock()
    }

    func takeDropReason() -> DropReason? {
        lock.lock()
        defer { reason = nil; lock.unlock() }
        return reason
    }
}

/// Lets exactly one of several racing callbacks through.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Incremental `text/event-stream` parser over raw bytes.
final class SseParser {
    private var line: [UInt8] = []
    private var event = ""
    private var data: [String] = []
    private var lastWasCR = false
    private let onEvent: (String, String) -> Void
    /// Every line, comments (the server's `: ping`) included: the connection is alive.
    private let onLine: (() -> Void)?

    init(onLine: (() -> Void)? = nil, _ onEvent: @escaping (String, String) -> Void) {
        self.onLine = onLine
        self.onEvent = onEvent
    }

    func feed(_ byte: UInt8) {
        if byte == 0x0A && lastWasCR {
            lastWasCR = false
            return
        }
        lastWasCR = byte == 0x0D
        if byte == 0x0A || byte == 0x0D {
            let l = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            onLine?()
            handle(l)
        } else {
            line.append(byte)
        }
    }

    private func handle(_ l: String) {
        if l.isEmpty {
            if !data.isEmpty { onEvent(event.isEmpty ? "message" : event, data.joined(separator: "\n")) }
            event = ""
            data = []
            return
        }
        if l.hasPrefix(":") { return }
        let parts = l.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = String(parts[0])
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        if field == "event" { event = value } else if field == "data" { data.append(value) }
    }
}
