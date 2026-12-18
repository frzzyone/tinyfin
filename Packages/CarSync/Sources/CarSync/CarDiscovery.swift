import Foundation
#if canImport(Network)
import Network


/// Where the car box might be, beyond the hotspot: what Bonjour finds (`_tboxdrop._tcp`), and every
/// address of the Wi-Fi network the phone is on (for a network that drops Bonjour).
public enum CarDiscovery {
    /// Boxes Bonjour finds within `timeout`, as http://<IPv4>:<port>/.
    public static func browse(timeout: TimeInterval = 1.5) async -> [URL] {
        let endpoints = await bonjourEndpoints(timeout: timeout)
        return await withTaskGroup(of: URL?.self) { group in
            for endpoint in endpoints { group.addTask { await resolve(endpoint) } }
            var urls: [URL] = []
            for await url in group { if let url { urls.append(url) } }
            return urls
        }
    }

    /// Every other address of the Wi-Fi network's /24 (not the hotspot's, probed on its own).
    public static func wifiSubnet() -> [URL] {
        guard let own = wifiAddress() else { return [] }
        return CarClient.subnetHosts(own: own).map { CarClient.baseURL(host: $0) }
    }

    // MARK: Bonjour

    private static func bonjourEndpoints(timeout: TimeInterval) async -> [NWEndpoint] {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: CarClient.serviceType, domain: nil), using: .tcp)
        let found = Collected<NWEndpoint>()
        browser.browseResultsChangedHandler = { results, _ in found.set(results.map(\.endpoint)) }
        browser.start(queue: DispatchQueue(label: "app.tinyjellyfin.car.browse"))
        try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
        browser.cancel()
        return found.values
    }

    /// The service's IPv4 address and port, by connecting to it (Bonjour gives a name).
    private static func resolve(_ endpoint: NWEndpoint) async -> URL? {
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: endpoint, using: parameters)
        let once = Collected<URL?>()
        return await withCheckedContinuation { continuation in
            let finish: (URL?) -> Void = { url in
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(returning: url)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint,
                       case let .ipv4(address) = host {
                        let text = "\(address)".split(separator: "%").first.map(String.init) ?? "\(address)"
                        finish(CarClient.baseURL(host: text, port: Int(port.rawValue)))
                    } else {
                        finish(nil)
                    }
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "app.tinyjellyfin.car.resolve"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { finish(nil) }
        }
    }

    // MARK: Wi-Fi address

    /// The phone's IPv4 address on Wi-Fi (`en0`), if it has one.
    public static func wifiAddress(interface: String = "en0") -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: item.ifa_name) == interface else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(cString: host)
        }
        return nil
    }
}

/// A value shared with Network's callback queues.
private final class Collected<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []
    private var claimed = false

    var values: [Value] { lock.withLock { stored } }
    func set(_ values: [Value]) { lock.withLock { stored = values } }
    /// True the first time only.
    func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
}
#endif
