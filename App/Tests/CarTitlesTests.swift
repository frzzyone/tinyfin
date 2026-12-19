import CarSync
import JellyfinKit
import XCTest
@testable import TinyJellyfin

final class CarTitlesTests: XCTestCase {
    var root: URL!
    var store: DownloadStore!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("car-titles-\(UUID().uuidString)")
        store = DownloadStore(root: root)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func hex(_ name: String) -> String {
        String((name.utf8.map { String(format: "%02x", $0) }.joined() + String(repeating: "0", count: 32)).prefix(32))
    }

    /// A finished download with its media file (and any extra files) written.
    @discardableResult
    func saved(_ name: String, type: ItemKind = .movie, mediaFile: String = "media.ts", bytes: Int = 1000,
               streams: [MediaStream] = [], files: [String: Data] = [:], configure: (inout BaseItem) -> Void = { _ in }) throws -> DownloadRecord {
        var record = download(hex(name), kind: .user, type: type)
        record.item.name = name
        record.mediaFile = mediaFile
        record.status = .done
        record.item.runTimeTicks = 600 * 10_000_000
        record.item.mediaSources = [source(streams: streams)]
        configure(&record.item)
        try store.save(record)
        try Data(count: bytes).write(to: store.file(record.id, mediaFile))
        for (name, data) in files { try data.write(to: store.file(record.id, name)) }
        return record
    }

    func make(probe: @escaping (URL) throws -> (start: Double, duration: Double?) = { _ in (0, nil) }) -> [CarTitle] {
        CarTitles.make(store.records(), store: store, probe: probe)
    }

    func testACopyWithSubtitlesAndPoster() throws {
        var english = MediaStream(type: .subtitle, index: 3, codec: "subrip")
        english.language = "eng"
        english.isForced = true
        english.title = "English SDH"
        var pgs = MediaStream(type: .subtitle, index: 4, codec: "pgssub")
        pgs.language = nil
        pgs.isDefault = true
        let notFetched = MediaStream(type: .subtitle, index: 5, codec: "subrip")
        try saved("copy", bytes: 4096, streams: [english, pgs, notFetched],
                  files: ["sub-3.srt": Data(count: 10), "sub-4.sup": Data(count: 20), "poster.jpg": Data(count: 30)]) {
            $0.productionYear = 2024
            $0.userData = UserItemData(playbackPositionTicks: 120 * 10_000_000, played: false)
        }
        let title = try XCTUnwrap(make().first)
        XCTAssertEqual(title.item.itemId, hex("copy"))
        XCTAssertEqual(title.item.title, "copy")
        XCTAssertEqual(title.item.year, 2024)
        XCTAssertEqual(title.item.runtimeMs, 600_000)
        XCTAssertEqual(title.item.resumeMs, 120_000)
        XCTAssertEqual(title.video.name, "video.ts")
        XCTAssertEqual(title.video.size, 4096)
        XCTAssertTrue(title.item.progressive)
        XCTAssertEqual(title.subtitles.map(\.name), ["sub.3.eng.forced.srt", "sub.4.und.default.sup"])
        XCTAssertEqual(title.item.subs.map(\.size), [10, 20])
        XCTAssertEqual(title.item.subs.map(\.lang), ["eng", "und"])
        XCTAssertEqual(title.item.subs.map(\.sdh), [true, nil], "names unchanged; only the catalog says SDH")
        XCTAssertEqual(title.poster?.size, 30)
        XCTAssertEqual(title.rank, 0, "the only title, first")
    }

    func testAnMKVOriginalAndAnMP4WithItsIndexAtTheEnd() throws {
        try saved("mkv", mediaFile: "media.mkv")
        // ftyp, then mdat, then moov.
        var mp4 = Data([0, 0, 0, 16]) + Data("ftypisom".utf8) + Data(count: 4)
        mp4 += Data([0, 0, 0, 16]) + Data("mdat".utf8) + Data(count: 8)
        mp4 += Data([0, 0, 0, 8]) + Data("moov".utf8)
        let record = try saved("mp4", mediaFile: "media.mp4")
        try mp4.write(to: store.file(record.id, "media.mp4"))
        let titles = Dictionary(uniqueKeysWithValues: make().map { ($0.item.title, $0) })
        XCTAssertEqual(titles["mkv"]?.video.name, "video.mkv")
        XCTAssertEqual(titles["mkv"]?.item.progressive, true)
        XCTAssertEqual(titles["mp4"]?.video.name, "video.mp4")
        XCTAssertEqual(titles["mp4"]?.item.progressive, false)
    }

    func testRuntimeFromTheFileWhenJellyfinHasNone() throws {
        try saved("unscanned") { $0.runTimeTicks = nil }
        XCTAssertEqual(make(probe: { _ in (1.44, 1234.5) }).first?.item.runtimeMs, 1_234_500)
    }

    func testUnfinishedAndOddDownloadsAreLeftOut() throws {
        var unfinished = download(hex("half"), kind: .user)
        unfinished.status = .downloading
        try store.save(unfinished)
        var notHex = download("finch", kind: .user)
        notHex.status = .done
        try store.save(notHex)
        try Data(count: 10).write(to: store.file("finch", notHex.mediaFile))
        var noFile = download(hex("nofile"), kind: .user)
        noFile.status = .done
        try store.save(noFile)
        XCTAssertTrue(make().isEmpty)
    }

    func testOrderInProgressThenNextEpisodesThenNewest() throws {
        let base = Date(timeIntervalSince1970: 1_766_000_000)
        func finished(_ name: String, _ minutes: Double) throws {
            var record = try XCTUnwrap(store.record(id: hex(name)))
            record.finished = base.addingTimeInterval(minutes * 60)
            try store.save(record)
        }
        func episode(_ name: String, _ season: Int, _ number: Int, played: Bool = false) throws {
            try saved(name, type: .episode) {
                $0.seriesId = "silo"
                $0.seriesName = "Silo"
                $0.parentIndexNumber = season
                $0.indexNumber = number
                $0.userData = UserItemData(played: played)
            }
        }
        try episode("s1e1", 1, 1, played: true)
        try episode("s1e2", 1, 2)
        try episode("s2e1", 2, 1)
        try saved("older-watch") { $0.userData = UserItemData(playbackPositionTicks: 10_000_000, played: false, lastPlayedDate: "2026-12-01T10:00:00.0000000Z") }
        try saved("recent-watch") { $0.userData = UserItemData(playbackPositionTicks: 10_000_000, played: false, lastPlayedDate: "2026-12-17T21:00:00.0000000Z") }
        try saved("old-film")
        try saved("new-film")
        try finished("old-film", 1); try finished("new-film", 30); try finished("s1e1", 5); try finished("s2e1", 10)

        let titles = make()
        XCTAssertEqual(titles.map(\.item.title), ["recent-watch", "older-watch", "s1e2", "new-film", "s2e1", "s1e1", "old-film"])
        XCTAssertEqual(titles.map(\.rank), Array(0..<7))

        XCTAssertEqual(make().map(\.item.title), titles.map(\.item.title), "the same order every time")

        let watched = ISO8601DateFormatter().date(from: "2026-12-10T20:00:00Z")!
        let withSeries = CarTitles.make(store.records(), store: store, probe: { _ in (0, nil) },
                                        seriesLastPlayed: { $0 == "silo" ? watched : nil })
        XCTAssertEqual(withSeries.first { $0.item.title == "s2e1" }?.item.seriesLastPlayedAt, Int64(watched.timeIntervalSince1970 * 1000))
        XCTAssertNil(withSeries.first { $0.item.title == "new-film" }?.item.seriesLastPlayedAt, "films don't carry it")

        let film = try XCTUnwrap(titles.first { $0.item.title == "new-film" })
        XCTAssertEqual(film.item.addedAt, Int64((base.timeIntervalSince1970 + 30 * 60) * 1000))
        XCTAssertNil(film.item.seriesId)
        XCTAssertEqual(titles.first { $0.item.title == "s1e2" }?.item.seriesId, "silo")
        XCTAssertEqual(titles.first { $0.item.title == "recent-watch" }?.item.lastPlayedAt,
                       Int64(ISO8601DateFormatter().date(from: "2026-12-17T21:00:00Z")!.timeIntervalSince1970 * 1000))
    }
}
