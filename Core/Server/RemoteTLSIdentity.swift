import CryptoKit
import Foundation
import Security

/// Per-host self-signed P-256 TLS identity for Vamp Assistant's encrypted
/// Remote Sessions listener.
///
/// The private key and certificate are persisted as a `0600` PKCS#12 bundle
/// under `~/Library/Application Support/BeetCode/` so the host's SHA-256
/// certificate fingerprint stays stable across Mac restarts and paired iPhones
/// keep verifying the exact pinned certificate without re-pairing.
struct RemoteTLSIdentity: @unchecked Sendable {
    let secIdentity: sec_identity_t
    let certificateDER: Data
    /// 43-character base64url-encoded SHA-256 digest of `certificateDER`.
    let fingerprint: String
    /// Stable per-Mac identifier published in Bonjour TXT records so paired
    /// iOS clients can automatically follow DHCP IP changes.
    let hostID: String

    enum IdentityError: Error, LocalizedError {
        case generationFailed(String)
        case importFailed(OSStatus)
        case certificateMissing

        var errorDescription: String? {
            switch self {
            case .generationFailed(let detail): "Could not generate TLS identity: \(detail)"
            case .importFailed(let status): "Could not import TLS identity (OSStatus \(status))."
            case .certificateMissing: "TLS identity did not contain a leaf certificate."
            }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: RemoteTLSIdentity?
    private static let hostIDKey = "vamp.remote.hostID"
    private static let passphraseService = "com.beetcode.app.remote-tls"
    private static let passphraseAccount = "p12-passphrase"

    /// Returns a stable host UUID for Bonjour and pairing metadata.
    static func stableHostID() -> String {
        if let existing = UserDefaults.standard.string(forKey: hostIDKey), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: hostIDKey)
        return created
    }

    /// Loads or creates the process-cached host TLS identity.
    static func loadOrCreate(ephemeral: Bool = false) throws -> RemoteTLSIdentity {
        if !ephemeral, let existing = lock.withLock({ cached }) {
            return existing
        }
        let isTestHost = ephemeral || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let hostID = isTestHost ? UUID().uuidString.lowercased() : stableHostID()

        if isTestHost {
            let passphrase = randomPassphrase()
            let p12Data = try generatePKCS12(passphrase: passphrase, hostID: hostID)
            return try buildIdentity(from: p12Data, passphrase: passphrase, hostID: hostID)
        }

        let fileURL = identityFileURL()
        if let passphrase = loadPassphrase(),
           let existingData = try? Data(contentsOf: fileURL),
           let loaded = try? buildIdentity(from: existingData, passphrase: passphrase, hostID: hostID) {
            lock.withLock { cached = loaded }
            return loaded
        }

        let passphrase = loadPassphrase() ?? {
            let generated = randomPassphrase()
            savePassphrase(generated)
            return generated
        }()
        let p12Data = try generatePKCS12(passphrase: passphrase, hostID: hostID)
        try persistPKCS12(p12Data, to: fileURL)
        let created = try buildIdentity(from: p12Data, passphrase: passphrase, hostID: hostID)
        lock.withLock { cached = created }
        return created
    }

    /// Base64url-encoded SHA-256 fingerprint of a DER-encoded X.509 certificate.
    static func fingerprint(for certificateDER: Data) -> String {
        let digest = SHA256.hash(data: certificateDER)
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static let importLock = NSLock()

    private static func buildIdentity(
        from p12Data: Data,
        passphrase: String,
        hostID: String
    ) throws -> RemoteTLSIdentity {
        let (status, rawItems): (OSStatus, CFArray?) = importLock.withLock {
            var items: CFArray?
            let options: [String: Any] = [
                kSecImportExportPassphrase as String: passphrase,
                kSecImportToMemoryOnly as String: kCFBooleanTrue as Any,
            ]
            let code = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &items)
            return (code, items)
        }
        guard status == errSecSuccess,
              let items = rawItems as? [[String: Any]],
              let rawIdentity = items.first(where: { $0[kSecImportItemIdentity as String] != nil })?[kSecImportItemIdentity as String] else {
            throw IdentityError.importFailed(status)
        }
        let identity = rawIdentity as! SecIdentity
        var certRef: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(identity, &certRef)
        guard certStatus == errSecSuccess, let certRef else {
            throw IdentityError.certificateMissing
        }
        guard let secIdentity = sec_identity_create(identity) else {
            throw IdentityError.certificateMissing
        }
        let der = SecCertificateCopyData(certRef) as Data
        return RemoteTLSIdentity(
            secIdentity: secIdentity,
            certificateDER: der,
            fingerprint: fingerprint(for: der),
            hostID: hostID)
    }

    private static func generatePKCS12(passphrase: String, hostID: String) throws -> Data {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vamp-tls-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyPath = tempDir.appendingPathComponent("host.key").path
        let certPath = tempDir.appendingPathComponent("host.crt").path
        let p12Path = tempDir.appendingPathComponent("host.p12").path
        let passFile = tempDir.appendingPathComponent("pass.txt")
        try Data(passphrase.utf8).write(to: passFile, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: passFile.path)

        let shortID = String(hostID.prefix(12))
        try runOpenSSL(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", keyPath], in: tempDir)
        try runOpenSSL([
            "req", "-new", "-x509", "-sha256",
            "-key", keyPath,
            "-out", certPath,
            "-days", "3650",
            "-subj", "/CN=Vamp Assistant \(shortID)",
        ], in: tempDir)
        try runOpenSSL([
            "pkcs12", "-export",
            "-name", "Vamp Assistant \(shortID)",
            "-inkey", keyPath,
            "-in", certPath,
            "-out", p12Path,
            "-passout", "file:\(passFile.path)",
        ], in: tempDir)

        return try Data(contentsOf: URL(fileURLWithPath: p12Path))
    }

    private static func runOpenSSL(_ arguments: [String], in directory: URL) throws {
        let result = try ShellRunner.runProcess(
            executable: "/usr/bin/openssl",
            arguments: arguments,
            workingDirectory: directory,
            timeout: 10)
        guard result.exitCode == 0 else {
            throw IdentityError.generationFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func identityFileURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeetCode", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("remote-tls-identity.p12")
    }

    private static func persistPKCS12(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func randomPassphrase() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255, using: &rng) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func loadPassphrase() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: passphraseService,
            kSecAttrAccount as String: passphraseAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    private static func savePassphrase(_ passphrase: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: passphraseService,
            kSecAttrAccount as String: passphraseAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var insert = query
        insert[kSecValueData as String] = Data(passphrase.utf8)
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        _ = SecItemAdd(insert as CFDictionary, nil)
    }
}
