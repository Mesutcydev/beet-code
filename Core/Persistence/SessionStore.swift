import CryptoKit
import Foundation
import Security

/// A git checkpoint taken immediately before an approved edit batch executes.
/// Stored with the session so "undo last agent action" survives relaunch.
struct SessionCheckpoint: Codable, Identifiable, Sendable, Equatable {
    var id: UUID
    var treeSHA: String
    var createdAt: Date
    var summary: String
    /// Local ref (`refs/beetcode/checkpoints/…`) pinning `treeSHA` so `git gc`
    /// cannot collect the snapshot. Optional because records written before
    /// refs were persisted decode without it; those refs are matched by tree
    /// SHA during the one-time orphan sweep.
    var refName: String? = nil
}

/// Small, durable generation details shown beneath a finished assistant
/// answer. Every field is optional at the provider boundary; older sessions
/// decode without it and providers that do not report usage fall back to an
/// explicitly approximate output-token count.
struct AnswerMetrics: Codable, Sendable, Equatable {
    var outputTokens: Int
    var tokensPerSecond: Double?
    var elapsedSeconds: Double
    var tokenCountIsEstimated: Bool
}

struct SessionMessage: Codable, Sendable, Equatable {
    enum Role: String, Codable, Sendable {
        case user
        case assistant
        /// Provider/local thought summaries shown in the transcript. These
        /// are durable UI history, never replayed as model context.
        case reasoning
        case toolCall
        case toolResult
        case system
    }

    var role: Role
    var content: String
    var toolName: String?
    var timestamp: Date
    var answerMetrics: AnswerMetrics?
    /// Echoed to Gemini on replay so function-calling turns do not 400.
    var thoughtSignature: String? = nil
    /// Images the user attached to this turn. Persisted base64 so a resumed
    /// session still shows (and can resend) what was attached; nil in
    /// sessions written before native image input existed.
    var images: [SessionImage]? = nil

    init(
        role: Role,
        content: String,
        toolName: String?,
        timestamp: Date,
        answerMetrics: AnswerMetrics? = nil,
        thoughtSignature: String? = nil,
        images: [SessionImage]? = nil
    ) {
        self.role = role
        self.content = content
        self.toolName = toolName
        self.timestamp = timestamp
        self.answerMetrics = answerMetrics
        self.thoughtSignature = thoughtSignature
        self.images = images
    }
}

/// A user-attached image as stored in a session record. Base64 on disk (the
/// session file is already encrypted with the app's Keychain key); the send
/// path bounds how many bytes can land here.
struct SessionImage: Codable, Sendable, Equatable {
    var name: String
    var mimeType: String
    var base64: String

    init(name: String, mimeType: String, base64: String) {
        self.name = name
        self.mimeType = mimeType
        self.base64 = base64
    }

    init(_ image: ChatImage) {
        self.name = image.name
        self.mimeType = image.mimeType
        self.base64 = image.data.base64EncodedString()
    }

    /// Back to the engine form. nil when the payload is not valid base64.
    var chatImage: ChatImage? {
        ChatImage(dataURL: "data:\(mimeType);base64,\(base64)")
    }
}

/// Where a session came from. `.app` sessions are BeetCode's own; the rest
/// are imported chat histories from external coding agents. Decoded with a
/// default so records written before this field existed stay valid.
enum SessionSource: String, Codable, Sendable, CaseIterable {
    case app
    case claude
    case codex
    case cursor
    /// A portable Beet Code task bundle that was explicitly rebound to a
    /// user-selected workspace during import.
    case bundle

    var label: String {
        switch self {
        case .app: "Vamp Assistant"
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .bundle: "Vamp Assistant bundle"
        }
    }

    var systemImage: String {
        switch self {
        case .app: "hammer"
        case .claude: "sparkle"
        case .codex: "terminal"
        case .cursor: "cursorarrow.rays"
        case .bundle: "shippingbox.fill"
        }
    }
}

struct SessionRecord: Codable, Identifiable, Sendable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var workspacePath: String
    var modelID: String
    var messages: [SessionMessage]
    var checkpoints: [SessionCheckpoint]
    /// Which app/agent this session originated from. Absent on records
    /// written before imports existed — those are `.app`.
    var source: SessionSource
    /// Optional schema version. Absent on records written by the original
    /// store — those are v1 and migrated on next save.
    var schemaVersion: Int?
    /// The Codex app-server thread backing an account-authenticated session.
    /// It is intentionally just an opaque server id; authentication remains
    /// owned by the local Codex process.
    var codexThreadID: String?
    /// Native dynamic tools registered when the Codex thread was created.
    /// App-server tool registration is thread-scoped, so a changed set forces
    /// a fresh thread while preserving the visible Beet Code conversation.
    var codexDynamicToolNames: [String]?

    static let currentSchemaVersion = 4

    init(
        id: UUID, title: String, createdAt: Date, updatedAt: Date,
        workspacePath: String, modelID: String, messages: [SessionMessage],
        checkpoints: [SessionCheckpoint], source: SessionSource = .app,
        schemaVersion: Int? = nil,
        codexThreadID: String? = nil,
        codexDynamicToolNames: [String]? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.workspacePath = workspacePath
        self.modelID = modelID
        self.messages = messages
        self.checkpoints = checkpoints
        self.source = source
        self.schemaVersion = schemaVersion
        self.codexThreadID = codexThreadID
        self.codexDynamicToolNames = codexDynamicToolNames
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        workspacePath = try container.decode(String.self, forKey: .workspacePath)
        modelID = try container.decode(String.self, forKey: .modelID)
        messages = try container.decode([SessionMessage].self, forKey: .messages)
        checkpoints = try container.decode([SessionCheckpoint].self, forKey: .checkpoints)
        source = try container.decodeIfPresent(SessionSource.self, forKey: .source) ?? .app
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
        codexThreadID = try container.decodeIfPresent(String.self, forKey: .codexThreadID)
        codexDynamicToolNames = try container.decodeIfPresent(
            [String].self, forKey: .codexDynamicToolNames)
    }
}

/// Symmetric encryption for session payloads using a Keychain-held local key.
/// Payload format: magic "LFS1" + nonce(12) + AES-GCM sealed box.
enum SessionCrypto {

    private static let magic = Data([0x4C, 0x46, 0x53, 0x31])  // "LFS1"
    private static let keychainService = "com.beetcode.session-key"
    private static let keychainAccount = "local"

    // The Keychain key is read ONCE and cached in memory: at launch the
    // session store decrypts every session file, and each raw SecItem access
    // can trigger a keychain password prompt on an ad-hoc-signed build.
    private static let keyCacheLock = NSLock()
    // Serialize the first Keychain read as well as the in-memory cache. Two
    // concurrent session loads must not both ask securityd for the same key.
    private static let keyReadLock = NSLock()
    // All access happens under keyCacheLock.
    private static nonisolated(unsafe) var cachedKey: SymmetricKey?
    private static nonisolated(unsafe) var nonInteractiveReadFailed = false
    /// Test seam: bypass the Keychain entirely (tests must be deterministic —
    //  and ad-hoc re-signs make Keychain ACLs re-prompt, which blocks).
    static nonisolated(unsafe) var overrideKey: SymmetricKey?

    static var isAvailable: Bool {
        (try? key(interactionAllowed: false)) != nil
    }

    static func encrypt(_ payload: Data) -> Data? {
        guard let key = try? key(interactionAllowed: false) else { return nil }
        do {
            let nonce = AES.GCM.Nonce()
            let sealed = try AES.GCM.seal(payload, using: key, nonce: nonce)
            var box = magic
            box.append(nonce.withUnsafeBytes { Data($0) })
            box.append(sealed.ciphertext)
            box.append(sealed.tag)
            return box
        } catch {
            return nil
        }
    }

    static func decrypt(_ data: Data) -> Data? {
        // LFS1 + 12-byte nonce + at least a 16-byte GCM tag. The old guard
        // only checked the nonce, so a 17–31 byte truncated file trapped in
        // the ciphertext range instead of failing closed.
        guard data.count >= magic.count + 12 + 16,
              data.prefix(magic.count) == magic,
              let key = try? key(interactionAllowed: false)
        else { return nil }
        do {
            var offset = data.startIndex + magic.count
            let nonceData = data[offset..<(offset + 12)]
            offset += 12
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let tagStart = data.endIndex - 16
            let ciphertext = data[offset..<tagStart]
            let tag = data[tagStart...]
            let sealed = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(sealed, using: key)
        } catch {
            return nil
        }
    }

    /// True when the last non-interactive key read failed because the
    /// Keychain wants user authorization (ad-hoc re-signed builds re-prompt
    /// after every binary change). Lets the UI offer one bounded interactive
    /// retry instead of hanging on a prompt nobody can see.
    private static nonisolated(unsafe) var needsInteractiveUnlockState = false

    static var needsInteractiveUnlock: Bool {
        keyCacheLock.lock()
        defer { keyCacheLock.unlock() }
        return needsInteractiveUnlockState
    }

    private static func setNeedsInteractiveUnlock(_ value: Bool) {
        keyCacheLock.lock()
        needsInteractiveUnlockState = value
        keyCacheLock.unlock()
    }

    /// One-time interactive unlock. MUST run where a Keychain prompt can
    /// actually be seen (the app's main window); caches the key on success.
    @discardableResult
    static func unlockInteractively() -> Bool {
        if (try? key(interactionAllowed: true)) != nil {
            setNeedsInteractiveUnlock(false)
            SessionStore.shared.retryPendingSaves()
            return true
        }
        return false
    }

    /// - Parameter interactionAllowed: false = never block on a Keychain
    ///   authorization dialog (skip-UI read, fail fast); true = the prompt may
    ///   appear (interactive contexts only).
    private static func key(interactionAllowed: Bool) throws -> SymmetricKey {
        // Test seam: deterministic key, no Keychain.
        if let override = overrideKey { return override }
        // Under the XCTest runner, Keychain ACLs are unreliable (ad-hoc
        // re-signs re-prompt invisibly and hang the suite) and tests must be
        // deterministic: self-install a process-local key the first time it
        // is needed. Never active outside the test runner. Detection covers
        // both the xcodebuild test host (XCTest injected via the bundle) and
        // the standalone `xcrun xctest` runner (no configuration-file env
        // var there, but XCTest.framework is always loaded when tests run).
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil {
            let testKey = SymmetricKey(size: .bits256)
            overrideKey = testKey
            return testKey
        }
        keyReadLock.lock()
        defer { keyReadLock.unlock() }
        // Fast path: reuse the cached key (no keychain access).
        keyCacheLock.lock()
        if let cached = cachedKey {
            keyCacheLock.unlock()
            return cached
        }
        if !interactionAllowed, nonInteractiveReadFailed {
            keyCacheLock.unlock()
            throw SessionCryptoError.keyStorageFailed(errSecInteractionNotAllowed)
        }
        keyCacheLock.unlock()

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if !interactionAllowed {
            // Fail fast instead of blocking on an invisible authorization
            // prompt — a hang here froze the whole app at launch.
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        }
        var item: CFTypeRef?
        let status = Keychain.withAuthenticationUI(interactionAllowed) {
            SecItemCopyMatching(query as CFDictionary, &item)
        }
        if status == errSecSuccess, let data = item as? Data, data.count == 32 {
            let key = SymmetricKey(data: data)
            keyCacheLock.lock()
            cachedKey = key
            keyCacheLock.unlock()
            setNeedsInteractiveUnlock(false)
            return key
        }
        if status == errSecInteractionNotAllowed {
            keyCacheLock.lock()
            nonInteractiveReadFailed = true
            keyCacheLock.unlock()
            setNeedsInteractiveUnlock(true)
            throw SessionCryptoError.keyStorageFailed(status)
        }
        if status == errSecItemNotFound {
            if hasExistingSessionFiles() {
                // A missing key with existing ciphertext means the designated
                // requirement changed. Minting a new key would orphan every chat.
                setNeedsInteractiveUnlock(true)
                throw SessionCryptoError.keyStorageFailed(status)
            }
            var newKey = Data(count: 32)
            let result = newKey.withUnsafeMutableBytes { buffer in
                SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
            }
            guard result == errSecSuccess else {
                throw SessionCryptoError.keyGenerationFailed
            }
            let addQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecValueData as String: newKey,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let addStatus = Keychain.withAuthenticationUI(false) {
                SecItemAdd(addQuery as CFDictionary, nil)
            }
            guard addStatus == errSecSuccess else {
                throw SessionCryptoError.keyStorageFailed(addStatus)
            }
            let key = SymmetricKey(data: newKey)
            keyCacheLock.lock()
            cachedKey = key
            keyCacheLock.unlock()
            return key
        }
        keyCacheLock.lock()
        nonInteractiveReadFailed = true
        keyCacheLock.unlock()
        throw SessionCryptoError.keyStorageFailed(status)
    }

    private static func hasExistingSessionFiles() -> Bool {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeetCode/Sessions", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.contains { $0.hasSuffix(".session") }
    }

    /// Test seam — clears the in-memory key cache.
    static func resetCache() {
        keyCacheLock.lock()
        cachedKey = nil
        nonInteractiveReadFailed = false
        keyCacheLock.unlock()
    }

    enum SessionCryptoError: Error {
        case keyGenerationFailed
        case keyStorageFailed(OSStatus)
    }
}

/// JSON-file-backed session persistence under Application Support/BeetCode.
/// The browsing fields of a saved session, without its transcript. Lists and
/// workspace lookups read these; a full record is decoded only for the few
/// sessions that are shown in detail.
struct SessionSummary: Sendable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let workspacePath: String
    let source: SessionSource
    let messageCount: Int

    init(_ record: SessionRecord) {
        id = record.id
        title = record.title
        createdAt = record.createdAt
        updatedAt = record.updatedAt
        workspacePath = record.workspacePath
        source = record.source
        messageCount = record.messages.count
    }
}

/// Sessions are encrypted with a Keychain-held key; the sessions directory
/// is additionally chmod 0700 as defense in depth.
final class SessionStore: @unchecked Sendable {

    enum SaveError: Error, LocalizedError, Sendable, Equatable {
        case encodingFailed(String)
        case encryptionUnavailable
        case writeFailed(String)
        case permissionsFailed(String)

        var errorDescription: String? {
            switch self {
            case .encodingFailed(let detail):
                "The conversation could not be encoded: \(detail)"
            case .encryptionUnavailable:
                "The conversation encryption key is unavailable. Unlock Vamp Assistant's Keychain item and retry."
            case .writeFailed(let detail):
                "The encrypted conversation could not be written: \(detail)"
            case .permissionsFailed(let detail):
                "The conversation was written, but its private file permissions could not be secured: \(detail)"
            }
        }
    }

    static let shared = SessionStore()

    private let lock = NSLock()
    /// Failed saves remain in memory so a successful Keychain unlock or a
    /// later explicit retry can persist them without ever falling back to
    /// plaintext on disk.
    private var pendingSaves: [UUID: SessionRecord] = [:]
    /// Bumped on delete so a save that finishes after delete cannot recreate the file.
    private var saveGenerations: [UUID: UInt64] = [:]

    /// Test seam: redirects the sessions directory away from the real
    /// Application Support folder.
    var overrideSessionsDir: URL?

    private var sessionsDir: URL {
        if let override = overrideSessionsDir {
            try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeetCode/Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    private func url(for id: UUID) -> URL {
        sessionsDir.appendingPathComponent("\(id.uuidString).session")
    }

    /// The session the user was working in last; nil when none or invalid.
    var currentSessionID: UUID? {
        get { AppPreferencesStore.shared.current.lastSessionID }
        set {
            var preferences = AppPreferencesStore.shared.current
            preferences.lastSessionID = newValue
            AppPreferencesStore.shared.save(preferences)
        }
    }

    // MARK: Persistence

    @discardableResult
    func save(_ record: SessionRecord) -> Result<Void, SaveError> {
        var record = record
        record.schemaVersion = SessionRecord.currentSchemaVersion
        // Bounded retention: sensitive command output and arguments are
        // redacted and oversized tool results are truncated before writing.
        record.messages = Self.redactAndBound(record.messages)
        let target = url(for: record.id)
        lock.lock()
        let generation = saveGenerations[record.id] ?? 0
        // Supersession guard: once a newer version of this record has been
        // submitted, an older one (typically a retry from pendingSaves) must
        // not overwrite it.
        if let newest = newestSaveStamp[record.id], newest > record.updatedAt {
            lock.unlock()
            return .success(())
        }
        newestSaveStamp[record.id] = record.updatedAt
        lock.unlock()
        // Encrypt + write OUTSIDE the store lock: encryption can block on
        // Keychain/securityd IPC, and holding the lock across it deadlocks
        // every concurrent load().
        let data: Data
        do {
            data = try JSONEncoder().encode(record)
        } catch {
            return rememberFailedSave(record, error: .encodingFailed(error.localizedDescription))
        }
        guard let payload = SessionCrypto.encrypt(data) else {
            return rememberFailedSave(record, error: .encryptionUnavailable)
        }
        do {
            try payload.write(to: target, options: .atomic)
        } catch {
            return rememberFailedSave(record, error: .writeFailed(error.localizedDescription))
        }
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch {
            return rememberFailedSave(record, error: .permissionsFailed(error.localizedDescription))
        }
        lock.lock()
        if (saveGenerations[record.id] ?? 0) != generation {
            lock.unlock()
            try? FileManager.default.removeItem(at: target)
            return .success(())
        }
        pendingSaves.removeValue(forKey: record.id)
        lock.unlock()
        // Update the browsing snapshot in place instead of dropping it: a
        // save during a chat must not force the next list/popover open to
        // re-decrypt the whole library.
        updateCache(with: record)
        return .success(())
    }

    /// Newest `updatedAt` submitted per record; blocks older retries from
    /// overwriting a newer save. Guarded by `lock`.
    private var newestSaveStamp: [UUID: Date] = [:]

    var pendingSaveCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingSaves.count
    }

    /// Retries the latest in-memory version of every failed record. Successful
    /// writes remove themselves from the queue; failures remain retryable.
    @discardableResult
    func retryPendingSaves() -> [UUID: Result<Void, SaveError>] {
        lock.lock()
        let snapshot = pendingSaves
        lock.unlock()
        return snapshot.mapValues { save($0) }
    }

    private func rememberFailedSave(
        _ record: SessionRecord,
        error: SaveError
    ) -> Result<Void, SaveError> {
        lock.lock()
        if let existing = pendingSaves[record.id], existing.updatedAt > record.updatedAt {
            // Keep the newest failed version; an older retry must not replace it.
        } else {
            pendingSaves[record.id] = record
        }
        lock.unlock()
        return .failure(error)
    }

    func load(id: UUID) -> SessionRecord? {
        // File IO + decrypt outside the lock (same rationale as save()).
        guard let data = try? Data(contentsOf: url(for: id)) else { return nil }
        if let decrypted = SessionCrypto.decrypt(data),
           let record = try? JSONDecoder().decode(SessionRecord.self, from: decrypted) {
            lock.lock()
            defer { lock.unlock() }
            return migrateIfNeeded(record)
        }
        if let record = try? JSONDecoder().decode(SessionRecord.self, from: data) {
            // Legacy plaintext: re-save encrypted on next save; decode now.
            return migrateIfNeeded(record)
        }
        return nil
    }

    func loadAll() -> [SessionRecord] {
        // Snapshot filenames under the lock, then do file IO + Keychain-backed
        // decryption OUTSIDE it. Holding the lock across decrypt could deadlock
        // any concurrent save() when a Keychain authorization prompt blocks
        // (ad-hoc re-signed builds re-prompt on every binary change).
        let dir = sessionsDir
        let names: [String]
        lock.lock()
        names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        lock.unlock()
        return names
            .filter { $0.hasSuffix(".session") }
            .compactMap { name in
                guard UUID(uuidString: String(name.dropLast(".session".count))) != nil
                else { return nil }
                let url = dir.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url) else { return nil }
                if let decrypted = SessionCrypto.decrypt(data),
                   let record = try? JSONDecoder().decode(SessionRecord.self, from: decrypted) {
                    return migrateIfNeeded(record)
                }
                return try? JSONDecoder().decode(SessionRecord.self, from: data)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func delete(_ record: SessionRecord) {
        lock.lock()
        saveGenerations[record.id] = (saveGenerations[record.id] ?? 0) &+ 1
        pendingSaves.removeValue(forKey: record.id)
        summaryGeneration &+= 1
        summaryCache?[record.id] = nil
        lock.unlock()
        try? FileManager.default.removeItem(at: url(for: record.id))
        // Release the tree pins this session created. Best-effort and outside
        // the store lock: a moved workspace or missing git must never block
        // deletion, and a slow git must not stall concurrent saves/loads.
        GitCheckpointer.prunePins(
            checkpoints: record.checkpoints, workspacePath: record.workspacePath)
    }

    /// Records whose last save failed and are still retryable in memory. The
    /// checkpoint-ref sweep keeps their pins alive.
    var pendingRecords: [SessionRecord] {
        lock.lock()
        defer { lock.unlock() }
        return Array(pendingSaves.values)
    }

    /// Browsing summaries of every saved session, keyed by id. Lists and the
    /// workspace digest read these instead of decoding transcripts. Built on
    /// first use, then kept current by save() and delete(). Nothing expires on
    /// a timer, so a warm list never re-decrypts the library, and the index
    /// holds no transcripts, so its size does not grow with message history.
    private var summaryCache: [UUID: SessionSummary]?
    /// Bumped by every save and delete. A build that raced with one is
    /// returned to its caller but not kept.
    private var summaryGeneration: UInt64 = 0

    /// Summaries of every saved session. The first call decodes each file once;
    /// later calls read the warm index.
    func summaries() -> [SessionSummary] {
        lock.lock()
        if let cache = summaryCache {
            lock.unlock()
            return Array(cache.values)
        }
        let generation = summaryGeneration
        lock.unlock()
        let built = buildSummaries()
        lock.lock()
        if summaryCache == nil, summaryGeneration == generation {
            summaryCache = built
        }
        lock.unlock()
        return Array(built.values)
    }

    /// Decodes every session file once, keeping only its summary. Each record
    /// is released as soon as its summary is taken.
    private func buildSummaries() -> [UUID: SessionSummary] {
        let dir = sessionsDir
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var built: [UUID: SessionSummary] = [:]
        for name in names where name.hasSuffix(".session") {
            guard UUID(uuidString: String(name.dropLast(".session".count))) != nil,
                  let data = try? Data(contentsOf: dir.appendingPathComponent(name))
            else { continue }
            let decoded: SessionRecord?
            if let decrypted = SessionCrypto.decrypt(data),
               let record = try? JSONDecoder().decode(SessionRecord.self, from: decrypted) {
                decoded = record
            } else {
                decoded = try? JSONDecoder().decode(SessionRecord.self, from: data)
            }
            if let decoded { built[decoded.id] = SessionSummary(decoded) }
        }
        return built
    }

    /// Fold one saved record into the browsing snapshot, keeping it warm.
    private func updateCache(with record: SessionRecord) {
        lock.lock()
        summaryGeneration &+= 1
        summaryCache?[record.id] = SessionSummary(record)
        lock.unlock()
    }

    /// The newest `limit` conversations, decoded straight from disk without
    /// decrypting the whole library. File modification dates order the list,
    /// so a history popover stays instant even with hundreds of sessions.
    func recent(limit: Int) -> [SessionRecord] {
        let dir = sessionsDir
        let entries: [(url: URL, modified: Date)] = {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            return names.compactMap { name in
                guard name.hasSuffix(".session"),
                      UUID(uuidString: String(name.dropLast(".session".count))) != nil
                else { return nil }
                let url = dir.appendingPathComponent(name)
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                return (url, modified)
            }
            .sorted { $0.modified > $1.modified }
            .prefix(max(1, limit))
            .map { $0 }
        }()
        return entries.compactMap { entry in
            guard let data = try? Data(contentsOf: entry.url) else { return nil }
            if let decrypted = SessionCrypto.decrypt(data),
               let record = try? JSONDecoder().decode(SessionRecord.self, from: decrypted) {
                return migrateIfNeeded(record)
            }
            return try? JSONDecoder().decode(SessionRecord.self, from: data)
        }
    }

    /// Drops the summary index. The next summaries() call rebuilds it from
    /// disk; tests use this to force a rebuild after a write that bypassed save().
    func invalidateCache() {
        lock.lock()
        summaryCache = nil
        summaryGeneration &+= 1
        lock.unlock()
    }

    /// True when the session's workspace binding still exists on disk.
    func validateWorkspaceBinding(_ record: SessionRecord) -> Bool {
        // An empty binding is intentional for project-free chat sessions.
        // These conversations never receive a synthetic user workspace.
        if record.workspacePath.isEmpty { return true }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: record.workspacePath, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: Migration

    private func migrateIfNeeded(_ record: SessionRecord) -> SessionRecord {
        // v1 → current: nothing structural changed yet; the version field is
        // stamped on next save. Future migrations branch here.
        record
    }

    // MARK: Redaction

    /// Scrubs obvious credentials from tool calls/results and bounds the size
    /// of persisted tool outputs.
    static func redactAndBound(_ messages: [SessionMessage], maxToolResultBytes: Int = 16_384) -> [SessionMessage] {
        messages.map { message in
            guard message.role == .toolCall || message.role == .toolResult else { return message }
            var scrubbed = message
            scrubbed.content = redact(message.content)
            if scrubbed.content.utf8.count > maxToolResultBytes {
                scrubbed.content = String(scrubbed.content.prefix(maxToolResultBytes))
                    + "\n…[truncated for persistence]…"
            }
            return scrubbed
        }
    }

    static func redact(_ text: String) -> String {
        var result = text
        for pattern in Self.secretPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                result = regex.stringByReplacingMatches(
                    in: result, range: NSRange(result.startIndex..., in: result),
                    withTemplate: "[redacted]")
            }
        }
        return result
    }

    private static let secretPatterns: [String] = [
        // Hugging Face tokens.
        "hf_[A-Za-z0-9]{10,}",
        // GitHub tokens.
        "ghp_[A-Za-z0-9]{20,}",
        "github_pat_[A-Za-z0-9_]{20,}",
        // Slack tokens.
        "xox[baprs]-[A-Za-z0-9-]{10,}",
        // Generic API keys.
        "sk-[A-Za-z0-9]{16,}",
        "AKIA[0-9A-Z]{16}",
        // Bearer headers.
        "(?i)bearer\\s+[A-Za-z0-9._~+/=-]{16,}",
        // Authorization lines.
        "(?i)authorization:\\s*[^\\n]{6,}",
    ]
}
