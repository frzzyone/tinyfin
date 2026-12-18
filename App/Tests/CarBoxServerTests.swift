import CarSync
import JellyfinKit
import XCTest
@testable import TinyJellyfin

/// The car sync end to end against the real box server from the tinybox project (its Mac harness),
/// not the stub. Opt-in: the server's code isn't in this repo. Build it there, then run with
///   TEST_RUNNER_CAR_BOX_CLASSES=<its build dir> TEST_RUNNER_CAR_BOX_JAVA=<java> xcodebuild test …
/// Skipped otherwise.
@MainActor
final class CarBoxServerTests: XCTestCase {
    var server: Process?
    var root: URL!
    var state: URL!
    var downloadsRoot: URL!
    var defaults: UserDefaults!
    var tokens: InMemoryTokenStore!
    var transfer: ImmediateTransfer!
    let port = 28765
    var account: CarAccount? = CarAccount(serverId: "https://jellyfin.example/", userId: "user")

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let classes = env["CAR_BOX_CLASSES"] else { throw XCTSkip("set TEST_RUNNER_CAR_BOX_CLASSES to run against the box server") }
        guard FileManager.default.fileExists(atPath: classes + "/local/tinyfin/car/core/Server.class") else {
            throw XCTSkip("no compiled box server in \(classes)")
        }
        let java = env["CAR_BOX_JAVA"] ?? "/opt/homebrew/opt/openjdk/bin/java"
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("car-box-\(UUID().uuidString)")
        root = temp.appendingPathComponent("root")
        state = temp.appendingPathComponent("state")
        downloadsRoot = temp.appendingPathComponent("downloads")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: java)
        process.arguments = ["-cp", classes, "local.tinyfin.car.core.Server", root.path, state.path, String(port), "0"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        server = process
        for _ in 0..<100 {
            if (try? await CarClient(baseURL: url).info(timeout: 0.3)) != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        defaults = UserDefaults(suiteName: "car-box-\(UUID().uuidString)")!
        tokens = InMemoryTokenStore()
        transfer = ImmediateTransfer()
    }

    override func tearDown() async throws {
        server?.terminate()
        server?.waitUntilExit()
        if let root { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    var url: URL { CarClient.baseURL(host: "127.0.0.1", port: port) }

    func hex(_ name: String) -> String {
        String((name.utf8.map { String(format: "%02x", $0) }.joined() + String(repeating: "0", count: 32)).prefix(32))
    }

    func onBox(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path)[.size] as? Int) ?? nil
    }

    func debug(_ what: String, _ body: [String: Any]) async throws {
        var request = URLRequest(url: url.appendingPathComponent("debug/" + what))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await URLSession.shared.data(for: request)
    }

    func boxState() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: state.appendingPathComponent("state.json"))) as! [String: Any]
    }

    func addDownload(_ name: String, to store: DownloadStore, videoBytes: Int = 20 << 20) throws {
        var subtitle = MediaStream(type: .subtitle, index: 3, codec: "subrip")
        subtitle.language = "eng"
        var record = download(hex(name), kind: .user)
        record.item.name = name
        record.item.runTimeTicks = 600 * 10_000_000
        record.item.mediaSources = [source(streams: [subtitle])]
        record.mediaFile = "media.ts"
        record.status = .done
        try store.save(record)
        try Data(count: videoBytes).write(to: store.file(record.id, "media.ts"))
        try Data(count: 64).write(to: store.file(record.id, "sub-3.srt"))
        try Data(count: 128).write(to: store.file(record.id, "poster.jpg"))
    }

    func makeModel(_ names: [String]) throws -> (CarSyncModel, Downloads) {
        let store = DownloadStore(root: downloadsRoot)
        for name in names { try addDownload(name, to: store) }
        let downloads = Downloads(store: store, server: { nil }, probe: { _ in (0, nil) })
        downloads.preferredLanguages = { [] }   // every subtitle track, whatever this machine's languages
        let model = CarSyncModel(downloads: downloads, tokens: tokens, defaults: defaults,
                                 account: { [unowned self] in self.account }, candidates: { [url] in [url] })
        model.transfer = transfer
        transfer.model = model
        return (model, downloads)
    }

    func pair(_ model: CarSyncModel) async throws {
        await model.sync(interactive: true)
        XCTAssertEqual(model.state, .needsPairing(pairing: false, problem: nil))
        await model.startPairing()
        let code = try String(contentsOf: state.appendingPathComponent("paircode"), encoding: .utf8)
        await model.pair(code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(model.state, .ready)
    }

    /// Until every video handed to the transfer has an answer.
    func settle(_ model: CarSyncModel) async {
        for _ in 0..<200 where !model.queuedIds.isEmpty {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testTheWholeRoundAgainstTheBoxServer() async throws {
        let (model, downloads) = try makeModel(["finch", "dune", "silo"])
        try await pair(model)
        await settle(model)

        // Everything arrived, named by Jellyfin id, poster and subtitles before the video.
        for name in ["finch", "dune", "silo"] {
            XCTAssertEqual(onBox("\(hex(name))/video.ts"), 20 << 20, name)
            XCTAssertEqual(onBox("\(hex(name))/sub.3.eng.srt"), 64, name)
            XCTAssertEqual(onBox("\(hex(name))/poster.jpg"), 128, name)
            XCTAssertEqual(model.titleState(downloads.record(hex(name))!), .inCar, name)
        }
        let catalog = try XCTUnwrap(boxState()["catalog"] as? [String: Any])
        XCTAssertEqual(catalog["serverId"] as? String, "https://jellyfin.example/")
        XCTAssertEqual((catalog["items"] as? [[String: Any]])?.count, 3)

        // Watched to the end in the car: back on the phone, acknowledged, and in the next catalog.
        try await debug("position", ["itemId": hex("finch"), "positionMs": 590_000])
        try await debug("position", ["itemId": hex("dune"), "positionMs": 120_000])
        await model.sync(interactive: false)
        XCTAssertEqual(downloads.record(hex("finch"))?.item.userData?.played, true)
        XCTAssertEqual(downloads.record(hex("dune"))?.item.userData?.playbackPositionTicks, 120 * 10_000_000)
        XCTAssertTrue((try boxState()["events"] as? [Any] ?? []).isEmpty, "acknowledged")
        let items = (try boxState()["catalog"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(items.first { $0["itemId"] as? String == hex("finch") }?["played"] as? Bool, true)

        // Deleted on the phone, but playing in the car: kept until it stops.
        try hex("silo").write(to: state.appendingPathComponent("playing"), atomically: true, encoding: .utf8)
        downloads.delete(hex("silo"))
        await model.sync(interactive: true)
        XCTAssertNotNil(onBox("\(hex("silo"))/video.ts"))
        try FileManager.default.removeItem(at: state.appendingPathComponent("playing"))
        await model.sync(interactive: true)
        XCTAssertNil(onBox("\(hex("silo"))/video.ts"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(hex("silo")).path), "folder gone")
        XCTAssertEqual(downloads.store.carRemovals, [])

        // Tapped in the car before it arrived: sent first.
        var request = URLRequest(url: url.appendingPathComponent("v1/files/\(hex("dune"))/video.ts"))
        request.httpMethod = "DELETE"
        request.setValue("Bearer " + (try XCTUnwrap(boxState()["token"] as? String)), forHTTPHeaderField: "Authorization")
        _ = try await URLSession.shared.data(for: request)
        try await debug("want", ["itemId": hex("dune")])
        transfer.enqueued = []
        await model.sync(interactive: true)
        XCTAssertEqual(transfer.enqueued.map(\.itemId), [hex("dune")])
        XCTAssertEqual(transfer.prioritized, [hex("dune")])
        await settle(model)
        XCTAssertEqual(onBox("\(hex("dune"))/video.ts"), 20 << 20)

        // Sign-out leaves the car alone.
        await downloads.signOut()
        await model.sync(interactive: true)
        XCTAssertNotNil(onBox("\(hex("finch"))/video.ts"))
        XCTAssertNotNil(onBox("\(hex("dune"))/video.ts"))

        // Another account changes nothing until Replace.
        account = CarAccount(serverId: "https://other.example/", userId: "someone")
        await model.sync(interactive: true)
        XCTAssertEqual(model.state, .anotherAccount)
        XCTAssertNotNil(onBox("\(hex("finch"))/video.ts"))
        await model.sync(interactive: true, replace: true)
        XCTAssertEqual(model.state, .ready)
        XCTAssertNil(onBox("\(hex("finch"))/video.ts"), "replaced by this account's downloads (none)")
    }

    func testPairingProblemsFromTheBoxServer() async throws {
        let (model, _) = try makeModel([])
        await model.sync(interactive: true)
        try "1".write(to: state.appendingPathComponent("background"), atomically: true, encoding: .utf8)
        await model.startPairing()
        XCTAssertEqual(model.state, .needsPairing(pairing: false, problem: "Open Tinyfin Car on the car screen"))
        try FileManager.default.removeItem(at: state.appendingPathComponent("background"))
        await model.startPairing()
        let code = try String(contentsOf: state.appendingPathComponent("paircode"), encoding: .utf8)
        let wrong = code.hasPrefix("0") ? "111111" : "000000"
        await model.pair(code: wrong)
        XCTAssertEqual(model.state, .needsPairing(pairing: true, problem: "That code didn't match. Try again."))
        await model.pair(code: wrong)
        await model.pair(code: wrong)
        XCTAssertEqual(model.state, .needsPairing(pairing: false, problem: "Too many wrong codes. Pairing is locked for 10 minutes."))
    }

    func testAFullCarStopsSending() async throws {
        let (model, downloads) = try makeModel(["finch"])
        try await pair(model)
        await settle(model)
        // Restart the box with a reserve larger than the disk: every new file answers 507.
        server?.terminate()
        server?.waitUntilExit()
        let process = Process()
        process.executableURL = server!.executableURL
        var arguments = server!.arguments!
        arguments[arguments.count - 1] = String(Int64.max / 2)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        server = process
        for _ in 0..<100 {
            if (try? await CarClient(baseURL: url).info(timeout: 0.3)) != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try addDownload("dune", to: downloads.store)
        let (fresh, _) = try makeModel([])
        await fresh.sync(interactive: true)
        XCTAssertEqual(fresh.state, .full, "the poster or subtitles answered 507")
        _ = model
    }
}
