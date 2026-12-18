#if canImport(Network)
import Foundation
import Network
import XCTest
@testable import CarSync

final class CarDiscoveryTests: XCTestCase {
    /// A listener advertising the box's service type is found and resolved to an IPv4 address and
    /// its port.
    func testBonjourFindsAnAdvertisedBox() async throws {
        let listener = try NWListener(using: .tcp)
        listener.service = NWListener.Service(name: "Tbox-test-\(UUID().uuidString.prefix(6))", type: CarClient.serviceType,
                                              txtRecord: NWTXTRecord(["api": "1", "boxId": String(repeating: "b", count: 32)]))
        listener.newConnectionHandler = { $0.start(queue: .global()); $0.cancel() }
        let ready = XCTestExpectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: DispatchQueue(label: "test.listener"))
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)

        var found: [URL] = []
        for _ in 0..<5 where !found.contains(where: { $0.port == Int(port) }) {
            found = await CarDiscovery.browse(timeout: 1.5)
        }
        let url = try XCTUnwrap(found.first { $0.port == Int(port) }, "found: \(found)")
        let host = try XCTUnwrap(url.host)
        XCTAssertEqual(host.split(separator: ".").count, 4, "an IPv4 address: \(host)")
    }

    func testWifiSubnetSkipsItself() {
        guard let own = CarDiscovery.wifiAddress() else { return }   // no Wi-Fi on this machine
        let urls = CarDiscovery.wifiSubnet()
        XCTAssertFalse(urls.contains { $0.host == own })
    }
}
#endif
