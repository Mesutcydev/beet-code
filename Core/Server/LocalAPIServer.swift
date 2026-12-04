import Darwin
import Foundation

/// Minimal HTTP/1.1 server over POSIX sockets — zero dependencies, matching
/// BeetCode's zero-dependency ethos (posix_spawn for shells, LFJSONValue
/// for JSON). Loopback by default; network-facing callers must explicitly
/// choose a non-loopback bind address and route surface.
///
/// Architecture: the actor owns lifecycle (config, sockets, running state).
/// All blocking syscalls (accept/read/write) run inside detached utility
/// tasks so the cooperative thread pool and the actor itself never stall.
/// Each connection gets its own task; requests on one connection are served
/// sequentially (read → route → write → next), which matches how local
/// coding tools talk to an inference server.
public actor LocalAPIServer {

    public struct Config: Sendable, Equatable {
        /// 0 lets the OS choose a free port (read back via `actualPort`).
        public var port: Int
        public var bindIPv6: Bool
        /// IPv4 address to bind. The default is loopback; remote session
        /// hosts explicitly use `0.0.0.0` so a Tailscale interface can reach
        /// the listener without changing the existing local API posture.
        public var bindHost: String
        public var modelIDOverride: String?
        /// When false, only the injected route resolver is exposed. This is
        /// used by the remote session host so it never becomes an accidental
        /// network-facing OpenAI-compatible inference endpoint.
        public var exposeStandardRoutes: Bool
        /// When set, every API request must carry a matching
        /// `Authorization: Bearer <token>` header (LM Studio-style). nil =
        /// open access, which is still loopback-only.
        public var bearerToken: String?
        /// Maximum request body accepted by this listener. The local model
        /// API keeps a generous limit for image/tool payloads; the remote
        /// session listener uses a much smaller limit because it only accepts
        /// pairing and prompt JSON.
        public var maxBodyBytes: Int
        /// Whether to emit the local API's permissive browser CORS headers.
        /// The remote session page is same-origin and deliberately disables
        /// cross-origin access.
        public var allowCORS: Bool
        /// Hard cap for accepted sockets. This bounds file descriptors and
        /// detached blocking tasks when a local or LAN client misbehaves.
        public var maxConcurrentConnections: Int
        /// Per-operation socket timeout. It also retires idle HTTP keep-alive
        /// clients so they cannot occupy a connection slot forever.
        public var socketTimeoutSeconds: Int
        /// Optional idle TTL: when no request arrives for this many seconds,
        /// the engine is unloaded (model leaves RAM/Metal). nil = keep
        /// resident. Mirrors LM Studio's "unload after idle".
        public var idleTTLSeconds: Int?

        public init(
            port: Int = 1234,
            bindIPv6: Bool = false,
            bindHost: String = "127.0.0.1",
            modelIDOverride: String? = nil,
            bearerToken: String? = nil,
            idleTTLSeconds: Int? = nil,
            exposeStandardRoutes: Bool = true,
            maxBodyBytes: Int = 32 * 1024 * 1024,
            allowCORS: Bool = false,
            maxConcurrentConnections: Int = 64,
            socketTimeoutSeconds: Int = 30
        ) {
            self.port = port
            self.bindIPv6 = bindIPv6
            self.bindHost = bindHost
            self.modelIDOverride = modelIDOverride
            self.bearerToken = bearerToken
            self.idleTTLSeconds = idleTTLSeconds
            self.exposeStandardRoutes = exposeStandardRoutes
            self.maxBodyBytes = max(0, maxBodyBytes)
            self.allowCORS = allowCORS
            self.maxConcurrentConnections = max(1, maxConcurrentConnections)
            self.socketTimeoutSeconds = max(1, socketTimeoutSeconds)
        }
    }

    public struct Request: Sendable {
        public let method: String
        public let path: String
        public let query: [String: String]
        public let headers: [String: String]
        public let body: Data
        /// Numeric peer address captured at accept time. It is intentionally
        /// exposed so a network-facing feature can apply per-client limits
        /// without trusting a forwarded header.
        public let remoteAddress: String
        /// True when the request arrived over the TLS 1.3 `LocalTLSServer`.
        public let isTLS: Bool

        public init(
            method: String,
            path: String,
            query: [String: String] = [:],
            headers: [String: String] = [:],
            body: Data = Data(),
            remoteAddress: String = "unknown",
            isTLS: Bool = false
        ) {
            self.method = method
            self.path = path
            self.query = query
            self.headers = headers
            self.body = body
            self.remoteAddress = remoteAddress
            self.isTLS = isTLS
        }

        public var bodyJSON: LFJSONValue? {
            guard !body.isEmpty else { return nil }
            return try? LFJSONValue.decode(body)
        }

        /// HTTP/1.1 keep-alive by default; honor explicit "Connection: close".
        public var isKeepAlive: Bool {
            headers["connection"]?.lowercased() != "close"
        }
    }

    public struct Response: Sendable {
        public var status: Int
        public var contentType: String
        public var body: Data
        public var headers: [(String, String)]

        public init(
            status: Int = 200,
            contentType: String = "application/json",
            body: Data = Data(),
            headers: [(String, String)] = []
        ) {
            self.status = status
            self.contentType = contentType
            self.body = body
            self.headers = headers
        }

        public static func json(_ value: LFJSONValue, status: Int = 200) -> Response {
            Response(status: status, contentType: "application/json", body: Data(value.encoded().utf8))
        }

        public static func text(_ text: String, status: Int = 200) -> Response {
            Response(status: status, contentType: "text/plain; charset=utf-8", body: Data(text.utf8))
        }

        public static func html(_ html: String, status: Int = 200) -> Response {
            Response(status: status, contentType: "text/html; charset=utf-8", body: Data(html.utf8))
        }
    }

    /// A route answers directly, or streams SSE lines (each element already a
    /// complete "data: ...\n\n" frame — see OpenAIRoutes).
    public enum RouteResult: Sendable {
        case response(Response)
        case stream(Response, lines: AsyncStream<Data>)
    }

    public typealias RouteHandler = @Sendable (Request) async -> RouteResult
    /// Resolves a request to a handler. Lets the app/CLI add or override
    /// routes without touching the transport.
    public typealias RouteResolver = @Sendable (Request) async -> RouteResult?

    public enum ServerError: Error, Equatable, LocalizedError {
        case bindFailed(Int32)
        case listenFailed(Int32)
        case alreadyRunning

        public var errorDescription: String? {
            switch self {
            case .bindFailed(let code): return "Could not bind port: errno \(code) (is the port already in use?)"
            case .listenFailed(let code): return "Could not listen on socket: errno \(code)"
            case .alreadyRunning: return "The local API server is already running."
            }
        }
    }

    private let engine: any LLMEngine
    private var config = Config()
    private var listeningFD: Int32 = -1
    private var acceptTask: Task<Void, Never>?
    private var idleMonitorTask: Task<Void, Never>?
    /// Retain live connection tasks so `stop()` can cancel blocked reads, and
    /// remove each task as soon as its socket closes. A long-lived browser
    /// client can poll for hours; completed tasks must not accumulate here.
    private var connectionTasks: [UUID: Task<Void, Never>] = [:]
    /// `shutdown` wakes a connection blocked in `read()` during `stop()`;
    /// `serveConnection` remains responsible for the final `close()`.
    private var connectionFDs: [UUID: Int32] = [:]
    private var connectionAddresses: [UUID: String] = [:]
    private static let maxConnectionsPerPeer = 16
    private(set) public var isRunning = false
    /// The real bound port — differs from config.port when it was 0.
    private(set) public var actualPort: Int = 0
    var activeConnectionCount: Int { connectionTasks.count }
    /// Shared with off-actor connection handlers so requests can stamp the
    /// last-activity time without hopping to the actor per byte.
    private let activity = ActivityBox()

    private final class ActivityBox: @unchecked Sendable {
        private let lock = NSLock()
        private var last = Date()
        var lastActivity: Date {
            get { lock.lock(); defer { lock.unlock() }; return last }
            set { lock.lock(); last = newValue; lock.unlock() }
        }
    }

    public init(engine: any LLMEngine) {
        self.engine = engine
    }

    /// The model identifier reported by /v1/models and completion responses:
    /// loaded model first, then the configured override, then a fixed name.
    public func reportedModelID() async -> String {
        if let loaded = await engine.loadedModelID { return loaded }
        if let override = config.modelIDOverride, !override.isEmpty { return override }
        return "beetcode"
    }

    // MARK: Lifecycle

    public func start(
        _ newConfig: Config,
        routeResolver customResolver: RouteResolver? = nil
    ) async throws {
        guard !isRunning else { throw ServerError.alreadyRunning }
        config = newConfig

        let fd = socket(config.bindIPv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ServerError.bindFailed(errno) }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        let bindResult: Int32
        if config.bindIPv6 {
            var addr = sockaddr_in6()
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = in_port_t(UInt16(config.port).bigEndian)
            addr.sin6_addr = in6addr_loopback
            bindResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(config.port).bigEndian)
            let addressResult = config.bindHost.withCString { value in
                inet_pton(AF_INET, value, &addr.sin_addr)
            }
            guard addressResult == 1 else {
                close(fd)
                throw ServerError.bindFailed(EINVAL)
            }
            bindResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard bindResult == 0 else {
            let code = errno
            close(fd)
            throw ServerError.bindFailed(code)
        }
        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw ServerError.listenFailed(code)
        }

        // Read back the port the OS actually assigned (config.port may be 0).
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &len)
            }
        }
        let port = named == 0 ? Int(UInt16(bigEndian: bound.sin_port)) : config.port
        actualPort = port > 0 ? port : config.port

        listeningFD = fd
        isRunning = true

        let engine = self.engine
        let bearerToken = config.bearerToken
        let activityBox = activity
        let resolver = customResolver ?? { [weak self] request in
            guard let self else { return nil }
            return await self.defaultRoute(for: request)
        }
        // The accept loop must NOT run on the actor — accept() blocks. It
        // waits on a GCD thread (a detached task would still park one of the
        // few cooperative threads for the app's lifetime), and closing the
        // listener socket in stop() ends the loop.
        acceptTask = Task.detached(priority: .userInitiated) { [weak self] in
            while true {
                let (clientFD, remoteAddress) = await offCooperativePool { Self.acceptClient(fd) }
                guard clientFD >= 0 else { return }  // listener closed or fatal errno
                await self?.handleAccepted(
                    clientFD,
                    remoteAddress: remoteAddress,
                    engine: engine,
                    resolver: resolver,
                    bearerToken: bearerToken,
                    exposeStandardRoutes: newConfig.exposeStandardRoutes,
                    maxBodyBytes: newConfig.maxBodyBytes,
                    allowCORS: newConfig.allowCORS,
                    activity: activityBox)
            }
        }

        // Idle TTL: poll activity; unload the model after the quiet window.
        if let ttl = config.idleTTLSeconds, ttl > 0 {
            activity.lastActivity = Date()
            idleMonitorTask = Task { [weak self, engine, activityBox] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard self != nil else { return }
                    let idle = Date().timeIntervalSince(activityBox.lastActivity)
                    if idle >= Double(ttl), await engine.loadedModelID != nil {
                        await engine.unload()
                        activityBox.lastActivity = Date()  // avoid re-unload storms
                        Log.app.info("[api] Idle TTL (\(ttl)s) reached — model unloaded")
                    }
                }
            }
        }
        Log.app.info("[api] Local API server listening on http://127.0.0.1:\(self.actualPort, privacy: .public)")
    }

    public func stop() async {
        guard isRunning else { return }
        isRunning = false
        if listeningFD >= 0 {
            close(listeningFD)  // unblocks accept() in the detached loop
            listeningFD = -1
        }
        acceptTask?.cancel()
        acceptTask = nil
        idleMonitorTask?.cancel()
        idleMonitorTask = nil
        for fd in connectionFDs.values { _ = shutdown(fd, SHUT_RDWR) }
        for task in connectionTasks.values { task.cancel() }
        connectionTasks.removeAll()
        connectionFDs.removeAll()
        connectionAddresses.removeAll()
        Log.app.info("[api] Local API server stopped")
    }

    private func handleAccepted(
        _ fd: Int32,
        remoteAddress: String,
        engine: any LLMEngine,
        resolver: @escaping RouteResolver,
        bearerToken: String?,
        exposeStandardRoutes: Bool,
        maxBodyBytes: Int,
        allowCORS: Bool,
        activity: ActivityBox
    ) {
        guard connectionTasks.count < config.maxConcurrentConnections else {
            _ = shutdown(fd, SHUT_RDWR)
            close(fd)
            Log.app.warning("[api] Connection limit reached; rejecting \(remoteAddress, privacy: .public)")
            return
        }
        let isLoopbackPeer = remoteAddress == "127.0.0.1" || remoteAddress == "::1"
        if !isLoopbackPeer {
            let peerCount = connectionAddresses.values.reduce(into: 0) { count, addr in
                if addr == remoteAddress { count += 1 }
            }
            if peerCount >= Self.maxConnectionsPerPeer {
                _ = shutdown(fd, SHUT_RDWR)
                close(fd)
                Log.app.warning("[api] Per-peer connection limit reached; rejecting \(remoteAddress, privacy: .public)")
                return
            }
        }
        Self.applySocketTimeout(fd, seconds: config.socketTimeoutSeconds)
        let connectionID = UUID()
        let task = Task.detached(priority: .utility) { [weak self] in
            await Self.serveConnection(
                fd,
                remoteAddress: remoteAddress,
                engine: engine,
                resolver: resolver,
                bearerToken: bearerToken,
                exposeStandardRoutes: exposeStandardRoutes,
                maxBodyBytes: maxBodyBytes,
                allowCORS: allowCORS,
                activity: activity)
            await self?.connectionFinished(connectionID)
        }
        connectionTasks[connectionID] = task
        connectionFDs[connectionID] = fd
        connectionAddresses[connectionID] = remoteAddress
    }

    private func connectionFinished(_ id: UUID) {
        connectionTasks.removeValue(forKey: id)
        connectionFDs.removeValue(forKey: id)
        connectionAddresses.removeValue(forKey: id)
    }

    private nonisolated static func acceptClient(_ fd: Int32) -> (Int32, String) {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let clientFD = withUnsafeMutablePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                accept(fd, address, &length)
            }
        }
        guard clientFD >= 0 else { return (clientFD, "unknown") }
        return (clientFD, numericAddress(storage, length: length))
    }

    private nonisolated static func applySocketTimeout(_ fd: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        withUnsafePointer(to: &timeout) { pointer in
            _ = setsockopt(
                fd,
                SOL_SOCKET,
                SO_RCVTIMEO,
                pointer,
                socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(
                fd,
                SOL_SOCKET,
                SO_SNDTIMEO,
                pointer,
                socklen_t(MemoryLayout<timeval>.size))
        }
    }

    private nonisolated static func numericAddress(
        _ storage: sockaddr_storage,
        length: socklen_t
    ) -> String {
        var copy = storage
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = withUnsafePointer(to: &copy) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                getnameinfo(
                    address,
                    length,
                    &buffer,
                    socklen_t(buffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST)
            }
        }
        guard result == 0 else { return "unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // MARK: Default routing (OpenAI-compatible surface)

    nonisolated private func defaultRoute(for request: Request) async -> RouteResult? {
        // Populated by OpenAIRoutes; kept on the resolver path so the CLI
        // could substitute a different engine surface later.
        nil
    }

    // MARK: Connection handling (off-actor)

    private static func serveConnection(
        _ fd: Int32, remoteAddress: String, engine: any LLMEngine,
        resolver: @escaping RouteResolver, bearerToken: String?,
        exposeStandardRoutes: Bool, maxBodyBytes: Int, allowCORS: Bool,
        activity: ActivityBox
    ) async {
        defer { close(fd) }
        var leftover = Data()
        while !Task.isCancelled {
            guard let request = await readRequest(
                fd,
                remoteAddress: remoteAddress,
                maxBodyBytes: maxBodyBytes,
                leftover: &leftover)
            else { return }
            activity.lastActivity = Date()
            // CORS: browser-based clients (e.g. lattice-composer) need these
            // on every response, errors included.
            let extra = allowCORS ? corsHeaders(for: request) : []

            // Bearer auth (when configured). Health checks are exempt so
            // monitoring stays trivial; everything else must authenticate.
            if let bearerToken, request.path != "/health" && request.path != "/healthz" {
                let header = request.headers["authorization"] ?? ""
                let expected = "Bearer \(bearerToken)"
                guard constantTimeEqual(header, expected) else {
                    let status = header.isEmpty ? 401 : 403
                    await writeResponse(fd, .json(
                        OpenAIRoutes.errorJSON(message: "Invalid or missing bearer token.", type: "authentication_error"),
                        status: status), extraHeaders: extra, keepAlive: request.isKeepAlive)
                    return
                }
            }

            let result = await OpenAIRoutes.route(
                request,
                engine: engine,
                resolver: resolver,
                includeStandardRoutes: exposeStandardRoutes)
            switch result {
            case .response(let response):
                await writeResponse(fd, response, extraHeaders: extra, keepAlive: request.isKeepAlive)
            case .stream(let response, let lines):
                // SSE responses carry "Connection: close" — end the
                // connection after the stream instead of expecting more
                // requests on the same socket.
                await writeStreamedResponse(fd, response, extraHeaders: extra, lines: lines)
                return
            }
            if !request.isKeepAlive { return }
        }
    }

    private static func corsHeaders(for request: Request) -> [(String, String)] {
        let rawOrigin = request.headers["origin"] ?? "*"
        let origin = rawOrigin.contains(where: { $0 == "\r" || $0 == "\n" }) ? "*" : rawOrigin
        return [
            ("Access-Control-Allow-Origin", origin),
            ("Access-Control-Allow-Methods", "GET, POST, OPTIONS"),
            ("Access-Control-Allow-Headers", "Content-Type, Authorization"),
            ("Vary", "Origin"),
        ]
    }

    // MARK: Request parsing

    static let maxBodyBytes = 32 * 1024 * 1024  // default 32 MiB request cap
    private static let maxHeaderBytes = 32 * 1024  // 32 KiB header cap (Slowloris defense)
    private static let headerDeadlineSeconds: TimeInterval = 5.0

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let count = max(a.count, b.count)
        var diff = UInt8(a.count ^ b.count)
        for index in 0..<count {
            diff |= (index < a.count ? a[index] : 0) ^ (index < b.count ? b[index] : 0)
        }
        return diff == 0
    }

    private static func readRequest(
        _ fd: Int32,
        remoteAddress: String,
        maxBodyBytes: Int,
        leftover: inout Data
    ) async -> Request? {
        var buffer = leftover
        leftover.removeAll(keepingCapacity: true)
        var headerEnd = indexOfHeaderEnd(buffer)
        var headerStart: Date? = buffer.isEmpty ? nil : Date()
        while headerEnd == nil {
            guard let chunk = await readChunk(fd, limit: 16_384) else { return nil }
            if chunk.isEmpty { return nil }  // clean EOF before a complete request
            let now = Date()
            if headerStart == nil { headerStart = now }
            if let started = headerStart, now.timeIntervalSince(started) > headerDeadlineSeconds {
                return nil
            }
            buffer.append(chunk)
            if buffer.count > maxHeaderBytes { return nil }
            headerEnd = indexOfHeaderEnd(buffer)
        }
        guard let split = headerEnd else { return nil }
        let headerData = buffer.prefix(split)
        var body = Data(buffer.dropFirst(split))
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        var headers: [String: String] = [:]
        var seenContentLength = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[line.startIndex..<colon]).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if name == "content-length" {
                if seenContentLength { return nil }  // reject duplicate Content-Length (RFC 9112 §6.3)
                seenContentLength = true
            }
            headers[name] = value
        }

        // curl sends "Expect: 100-continue" for large bodies; acknowledge
        // it so the body actually arrives.
        if headers["expect"]?.lowercased() == "100-continue" {
            _ = await writeAll(fd, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }

        guard headers["transfer-encoding"] == nil else { return nil }
        let contentLength: Int
        if let rawContentLength = headers["content-length"] {
            guard let parsed = Int(rawContentLength), parsed >= 0, parsed <= maxBodyBytes else { return nil }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        while body.count < contentLength {
            guard let chunk = await readChunk(fd, limit: min(65_536, contentLength - body.count)) else { return nil }
            if chunk.isEmpty { return nil }
            body.append(chunk)
        }
        if body.count > contentLength {
            // Preserve pipelined/subsequent request bytes on keep-alive sockets.
            leftover = Data(body.dropFirst(contentLength))
            body = Data(body.prefix(contentLength))
        }
        let (path, query) = splitTarget(target)
        return Request(
            method: method,
            path: path,
            query: query,
            headers: headers,
            body: body,
            remoteAddress: remoteAddress)
    }

    private static func splitTarget(_ target: String) -> (String, [String: String]) {
        guard let q = target.firstIndex(of: "?") else { return (target, [:]) }
        let path = String(target[..<q])
        var query: [String: String] = [:]
        for pair in target[target.index(after: q)...].split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard let key = kv.first else { continue }
            query[String(key)] = kv.count > 1 ? String(kv[1]) : ""
        }
        return (path, query)
    }

    private static func indexOfHeaderEnd(_ data: Data) -> Int? {
        // "\r\n\r\n" search over raw bytes.
        let needle: [UInt8] = [0x0d, 0x0a, 0x0d, 0x0a]
        guard data.count >= 4 else { return nil }
        let bytes = [UInt8](data)
        var i = 0
        while i + 4 <= bytes.count {
            if bytes[i] == needle[0], bytes[i + 1] == needle[1],
               bytes[i + 2] == needle[2], bytes[i + 3] == needle[3] {
                return i + 4
            }
            i += 1
        }
        return nil
    }

    /// Blocking read isolated on a utility thread. Returns nil on error,
    /// empty Data on clean EOF.
    private static func readChunk(_ fd: Int32, limit: Int) async -> Data? {
        await offCooperativePool(qos: .utility) { () -> Data? in
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: limit, alignment: 8)
            defer { buffer.deallocate() }
            var n = -1
            repeat {
                n = read(fd, buffer, limit)
            } while n < 0 && errno == EINTR
            guard n > 0 else { return n == 0 ? Data() : nil }
            return Data(bytes: buffer, count: n)
        }
    }

    // MARK: Response writing

    private static func writeResponse(
        _ fd: Int32, _ response: Response, extraHeaders: [(String, String)], keepAlive: Bool
    ) async {
        var head = "HTTP/1.1 \(response.status) \(reason(for: response.status))\r\n"
        head += "Content-Type: \(response.contentType)\r\n"
        head += "Content-Length: \(response.body.count)\r\n"
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
        }
        for (name, value) in extraHeaders {
            head += "\(name): \(value)\r\n"
        }
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        guard await writeAll(fd, Data(head.utf8)) else { return }
        if !response.body.isEmpty {
            _ = await writeAll(fd, response.body)
        }
    }

    private static func writeStreamedResponse(
        _ fd: Int32, _ response: Response, extraHeaders: [(String, String)],
        lines: AsyncStream<Data>
    ) async {
        var head = "HTTP/1.1 \(response.status) \(reason(for: response.status))\r\n"
        head += "Content-Type: \(response.contentType)\r\n"
        head += "Transfer-Encoding: chunked\r\n"
        head += "Cache-Control: no-cache\r\n"
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
        }
        for (name, value) in extraHeaders {
            head += "\(name): \(value)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        guard await writeAll(fd, Data(head.utf8)) else { return }
        for await line in lines {
            let written = await writeChunked(fd, line)
            if !written { return }
        }
        _ = await writeChunked(fd, Data())  // terminating zero-length chunk
    }

    private static func writeChunked(_ fd: Int32, _ payload: Data) async -> Bool {
        var out = Data()
        out.append(Data(String(payload.count, radix: 16).utf8))
        out.append(Data([0x0d, 0x0a]))
        out.append(payload)
        out.append(Data([0x0d, 0x0a]))
        return await writeAll(fd, out)
    }

    /// Blocking writes isolated on a utility thread.
    private static func writeAll(_ fd: Int32, _ data: Data) async -> Bool {
        guard !data.isEmpty else { return true }
        return await offCooperativePool(qos: .utility) {
            var offset = 0
            let bytes = [UInt8](data)
            while offset < bytes.count {
                let written = bytes.withUnsafeBufferPointer { raw -> Int in
                    var n = -1
                    repeat {
                        // A browser or remote client may close an SSE connection
                        // between chunks. Suppress SIGPIPE so that normal disconnect
                        // is reported as a failed write instead of terminating BeetCode.
                        n = send(fd, raw.baseAddress! + offset, bytes.count - offset, MSG_NOSIGNAL)
                    } while n < 0 && errno == EINTR
                    return n
                }
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 409: "Conflict"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        default: "Unknown"
        }
    }
}

/// Runs a blocking call (accept, read, write, `availableData`) on a GCD thread.
/// Swift concurrency has one cooperative thread per core; a task parked in a
/// syscall holds one until it returns, and the API server, MCP clients and the
/// Codex app server each held one for their whole lifetime. GCD grows its pool
/// for blocked work, so that is where waiting belongs.
func offCooperativePool<T: Sendable>(
    qos: DispatchQoS.QoSClass = .userInitiated,
    _ work: @escaping @Sendable () -> T
) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: qos).async { continuation.resume(returning: work()) }
    }
}
