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
        XCTAssertEqual(title.poster?.size, 30)
        XCTAssertEqual(title.rank, 1, "started")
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

    func testRankNextUnwatchedEpisodeThenStartedThenTheRest() throws {
        func episode(_ name: String, _ season: Int, _ number: Int, played: Bool = false, position: Int64 = 0) throws {
            try saved(name, type: .episode) {
                $0.seriesId = "silo"
                $0.parentIndexNumber = season
                $0.indexNumber = number
                $0.userData = UserItemData(playbackPositionTicks: position, played: played)
            }
        }
        try episode("s1e1", 1, 1, played: true)
        try episode("s1e2", 1, 2)
        try episode("s2e1", 2, 1)
        try saved("started") { $0.userData = UserItemData(playbackPositionTicks: 10_000_000, played: false) }
        try saved("unstarted")
        let ranks = Dictionary(uniqueKeysWithValues: make().map { ($0.item.title, $0.rank) })
        XCTAssertEqual(ranks, ["s1e2": 0, "started": 1, "s1e1": 2, "s2e1": 2, "unstarted": 2])
        XCTAssertEqual(make().first { $0.item.title == "s1e1" }?.item.played, true)
        XCTAssertEqual(make().first { $0.item.title == "s1e2" }?.item.kind, .episode)
    }
}
