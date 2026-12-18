import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import CarSync

/// Runs scripts/test-car-box.py, the stub of the box's contract. Only where the test process can
/// start it (macOS, Linux); elsewhere the tests are skipped.
final class CarBoxStub {
    let port: Int
    #if os(macOS) || os(Linux)
    private let process = Process()
    #endif

    init() throws {
        #if os(macOS) || os(Linux)
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("../../scripts/test-car-box.py").standardizedFileURL
        guard FileManager.default.fileExists(atPath: script.path) else { throw XCTSkip("stub script missing") }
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
        #else
        throw XCTSkip("the car box stub runs on macOS and Linux only")
        #endif
    }

    deinit {
        #if os(macOS) || os(Linux)
        process.terminate()
        #endif
    }

    var url: URL { CarClient.baseURL(host: "127.0.0.1", port: port) }

    func set(_ values: [String: Any]) async throws {
        var request = URLRequest(url: url.appendingPathComponent("local/set"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: values)
        _ = try await data(request)
    }

    func state() async throws -> [String: Any] {
        let data = try await data(URLRequest(url: url.appendingPathComponent("local/state")))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    private func data(_ request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
            }.resume()
        }
    }
}

final class CarClientTests: XCTestCase {
    let itemId = "0123456789abcdef0123456789abcdef"

    func paired(_ stub: CarBoxStub) async throws -> CarClient {
        let client = CarClient(baseURL: stub.url)
        _ = try await client.startPairing()
        return CarClient(baseURL: stub.url, token: try await client.pair(code: "123456", deviceName: "iPhone"))
    }

    func testFindsTheBoxAmongDeadAddresses() async throws {
        let stub = try CarBoxStub()
        let dead = [1, 9, 13].map { CarClient.baseURL(host: "127.0.0.1", port: $0) }
        let start = Date()
        let found = await CarClient.find(dead + [stub.url] + dead)
        XCTAssertEqual(found?.0, stub.url)
        XCTAssertEqual(found?.1.boxId, "b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5)
        let none = await CarClient.find(dead)
        XCTAssertNil(none)
    }

    func testHotspotHosts() {
        XCTAssertEqual(CarClient.hotspotHosts.first, "172.20.10.2")
        XCTAssertEqual(CarClient.hotspotHosts.last, "172.20.10.14")
        XCTAssertEqual(CarClient.hotspotHosts.count, 13)
    }

    func testSubnetHosts() {
        let home = CarClient.subnetHosts(own: "192.168.1.37")
        XCTAssertEqual(home.count, 253)
        XCTAssertEqual(home.first, "192.168.1.1")
        XCTAssertEqual(home.last, "192.168.1.254")
        XCTAssertFalse(home.contains("192.168.1.37"), "not the phone itself")
        XCTAssertEqual(CarClient.subnetHosts(own: "10.0.4.2").count, 253)
        XCTAssertEqual(CarClient.subnetHosts(own: "172.16.0.9").first, "172.16.0.1")
        XCTAssertTrue(CarClient.subnetHosts(own: "172.20.10.1").isEmpty, "the hotspot is probed on its own")
        XCTAssertTrue(CarClient.subnetHosts(own: "17.253.144.10").isEmpty, "not a private network")
        XCTAssertTrue(CarClient.subnetHosts(own: "fe80::1").isEmpty)
        XCTAssertTrue(CarClient.subnetHosts(own: "192.168.1").isEmpty)
    }

    func testPairing() async throws {
        let stub = try CarBoxStub()
        let client = CarClient(baseURL: stub.url)
        try await stub.set(["foreground": false])
        do { _ = try await client.startPairing(); XCTFail("paired with the car app closed") } catch { XCTAssertEqual(error as? CarError, .openApp) }
        try await stub.set(["foreground": true])
        _ = try await client.startPairing()
        do { _ = try await client.pair(code: "000000", deviceName: "iPhone"); XCTFail() } catch { XCTAssertEqual(error as? CarError, .badCode) }
        let token = try await client.pair(code: "123456", deviceName: "iPhone")
        XCTAssertEqual(token.count, 64)
        let info = try await client.info()
        XCTAssertTrue(info.paired)
    }

    func testLockedAfterThreeWrongCodes() async throws {
        let stub = try CarBoxStub()
        let client = CarClient(baseURL: stub.url)
        _ = try await client.startPairing()
        var last: CarError?
        for _ in 0..<3 {
            do { _ = try await client.pair(code: "999999", deviceName: "iPhone") } catch { last = error as? CarError }
        }
        XCTAssertEqual(last, .locked)
    }

    func testWithoutTokenIsUnauthorized() async throws {
        let stub = try CarBoxStub()
        _ = try await paired(stub)
        do { _ = try await CarClient(baseURL: stub.url, token: "wrong").files(); XCTFail() } catch {
            XCTAssertEqual(error as? CarError, .unauthorized)
        }
    }

    func testCatalogFilesDeleteWantPlayedAndAck() async throws {
        let stub = try CarBoxStub()
        let client = try await paired(stub)
        let catalog = CarCatalog(serverId: "s", userId: "u", items: [
            CarCatalogItem(itemId: itemId, kind: .movie, title: "Film", runtimeMs: 1, video: CarFileRef(name: "video.ts", size: 3)),
        ])
        try await client.putCatalog(catalog)
        let stored = try await stub.state()["catalog"] as? [String: Any]
        XCTAssertEqual(stored?["serverId"] as? String, "s")

        try await client.upload(Data("abc".utf8), to: "\(itemId)/video.ts")
        let files = try await client.files()
        XCTAssertEqual(files, [CarFile(path: "\(itemId)/video.ts", size: 3)])
        // Same size again: the box answers 200, which counts as done.
        try await client.upload(Data("xyz".utf8), to: "\(itemId)/video.ts")

        try await stub.set(["want": [itemId, "ffffffffffffffffffffffffffffffff"],
                            "events": [["seq": 1, "itemId": itemId, "positionMs": 500, "durationMs": 1000, "played": false],
                                       ["seq": 2, "itemId": itemId, "positionMs": 950, "durationMs": 1000, "played": true]]])
        let wanted = try await client.want()
        XCTAssertEqual(wanted, [itemId], "only titles in the catalog")
        let events = try await client.played()
        XCTAssertEqual(events.map(\.seq), [1, 2])
        try await client.ack(upToSeq: 2)
        let after = try await client.played()
        XCTAssertTrue(after.isEmpty)

        try await client.delete("\(itemId)/video.ts")
        try await client.delete("\(itemId)/video.ts")   // already gone: not an error
        let left = try await client.files()
        XCTAssertTrue(left.isEmpty)
    }

    func testEarlyAnswerToALargeUploadArrivesAsAStatus() async throws {
        let stub = try CarBoxStub()
        let client = try await paired(stub)
        try await stub.set(["playing": ["\(itemId)/video.ts"]])
        let body = Data(count: 20_000_000)
        do { try await client.upload(body, to: "\(itemId)/video.ts"); XCTFail() } catch {
            XCTAssertEqual(error as? CarError, .playing)
        }
        try await stub.set(["playing": [], "freeBytes": 10_000_000, "reserveBytes": 0])
        do { try await client.upload(body, to: "\(itemId)/video.ts"); XCTFail() } catch {
            XCTAssertEqual(error as? CarError, .full(freeBytes: 10_000_000))
        }
    }

    func testFullAfterTheBody() async throws {
        let stub = try CarBoxStub()
        let client = try await paired(stub)
        try await stub.set(["fullAtEnd": true])
        do { try await client.upload(Data(count: 1_000_000), to: "\(itemId)/video.ts"); XCTFail() } catch {
            XCTAssertEqual(error as? CarError, .full(freeBytes: 0))
        }
    }

    func testBadPathIsRefused() async throws {
        let stub = try CarBoxStub()
        let client = try await paired(stub)
        do { try await client.upload(Data("x".utf8), to: "\(itemId)/.hidden"); XCTFail() } catch {
            XCTAssertEqual(error as? CarError, .status(400, "bad_path"))
        }
    }

    /// Contract v1.2: a large upload cut short is kept and listed, and the rest resumes onto it.
    func testResumeAfterACutOffUpload() async throws {
        let stub = try CarBoxStub()
        let client = try await paired(stub)
        let path = "\(itemId)/video.ts"
        let size = 20 << 20
        let body = Data((0..<size).map { UInt8($0 % 251) })
        try await stub.set(["dropAt": 5 << 20])
        do { try await client.upload(body, to: path); XCTFail("the stub cut it off") } catch {
            guard case .connection? = error as? CarError else { return XCTFail("\(error)") }
        }
        let list = try await client.fileList()
        XCTAssertTrue(list.files.isEmpty)
        XCTAssertEqual(list.partial, [CarPartialFile(path: path, received: 5 << 20, total: Int64(size))])

        // A resume from the wrong place is refused with where to start.
        let wrong = try await send(client.request(forUploadOf: path, size: Int64(size), offset: 1 << 20), body: body.suffix(from: 1 << 20))
        XCTAssertEqual(wrong, .offset(received: 5 << 20))

        // The rest, from the right place.
        let rest = try await send(client.request(forUploadOf: path, size: Int64(size), offset: 5 << 20), body: body.suffix(from: 5 << 20))
        XCTAssertNil(rest)
        let after = try await client.fileList()
        XCTAssertEqual(after.files, [CarFile(path: path, size: Int64(size))])
        XCTAssertEqual(after.partial ?? [], [])
    }

    func testAVideoOfTheWrongSizeIsRefused() async throws {
        let stub = try CarBoxStub()
        let client = try await paired(stub)
        try await client.putCatalog(CarCatalog(serverId: "s", userId: "u", items: [
            CarCatalogItem(itemId: itemId, kind: .movie, title: "Film", runtimeMs: 1, video: CarFileRef(name: "video.ts", size: 100)),
        ]))
        do { try await client.upload(Data(), to: "\(itemId)/video.ts"); XCTFail("an empty video") } catch {
            XCTAssertEqual(error as? CarError, .size(expected: 100))
        }
    }

    /// Sends one request with a body and returns the box's verdict (nil for success).
    private func send(_ request: URLRequest, body: Data) async throws -> CarError? {
        try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.uploadTask(with: request, from: body) { data, response, error in
                if let http = response as? HTTPURLResponse {
                    continuation.resume(returning: CarClient.outcome(status: http.statusCode, body: data))
                } else {
                    continuation.resume(throwing: error ?? CarError.badResponse)
                }
            }.resume()
        }
    }

    func testOutcomes() {
        func body(_ code: String) -> Data { Data(#"{"error":"\#(code)","message":"m"}"#.utf8) }
        XCTAssertNil(CarClient.outcome(status: 201, body: nil))
        XCTAssertNil(CarClient.outcome(status: 200, body: nil))
        XCTAssertEqual(CarClient.outcome(status: 400, body: body("incomplete")), .incomplete)
        XCTAssertEqual(CarClient.outcome(status: 507, body: Data(#"{"error":"full","freeBytes":7}"#.utf8)), .full(freeBytes: 7))
        XCTAssertEqual(CarClient.outcome(status: 409, body: body("playing")), .playing)
        XCTAssertEqual(CarClient.outcome(status: 409, body: Data(#"{"error":"offset","received":42}"#.utf8)), .offset(received: 42))
        XCTAssertEqual(CarClient.outcome(status: 409, body: Data(#"{"error":"size","expected":7}"#.utf8)), .size(expected: 7))
        XCTAssertEqual(CarClient.outcome(status: 401, body: nil), .unauthorized)
        XCTAssertEqual(CarClient.outcome(status: 500, body: nil), .status(500, nil))
    }

    func testUploadRequest() {
        let request = CarClient(baseURL: CarClient.baseURL(host: "172.20.10.2"), token: "t")
            .request(forUploadOf: "\(itemId)/video.ts", size: 42)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.absoluteString, "http://172.20.10.2:8765/v1/files/\(itemId)/video.ts")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        XCTAssertEqual(request.timeoutInterval, 120)
        XCTAssertNil(request.value(forHTTPHeaderField: "Content-Range"))

        let resume = CarClient(baseURL: CarClient.baseURL(host: "172.20.10.2"), token: "t")
            .request(forUploadOf: "\(itemId)/video.ts", size: 100, offset: 40)
        XCTAssertEqual(resume.value(forHTTPHeaderField: "Content-Range"), "bytes 40-99/100")
        XCTAssertEqual(resume.value(forHTTPHeaderField: "Content-Length"), "60")
    }

    func testSliceIsTheRestOfTheFile() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("slice-src-\(UUID().uuidString)")
        let slice = FileManager.default.temporaryDirectory.appendingPathComponent("slice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: slice) }
        let data = Data((0..<(20 << 20)).map { UInt8($0 % 249) })
        try data.write(to: source)
        try CarSlice.make(from: source, offset: 7 << 20, to: slice)
        XCTAssertEqual(try Data(contentsOf: slice), data.suffix(from: 7 << 20))
        XCTAssertThrowsError(try CarSlice.make(from: source, offset: Int64(data.count), to: slice))
    }
}
