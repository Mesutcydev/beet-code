import Darwin
import Foundation
import Observation

struct DiscoveredVampMac: Identifiable, Equatable {
    let id: String
    let name: String
    let host: String
    let port: Int
    let isTLS: Bool
    let tlsFingerprint: String?
    let hostID: String?

    var pairingAddress: String {
        let scheme = isTLS ? "https" : "http"
        var url = "\(scheme)://\(host):\(port)/"
        var params: [String] = []
        if let tlsFingerprint, !tlsFingerprint.isEmpty {
            params.append("fp=\(tlsFingerprint)")
        }
        if let hostID, !hostID.isEmpty {
            params.append("hid=\(hostID)")
        }
        if !params.isEmpty {
            url += "?" + params.joined(separator: "&")
        }
        return url
    }

    var baseURL: URL? {
        URL(string: "\(isTLS ? "https" : "http")://\(host):\(port)")
    }
}

/// Discovers nearby Macs running Vamp Assistant via Bonjour (`_vamp._tcp`).
///
/// Bonjour NEVER carries the pairing code — users still scan the QR code or
/// enter the 6-digit code shown on the Mac. Discovery simply removes manual IP
/// entry on local Wi-Fi and allows paired devices to follow DHCP IP changes.
@MainActor
@Observable
final class RemoteBonjourBrowser: NSObject {
    private(set) var discovered: [DiscoveredVampMac] = []
    private(set) var isSearching = false

    private var browser: NetServiceBrowser?
    private var resolving: [NetService] = []
    private var resolvedByServiceName: [String: DiscoveredVampMac] = [:]

    func start() {
        guard !isSearching else { return }
        let next = NetServiceBrowser()
        next.delegate = self
        next.schedule(in: .main, forMode: .common)
        next.searchForServices(ofType: "_vamp._tcp.", inDomain: "local.")
        browser = next
        isSearching = true
    }

    func stop() {
        browser?.stop()
        browser?.delegate = nil
        browser = nil
        for service in resolving {
            service.stop()
            service.delegate = nil
        }
        resolving.removeAll()
        isSearching = false
    }

    private func publish() {
        discovered = resolvedByServiceName.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    nonisolated private static func ipv4Address(from addresses: [Data]?) -> String? {
        guard let addresses else { return nil }
        for data in addresses {
            let address: String? = data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress,
                      raw.count >= MemoryLayout<sockaddr_in>.size else { return nil }
                let sa = base.assumingMemoryBound(to: sockaddr.self)
                guard sa.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
                var addr = base.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(buffer.count)) != nil else {
                    return nil
                }
                return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            if let address, !address.isEmpty, !address.hasPrefix("169.254.") {
                return address
            }
        }
        return nil
    }

    nonisolated private static func txtDictionary(from data: Data?) -> [String: String] {
        guard let data else { return [:] }
        let raw = NetService.dictionary(fromTXTRecord: data)
        var result: [String: String] = [:]
        for (key, value) in raw {
            if let text = String(data: value, encoding: .utf8) {
                result[key] = text
            }
        }
        return result
    }
}

private struct UncheckedNetServiceBox: @unchecked Sendable {
    let service: NetService
}

extension RemoteBonjourBrowser: NetServiceBrowserDelegate {
    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        let box = UncheckedNetServiceBox(service: service)
        MainActor.assumeIsolated {
            let service = box.service
            service.delegate = self
            service.schedule(in: .main, forMode: .common)
            self.resolving.append(service)
            service.resolve(withTimeout: 5)
        }
    }

    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didRemove service: NetService,
        moreComing: Bool
    ) {
        let name = service.name
        MainActor.assumeIsolated {
            self.resolvedByServiceName.removeValue(forKey: name)
            self.publish()
        }
    }
}

extension RemoteBonjourBrowser: NetServiceDelegate {
    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let serviceName = sender.name
        let port = sender.port
        let txt = Self.txtDictionary(from: sender.txtRecordData())
        let ip = Self.ipv4Address(from: sender.addresses)
        MainActor.assumeIsolated {
            guard let ip, port > 0 else { return }
            let fp = txt["fp"]
            let hostID = txt["hid"]
            let displayName = (txt["name"]?.isEmpty == false) ? txt["name"]! : serviceName
            let item = DiscoveredVampMac(
                id: hostID ?? "\(ip):\(port)",
                name: displayName,
                host: ip,
                port: port,
                isTLS: !(fp ?? "").isEmpty,
                tlsFingerprint: fp,
                hostID: hostID)
            self.resolvedByServiceName[serviceName] = item
            self.publish()
        }
    }
}
