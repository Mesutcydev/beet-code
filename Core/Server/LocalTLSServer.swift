import Foundation
import Network
import Security

/// Native TLS 1.3 HTTP/1.1 listener built on Apple's `Network.framework`
/// (`NWListener` + `NWProtocolTLS`), with integrated Bonjour `_vamp._tcp`
/// service advertisement.
///
/// Shares the exact `LocalAPIServer.Request`, `Response`, and `RouteResult`
/// types so every Remote Sessions route works identically over QR-pinned TLS 1.3
/// with `request.isTLS == true`.
actor LocalTLSServer {

    struct BonjourConfig: Sendable, Equatable {
        let serviceName: String
        let txtRecord: [String: String]
    }

    struct Config: Sendable {
        let port: Int
        let identity: RemoteTLSIdentity
        let maxBodyBytes: Int
        let maxConcurrentConnections: Int
        let bonjour: BonjourConfig?

        init(
            port: Int,
            identity: RemoteTLSIdentity,
            maxBodyBytes: Int = 20 * 1024 * 1024,
            maxConcurrentConnections: Int = 64,
            bonjour: BonjourConfig? = nil
        ) {
            self.port = port
            self.identity = identity
            self.maxBodyBytes = max(0, maxBodyBytes)
            self.maxConcurrentConnections = max(1, maxConcurrentConnections)
            self.bonjour = bonjour
        }
    }

    enum ServerError: Error, LocalizedError {
        case invalidPort
        case failedToStart(String)

        var errorDescription: String? {
            switch self {
            case .invalidPort: "Invalid TLS port."
            case .failedToStart(let reason): "TLS listener failed: \(reason)"
            }
        }
    }

    private static let maxHeaderBytes = 32 * 1024
    private static let headerDeadlineSeconds: TimeInterval = 5.0
    private static let maxConnectionsPerPeer = 16

    private let queue = DispatchQueue(label: "com.beetcode.remote.tls", qos: .userInitiated)
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var connectionTasks: [UUID: Task<Void, Never>] = [:]
    private var connectionPeers: [UUID: String] = [:]
    private(set) var actualPort: Int = 0
    private(set) var isRunning = false

    func start(
        _ config: Config,
        routeResolver: @escaping LocalAPIServer.RouteResolver
    ) async throws {
        await stop()

        let tlsOptions = NWProtocolTLS.Options()
        let secOpts = tlsOptions.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(secOpts, .TLSv13)
        sec_protocol_options_set_local_identity(secOpts, config.identity.secIdentity)
        let parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true

        let nwListener: NWListener
        if config.port == 0 {
            nwListener = try NWListener(using: parameters)
        } else {
            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(config.port)) else {
                throw ServerError.invalidPort
            }
            nwListener = try NWListener(using: parameters, on: nwPort)
        }

        if let bonjour = config.bonjour {
            var txt = NWTXTRecord()
            for (key, value) in bonjour.txtRecord {
                txt[key] = value
            }
            nwListener.service = NWListener.Service(
                name: bonjour.serviceName,
                type: "_vamp._tcp",
                domain: nil,
                txtRecord: txt)
        }

        self.listener = nwListener
        let boundPort: Int = try await withCheckedThrowingContinuation { continuation in
            let resumeLock = NSLock()
            nonisolated(unsafe) var resumed = false
            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let portValue = Int(nwListener.port?.rawValue ?? 0)
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume {
                        if portValue > 0 {
                            continuation.resume(returning: portValue)
                        } else {
                            continuation.resume(throwing: ServerError.failedToStart("No port assigned."))
                        }
                    }
                case .failed(let error):
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: ServerError.failedToStart(error.localizedDescription))
                    }
                case .cancelled:
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: ServerError.failedToStart("Cancelled."))
                    }
                default:
                    break
                }
            }
            nwListener.newConnectionHandler = { [weak self] connection in
                Task { await self?.accept(connection, config: config, resolver: routeResolver) }
            }
            nwListener.start(queue: queue)
        }

        actualPort = boundPort
        isRunning = true
        Log.app.info("[tls] Remote TLS 1.3 listener active on port \(boundPort, privacy: .public)")
    }

    func stop() async {
        isRunning = false
        actualPort = 0
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for task in connectionTasks.values { task.cancel() }
        for conn in connections.values { conn.cancel() }
        connectionTasks.removeAll()
        connections.removeAll()
        connectionPeers.removeAll()
    }

    private func accept(
        _ connection: NWConnection,
        config: Config,
        resolver: @escaping LocalAPIServer.RouteResolver
    ) {
        let peer = Self.peerAddress(from: connection.endpoint)
        guard connections.count < config.maxConcurrentConnections else {
            connection.cancel()
            return
        }
        let isLoopback = peer == "127.0.0.1" || peer == "::1"
        if !isLoopback {
            let count = connectionPeers.values.reduce(into: 0) { if $1 == peer { $0 += 1 } }
            if count >= Self.maxConnectionsPerPeer {
                connection.cancel()
                return
            }
        }
        let id = UUID()
        connections[id] = connection
        connectionPeers[id] = peer
        let queue = self.queue
        let task = Task.detached(priority: .utility) { [weak self] in
            await Self.serve(
                connection,
                queue: queue,
                remoteAddress: peer,
                maxBodyBytes: config.maxBodyBytes,
                resolver: resolver)
            await self?.connectionFinished(id)
        }
        connectionTasks[id] = task
    }

    private func connectionFinished(_ id: UUID) {
        connections.removeValue(forKey: id)
        connectionTasks.removeValue(forKey: id)
        connectionPeers.removeValue(forKey: id)
    }

    private static func serve(
        _ connection: NWConnection,
        queue: DispatchQueue,
        remoteAddress: String,
        maxBodyBytes: Int,
        resolver: @escaping LocalAPIServer.RouteResolver
    ) async {
        defer { connection.cancel() }
        guard await waitUntilReady(connection, queue: queue) else { return }

        var leftover = Data()
        while !Task.isCancelled {
            guard let request = await readRequest(
                connection,
                remoteAddress: remoteAddress,
                maxBodyBytes: maxBodyBytes,
                leftover: &leftover)
            else { return }

            let result = await resolver(request) ?? .response(
                LocalAPIServer.Response(status: 404, contentType: "application/json", body: Data("{\"error\":\"Not found\"}".utf8)))
            switch result {
            case .response(let response):
                let keepAlive = request.isKeepAlive
                guard await writeResponse(connection, response, keepAlive: keepAlive) else { return }
                if !keepAlive { return }
            case .stream(let response, let lines):
                await writeStreamedResponse(connection, response, lines: lines)
                return
            }
        }
    }

    private static func waitUntilReady(_ connection: NWConnection, queue: DispatchQueue) async -> Bool {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            nonisolated(unsafe) var done = false
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let should = lock.withLock { () -> Bool in
                        guard !done else { return false }; done = true; return true
                    }
                    if should { continuation.resume(returning: true) }
                case .failed, .cancelled:
                    let should = lock.withLock { () -> Bool in
                        guard !done else { return false }; done = true; return true
                    }
                    if should { continuation.resume(returning: false) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private static func receiveChunk(_ connection: NWConnection, limit: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if error != nil || isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    private static func sendAll(_ connection: NWConnection, _ data: Data) async -> Bool {
        guard !data.isEmpty else { return true }
        return await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private static func readRequest(
        _ connection: NWConnection,
        remoteAddress: String,
        maxBodyBytes: Int,
        leftover: inout Data
    ) async -> LocalAPIServer.Request? {
        var buffer = leftover
        leftover.removeAll(keepingCapacity: true)
        var headerEnd = indexOfHeaderEnd(buffer)
        var headerStart: Date? = buffer.isEmpty ? nil : Date()
        while headerEnd == nil {
            guard let chunk = await receiveChunk(connection, limit: 16_384) else { return nil }
            if chunk.isEmpty { return nil }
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
                if seenContentLength { return nil }
                seenContentLength = true
            }
            headers[name] = value
        }

        if headers["expect"]?.lowercased() == "100-continue" {
            _ = await sendAll(connection, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }
        guard headers["transfer-encoding"] == nil else { return nil }
        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0, parsed <= maxBodyBytes else { return nil }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        while body.count < contentLength {
            guard let chunk = await receiveChunk(connection, limit: min(65_536, contentLength - body.count)) else {
                return nil
            }
            if chunk.isEmpty { return nil }
            body.append(chunk)
        }
        if body.count > contentLength {
            leftover = Data(body.dropFirst(contentLength))
            body = Data(body.prefix(contentLength))
        }
        let (path, query) = splitTarget(target)
        return LocalAPIServer.Request(
            method: method,
            path: path,
            query: query,
            headers: headers,
            body: body,
            remoteAddress: remoteAddress,
            isTLS: true)
    }

    private static func writeResponse(
        _ connection: NWConnection,
        _ response: LocalAPIServer.Response,
        keepAlive: Bool
    ) async -> Bool {
        var head = "HTTP/1.1 \(response.status) \(statusReason(response.status))\r\n"
        head += "Content-Type: \(response.contentType)\r\n"
        head += "Content-Length: \(response.body.count)\r\n"
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n"
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        var wire = Data(head.utf8)
        wire.append(response.body)
        return await sendAll(connection, wire)
    }

    private static func writeStreamedResponse(
        _ connection: NWConnection,
        _ response: LocalAPIServer.Response,
        lines: AsyncStream<Data>
    ) async {
        var head = "HTTP/1.1 \(response.status) \(statusReason(response.status))\r\n"
        head += "Content-Type: \(response.contentType)\r\n"
        head += "Cache-Control: no-cache\r\n"
        head += "Connection: close\r\n"
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        guard await sendAll(connection, Data(head.utf8)) else { return }
        for await chunk in lines {
            if Task.isCancelled { return }
            guard await sendAll(connection, chunk) else { return }
        }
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
        guard data.count >= 4 else { return nil }
        return data.withUnsafeBytes { rawBuffer -> Int? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var i = 0
            while i + 4 <= bytes.count {
                if bytes[i] == 0x0d, bytes[i + 1] == 0x0a,
                   bytes[i + 2] == 0x0d, bytes[i + 3] == 0x0a {
                    return i + 4
                }
                i += 1
            }
            return nil
        }
    }

    private static func statusReason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Payload Too Large"
        case 423: "Locked"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        default: "Status"
        }
    }

    private static func peerAddress(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            let raw = "\(host)"
            // Strip IPv6 zone identifier (e.g. "fe80::1%en0") and IPv4-mapped prefix.
            let stripped = raw.split(separator: "%").first.map(String.init) ?? raw
            if stripped.hasPrefix("::ffff:") {
                return String(stripped.dropFirst("::ffff:".count))
            }
            return stripped
        default:
            return "unknown"
        }
    }
}
