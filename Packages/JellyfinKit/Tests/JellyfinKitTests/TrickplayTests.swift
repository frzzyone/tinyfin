import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import JellyfinKit

final class TrickplayTests: XCTestCase {
    /// The shape the demo server (12.4) sends on `/Items/{id}`.
    func testDecodesTheServersShapeAndPicksTheSource() throws {
        let json = #"""
        {"Id":"film","Trickplay":{
          "src-a":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":447,"Interval":10000,"Bandwidth":7284},
                   "640":{"Width":640,"Height":360,"TileWidth":10,"TileHeight":10,"ThumbnailCount":447,"Interval":10000}},
          "src-b":{"480":{"Width":480,"Height":270,"TileWidth":5,"TileHeight":5,"ThumbnailCount":90,"Interval":5000}}}}
        """#
        let item = try JSONCoding.decoder.decode(BaseItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.trickplay(for: "src-a")?.width, 320, "the smallest width of that source")
        XCTAssertEqual(item.trickplay(for: "src-b")?.tileWidth, 5)
        XCTAssertEqual(item.trickplay(for: "unknown")?.width, 320, "falls back to a source the item has")
        XCTAssertNil(BaseItem(id: "x").trickplay(for: "src-a"), "no trickplay: nothing to show")
    }

    func testTilePositions() {
        let info = TrickplayInfo(width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 447, interval: 10_000)
        XCTAssertTrue(info.tile(at: 0) == (0, 0, 0))
        XCTAssertTrue(info.tile(at: 19.9) == (0, 320, 0), "picture 1: the second column")
        XCTAssertTrue(info.tile(at: 125) == (0, 2 * 320, 1 * 180), "picture 12: row 1, column 2")
        XCTAssertTrue(info.tile(at: 1000) == (1, 0, 0), "picture 100 opens the second sheet")
        XCTAssertTrue(info.tile(at: 4235) == (4, 3 * 320, 2 * 180), "picture 423: sheet 4, row 2, column 3")
    }

    func testTimesOutsideTheFilmAreClamped() {
        let info = TrickplayInfo(width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 447, interval: 10_000)
        XCTAssertTrue(info.tile(at: -5) == (0, 0, 0))
        XCTAssertTrue(info.tile(at: 99_999) == (4, 6 * 320, 4 * 180), "the last picture, 446")
    }

    func testSheetRequest() async throws {
        let server = StubServer()
        server.on("GET", "/Videos/film/Trickplay/320/3.jpg") { _ in (200, Data([0xFF, 0xD8])) }
        let data = try await server.client(token: "tok").trickplaySheet(itemId: "film", mediaSourceId: "src-a", width: 320, index: 3)
        XCTAssertEqual(data, Data([0xFF, 0xD8]))
        let request = server.lastRequest(path: "/Videos/film/Trickplay/320/3.jpg")
        XCTAssertEqual(queryValue(request, "mediaSourceId"), "src-a")
        XCTAssertTrue(request?.value(forHTTPHeaderField: "Authorization")?.contains("tok") ?? false,
                      "sheets need the header: the server refuses api_key in the address")
    }
}
