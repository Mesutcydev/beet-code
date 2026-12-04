import CryptoKit
import Foundation
import Security

/// Strict fail-closed TLS 1.3 certificate-pinning delegate and redirect blocker
/// for `RemoteAPIClient`.
///
/// Paired Macs present a self-signed P-256 certificate whose 43-character
/// base64url SHA-256 leaf fingerprint is embedded in the one-time pairing QR
/// code (`fp=`). Every HTTPS request, SSE stream, and H.264 stream verifies
/// the server's leaf certificate against that exact pinned digest in constant
/// time, rejecting any MITM or mismatched host immediately.
final class RemoteTLSPinningDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    let expectedFingerprint: String?

    init(expectedFingerprint: String?) {
        let trimmed = expectedFingerprint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.expectedFingerprint = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // The paired Mac never redirects API calls. Refusing redirects stops
        // URLSession from replaying bearer tokens to an unpaired host.
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let expected = expectedFingerprint else {
            // No pin configured: fall back to standard Apple CA trust validation
            // (so unpinned self-signed certificates are rejected).
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard Self.matchesPinnedFingerprint(trust: trust, expected: expected) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    static func matchesPinnedFingerprint(trust: SecTrust, expected: String) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return false }
        let der = SecCertificateCopyData(leaf) as Data
        let actual = fingerprint(for: der)
        return constantTimeEqual(actual, expected)
    }

    /// Base64url-encoded SHA-256 digest of a DER X.509 certificate (matches macOS `RemoteTLSIdentity`).
    static func fingerprint(for certificateDER: Data) -> String {
        let digest = SHA256.hash(data: certificateDER)
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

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
}

/// Caches pinned `URLSession` triplets per certificate fingerprint so keep-alive
/// sockets stay warm without leaking sessions across requests.
enum RemotePinnedSessionPool {
    struct Bundle: @unchecked Sendable {
        let api: URLSession
        let control: URLSession
        let stream: URLSession
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Bundle] = [:]

    static func bundle(for fingerprint: String?) -> Bundle {
        let key = fingerprint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return lock.withLock {
            if let existing = cache[key] { return existing }
            let delegate = RemoteTLSPinningDelegate(expectedFingerprint: key.isEmpty ? nil : key)

            let apiConfig = URLSessionConfiguration.ephemeral
            apiConfig.httpMaximumConnectionsPerHost = 6
            apiConfig.timeoutIntervalForRequest = 30
            apiConfig.timeoutIntervalForResource = 45
            apiConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            apiConfig.waitsForConnectivity = true

            let controlConfig = URLSessionConfiguration.ephemeral
            controlConfig.httpMaximumConnectionsPerHost = 1
            controlConfig.timeoutIntervalForRequest = 2
            controlConfig.timeoutIntervalForResource = 15
            controlConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            controlConfig.waitsForConnectivity = false

            let streamConfig = URLSessionConfiguration.ephemeral
            streamConfig.timeoutIntervalForRequest = 24 * 60 * 60
            streamConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            streamConfig.waitsForConnectivity = true

            let created = Bundle(
                api: URLSession(configuration: apiConfig, delegate: delegate, delegateQueue: nil),
                control: URLSession(configuration: controlConfig, delegate: delegate, delegateQueue: nil),
                stream: URLSession(configuration: streamConfig, delegate: delegate, delegateQueue: nil))
            cache[key] = created
            return created
        }
    }
}
