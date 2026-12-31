import CarSync
import JellyfinKit
import XCTest
@testable import TinyJellyfin

/// scripts/test-car-box.py, the stub of the car box's contract.
final class CarBoxProcess {
    let port: Int
    private let process = Process()

    init() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../scripts/test-car-box.py").standardizedFileURL
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let line = String(data: pipe.fileHandleForReading.availableData, encoding: .utf8) ?? ""
        guard let port = Int(line.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            process.terminate()
            throw XCTSkip("could not start the car box stub")
        }
        self.port = port
    }

    deinit { stop() }

    func stop() {
        process.terminate()
        process.waitUntilExit()
    }

    var url: URL { CarClient.baseURL(host: "127.0.0.1", port: port) }

    func set(_ values: [String: Any]) async throws {
        var request = URLRequest(url: url.appendingPathComponent("local/set"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: values)
        _ = try await URLSession.shared.data(for: request)
    }

    func state() async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: url.appendingPathComponent("local/state"))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func files() async throws -> [String: Int] { try await state()["files"] as? [String: Int] ?? [:] }
}

/// Stands in for the background session: sends the videos one after another with a plain PUT, as
/// the real session does (one connection per host; the box takes one large upload at a time and a
/// newer one aborts the older).
final class ImmediateTransfer: CarUploadTransfer {
    weak var model: CarSyncModel?
    var enqueued: [CarUpload] = []
    var prioritized: [String] = []
    var cancelled = 0
    private var tail: Task<Void, Never>?

    func queued() async -> [String: Int64] { [:] }

    func enqueue(_ uploads: [CarUpload], client: CarClient) {
        enqueued += uploads
        for upload in uploads {
            let data = try! Data(contentsOf: upload.file.url)
            let previous = tail
            tail = Task { @MainActor in
                await previous?.value
                var failure: CarError?
                do { try await client.upload(data, to: upload.path) } catch { failure = error as? CarError }
                self.model?.uploadFinished(upload.itemId, path: upload.path, size: upload.file.size, error: failure)
            }
        }
    }

    func prioritize(_ itemId: String) async { prioritized.append(itemId) }
    func cancelAll() { cancelled += 1 }
}

/// Takes uploads and never sends them: they stay waiting, as in the real session.
final class SilentTransfer: CarUploadTransfer {
    var waiting: [String: Int64] = [:]
    func queued() async -> [String: Int64] { waiting }
    func enqueue(_ uploads: [CarUpload], client: CarClient) {
        for upload in uploads { waiting[upload.path] = upload.file.size - upload.offset }
    }
    func prioritize(_ itemId: String) async {}
    func cancelAll() {}
}

@MainActor
final class CarSyncModelTests: XCTestCase {
    var root: URL!
    var box: CarBoxProcess!
    var defaults: UserDefaults!
    var tokens: InMemoryTokenStore!
    var transfer: ImmediateTransfer!
    var account: CarAccount? = CarAccount(serverId: "https://jellyfin.example", userId: "user")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("car-sync-\(UUID().uuidString)")
        box = try CarBoxProcess()
        defaults = UserDefaults(suiteName: "car-\(UUID().uuidString)")!
        tokens = InMemoryTokenStore()
        transfer = ImmediateTransfer()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        box = nil
    }

    func hex(_ name: String) -> String {
        String((name.utf8.map { String(format: "%02x", $0) }.joined() + String(repeating: "0", count: 32)).prefix(32))
    }

    /// A finished download with a 2 KB video, an English SRT and a poster.
    func addDownload(_ name: String, to store: DownloadStore) throws {
        var subtitle = MediaStream(type: .subtitle, index: 3, codec: "subrip")
        subtitle.language = "eng"
        var record = download(hex(name), kind: .user)
        record.item.name = name
        record.item.runTimeTicks = 600 * 10_000_000
        record.item.mediaSources = [source(streams: [subtitle])]
        record.mediaFile = "media.ts"
        record.status = .done
        try store.save(record)
        try Data(count: 2048).write(to: store.file(record.id, "media.ts"))
        try Data(count: 64).write(to: store.file(record.id, "sub-3.srt"))
        try Data(count: 128).write(to: store.file(record.id, "poster.jpg"))
    }

    func makeModel(_ names: [String]) throws -> (CarSyncModel, Downloads) {
        let store = DownloadStore(root: root)
        for name in names { try addDownload(name, to: store) }
        let downloads = Downloads(store: store, server: { nil }, probe: { _ in (0, nil) })
        downloads.preferredLanguages = { [] }   // every subtitle track, whatever this machine's languages
        let model = CarSyncModel(downloads: downloads, tokens: tokens, defaults: defaults,
                                 account: { [unowned self] in self.account }, candidates: { [box] in [box!.url] })
        model.transfer = transfer
        transfer.model = model
        return (model, downloads)
    }

    func pair(_ model: CarSyncModel) async {
        await model.sync(interactive: true)
        XCTAssertEqual(model.state, .needsPairing(pairing: false, problem: nil))
        await model.startPairing()
        XCTAssertEqual(model.state, .needsPairing(pairing: true, problem: nil))
        await model.pair(code: "123456")
    }

    func settle() async {
        for _ in 0..<50 where transfer.enqueued.count > 0 {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    func testPairingThenTheFirstSyncSendsEverything() async throws {
        let (model, downloads) = try makeModel(["finch", "dune"])
        XCTAssertEqual(model.state, .none, "nothing about the car before pairing")
        await pair(model)
        XCTAssertEqual(model.state, .ready)
        XCTAssertTrue(model.isPaired)
        await settle()

        let state = try await box.state()
        let catalog = try XCTUnwrap(state["catalog"] as? [String: Any])
        XCTAssertEqual(catalog["serverId"] as? String, "https://jellyfin.example")
        XCTAssertEqual((catalog["items"] as? [Any])?.count, 2)
        let files = try await box.files()
        for name in ["finch", "dune"] {
            XCTAssertEqual(files["\(hex(name))/video.ts"], 2048)
            XCTAssertEqual(files["\(hex(name))/sub.3.eng.srt"], 64)
            XCTAssertEqual(files["\(hex(name))/poster.jpg"], 128)
        }
        XCTAssertEqual(model.titleState(downloads.record(hex("finch"))!), .inCar)
        // Nothing went in the foreground: the background transfer got every file, title by title,
        // each title's poster and subtitles just before its video.
        let names = transfer.enqueued.map { String($0.path.dropFirst(33)) }
        XCTAssertEqual(names, ["poster.jpg", "sub.3.eng.srt", "video.ts", "poster.jpg", "sub.3.eng.srt", "video.ts"])
        XCTAssertEqual(Set(transfer.enqueued.prefix(3).map(\.itemId)).count, 1)

        // A second sync sends nothing again.
        transfer.enqueued = []
        await model.sync(interactive: true)
        XCTAssertTrue(transfer.enqueued.isEmpty)
    }

    func testASyncKeepsTheAppRunningUntilItIsDone() async throws {
        let (model, _) = try makeModel(["finch"])
        var held: [String] = []
        var released = 0
        CarSyncModel.keepAlive = { name in held.append(name); return { released += 1 } }
        defer { CarSyncModel.keepAlive = nil }
        await pair(model)
        await model.sync(interactive: false)
        XCTAssertFalse(held.isEmpty, "a sync asks iOS for time, so locking the phone doesn't cut it off")
        XCTAssertEqual(released, held.count, "and gives it back when done")
    }

    func testSyncsAskedForTogetherAllReturn() async throws {
        // Build 34 hung here: a second caller looped on the finished task without yielding, the
        // first never cleared it, and iOS killed the app.
        let (model, _) = try makeModel(["finch"])
        await pair(model)
        async let first: Void = model.sync(interactive: false)
        async let second: Void = model.sync(interactive: true)
        async let third: Void = model.sync(interactive: false)
        _ = await (first, second, third)
        await model.sync(interactive: true)   // and the next one still runs
        XCTAssertEqual(model.state, .ready)
    }

    func testInCarSurvivesARelaunchWithTheCarOff() async throws {
        let (model, downloads) = try makeModel(["finch"])
        await pair(model)
        await settle()
        box.stop()
        let relaunched = CarSyncModel(downloads: downloads, tokens: tokens, defaults: defaults,
                                      account: { [unowned self] in self.account }, candidates: { [] })
        XCTAssertTrue(relaunched.boxDescription?.hasPrefix("127.0.0.1 · b0b0b0b0") == true,
                      "the box's line is there before the box is found again: \(relaunched.boxDescription ?? "nil")")
        XCTAssertEqual(relaunched.boxLine?.hasPrefix("Car box last seen at 127.0.0.1 · b0b0b0b0"), true,
                       "not found yet in this launch, so the address is only the last one: \(relaunched.boxLine ?? "nil")")
        await relaunched.sync(interactive: true)
        XCTAssertEqual(relaunched.state, .waitingForCar)
        XCTAssertEqual(relaunched.titleState(downloads.record(hex("finch"))!), .inCar)
    }

    func testWhatTheBoxKeptIsResumed() async throws {
        let (model, _) = try makeModel(["finch"])
        model.transfer = nil
        await pair(model)
        model.transfer = transfer
        let path = "\(hex("finch"))/video.ts"
        try await box.set(["partial": [path: [1000, 2048]]])
        transfer.enqueued = []
        await model.sync(interactive: true)
        XCTAssertEqual(transfer.enqueued.first { $0.path == path }?.offset, 1000)
    }

    func testHeadlineSaysWhatKeepsTitlesOut() async throws {
        let (model, downloads) = try makeModel(["finch"])
        model.transfer = nil
        await pair(model)
        XCTAssertEqual(model.readyHeadline, "Car is up to date", "the stand-in transfer queues nothing")
        XCTAssertTrue(model.boxDescription?.hasPrefix("127.0.0.1 · b0b0b0b0") == true, model.boxDescription ?? "nil")
        let record = try XCTUnwrap(downloads.record(hex("finch")))
        model.uploadFinished(record.id, path: "\(record.id)/video.ts", size: 1, error: .playing)
        XCTAssertEqual(model.readyHeadline, "1 title couldn't be sent")
        try await box.set(["freeBytes": 1000, "reserveBytes": 0])
        try await box.set(["files": [:]])
        await model.sync(interactive: true)
        XCTAssertEqual(model.readyHeadline, "1 title is waiting for space in the car")
    }

    func testLookingForTheCarIsNotCalledSyncing() async throws {
        let (model, _) = try makeModel(["finch"])
        let url = box.url
        var seen: [String] = []
        func label(_ state: CarSyncModel.State) -> String { state == .searching ? "searching" : state == .none ? "none" : "other" }
        model.candidates = { [unowned model] in
            seen.append("\(label(model.state)): \(model.busyHeadline)")
            return [url]
        }
        await model.sync(interactive: true)
        XCTAssertEqual(seen.first?.hasPrefix("none"), true, "never paired: nothing about the car shows while it looks. \(seen)")
        XCTAssertEqual(model.state, .needsPairing(pairing: false, problem: nil), "a box that is found still offers pairing")
        XCTAssertEqual(model.busyHeadline, "Syncing with the car…", "once the box is found, the spinner's line is the sync's")

        await model.startPairing()
        await model.pair(code: "123456")
        await settle()
        box.stop()   // the car is off
        await model.sync(interactive: true)
        XCTAssertEqual(model.state, .waitingForCar)
        seen = []
        await model.sync(interactive: true)
        XCTAssertEqual(seen.first, "searching: Looking for the car…", "paired and looking: the box is not found yet, so nothing is syncing")
        XCTAssertEqual(model.state, .waitingForCar)
    }

    func testQueuedWhileTheCarIsThere() async throws {
        let (model, downloads) = try makeModel(["finch"])
        model.transfer = nil
        await pair(model)
        let silent = SilentTransfer()   // the model holds its transfer weakly
        model.transfer = silent
        await model.sync(interactive: true)
        let record = try XCTUnwrap(downloads.record(hex("finch")))
        XCTAssertEqual(model.titleState(record), .queued)
        // The car gone: no longer "queued", even while the phone looks for it again.
        box.stop()
        await model.sync(interactive: true)
        XCTAssertEqual(model.titleState(record), .waitingForCar)
        withExtendedLifetime(silent) {}
    }

    func testSendingShowsItsRate() async throws {
        let (model, downloads) = try makeModel(["finch"])
        model.transfer = nil   // nothing actually sent: the film stays out of the car
        await pair(model)
        let record = try XCTUnwrap(downloads.record(hex("finch")))
        model.uploadProgress(record.id, fraction: 0.4)
        XCTAssertEqual(model.titleState(record), .sending(0.4, bytesPerSecond: nil), "no rate before a second has passed")
        model.uploadProgress(record.id, fraction: 0.5, bytesPerSecond: 11_000_000)
        XCTAssertEqual(model.titleState(record), .sending(0.5, bytesPerSecond: 11_000_000))
    }

    func testTheBarIsHowMuchOfTheRunHasBeenSent() async throws {
        let (model, _) = try makeModel(["finch"])
        model.transfer = nil
        await pair(model)
        XCTAssertNil(model.sendingProgress, "nothing handed over: no bar")
        let silent = SilentTransfer()   // takes the files and sends none: the test says how far they are
        model.transfer = silent
        await model.sync(interactive: true)
        // The film's video (2048 bytes), subtitle (64) and poster (128): 2240 to send.
        let id = hex("finch")
        XCTAssertEqual(model.sendingProgress, 0)
        XCTAssertEqual(silent.waiting.count, 3)
        model.uploadProgress(id, fraction: 0.5, path: "\(id)/video.ts", left: 1024)
        XCTAssertEqual(try XCTUnwrap(model.sendingProgress), 1024.0 / 2240, accuracy: 0.0001)
        // A sync meanwhile (another download finished) keeps the run and what it has sent: the
        // transfer's count of the video is from before the report above.
        await model.sync(interactive: true)
        XCTAssertEqual(try XCTUnwrap(model.sendingProgress), 1024.0 / 2240, accuracy: 0.0001)
        model.uploadFinished(id, path: "\(id)/poster.jpg", size: 128, error: nil)
        XCTAssertEqual(try XCTUnwrap(model.sendingProgress), (1024.0 + 128) / 2240, accuracy: 0.0001)
        model.uploadFinished(id, path: "\(id)/sub.3.eng.srt", size: 64, error: nil)
        model.uploadFinished(id, path: "\(id)/video.ts", size: 2048, error: nil)
        XCTAssertNil(model.sendingProgress, "all sent: the bar goes")
        withExtendedLifetime(silent) {}
    }

    func testAnUnpairedBoxIsNotPairedFromTheBackground() async throws {
        let (model, _) = try makeModel(["finch"])
        await model.sync(interactive: false)
        XCTAssertEqual(model.state, .none)
        let files = try await box.files()
        XCTAssertTrue(files.isEmpty)
    }

    func testPairingProblems() async throws {
        let (model, _) = try makeModel([])
        await model.sync(interactive: true)
        try await box.set(["foreground": false])
        await model.startPairing()
        XCTAssertEqual(model.state, .needsPairing(pairing: false, problem: "Open Tinyfin Car on the car screen"))
        try await box.set(["foreground": true])
        await model.startPairing()
        await model.pair(code: "000000")
        XCTAssertEqual(model.state, .needsPairing(pairing: true, problem: "That code didn't match. Try again."))
    }

    func testNoBoxMeansWaitingForCar() async throws {
        let (model, _) = try makeModel(["finch"])
        await pair(model)
        await settle()
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(model.boxLine?.hasPrefix("Car box: 127.0.0.1 · b0b0b0b0"), true, "the box just answered there: \(model.boxLine ?? "nil")")
        box.stop()   // the car is off
        await model.sync(interactive: false)
        XCTAssertEqual(model.state, .waitingForCar)
        XCTAssertEqual(model.boxLine?.hasPrefix("Car box last seen at 127.0.0.1 · b0b0b0b0"), true,
                       "the car is gone, so the address is where it was: \(model.boxLine ?? "nil")")
    }

    func testADeletedDownloadLeavesTheCarAndSignOutDoesNot() async throws {
        let (model, downloads) = try makeModel(["finch", "dune", "silo"])
        await pair(model)
        await settle()

        downloads.delete(hex("finch"))
        await model.sync(interactive: true)
        var files = try await box.files()
        XCTAssertNil(files["\(hex("finch"))/video.ts"])
        XCTAssertNil(files["\(hex("finch"))/poster.jpg"])
        XCTAssertNotNil(files["\(hex("dune"))/video.ts"])
        XCTAssertEqual(downloads.store.carRemovals, [], "forgotten once the car has removed it")

        await downloads.signOut()
        await model.sync(interactive: true)
        files = try await box.files()
        XCTAssertNotNil(files["\(hex("dune"))/video.ts"], "sign-out leaves the car alone")
        XCTAssertNotNil(files["\(hex("silo"))/video.ts"])
    }

    func testAPlayingTitleIsRemovedLater() async throws {
        let (model, downloads) = try makeModel(["finch", "dune", "silo"])
        await pair(model)
        await settle()
        try await box.set(["playing": ["\(hex("finch"))/video.ts"]])
        downloads.delete(hex("finch"))
        await model.sync(interactive: true)
        var files = try await box.files()
        XCTAssertNotNil(files["\(hex("finch"))/video.ts"])
        XCTAssertEqual(downloads.store.carRemovals, [hex("finch")], "remembered for the next sync")

        try await box.set(["playing": []])
        await model.sync(interactive: true)
        files = try await box.files()
        XCTAssertNil(files["\(hex("finch"))/video.ts"])
        XCTAssertEqual(downloads.store.carRemovals, [])
    }

    func testAnotherAccountChangesNothingUntilReplace() async throws {
        let (model, _) = try makeModel(["finch"])
        await pair(model)
        await settle()
        account = CarAccount(serverId: "https://other.example", userId: "someone")
        let before = try await box.files()
        await model.sync(interactive: true)
        XCTAssertEqual(model.state, .anotherAccount)
        let after = try await box.files()
        XCTAssertEqual(after, before)

        await model.sync(interactive: true, replace: true)
        XCTAssertEqual(model.state, .ready)
        let catalog = try await box.state()["catalog"] as? [String: Any]
        XCTAssertEqual(catalog?["serverId"] as? String, "https://other.example")
    }

    func testViewingInTheCarComesBackAndIsAcknowledged() async throws {
        let (model, downloads) = try makeModel(["finch"])
        await pair(model)
        await settle()
        try await box.set(["events": [["seq": 1, "itemId": hex("finch"), "positionMs": 300_000, "durationMs": 600_000, "played": false],
                                      ["seq": 2, "itemId": hex("finch"), "positionMs": 590_000, "durationMs": 600_000, "played": true]]])
        await model.sync(interactive: false)
        XCTAssertEqual(downloads.record(hex("finch"))?.item.userData?.played, true)
        let acked = try await box.state()["ackedSeq"] as? Int
        XCTAssertEqual(acked, 2)
        let catalog = try await box.state()["catalog"] as? [String: Any]
        let item = (catalog?["items"] as? [[String: Any]])?.first
        XCTAssertEqual(item?["played"] as? Bool, true, "the catalog carries the merged state")
    }

    func testAWantIsSentFirst() async throws {
        let (model, _) = try makeModel(["finch", "dune"])
        await pair(model)
        await settle()
        // The car lost dune's video; the user taps it in the car.
        var request = URLRequest(url: box.url.appendingPathComponent("v1/files/\(hex("dune"))/video.ts"))
        request.httpMethod = "DELETE"
        request.setValue("Bearer " + String(repeating: "ab", count: 32), forHTTPHeaderField: "Authorization")
        _ = try await URLSession.shared.data(for: request)
        try await box.set(["want": [hex("dune")]])
        transfer.enqueued = []
        await model.sync(interactive: true)
        XCTAssertEqual(transfer.enqueued.map(\.itemId), [hex("dune")])
        XCTAssertEqual(transfer.prioritized, [hex("dune")])
    }

    func testFullCarStopsSending() async throws {
        let (model, _) = try makeModel(["finch"])
        await pair(model)
        await settle()
        model.uploadFinished(hex("dune"), path: "\(hex("dune"))/video.ts", size: 1, error: .full(freeBytes: 0))
        XCTAssertEqual(model.state, .full)
        XCTAssertEqual(transfer.cancelled, 1)
    }

    // MARK: A confirmation tapped while a sync is running

    /// Starts a sync of the app's own (a download finished, say) and returns once it is under way.
    private func syncUnderWay(_ model: CarSyncModel) async -> Task<Void, Never> {
        let own = Task { await model.sync(interactive: false) }
        let deadline = Date().addingTimeInterval(2)
        while model.state != .syncing, Date() < deadline { await Task.yield() }
        XCTAssertEqual(model.state, .syncing, "the app's own sync is running")
        return own
    }

    func testReplaceTappedWhileASyncIsRunningStillReplaces() async throws {
        let (model, _) = try makeModel(["finch"])
        await pair(model)
        await settle()
        account = CarAccount(serverId: "https://other.example", userId: "someone")
        await model.sync(interactive: true)
        XCTAssertEqual(model.state, .anotherAccount)

        let own = await syncUnderWay(model)
        await model.sync(interactive: true, replace: true)   // the user confirms Replace meanwhile
        await own.value
        XCTAssertEqual(model.state, .ready, "the tap is not lost to the sync that was running")
        let catalog = try await box.state()["catalog"] as? [String: Any]
        XCTAssertEqual(catalog?["serverId"] as? String, "https://other.example")
    }

    func testRemoveFromCarTappedWhileASyncIsRunningStillRemoves() async throws {
        let (model, downloads) = try makeModel(["finch", "dune", "silo"])
        await pair(model)
        await settle()
        downloads.delete(hex("finch"))
        downloads.delete(hex("dune"))                         // two of the car's three: it asks first
        await model.sync(interactive: true)
        XCTAssertEqual(model.state, .confirmRemoval(count: 2, total: 3))

        let own = await syncUnderWay(model)
        await model.sync(interactive: true, confirmRemoval: true)   // the user taps Remove from car meanwhile
        await own.value
        XCTAssertEqual(model.state, .ready, "the tap is not lost to the sync that was running")
        let files = try await box.files()
        XCTAssertNil(files["\(hex("finch"))/video.ts"])
        XCTAssertNil(files["\(hex("dune"))/video.ts"])
        XCTAssertNotNil(files["\(hex("silo"))/video.ts"])
    }
}
