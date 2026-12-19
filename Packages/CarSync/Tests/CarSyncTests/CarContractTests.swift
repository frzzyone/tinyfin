import XCTest
@testable import CarSync

/// The JSON here is copied from the contract in openspec/changes/car-sync/design.md.
final class CarContractTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testInfoIgnoresUnknownFields() throws {
        let info = try decode(CarInfo.self, """
        {"name":"Tbox","boxId":"0123456789abcdef0123456789abcdef","apiVersion":1,"freeBytes":98000000000,
         "reserveBytes":5368709120,"paired":true,"somethingNew":{"a":[1,2]}}
        """)
        XCTAssertEqual(info.boxId, "0123456789abcdef0123456789abcdef")
        XCTAssertEqual(info.reserveBytes, 5_368_709_120)
        XCTAssertTrue(info.paired)
    }

    func testCatalogEncodesAsTheContractSays() throws {
        let catalog = CarCatalog(serverId: "s", userId: "u", items: [
            CarCatalogItem(itemId: "0123456789abcdef0123456789abcdef", kind: .episode, title: "Pilot", year: 2024,
                           series: "Show", season: 1, episode: 2, runtimeMs: 5_400_000,
                           video: CarFileRef(name: "video.mkv", size: 123),
                           subs: [CarSubtitleRef(name: "sub.3.eng.forced.srt", size: 12, lang: "eng", forced: true, isDefault: false)],
                           poster: CarFileRef(name: "poster.jpg", size: 34567)),
        ])
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(catalog)) as! [String: Any]
        let item = (object["items"] as! [[String: Any]])[0]
        XCTAssertEqual(item["kind"] as? String, "episode")
        XCTAssertEqual(item["runtimeMs"] as? Int, 5_400_000)
        XCTAssertEqual(item["progressive"] as? Bool, true)
        XCTAssertEqual(item["resumeMs"] as? Int, 0)
        let sub = (item["subs"] as! [[String: Any]])[0]
        XCTAssertEqual(sub["default"] as? Bool, false)
        XCTAssertNil(sub["isDefault"])
        XCTAssertEqual(try JSONDecoder().decode(CarCatalog.self, from: JSONEncoder().encode(catalog)), catalog)
    }

    func testVersionOnePointThreeFields() throws {
        let item = CarCatalogItem(itemId: "0123456789abcdef0123456789abcdef", kind: .episode, title: "Pilot", runtimeMs: 1,
                                  video: CarFileRef(name: "video.ts", size: 2), addedAt: 1_766_000_000_000,
                                  lastPlayedAt: 1_766_000_500_000, seriesId: "fedcba9876543210fedcba9876543210",
                                  seriesLastPlayedAt: 1_765_900_000_000)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
        XCTAssertEqual(object["addedAt"] as? Int64, 1_766_000_000_000)
        XCTAssertEqual(object["lastPlayedAt"] as? Int64, 1_766_000_500_000)
        XCTAssertEqual(object["seriesId"] as? String, "fedcba9876543210fedcba9876543210")
        XCTAssertEqual(object["seriesLastPlayedAt"] as? Int64, 1_765_900_000_000)
        let film = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            CarCatalogItem(itemId: "0123456789abcdef0123456789abcdef", kind: .movie, title: "F", runtimeMs: 1,
                           video: CarFileRef(name: "video.ts", size: 2)))) as! [String: Any]
        XCTAssertNil(film["seriesId"], "absent, not null, when unknown")
        XCTAssertNil(film["addedAt"])
        XCTAssertNil(film["lastPlayedAt"])
        XCTAssertNil(film["seriesLastPlayedAt"])

        let subs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([
            CarSubtitleRef(name: "sub.3.eng.srt", size: 1, lang: "eng", forced: false, isDefault: false, sdh: true),
            CarSubtitleRef(name: "sub.4.eng.srt", size: 1, lang: "eng", forced: false, isDefault: false),
        ])) as! [[String: Any]]
        XCTAssertEqual(subs[0]["sdh"] as? Bool, true)
        XCTAssertNil(subs[1]["sdh"], "omitted when false")
    }

    func testCatalogItemOptionalFieldsMayBeMissing() throws {
        let item = try decode(CarCatalogItem.self, """
        {"itemId":"0123456789abcdef0123456789abcdef","kind":"movie","title":"Film","runtimeMs":1,
         "video":{"name":"video.ts","size":2},"subs":[],"progressive":true,"resumeMs":0,"played":false}
        """)
        XCTAssertNil(item.year)
        XCTAssertNil(item.series)
        XCTAssertNil(item.poster)
    }

    func testFilesWantPlayedAndErrors() throws {
        let files = try decode(CarFileList.self, """
        {"files":[{"path":"0123456789abcdef0123456789abcdef/video.mkv","size":123,"playing":false}]}
        """)
        XCTAssertEqual(files.files[0].itemId, "0123456789abcdef0123456789abcdef")

        XCTAssertEqual(try decode(CarWant.self, #"{"itemIds":["a","b"]}"#).itemIds, ["a", "b"])

        let played = try decode(CarPlayedEvents.self, """
        {"events":[{"seq":17,"itemId":"x","positionMs":1000,"durationMs":2000,"played":true}]}
        """)
        XCTAssertEqual(played.events, [CarPlayedEvent(seq: 17, itemId: "x", positionMs: 1000, durationMs: 2000, played: true)])

        let error = try decode(CarErrorBody.self, #"{"error":"full","message":"Car box is full","freeBytes":42}"#)
        XCTAssertEqual(error.error, CarContract.fullError)
        XCTAssertEqual(error.freeBytes, 42)

        let pair = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CarPairRequest(code: "123456", deviceName: "iPhone"))) as! [String: String]
        XCTAssertEqual(pair, ["code": "123456", "deviceName": "iPhone"])
    }
}
