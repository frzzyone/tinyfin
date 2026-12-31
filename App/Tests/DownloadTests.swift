import PlayerCore
import JellyfinKit
import Observation
import XCTest
@testable import TinyJellyfin

final class DownloadStoreTests: XCTestCase {
    var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("downloads-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testRecordsRoundTripAndADamagedFolderIsSkipped() throws {
        let store = DownloadStore(root: root)
        var film = download("finch", kind: .user)
        film.item.mediaSources = [source(streams: [MediaStream(type: .video, index: 0, codec: "hevc")])]
        film.status = .failed("Not enough space")
        try store.save(film)
        try store.save(download("silo-1", kind: .forYou))
        try FileManager.default.createDirectory(at: store.folder("broken"), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.file("broken", "record.json"))
        store.dismissed = ["dune"]

        let again = DownloadStore(root: root)
        XCTAssertEqual(again.records().map(\.id), ["finch", "silo-1"], "oldest first, the broken folder skipped")
        XCTAssertEqual(again.record(id: "finch"), film)
        XCTAssertEqual(again.dismissed, ["dune"])
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testDeleteFreesTheFolder() throws {
        let store = DownloadStore(root: root)
        try store.save(download("finch", kind: .user))
        try Data(count: 1000).write(to: store.file("finch", "media.mkv"))
        XCTAssertGreaterThan(store.bytes("finch"), 1000)
        store.delete("finch")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder("finch").path))
        try store.save(download("silo-1", kind: .forYou))
        store.dismissed = ["dune"]
        store.deleteAll()
        XCTAssertEqual(store.records(), [])
        XCTAssertEqual(store.dismissed, [])
    }

    /// The player is told what the phone has: a copy's one audio track and the subtitles fetched
    /// with it, as files; an original's own tracks.
    func testDownloadedSourceForACopyAndAnOriginal() {
        var video = MediaStream(type: .video, index: 0, codec: "av1")
        video.width = 3840
        video.height = 2160
        var embeddedText = MediaStream(type: .subtitle, index: 3, codec: "subrip")
        embeddedText.isTextSubtitleStream = true
        var external = MediaStream(type: .subtitle, index: 5, codec: "srt")
        external.isExternal = true
        var original = source(streams: [video, MediaStream(type: .audio, index: 1, codec: "dts"),
                                        MediaStream(type: .audio, index: 2, codec: "eac3"),
                                        embeddedText, MediaStream(type: .subtitle, index: 4, codec: "pgssub"), external])
        original.defaultAudioStreamIndex = 2
        original.defaultSubtitleStreamIndex = 4

        let copy = DownloadedSource.make(original, isCopy: true, audio: nil, subtitles: [3, 5])
        XCTAssertEqual(copy.audioStreams.map(\.index), [2], "the server's pick for the user")
        XCTAssertEqual(copy.subtitleStreams.map(\.index), [3, 5])
        XCTAssertTrue(copy.subtitleStreams.allSatisfy { $0.isExternal == true }, "files beside the copy")
        XCTAssertNil(copy.defaultSubtitleStreamIndex, "the picture track didn't come along")
        XCTAssertEqual(copy.videoStream?.height, 1080)
        XCTAssertEqual(copy.videoStream?.width, 1920)
        XCTAssertEqual(copy.container, "ts")

        let file = DownloadedSource.make(original, isCopy: false, audio: nil, subtitles: [])
        XCTAssertEqual(file.audioStreams.count, 2)
        XCTAssertEqual(file.subtitleStreams.map(\.index), [3, 4], "embedded tracks stay; the external one wasn't fetched")
        XCTAssertEqual(file.subtitleStreams.first?.isExternal, nil)
        XCTAssertEqual(file.defaultSubtitleStreamIndex, 4)
    }

    func testSizeIsTheFileWhenSmallElseTheCopysBitrate() {
        var small = BaseItem(id: "s")
        small.runTimeTicks = Ticks.from(seconds: 3600)
        var smallSource = source(streams: [MediaStream(type: .video, index: 0)])
        smallSource.size = 2_000_000_000
        smallSource.bitrate = 5_000_000
        small.mediaSources = [smallSource]
        XCTAssertEqual(DownloadSize.estimate(small), 2_000_000_000)

        var remux = small
        remux.mediaSources![0].bitrate = 60_000_000
        remux.mediaSources![0].size = 27_000_000_000
        XCTAssertEqual(DownloadSize.estimate(remux), 3_600_000_000, "8 Mbps for an hour")
    }
}

final class ProgressQueueTests: XCTestCase {
    final class FakeServer: ProgressServer {
        var data: [String: UserItemData] = [:]
        var failing: Set<String> = []
        var sent: [(String, Double, Bool, Date)] = []

        /// What asking about an item, or sending its viewing, fails with.
        var askErrors: [String: Error] = [:]
        var sendErrors: [String: Error] = [:]

        func userData(itemId: String) async throws -> UserItemData? {
            if failing.contains(itemId) { throw URLError(.notConnectedToInternet) }
            if let error = askErrors[itemId] { throw error }
            return data[itemId]
        }

        func updateUserData(_ itemId: String, positionSeconds: Double, played: Bool, lastPlayed: Date) async throws -> UserItemData {
            if let error = sendErrors[itemId] { throw error }
            sent.append((itemId, positionSeconds, played, lastPlayed))
            return UserItemData(played: played)
        }
    }

    var url: URL!
    override func setUp() { url = FileManager.default.temporaryDirectory.appendingPathComponent("progress-\(UUID().uuidString).json") }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    func testNinetyPercentIsWatchedAndEntriesSurviveARestart() {
        let queue = ProgressQueue(url: url)
        queue.record(itemId: "a", positionSeconds: 1200, runtimeSeconds: 3000)
        queue.record(itemId: "b", positionSeconds: 2750, runtimeSeconds: 3000)
        queue.record(itemId: "c", positionSeconds: 10, runtimeSeconds: nil, ended: true)
        let again = ProgressQueue(url: url)
        XCTAssertEqual(again.entries["a"]?.played, false)
        XCTAssertEqual(again.entries["a"]?.positionSeconds, 1200)
        XCTAssertEqual(again.entries["b"]?.played, true)
        XCTAssertEqual(again.entries["b"]?.positionSeconds, 0, "a watched title has no resume point")
        XCTAssertEqual(again.entries["c"]?.played, true)
    }

    func testFlushSendsKeepsFailuresAndYieldsToNewerViewing() async {
        let queue = ProgressQueue(url: url)
        let watched = Date(timeIntervalSince1970: 1_794_000_000)
        queue.record(itemId: "sent", positionSeconds: 600, runtimeSeconds: 3000, at: watched)
        queue.record(itemId: "elsewhere", positionSeconds: 1200, runtimeSeconds: 6000, at: watched)
        queue.record(itemId: "offline", positionSeconds: 60, runtimeSeconds: 3000, at: watched)
        let server = FakeServer()
        // Watched to 1:10 on the TV after the phone stopped at 20 minutes.
        server.data["elsewhere"] = UserItemData(playbackPositionTicks: Ticks.from(seconds: 4200), played: false,
                                                lastPlayedDate: "2026-11-07T08:30:00.0000000Z")
        server.data["sent"] = UserItemData(played: false, lastPlayedDate: "2026-11-01T08:30:00.0000000Z")
        server.failing = ["offline"]

        let settled = await queue.flush(to: server)
        XCTAssertEqual(settled, ["sent": false, "elsewhere": false])
        XCTAssertEqual(server.sent.map(\.0), ["sent"], "the newer viewing on the TV is kept")
        XCTAssertEqual(server.sent.first?.1, 600)
        XCTAssertEqual(server.sent.first?.3, watched, "stamped with when it was watched, not when it was sent")
        XCTAssertEqual(Array(queue.entries.keys), ["offline"], "kept for next time")
        XCTAssertEqual(Array(ProgressQueue(url: url).entries.keys), ["offline"])
    }

    func testViewingOfATitleGoneFromTheServerIsDropped() async {
        let queue = ProgressQueue(url: url)
        for id in ["gone", "goneOnSending", "broken", "fine"] {
            queue.record(itemId: id, positionSeconds: 600, runtimeSeconds: 3000)
        }
        let server = FakeServer()
        server.askErrors["gone"] = JellyfinError.server(status: 404, message: nil)
        server.sendErrors["goneOnSending"] = JellyfinError.server(status: 404, message: nil)
        server.askErrors["broken"] = JellyfinError.server(status: 500, message: nil)

        let settled = await queue.flush(to: server)
        XCTAssertEqual(settled, ["fine": false], "nothing is settled about a title the server no longer has")
        XCTAssertEqual(server.sent.map(\.0), ["fine"])
        XCTAssertEqual(Array(queue.entries.keys), ["broken"],
                       "a title gone from the server is not asked about for ever; a server in trouble is asked again")
        XCTAssertEqual(Array(ProgressQueue(url: url).entries.keys), ["broken"])
    }

    /// A server (or a proxy in front of it) that answers 404 to everything says nothing about one title.
    func testAServerThatSaysNotFoundToEverythingLosesNoViewing() async {
        let queue = ProgressQueue(url: url)
        queue.record(itemId: "a", positionSeconds: 600, runtimeSeconds: 3000)
        queue.record(itemId: "b", positionSeconds: 900, runtimeSeconds: 3000)
        let server = FakeServer()
        server.askErrors["a"] = JellyfinError.server(status: 404, message: nil)
        server.askErrors["b"] = JellyfinError.server(status: 404, message: nil)
        let settled = await queue.flush(to: server)
        XCTAssertEqual(settled, [:])
        XCTAssertEqual(Set(queue.entries.keys), ["a", "b"], "kept until the server answers for something")
        XCTAssertEqual(Set(ProgressQueue(url: url).entries.keys), ["a", "b"])
    }

    func testJellyfinDatesWithSevenFractionDigits() {
        XCTAssertEqual(ProgressQueue.date("2026-11-10T08:30:00.0000000Z"), ProgressQueue.date("2026-11-10T08:30:00Z"))
        XCTAssertNotNil(ProgressQueue.date("2026-11-10T08:30:00Z"))
    }
}

final class DownloadPlannerTests: XCTestCase {
    func episode(_ id: String, series: String) -> BaseItem {
        var item = BaseItem(id: id, name: id, type: .episode)
        item.seriesId = series
        return item
    }

    func film(_ id: String) -> BaseItem { BaseItem(id: id, name: id, type: .movie) }

    let gb: Int64 = 1_000_000_000

    func testSmartDownloadsSwapsAFinishedEpisodeForTheNext() {
        let finished = download("silo-3", kind: .user, type: .episode)
        let next = episode("silo-4", series: "silo")
        let swap = DownloadPlanner.afterFinishing(finished, next: next, records: [finished])
        XCTAssertEqual(swap.delete, "silo-3")
        XCTAssertEqual(swap.download?.item.id, "silo-4")
        XCTAssertEqual(swap.download?.kind, .user, "the user's own, as the finished one was")

        let pick = download("silo-3", kind: .forYou, type: .episode)
        XCTAssertEqual(DownloadPlanner.afterFinishing(pick, next: next, records: [pick]).download?.kind, .forYou)

        let end = DownloadPlanner.afterFinishing(finished, next: nil, records: [finished])
        XCTAssertEqual(end.delete, "silo-3", "end of the series: deleted, nothing new")
        XCTAssertNil(end.download)

        let have = download("silo-4", kind: .user, type: .episode)
        XCTAssertNil(DownloadPlanner.afterFinishing(finished, next: next, records: [finished, have]).download,
                     "the next one is already on the phone")

        let movie = download("finch", kind: .user, type: .movie)
        let none = DownloadPlanner.afterFinishing(movie, next: nil, records: [movie])
        XCTAssertNil(none.delete, "a film stays")
        XCTAssertNil(none.download)
    }

    func testKeepsThreeEpisodesOfThreeShowsAndThreeFilmsInRounds() {
        let shows = [["a2", "a3", "a4", "a5"].map { episode($0, series: "a") }, ["b5", "b6"].map { episode($0, series: "b") },
                     ["c1", "c2", "c3"].map { episode($0, series: "c") }, [episode("d9", series: "d")]]
        let resume = [episode("a1", series: "a"), film("finch"), film("dune"), film("alien"), film("tron")]
        let plan = DownloadPlanner.forYou(shows: shows, resume: resume, records: [], dismissed: [], busy: [],
                                          freeBytes: 100 * gb, size: { _ in self.gb })
        XCTAssertEqual(plan.download.map(\.id), ["a2", "b5", "c1", "finch", "a3", "b6", "c2", "dune", "a4", "c3", "alien"],
                       "every show's next episode before any show's third; d is the fourth show")
    }

    func testStopsAtTheBudgetWithoutSkippingAhead() {
        let shows = [[episode("a2", series: "a")], [episode("b5", series: "b")], [episode("c1", series: "c")]]
        let sizes: [String: Int64] = ["a2": 12 * gb, "b5": 12 * gb, "c1": 12 * gb, "finch": 2 * gb]
        let plan = DownloadPlanner.forYou(shows: shows, resume: [film("finch")], records: [], dismissed: [], busy: [],
                                          freeBytes: 100 * gb, size: { sizes[$0.id]! })
        XCTAssertEqual(plan.download.map(\.id), ["a2", "b5"], "c1 would pass 30 GB, and the small film waits behind it")
    }

    func testKeepsFiveGigabytesFree() {
        let plan = DownloadPlanner.forYou(shows: [[episode("a2", series: "a")]], resume: [], records: [], dismissed: [], busy: [],
                                          freeBytes: 6 * gb, size: { _ in 3 * self.gb })
        XCTAssertEqual(plan.download, [])
        // Space a download under way still needs counts as taken.
        var underWay = download("x", kind: .user)
        underWay.status = .downloading
        underWay.expectedBytes = 4 * gb
        let tight = DownloadPlanner.forYou(shows: [[episode("a2", series: "a")]], resume: [], records: [underWay], dismissed: [], busy: [],
                                           freeBytes: 11 * gb, size: { _ in 3 * self.gb })
        XCTAssertEqual(tight.download, [], "11 GB free, 4 GB still coming: 3 GB more would leave 4")
    }

    func testUserDownloadsCountAsReadyAndDismissedPicksStayOut() {
        let shows = [[episode("a2", series: "a")], [episode("b5", series: "b")]]
        var mine = download("a2", kind: .user, type: .episode)
        mine.status = .done
        mine.receivedBytes = 14 * gb
        let plan = DownloadPlanner.forYou(shows: shows, resume: [film("finch")], records: [mine], dismissed: ["b5"], busy: [],
                                          freeBytes: 100 * gb, size: { _ in 3 * self.gb })
        XCTAssertEqual(plan.download.map(\.id), ["finch"], "a2 is the user's (not counted), b5 was deleted by hand")
        XCTAssertEqual(plan.delete, [])
        XCTAssertEqual(DownloadPlanner.stillDismissed(["b5", "gone"], shows: shows, resume: []), ["b5"],
                       "a dismissed pick that left the rows may be picked again later")
    }

    func testDeletesPicksNoLongerWantedButNotTheUsersOrBusyOnes() {
        var old = download("a1", kind: .forYou, type: .episode)
        old.status = .done
        let playing = download("b4", kind: .forYou, type: .episode)
        let mine = download("z1", kind: .user, type: .episode)
        let plan = DownloadPlanner.forYou(shows: [[episode("a2", series: "a")]], resume: [], records: [old, playing, mine],
                                          dismissed: [], busy: ["b4"], freeBytes: 100 * gb, size: { _ in self.gb })
        XCTAssertEqual(plan.delete, ["a1"])
        XCTAssertEqual(plan.download.map(\.id), ["a2"])
    }
}

func download(_ id: String, kind: DownloadRecord.Kind, type: ItemKind = .movie) -> DownloadRecord {
    DownloadRecord(item: BaseItem(id: id, name: id, type: type), kind: kind, isCopy: false, mediaFile: "media.mkv",
                   expectedBytes: 1_000_000_000)
}

func source(streams: [MediaStream]) -> MediaSourceInfo {
    var source = try! JSONDecoder().decode(MediaSourceInfo.self, from: Data("{}".utf8))
    source.id = "src"
    source.mediaStreams = streams
    return source
}

/// A download plays in the same player, answered from the phone.
@MainActor
final class LocalPlaybackTests: XCTestCase {
    final class Reports: @unchecked Sendable {
        let lock = NSLock()
        var all: [(id: String, position: Double, stopped: Bool)] = []
        func add(_ id: String, _ position: Double, _ stopped: Bool) { lock.withLock { all.append((id, position, stopped)) } }
        var stops: [Double] { lock.withLock { all.filter(\.stopped).map(\.position) } }
    }

    func testACopyPlaysFromThePhoneWithItsSubtitlesAndNoQualityMenu() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("1\n00:00:01,000 --> 00:00:04,000\nHello from the phone\n".utf8)
            .write(to: folder.appendingPathComponent(LocalPlaybackService.subtitleFile(2, picture: false)))

        var item = movie(height: 2160)
        item.mediaSources = [DownloadedSource.make(item.mediaSources![0], isCopy: true, audio: nil, subtitles: [2])]
        var download = DownloadRecord(item: item, kind: .user, isCopy: true, mediaFile: "media.ts", expectedBytes: 1)
        download.status = .done
        download.timelineOffset = -1.44
        let reports = Reports()
        let service = LocalPlaybackService(record: download, folder: folder,
                                           userData: UserItemData(playbackPositionTicks: Ticks.from(seconds: 120)),
                                           onReport: { reports.add($0, $1, $2) })

        var engines: [FakeEngine] = []
        let controller = PlaybackController(engineFactory: { let e = FakeEngine(); engines.append(e); return e },
                                            preferences: AppPreferences(defaults: UserDefaults(suiteName: "lp-\(UUID().uuidString)")!),
                                            capabilities: PlaybackCapabilities(av1: false))
        controller.start(item: item, resume: true, service: service)
        let started = await eventually { controller.session != nil }
        XCTAssertTrue(started, "\(controller.status)")
        let engine = engines.last!
        let (source, startAt) = engine.prepared[0]
        XCTAssertEqual(source.url, folder.appendingPathComponent("media.ts"))
        XCTAssertTrue(source.headers.isEmpty)
        XCTAssertEqual(source.timelineOffset, -1.44)
        XCTAssertNil(source.audioTrack, "a copy has one audio track")
        XCTAssertEqual(startAt, 120, "from where the phone knows the user stopped")
        XCTAssertEqual(controller.qualityOptions, [])
        XCTAssertEqual(controller.qualityLabel, "Downloaded")
        XCTAssertEqual(controller.subtitleOptions.map(\.id), [2])

        controller.selectSubtitle(2)
        let cues = await eventually { engine.externalCues?.first?.text == "Hello from the phone" }
        XCTAssertTrue(cues, "subtitles from the file beside the copy")

        engine.currentTime = 300
        controller.stop()
        let stopped = await eventually { reports.stops == [300] }
        XCTAssertTrue(stopped, "the stop goes to the phone's queue: \(reports.all)")
    }
}

@MainActor
final class DownloadsTests: XCTestCase {
    final class FakeTransfer: DownloadTransfer {
        var begun: [(id: String, url: URL?, resume: Data?, destination: URL)] = []
        var cancelled: [String] = []
        func begin(id: String, request: URLRequest, resumeData: Data?, destination: URL) {
            begun.append((id, request.url, resumeData, destination))
        }
        func cancel(id: String) { cancelled.append(id) }
        func cancelAll() { cancelled.append("*") }
    }

    final class FakeServer: DownloadServer, @unchecked Sendable {
        /// Who is signed in: "address|user id".
        var account: String? = "https://jf.test|frank"
        var streams: [String: ResolvedStream] = [:]
        var items: [String: BaseItem] = [:]
        var nextUpBySeries: [String: BaseItem] = [:]
        var nextUpRow: [BaseItem] = []
        var subtitleLanguage: String?
        var subtitleMode: SubtitlePreferences.Mode?
        var preferencesError: Error?
        func subtitlePreferences() async throws -> SubtitlePreferences {
            if let preferencesError { throw preferencesError }
            return SubtitlePreferences(language: subtitleLanguage, mode: subtitleMode)
        }
        var seriesWatched: [String: String] = [:]
        var onSeriesQuery: (() -> Void)?
        func seriesLastPlayedDate(seriesId: String) async throws -> String? {
            onSeriesQuery?()
            try await Task.sleep(nanoseconds: 50_000_000)
            return seriesWatched[seriesId]
        }
        var coming: [String: [BaseItem]] = [:]
        var ended: [String] = []
        var userData: [String: UserItemData] = [:]
        var updates: [String] = []
        var subtitleAsks: [Int] = []
        /// The record `SendToPhone` keeps; nil reads fail as with no connection.
        var prefs: [String: String]? = [:]
        var prefWrites = 0
        /// Items whose fetch fails as with no connection.
        var unreachable: Set<String> = []
        let files: URL

        init(files: URL) { self.files = files }

        /// What asking how to download fails with, once (e.g. a dropped connection).
        var resolveError: Error?
        /// Runs while the request is out (e.g. the user deleting the download meanwhile).
        var onResolve: (() -> Void)?
        func resolveDownload(_ item: BaseItem) async throws -> ResolvedStream {
            onResolve?()
            if let error = resolveError { resolveError = nil; throw error }
            guard let stream = streams[item.id] else { throw JellyfinError.noPlayableStream(nil) }
            return stream
        }
        /// How long each ask for an item takes, in the order they come; none left: answered at once.
        var itemWaits: [TimeInterval] = []
        func item(id: String) async throws -> BaseItem {
            if !itemWaits.isEmpty {
                let wait = itemWaits.removeFirst()
                try? await Task.sleep(for: .seconds(wait))
            }
            if unreachable.contains(id) { throw URLError(.notConnectedToInternet) }
            guard let item = items[id] else { throw JellyfinError.server(status: 404, message: nil) }
            return item
        }
        func customPreferences(id: String) async throws -> [String: String] {
            guard id == SendToPhone.recordId, let prefs else { throw URLError(.notConnectedToInternet) }
            return prefs
        }
        func setCustomPreferences(_ preferences: [String: String], id: String) async throws {
            guard id == SendToPhone.recordId, prefs != nil else { throw URLError(.notConnectedToInternet) }
            prefs = preferences
            prefWrites += 1
        }
        func nextUp(limit: Int, seriesId: String?) async throws -> [BaseItem] {
            seriesId.map { nextUpBySeries[$0].map { [$0] } ?? [] } ?? nextUpRow
        }
        /// Each ask for the episodes from one on: "series:from:limit".
        var episodeAsks: [String] = []
        func episodes(seriesId: String, from startItemId: String, limit: Int) async throws -> [BaseItem] {
            episodeAsks.append("\(seriesId):\(startItemId):\(limit)")
            guard let coming = coming[seriesId] else { throw JellyfinError.noPlayableStream(nil) }
            return Array(coming.prefix(limit))
        }
        func resumeItems(limit: Int) async throws -> [BaseItem] { [] }
        func endEncoding(playSessionId: String) async throws { ended.append(playSessionId) }
        func userData(itemId: String) async throws -> UserItemData? { userData[itemId] }
        var failUpdates = false
        func updateUserData(_ itemId: String, positionSeconds: Double, played: Bool, lastPlayed: Date) async throws -> UserItemData {
            if failUpdates { throw JellyfinError.network("offline") }
            updates.append(itemId)
            return UserItemData(played: played)
        }
        func request(_ url: URL) -> URLRequest { URLRequest(url: url) }
        func subtitleURL(itemId: String, mediaSourceId: String, streamIndex: Int, picture: Bool) -> URL {
            subtitleAsks.append(streamIndex)
            return files.appendingPathComponent("sub\(streamIndex).\(picture ? "sup" : "srt")")
        }
        var previewAsks: [Int] = []
        /// Where the sheets are instead of `files` (`SheetHost`).
        var previewHost: URL?
        func previewURL(itemId: String, mediaSourceId: String, width: Int, index: Int) -> URL {
            previewAsks.append(index)
            if let previewHost { return previewHost.appendingPathComponent("\(index).jpg") }
            return files.appendingPathComponent("sheet-\(mediaSourceId)-\(width)-\(index).jpg")
        }
        func posterURL(for item: BaseItem) -> URL? { files.appendingPathComponent("poster-\(item.id).jpg") }
        /// Each ask for a title's segments (its intro, credits), by item id.
        var segmentAsks: [String] = []
        func segmentsURL(itemId: String) -> URL {
            segmentAsks.append(itemId)
            return files.appendingPathComponent("segments-\(itemId).json")
        }
    }

    var root: URL!
    var transfer: FakeTransfer!
    var server: FakeServer!
    var probed: (start: Double, duration: Double?) = (0, 600)
    nonisolated(unsafe) var probedOnMainThread: Bool?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        transfer = FakeTransfer()
        server = FakeServer(files: root)
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHi\n".utf8).write(to: root.appendingPathComponent("sub2.srt"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func makeDownloads(free: Int64 = 100_000_000_000) -> Downloads {
        let downloads = Downloads(store: DownloadStore(root: root.appendingPathComponent("store")), server: { [server] in server },
                                  probe: { [unowned self] _ in self.probedOnMainThread = Thread.isMainThread; return self.probed })
        downloads.transfer = transfer
        downloads.freeBytes = { free }
        // No languages known: every subtitle track, whatever the machine running the tests is set to.
        downloads.preferredLanguages = { [] }
        return downloads
    }

    func film(_ id: String, bitrate: Int = 20_000_000) -> BaseItem {
        var item = movie()
        item.id = id
        item.mediaSources![0].size = 3_000_000_000
        item.mediaSources![0].bitrate = bitrate
        item.mediaSources![0].container = "mkv"
        return item
    }

    func stream(_ item: BaseItem, copy: Bool, session: String? = nil) -> ResolvedStream {
        ResolvedStream(url: URL(string: "https://jf.test/\(item.id)/\(copy ? "stream.ts" : "stream")")!,
                       playMethod: copy ? .transcode : .directPlay, mediaSource: item.mediaSources![0],
                       mediaSourceId: "src", playSessionId: session, timelineOffset: 0)
    }

    /// Writes the file the transfer would have saved, then reports it finished.
    func finish(_ downloads: Downloads, _ id: String) async throws {
        let destination = transfer.begun.last { $0.id == id }!.destination
        try Data(count: 4096).write(to: destination)
        await downloads.finished(id)
    }

    func testAnOriginalDownloadsAsItIsWithItsExternalSubtitles() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.items["small"] = item
        server.streams["small"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        let record = try XCTUnwrap(downloads.record("small"))
        XCTAssertFalse(record.isCopy)
        XCTAssertEqual(record.mediaFile, "media.mkv")
        XCTAssertEqual(record.status, .downloading)
        XCTAssertEqual(record.expectedBytes, 3_000_000_000, "the file's own size")
        XCTAssertEqual(transfer.begun.map(\.url?.path), ["/small/stream"])
        XCTAssertEqual(record.source?.subtitleStreams.map(\.index), [2, 3], "embedded tracks stay; external 4's file never came")
        try await finish(downloads, "small")
        XCTAssertEqual(downloads.record("small")?.status, .done)
        XCTAssertEqual(downloads.fraction(downloads.record("small")!), 1)
        XCTAssertNotNil(downloads.playbackService(for: item))
    }

    func testAFinishedDownloadIsAnnounced() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.streams["small"] = stream(item, copy: false)
        let downloads = makeDownloads()
        var announced = 0
        downloads.onFinished = { announced += 1 }
        await downloads.download(item)
        XCTAssertEqual(announced, 0)
        try await finish(downloads, "small")
        XCTAssertEqual(announced, 1, "the iPhone sends it to the car from here, in the background too")
    }

    func testAPosterThatDidNotComeIsFetchedOnTheNextSync() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.items["small"] = item
        server.streams["small"] = stream(item, copy: false)
        let downloads = makeDownloads()
        let poster = downloads.store.file("small", LocalPlaybackService.posterFile)
        await downloads.download(item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: poster.path), "the server didn't send it")
        try Data("JPEG".utf8).write(to: root.appendingPathComponent("poster-small.jpg"))
        nonisolated(unsafe) var redrawn = false
        withObservationTracking { _ = downloads.postersArrived } onChange: { redrawn = true }
        await downloads.sync()
        XCTAssertEqual(try? Data(contentsOf: poster), Data("JPEG".utf8))
        XCTAssertTrue(redrawn, "the row redraws: its record didn't change, the file did")
    }

    /// Saved with the film, so scrubbing it shows pictures with no connection. A sheet that didn't
    /// come is asked for on the next sync; the ones here aren't asked for again.
    func testScrubPreviewsComeWithTheDownload() async throws {
        var item = film("small", bitrate: 5_000_000)
        item.trickplay = ["src": ["4": smallTrickplay]]   // 20 pictures, 4 a sheet
        server.items["small"] = item
        server.streams["small"] = stream(item, copy: false)
        let sheet = try trickplaySheetFixture()
        for index in 0..<3 { try sheet.write(to: root.appendingPathComponent("sheet-src-4-\(index).jpg")) }
        let downloads = makeDownloads()
        await downloads.download(item)
        await downloads.previewsTask?.value
        XCTAssertEqual(server.previewAsks, [0, 1, 2, 3], "stops at the first that doesn't come")
        try await finish(downloads, "small")
        await downloads.previewsTask?.value
        for index in 3..<5 { try sheet.write(to: root.appendingPathComponent("sheet-src-4-\(index).jpg")) }
        server.previewAsks = []
        await downloads.sync()
        await downloads.previewsTask?.value
        XCTAssertEqual(server.previewAsks, [3, 4])
        await downloads.sync()
        await downloads.previewsTask?.value
        XCTAssertEqual(server.previewAsks, [3, 4], "all here")

        let service = try XCTUnwrap(downloads.playbackService(for: item))
        let playing = try await service.item(id: "small")
        let previews = try XCTUnwrap(PlaybackController.previews(for: playing, mediaSourceId: "src", service: service))
        _ = previews.image(at: 195)
        let shown = await eventually { previews.image(at: 195) != nil }
        XCTAssertTrue(shown, "the last sheet, from the phone")
    }

    /// Answers a sheet by its number: 0 a picture, 1 a login page with status 200, 2 a 404, 3 a proxy's
    /// 502; from 4 on no connection.
    final class SheetHost: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "sheets.test" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let index = Int(request.url!.deletingPathExtension().lastPathComponent)!
            guard index < 4 else { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
            let body = index == 0 ? try! trickplaySheetFixture() : Data("<html>Sign in to the hotel Wi-Fi</html>".utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: [200, 200, 404, 502][index], httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// Neither a web page nor a refusal is kept as a picture or asked for at every sync; a server out
    /// of reach ends the pass instead of costing every title a timeout.
    func testWhatIsNotAPictureIsNotKept() async throws {
        URLProtocol.registerClass(SheetHost.self)
        defer { URLProtocol.unregisterClass(SheetHost.self) }
        let downloads = makeDownloads()
        func add(_ id: String, skipping here: Range<Int>) async throws {
            var item = film(id, bitrate: 5_000_000)
            item.trickplay = ["src": ["4": smallTrickplay]]
            server.items[id] = item
            server.streams[id] = stream(item, copy: false)
            server.previewHost = nil
            await downloads.download(item)
            await downloads.previewsTask?.value
            for index in here { try Data("here".utf8).write(to: downloads.store.file(id, LocalPlaybackService.previewFile(width: 4, index: index))) }
            server.previewHost = URL(string: "https://sheets.test")
            server.previewAsks = []
        }
        func have(_ id: String, _ index: Int) -> Bool {
            FileManager.default.fileExists(atPath: downloads.store.file(id, LocalPlaybackService.previewFile(width: 4, index: index)).path)
        }
        for (id, here, asked) in [("page", 0..<0, [0, 1]), ("gone", 0..<2, [2])] {
            try await add(id, skipping: here)
            for _ in 0..<2 { await downloads.startNext(); await downloads.previewsTask?.value }
            XCTAssertEqual(server.previewAsks, asked, "\(id): once")
            XCTAssertFalse(have(id, asked.last!), id)
        }
        XCTAssertTrue(have("page", 0))
        try await add("far", skipping: 0..<3)
        try await add("far2", skipping: 0..<3)
        await downloads.startNext()
        await downloads.previewsTask?.value
        XCTAssertEqual(server.previewAsks, [3], "502: the second title isn't tried")
        for id in ["far", "far2"] { try Data("here".utf8).write(to: downloads.store.file(id, LocalPlaybackService.previewFile(width: 4, index: 3))) }
        await downloads.startNext()
        await downloads.previewsTask?.value
        XCTAssertEqual(server.previewAsks, [3, 4], "tried again, and no connection ends it too")
    }

    /// Films already on the phone, saved before the server had made the pictures or the app kept them.
    func testAnOlderDownloadGetsItsScrubPreviews() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.items["small"] = item
        server.streams["small"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "small")
        var made = item
        made.trickplay = ["src": ["4": smallTrickplay]]
        server.items["small"] = made
        for index in 0..<5 { try trickplaySheetFixture().write(to: root.appendingPathComponent("sheet-src-4-\(index).jpg")) }
        await downloads.previewsTask?.value
        // Asked once a launch: this is the next one.
        let relaunched = makeDownloads()
        await relaunched.sync()
        await relaunched.previewsTask?.value
        XCTAssertEqual(server.previewAsks, [0, 1, 2, 3, 4])
        XCTAssertEqual(relaunched.record("small")?.item.trickplay, made.trickplay)
        XCTAssertEqual(DownloadStore(root: root.appendingPathComponent("store")).record(id: "small")?.item.trickplay, made.trickplay, "kept for the next launch")
    }

    /// Avatar's English track: the server was still pulling it out of the remux when the download
    /// asked, so it came on a later sync instead of never.
    func testASubtitleThatDidNotComeIsFetchedOnTheNextSync() async throws {
        var item = film("remux")
        item.mediaSources![0].defaultSubtitleStreamIndex = 3
        server.items["remux"] = item
        server.streams["remux"] = stream(item, copy: true)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "remux")
        XCTAssertEqual(downloads.record("remux")?.source?.subtitleStreams.map(\.index), [2], "3's file wasn't ready")
        try Data("PG".utf8).write(to: root.appendingPathComponent("sub3.sup"))
        server.subtitleAsks = []
        await downloads.sync()
        XCTAssertEqual(server.subtitleAsks, [3, 4], "only the missing tracks (external 4 never comes)")
        let record = try XCTUnwrap(downloads.record("remux"))
        XCTAssertEqual(record.source?.subtitleStreams.map(\.index), [2, 3])
        XCTAssertEqual(record.source?.subtitleStreams.last?.isExternal, true)
        XCTAssertEqual(record.source?.defaultSubtitleStreamIndex, 3, "selected at the start again")
        XCTAssertEqual(record.source?.audioStreams.map(\.index), [1], "still the copy's one audio track")
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.store.file("remux", "sub-3.sup").path))
    }

    /// A track the server never sends is asked for once a launch, not on every sync.
    func testAMissingSubtitleIsAskedForOnceALaunch() async throws {
        let item = film("remux")
        server.items["remux"] = item
        server.streams["remux"] = stream(item, copy: true)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "remux")
        server.subtitleAsks = []
        await downloads.sync()
        await downloads.sync()
        XCTAssertEqual(server.subtitleAsks, [3, 4])
        XCTAssertEqual(downloads.record("remux")?.source?.subtitleStreams.map(\.index), [2])
    }

    /// What the Mac sent: taken as the user's own download and off the queue; one already here or
    /// gone from the server leaves without a download; Jellyfin's own entries aren't written back.
    func testTheMacsQueueIsTakenOnTheSync() async throws {
        let sent = film("sent", bitrate: 5_000_000), had = film("had", bitrate: 5_000_000)
        server.items = ["sent": sent, "had": had]
        server.streams = ["sent": stream(sent, copy: false), "had": stream(had, copy: false)]
        let downloads = makeDownloads()
        await downloads.download(had)
        server.prefs = ["item.sent": "2026-11-30T10:00:00Z", "item.had": "2026-11-30T10:01:00Z",
                        "item.gone": "2026-11-30T10:02:00Z", "skipForwardLength": "15000"]
        await downloads.sync()
        XCTAssertEqual(downloads.record("sent")?.kind, .user)
        XCTAssertEqual(downloads.records.filter { $0.id == "had" }.count, 1, "one copy")
        XCTAssertNil(downloads.record("gone"))
        XCTAssertEqual(server.prefs?.keys.sorted(), ["have.had", "have.sent", "phone"],
                       "taken; what the phone holds; the phone marked; nothing of Jellyfin's")
    }

    func testWatchedSinceQueuedIsNotDownloadedAndWatchedSinceBeganIsCancelled() async throws {
        // Queued at 10:00: one marked watched at 11:00, one watched before (queued to watch again).
        var marked = film("marked", bitrate: 5_000_000)
        marked.userData = UserItemData(played: true, lastPlayedDate: "2026-11-30T11:00:00.0000000Z")
        var again = film("again", bitrate: 5_000_000)
        again.userData = UserItemData(played: true, lastPlayedDate: "2026-11-29T20:00:00.0000000Z")
        server.items = ["marked": marked, "again": again]
        server.streams = ["marked": stream(marked, copy: false), "again": stream(again, copy: false)]
        server.prefs = ["item.marked": "2026-11-30T10:00:00Z", "item.again": "2026-11-30T10:00:01Z"]
        let downloads = makeDownloads()
        await downloads.sync()
        XCTAssertNil(downloads.record("marked"), "watched since it was queued: not downloaded")
        XCTAssertNotNil(downloads.record("again"), "queued to watch again: downloaded")
        XCTAssertFalse(SendToPhone.isQueued("marked", in: server.prefs ?? [:]), "and off the queue")

        // Being watched again elsewhere (played, with a position): kept.
        let later = ISO8601DateFormatter().string(from: Date().addingTimeInterval(60))
        server.userData["again"] = UserItemData(playbackPositionTicks: 600_000_000, played: true, lastPlayedDate: later)
        downloads.lastWatchedCheck = nil
        await downloads.sync()
        XCTAssertNotNil(downloads.record("again"))
        // Downloading, then marked watched elsewhere: cancelled at the next check.
        server.userData["again"] = UserItemData(played: true, lastPlayedDate: later)
        await downloads.sync()
        XCTAssertNotNil(downloads.record("again"), "at most every 5 minutes")
        downloads.lastWatchedCheck = nil
        await downloads.sync()
        XCTAssertNil(downloads.record("again"))
        XCTAssertTrue(transfer.cancelled.contains("again"))
    }

    func testWatchedSinceRule() {
        let queued = ISO8601DateFormatter().date(from: "2026-11-30T10:00:00Z")!
        func item(_ played: Bool, _ last: String?) -> BaseItem {
            var item = BaseItem(id: "x", name: "X", type: .episode)
            item.userData = UserItemData(played: played, lastPlayedDate: last)
            return item
        }
        XCTAssertTrue(SendToPhone.watched(item(true, "2026-11-30T10:00:05.1234567Z"), since: queued))
        XCTAssertFalse(SendToPhone.watched(item(true, "2026-11-30T09:59:00Z"), since: queued), "watched before: to watch again")
        XCTAssertFalse(SendToPhone.watched(item(false, "2026-11-30T11:00:00Z"), since: queued), "started, not watched")
        XCTAssertFalse(SendToPhone.watched(item(true, nil), since: queued))
        var rewatching = item(true, "2026-11-30T11:00:00Z")
        rewatching.userData?.playbackPositionTicks = 600_000_000
        XCTAssertFalse(SendToPhone.watched(rewatching, since: queued), "watched before, being watched again now")
        let prefs = ["item.x": "2026-11-30T10:00:00Z"]
        XCTAssertEqual(SendToPhone.watchedSinceQueued([item(true, "2026-11-30T12:00:00Z")], prefs: prefs), ["x"])
        XCTAssertEqual(SendToPhone.watchedSinceQueued([item(true, "2026-11-30T09:00:00Z")], prefs: prefs), [])
    }

    /// The Mac shows On phone from what the last sync wrote, so a delete reaches it at the next one.
    func testWhatThePhoneHoldsIsWrittenOnlyWhenItChanges() async {
        let had = film("had", bitrate: 5_000_000)
        server.items = ["had": had]
        server.streams = ["had": stream(had, copy: false)]
        server.prefs = ["phone": "2026-11-29T08:00:00Z"]
        let downloads = makeDownloads()
        await downloads.download(had)
        await downloads.sync()
        await downloads.sync()
        XCTAssertEqual(server.prefWrites, 1)
        XCTAssertTrue(SendToPhone.isOnPhone("had", in: server.prefs ?? [:]))
        downloads.delete("had")
        await downloads.sync()
        XCTAssertEqual(server.prefs, ["phone": "2026-11-29T08:00:00Z"])
    }

    func testTheQueueWaitsWhileTheServerIsOutOfReach() async {
        let a = film("a", bitrate: 5_000_000)
        server.items = ["a": a]
        server.streams = ["a": stream(a, copy: false)]
        server.unreachable = ["b"]
        server.prefs = ["item.b": "2026-11-30T10:00:00Z", "item.a": "2026-11-30T10:01:00Z", "phone": "2026-11-29T08:00:00Z"]
        let downloads = makeDownloads()
        await downloads.sync()
        XCTAssertNil(downloads.record("a"), "taken in order: b failed, so a waits too")
        XCTAssertEqual(server.prefWrites, 0)
        server.prefs = nil
        await downloads.sync()
        XCTAssertNil(downloads.record("a"))
        server.unreachable = []
        server.prefs = ["item.b": "2026-11-30T10:00:00Z", "item.a": "2026-11-30T10:01:00Z", "phone": "2026-11-29T08:00:00Z"]
        await downloads.sync()
        XCTAssertNotNil(downloads.record("a"))
        XCTAssertEqual(server.prefs, ["phone": "2026-11-29T08:00:00Z", "have.a": "1"])
    }

    func testThePhoneMarksItselfOnTheFirstSync() async {
        let downloads = makeDownloads()
        await downloads.sync()
        XCTAssertTrue(SendToPhone.hasPhone(server.prefs ?? [:]))
        await downloads.sync()
        XCTAssertEqual(server.prefWrites, 1, "nothing to write the second time")
    }

    func testACopyStoresItsStartAndEndsItsEncode() async throws {
        let item = film("remux")
        server.streams["remux"] = stream(item, copy: true, session: "ps1")
        try Data("PG".utf8).write(to: root.appendingPathComponent("sub3.sup"))
        let downloads = makeDownloads()
        await downloads.download(item)
        XCTAssertEqual(downloads.record("remux")?.mediaFile, "media.ts")
        XCTAssertEqual(downloads.record("remux")?.source?.audioStreams.map(\.index), [1], "one audio track")
        XCTAssertEqual(downloads.record("remux")?.source?.subtitleStreams.map(\.index), [2, 3],
                       "the tracks whose files came, the picture one too though it isn't the default")
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.store.file("remux", "sub-2.srt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.store.file("remux", "sub-3.sup").path))
        probed = (1.44, 600)
        try await finish(downloads, "remux")
        XCTAssertEqual(downloads.record("remux")?.status, .done)
        XCTAssertEqual(downloads.record("remux")?.timelineOffset, -1.44)
        XCTAssertEqual(probedOnMainThread, false, "probing reads megabytes: not on the main thread")
        let ended = await eventually { self.server.ended == ["ps1"] }
        XCTAssertTrue(ended, "the server stops encoding: \(server.ended)")
    }

    func testACopyTheServerCutShortFailsWithoutAnotherEncode() async throws {
        let item = film("remux")
        server.streams["remux"] = stream(item, copy: true, session: "ps1")
        let downloads = makeDownloads()
        await downloads.download(item)
        probed = (1.44, 300)
        try await finish(downloads, "remux")
        XCTAssertEqual(transfer.begun.count, 1, "the same encode would fail the same way")
        XCTAssertEqual(downloads.record("remux")?.status, .failed("The server stopped making the copy"))
        let ended = await eventually { self.server.ended == ["ps1"] }
        XCTAssertTrue(ended, "the server stops encoding: \(server.ended)")
        await downloads.tryAgain("remux")
        XCTAssertEqual(transfer.begun.count, 2)
    }

    func testOneCopyAtATimeAndOriginalsAlongside() async throws {
        let a = film("a"), b = film("b"), small = film("small", bitrate: 4_000_000)
        server.streams = ["a": stream(a, copy: true), "b": stream(b, copy: true), "small": stream(small, copy: false)]
        let downloads = makeDownloads()
        await downloads.download(a)
        await downloads.download(b)
        await downloads.download(small)
        XCTAssertEqual(transfer.begun.map(\.id), ["a", "small"])
        XCTAssertEqual(downloads.record("b")?.status, .queued)
        try await finish(downloads, "a")
        XCTAssertEqual(transfer.begun.map(\.id), ["a", "small", "b"])
    }

    func testAnInterruptedOriginalResumes() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.streams["small"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        await downloads.failed("small", error: URLError(.networkConnectionLost), resumeData: Data("resume".utf8))
        XCTAssertEqual(transfer.begun.last?.resume, Data("resume".utf8))
        XCTAssertEqual(downloads.record("small")?.status, .downloading)
    }

    func testALostConnectionBeforeTheTransferStaysQueued() async {
        let item = film("small", bitrate: 5_000_000)
        server.streams["small"] = stream(item, copy: false)
        server.resolveError = JellyfinError.network("The network connection was lost.")
        let downloads = makeDownloads()
        await downloads.download(item)
        XCTAssertEqual(downloads.record("small")?.status, .queued, "not failed: the next sync begins it")
        XCTAssertTrue(transfer.begun.isEmpty)
        await downloads.startNext()
        XCTAssertEqual(downloads.record("small")?.status, .downloading)
        XCTAssertEqual(transfer.begun.map(\.id), ["small"])
        // iOS ending the background time cancels the request: still queued.
        let late = film("late")
        server.streams["late"] = stream(late, copy: false)
        server.resolveError = CancellationError()
        await downloads.download(late)
        XCTAssertEqual(downloads.record("late")?.status, .queued)
        downloads.delete("late")
        // Deleted while the request was out: stays deleted.
        let flaky = film("flaky")
        server.resolveError = JellyfinError.network("lost")
        server.onResolve = { [unowned downloads] in downloads.delete("flaky") }
        await downloads.download(flaky)
        server.onResolve = nil
        XCTAssertNil(downloads.record("flaky"), "not brought back as queued")
        // A real refusal still fails it.
        let other = film("gone")
        server.resolveError = JellyfinError.server(status: 404, message: nil)
        await downloads.download(other)
        XCTAssertEqual(downloads.record("gone")?.status, .failed("The server said 404"))
        // The Downloads page's refresh tries every failed one again.
        server.streams["gone"] = stream(other, copy: false)
        await downloads.tryAgainFailed()
        XCTAssertEqual(downloads.record("gone")?.status, .downloading)
    }

    func testNotEnoughSpace() async {
        let item = film("remux")
        server.streams["remux"] = stream(item, copy: true)
        let downloads = makeDownloads(free: 1_000_000_000)
        await downloads.download(item)
        XCTAssertEqual(downloads.record("remux")?.status, .failed("Not enough space on this iPhone"))
        XCTAssertEqual(transfer.begun.count, 0)
    }

    func testDeletingAPickDismissesItAndStopsTheTransfer() async {
        let item = film("remux")
        server.streams["remux"] = stream(item, copy: true, session: "ps9")
        let downloads = makeDownloads()
        await downloads.download(item, kind: .forYou)
        downloads.delete("remux")
        XCTAssertNil(downloads.record("remux"))
        XCTAssertEqual(transfer.cancelled, ["remux"])
        XCTAssertEqual(downloads.store.dismissed, ["remux"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloads.store.folder("remux").path))
    }

    /// A copy brings only the user's subtitle languages (and forced or default tracks), not every
    /// track a remux carries.
    func testOnlyTheUsersSubtitleLanguagesAreFetched() {
        func track(_ index: Int, _ language: String?, codec: String = "subrip", forced: Bool = false) -> MediaStream {
            var stream = MediaStream(type: .subtitle, index: index, codec: codec)
            stream.language = language
            stream.isForced = forced
            stream.isTextSubtitleStream = codec != "pgssub"
            return stream
        }
        let source = source(streams: [track(2, "eng"), track(3, "spa"), track(4, "vie", codec: "pgssub"), track(5, "fre", codec: "pgssub"),
                                      track(6, "jpn", forced: true), track(7, nil)])
        let languages = SubtitleLanguages.codes(preferredLanguages: ["vi-VN", "en-US"], jellyfinPreference: nil)
        let fetched = Downloads.subtitlesToFetch(source, isCopy: true, languages: languages)
        XCTAssertEqual(fetched.map(\.index), [2, 4, 6])
        XCTAssertEqual(fetched.first { $0.index == 4 }?.picture, true)
        XCTAssertEqual(Downloads.subtitlesToFetch(source, isCopy: true).count, 6, "no languages known: every track")
    }

    func testTheJellyfinSubtitleLanguageComesWithTheSync() async {
        server.subtitleLanguage = "ger"
        let downloads = makeDownloads()
        downloads.preferredLanguages = { ["en"] }
        await downloads.sync()
        XCTAssertTrue(downloads.subtitleLanguages.isSuperset(of: ["eng", "ger", "deu"]), "\(downloads.subtitleLanguages)")
        server.subtitleLanguage = nil
        await downloads.sync()
        XCTAssertFalse(downloads.subtitleLanguages.contains("ger"), "unset in Jellyfin: gone here too")
    }

    /// The settings changed in Jellyfin after the download: it starts with them, offline too.
    func testADownloadFollowsTheSubtitleSettingsOfTheLastSync() async throws {
        var item = film("remux")
        item.mediaSources![0].defaultSubtitleStreamIndex = 3
        server.items["remux"] = item
        server.streams["remux"] = stream(item, copy: true)
        for (index, kind) in [(2, "srt"), (3, "sup"), (4, "srt")] {
            try Data("x".utf8).write(to: root.appendingPathComponent("sub\(index).\(kind)"))
        }
        let languages = { ["es", "fr"] }
        let downloads = makeDownloads()
        downloads.preferredLanguages = languages
        await downloads.download(item)
        try await finish(downloads, "remux")
        func pick(_ downloads: Downloads) -> Int? { downloads.playbackService(for: item)?.record.source?.defaultSubtitleStreamIndex }
        XCTAssertEqual(pick(downloads), 3, "nothing known yet: the pick it came with")
        server.subtitleLanguage = "fra"
        server.subtitleMode = .always
        await downloads.sync()
        XCTAssertEqual(pick(downloads), 4)
        server.preferencesError = URLError(.notConnectedToInternet)
        let relaunched = makeDownloads()
        relaunched.preferredLanguages = languages
        await relaunched.sync()
        XCTAssertEqual(pick(relaunched), 4, "kept without a connection")
        server.preferencesError = nil
        server.subtitleMode = .off
        await relaunched.sync()
        XCTAssertNil(pick(relaunched))
        XCTAssertEqual(relaunched.record("remux")?.source?.defaultSubtitleStreamIndex, 3, "the record itself is left alone")
    }

    /// A language set in Jellyfin later: its track is fetched at that sync, though this launch asked
    /// already, and the player starts on the SDH one.
    func testANewSubtitleLanguageIsFetchedAndPlayed() async throws {
        var item = film("remux")
        var sdh = MediaStream(type: .subtitle, index: 6, codec: "subrip")
        sdh.language = "eng"
        sdh.title = "English SDH"
        sdh.isTextSubtitleStream = true
        item.mediaSources![0].mediaStreams!.append(sdh)
        server.items["remux"] = item
        server.streams["remux"] = stream(item, copy: true)
        for (index, kind) in [(2, "srt"), (3, "sup"), (4, "srt"), (6, "srt")] {
            try Data("x".utf8).write(to: root.appendingPathComponent("sub\(index).\(kind)"))
        }
        let downloads = makeDownloads()
        downloads.preferredLanguages = { ["es"] }
        await downloads.download(item)
        try await finish(downloads, "remux")
        await downloads.sync()
        XCTAssertEqual(downloads.record("remux")?.source?.subtitleStreams.map(\.index), [3])
        server.subtitleLanguage = "eng"
        server.subtitleMode = .always
        await downloads.sync()
        XCTAssertEqual(downloads.record("remux")?.source?.subtitleStreams.map(\.index), [2, 3, 6])

        let controller = PlaybackController(engineFactory: { FakeEngine() },
                                            preferences: AppPreferences(defaults: UserDefaults(suiteName: "sdh-\(UUID().uuidString)")!),
                                            capabilities: PlaybackCapabilities(av1: false))
        controller.prefersSDH = true
        controller.start(item: item, resume: false, service: try XCTUnwrap(downloads.playbackService(for: item)))
        let started = await eventually { controller.selectedSubtitle != nil }
        XCTAssertTrue(started)
        XCTAssertEqual(controller.selectedSubtitle, 6)
        controller.stop()
    }

    func testViewingElsewhereMovesTheDownloadsResumePoint() async throws {
        let tv = film("finch", bitrate: 4_000_000), phone = film("dune", bitrate: 4_000_000), stale = film("silo", bitrate: 4_000_000)
        for item in [tv, phone, stale] { server.streams[item.id] = stream(item, copy: false) }
        let downloads = makeDownloads()
        for item in [tv, phone, stale] { await downloads.download(item) }
        for id in ["finch", "dune", "silo"] { try await finish(downloads, id) }
        // Watched on the TV since: newer on the server.
        server.userData["finch"] = UserItemData(playbackPositionTicks: Ticks.from(seconds: 400), played: false,
                                                lastPlayedDate: "2099-01-01T10:00:00.0000000Z")
        // Watched on the phone and not sent yet: the phone's stays (played on the reloaded instance below).
        server.userData["dune"] = UserItemData(playbackPositionTicks: Ticks.from(seconds: 5), played: false,
                                               lastPlayedDate: "2001-01-01T10:00:00.0000000Z")
        server.failUpdates = true
        // Older on the server than on the download (with nothing waiting to be sent): the download's stays.
        var silo = try XCTUnwrap(downloads.record("silo"))
        silo.item.userData = UserItemData(playbackPositionTicks: Ticks.from(seconds: 300), lastPlayedDate: "2030-01-01T00:00:00.0000000Z")
        try downloads.store.save(silo)
        let reloaded = Downloads(store: downloads.store, server: { [server] in server }, probe: { _ in (0, nil) })
        reloaded.preferredLanguages = { [] }
        reloaded.played("dune", position: 120, stopped: false)
        server.userData["silo"] = UserItemData(playbackPositionTicks: Ticks.from(seconds: 10), lastPlayedDate: "2001-01-01T00:00:00.0000000Z")
        await reloaded.sync()
        XCTAssertEqual(reloaded.record("finch")?.item.userData?.playbackPositionTicks, Ticks.from(seconds: 400))
        XCTAssertEqual(reloaded.record("dune")?.item.userData?.playbackPositionTicks, Ticks.from(seconds: 120))
        XCTAssertEqual(reloaded.record("silo")?.item.userData?.playbackPositionTicks, Ticks.from(seconds: 300))

        // Not again within 15 minutes.
        server.userData["silo"] = UserItemData(playbackPositionTicks: Ticks.from(seconds: 900), lastPlayedDate: "2099-01-01T00:00:00.0000000Z")
        await reloaded.sync()
        XCTAssertEqual(reloaded.record("silo")?.item.userData?.playbackPositionTicks, Ticks.from(seconds: 300))
    }

    func testASeriesKnowsWhenItWasLastWatched() async throws {
        var episode = film("s2e1", bitrate: 4_000_000)
        episode.type = .episode
        episode.seriesId = "silo"
        server.streams["s2e1"] = stream(episode, copy: false)
        let downloads = makeDownloads()
        await downloads.download(episode)
        try await finish(downloads, "s2e1")
        XCTAssertNil(downloads.seriesLastPlayed("silo"))
        // Season 1 was watched on the TV and its episodes are gone from the phone.
        server.seriesWatched["silo"] = "2026-12-10T20:00:00.0000000Z"
        await downloads.sync()
        XCTAssertEqual(downloads.seriesLastPlayed("silo"), ISO8601DateFormatter().date(from: "2026-12-10T20:00:00Z"))
        // Watching on the phone since is later.
        downloads.played("s2e1", position: 60, stopped: false)
        XCTAssertGreaterThan(try XCTUnwrap(downloads.seriesLastPlayed("silo")), ISO8601DateFormatter().date(from: "2026-12-10T20:00:00Z")!)
        XCTAssertNil(downloads.seriesLastPlayed("other"))

        // Marked unwatched on the server: the stored date goes at the next refresh (after 15 min).
        server.seriesWatched["silo"] = nil
        await downloads.signOut()
        XCTAssertNil(downloads.seriesLastPlayed("silo"), "sign-out forgets it")
    }

    func testASeriesDateFromBeforeASignOutIsNotKept() async throws {
        var episode = film("s2e1", bitrate: 4_000_000)
        episode.type = .episode
        episode.seriesId = "silo"
        server.streams["s2e1"] = stream(episode, copy: false)
        let downloads = makeDownloads()
        await downloads.download(episode)
        try await finish(downloads, "s2e1")
        server.seriesWatched["silo"] = "2026-12-10T20:00:00.0000000Z"
        server.onSeriesQuery = { Task { @MainActor in await downloads.signOut() } }
        await downloads.sync()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(downloads.store.seriesLastPlayed, [:])
    }

    func testAFinishedDownloadKnowsWhen() async throws {
        let item = film("finch", bitrate: 4_000_000)
        server.streams["finch"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        XCTAssertNil(downloads.record("finch")?.finished)
        let before = Date()
        try await finish(downloads, "finch")
        let finished = try XCTUnwrap(downloads.record("finch")?.finished)
        XCTAssertGreaterThanOrEqual(finished, before.addingTimeInterval(-1))
        // A record from before this was kept still reads.
        let old = Data(#"{"item":{"id":"x","name":"x"},"kind":"user","status":{"done":{}},"isCopy":false,"mediaFile":"media.mkv","expectedBytes":1,"receivedBytes":1,"timelineOffset":0,"attempts":0,"added":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(DownloadRecord.self, from: old).finished)
    }

    func testOldDownloadsKeepOnlyTheUsersSubtitles() async throws {
        let item = film("remux", bitrate: 4_000_000)
        server.streams["remux"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "remux")
        // As if downloaded before the rule: three external text tracks on the phone.
        var record = try XCTUnwrap(downloads.record("remux"))
        let tracks = [(13, "eng"), (14, "spa"), (15, "ita")].map { index, language -> MediaStream in
            var stream = MediaStream(type: .subtitle, index: index, codec: "subrip")
            stream.language = language
            stream.isExternal = true
            stream.isTextSubtitleStream = true
            return stream
        }
        record.item.mediaSources![0].mediaStreams = (record.source?.mediaStreams ?? []).filter { $0.type != .subtitle } + tracks
        try downloads.store.save(record)
        for index in [13, 14, 15] { try Data("1\n".utf8).write(to: downloads.store.file("remux", "sub-\(index).srt")) }
        let reloaded = Downloads(store: downloads.store, server: { [server] in server }, probe: { _ in (0, nil) })
        reloaded.preferredLanguages = { ["en"] }
        reloaded.pruneSubtitles()
        XCTAssertEqual(reloaded.record("remux")?.source?.subtitleStreams.map(\.index), [13])
        XCTAssertTrue(FileManager.default.fileExists(atPath: reloaded.store.file("remux", "sub-13.srt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reloaded.store.file("remux", "sub-14.srt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reloaded.store.file("remux", "sub-15.srt").path))
    }

    func testRemovedDownloadsAreRememberedForTheCar() async throws {
        let user = film("finch", bitrate: 4_000_000), pick = film("dune", bitrate: 4_000_000), unfinished = film("silo", bitrate: 4_000_000)
        for item in [user, pick, unfinished] { server.streams[item.id] = stream(item, copy: false) }
        let downloads = makeDownloads()
        await downloads.download(user)
        await downloads.download(pick, kind: .forYou)
        await downloads.download(unfinished)
        try await finish(downloads, "finch")
        try await finish(downloads, "dune")
        downloads.delete("finch")
        downloads.delete("dune", byUser: false)   // Downloads for you rotating it out
        downloads.delete("silo")                  // never finished, so never in the car
        XCTAssertEqual(downloads.store.carRemovals, ["finch", "dune"])
    }

    func testSignOutLeavesTheCarAlone() async throws {
        let item = film("finch", bitrate: 4_000_000)
        server.streams["finch"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "finch")
        await downloads.signOut()
        XCTAssertEqual(downloads.store.carRemovals, [], "sign-out removes nothing from the car")
    }

    func testViewingInTheCarIsKeptAndSent() async throws {
        let finished = film("finch", bitrate: 4_000_000), started = film("dune", bitrate: 4_000_000)
        for item in [finished, started] { server.streams[item.id] = stream(item, copy: false) }
        let downloads = makeDownloads()
        await downloads.download(finished)
        await downloads.download(started)
        try await finish(downloads, "finch")
        try await finish(downloads, "dune")
        downloads.carPlayed([(itemId: "finch", positionSeconds: 100, played: false),
                             (itemId: "finch", positionSeconds: 590, played: true),
                             (itemId: "dune", positionSeconds: 300, played: false),
                             (itemId: "gone", positionSeconds: 50, played: false)])
        XCTAssertEqual(downloads.record("finch")?.item.userData?.played, true)
        XCTAssertEqual(downloads.record("dune")?.item.userData?.played, false)
        let resume = try await downloads.playbackService(for: downloads.record("dune")!.item)!.item(id: "dune")
        XCTAssertEqual(resume.resumePositionSeconds, 300)
        // Kept on disk before the car is told, so a crash after the ack loses nothing.
        let saved = ProgressQueue(url: downloads.store.root.appendingPathComponent("progress.json"))
        XCTAssertEqual(saved.entries["finch"]?.played, true)
        XCTAssertEqual(saved.entries["gone"]?.positionSeconds, 50, "a title no longer on the phone still reaches the server")
        await downloads.sync()
        XCTAssertEqual(Set(server.updates), ["finch", "dune", "gone"])
    }

    func testWherePlaybackStoppedOutlastsSendingIt() async throws {
        let item = film("flipped", bitrate: 4_000_000)
        server.streams["flipped"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "flipped")
        downloads.played("flipped", position: 300, stopped: false)
        await downloads.sync()
        XCTAssertEqual(server.updates, ["flipped"], "sent")
        let fromDownloads = try await downloads.playbackService(for: downloads.record("flipped")!.item)!.item(id: "flipped")
        XCTAssertEqual(fromDownloads.resumePositionSeconds, 300)
        XCTAssertEqual(downloads.record("flipped")?.item.userData?.playedPercentage, 50, "the row's bar")
        let staleCard = try await downloads.playbackService(for: item)!.item(id: "flipped")
        XCTAssertEqual(staleCard.resumePositionSeconds, 300, "a card from before")

        var watchedOnTV = item
        watchedOnTV.userData = UserItemData(playbackPositionTicks: Ticks.from(seconds: 500),
                                            lastPlayedDate: ISO8601DateFormatter().string(from: Date().addingTimeInterval(60)))
        let fresherCard = try await downloads.playbackService(for: watchedOnTV)!.item(id: "flipped")
        XCTAssertEqual(fresherCard.resumePositionSeconds, 500, "viewing elsewhere since")
    }

    func testFinishingAnEpisodeSwapsItForTheNextAfterTheSync() async throws {
        var e3 = film("e3", bitrate: 4_000_000)
        e3.type = .episode
        e3.seriesId = "silo"
        var e4 = e3
        e4.id = "e4"
        server.streams = ["e3": stream(e3, copy: false), "e4": stream(e4, copy: false)]
        server.items = ["e3": e3, "e4": e4]
        server.nextUpBySeries["silo"] = e4
        let downloads = makeDownloads()
        await downloads.download(e3)
        try await finish(downloads, "e3")
        downloads.played("e3", position: 595, stopped: false)
        await downloads.sync()
        XCTAssertEqual(server.updates, ["e3"], "watched, sent")
        XCTAssertNil(downloads.record("e3"), "deleted once the server knows")
        XCTAssertEqual(downloads.store.carRemovals, ["e3"], "Smart Downloads' removal reaches the car")
        XCTAssertEqual(downloads.record("e4")?.kind, .user)
        XCTAssertEqual(downloads.record("e4")?.status, .downloading)
    }

    func testDownloadsForYouTakesTheComingUnwatchedEpisodes() async {
        let episodes = ["e4", "e5", "e6", "e7"].map { id -> BaseItem in
            var item = film(id, bitrate: 4_000_000)
            item.type = .episode
            item.seriesId = "silo"
            if id == "e5" { item.userData = UserItemData(played: true) }
            server.streams[id] = stream(item, copy: false)
            return item
        }
        server.nextUpRow = [episodes[0]]
        server.coming["silo"] = episodes
        let downloads = makeDownloads()
        await downloads.sync()
        XCTAssertEqual(downloads.records.map(\.id).sorted(), ["e4", "e6"], "three asked for, e5 already watched")
        XCTAssertEqual(Set(downloads.records.map(\.kind)), [.forYou])
    }

    // MARK: What follows a downloaded episode

    func episode(_ id: String, series: String = "show", season: Int = 1, number: Int) -> BaseItem {
        var item = film(id)
        item.type = .episode
        item.seriesId = series
        item.parentIndexNumber = season
        item.indexNumber = number
        return item
    }

    /// Downloads with these on the phone, finished.
    func downloadsHolding(_ items: [BaseItem]) async throws -> Downloads {
        let downloads = makeDownloads()
        for item in items {
            server.items[item.id] = item
            server.streams[item.id] = stream(item, copy: false)
            await downloads.download(item)
            try await finish(downloads, item.id)
        }
        return downloads
    }

    func testTheServerSaysWhatFollowsADownloadedEpisode() async throws {
        let e1 = episode("e1", number: 1), e2 = episode("e2", number: 2), e3 = episode("e3", number: 3)
        let downloads = try await downloadsHolding([e1, e3])
        server.coming["show"] = [e1, e2]
        server.episodeAsks = []
        let next = await downloads.following(e1)
        XCTAssertEqual(next?.id, "e2", "the server's order, though the next one on the phone is e3")
        // The player asks through the download's own service.
        let service = try XCTUnwrap(downloads.playbackService(for: e1))
        let asked = try await service.following(e1)
        XCTAssertEqual(asked?.id, "e2")
        XCTAssertEqual(server.episodeAsks, ["show:e1:2", "show:e1:2"])
    }

    func testWithoutTheServerTheNextEpisodeOnThePhoneFollows() async throws {
        let e1 = episode("e1", number: 1), e3 = episode("e3", number: 3), s2e1 = episode("s2e1", season: 2, number: 1)
        let downloads = try await downloadsHolding([s2e1, episode("other", series: "another", number: 2), e3, e1])
        // Still downloading: not offered.
        let e2 = episode("e2", number: 2)
        server.items["e2"] = e2
        server.streams["e2"] = stream(e2, copy: false)
        await downloads.download(e2)
        XCTAssertEqual(downloads.record("e2")?.isDone, false)
        server.episodeAsks = []
        downloads.isOnline = false
        var next = await downloads.following(e1)
        XCTAssertEqual(next?.id, "e3", "the next one that is on the phone, finished")
        next = await downloads.following(e3)
        XCTAssertEqual(next?.id, "s2e1", "on into the next season")
        next = await downloads.following(s2e1)
        XCTAssertNil(next)
        var unnumbered = BaseItem(id: "u", name: "u", type: .episode)
        unnumbered.seriesId = "show"
        next = await downloads.following(unnumbered)
        XCTAssertNil(next, "no numbers to go by: no guess")
        XCTAssertEqual(server.episodeAsks, [], "offline: the server is not asked")
        // Online, but the server doesn't answer (the fake throws for a series it has no list for): the same.
        downloads.isOnline = true
        next = await downloads.following(e1)
        XCTAssertEqual(next?.id, "e3")
        XCTAssertEqual(server.episodeAsks, ["show:e1:2"])
    }

    func testNothingFollowsTheLastEpisodeOrAFilm() async throws {
        let e1 = episode("e1", number: 1), e2 = episode("e2", number: 2), dune = film("dune")
        let downloads = try await downloadsHolding([e1, e2, dune])
        server.coming["show"] = [e2]   // the server sends the last one alone
        server.episodeAsks = []
        var next = await downloads.following(e2)
        XCTAssertNil(next, "the server said it is the last: an earlier one on the phone doesn't follow")
        next = await downloads.following(dune)
        XCTAssertNil(next)
        XCTAssertEqual(server.episodeAsks, ["show:e2:2"], "a film asks nothing")
        downloads.isOnline = false
        next = await downloads.following(e2)
        XCTAssertNil(next, "offline too: nothing later is on the phone")
        next = await downloads.following(dune)
        XCTAssertNil(next)
    }

    // MARK: A download keeps where the intro is

    func testADownloadKeepsTheTitlesSegmentsForItsSkipButton() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.items["small"] = item
        server.streams["small"] = stream(item, copy: false)
        try Data(#"{"Items":[{"Id":"a","ItemId":"small","Type":"Intro","StartTicks":300000000,"EndTicks":900000000}]}"#.utf8)
            .write(to: root.appendingPathComponent("segments-small.json"))
        let downloads = makeDownloads()
        await downloads.download(item)
        XCTAssertEqual(server.segmentAsks, ["small"])
        try await finish(downloads, "small")
        let service = try XCTUnwrap(downloads.playbackService(for: item))
        let segments = try await service.segments(item)
        XCTAssertEqual(segments, [MediaSegment(type: .intro, start: 30, end: 90)], "offline too, the player can offer Skip Intro")
    }

    func testAServerWithoutSegmentsLeavesNothingBesideTheDownload() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.items["small"] = item
        server.streams["small"] = stream(item, copy: false)
        // An old server's answer to an address it doesn't know.
        try Data("<html>Not found</html>".utf8).write(to: root.appendingPathComponent("segments-small.json"))
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "small")
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloads.store.file("small", LocalPlaybackService.segmentsFile).path),
                       "what isn't an answer isn't kept")
        let service = try XCTUnwrap(downloads.playbackService(for: item))
        let segments = try await service.segments(item)
        XCTAssertEqual(segments, [])
        XCTAssertEqual(downloads.record("small")?.isDone, true, "and the download is none the worse for it")
    }

    // MARK: Asked for twice

    func testATitleAskedForTwiceAtOnceDownloadsOnce() async throws {
        let item = film("small", bitrate: 5_000_000)
        server.items["small"] = item
        server.streams["small"] = stream(item, copy: false)
        // A double tap: the second ask about the title is answered after the first one's download began.
        server.itemWaits = [0.05, 0.4]
        let downloads = makeDownloads()
        async let first: Void = downloads.download(item)
        async let second: Void = downloads.download(item)
        _ = await (first, second)
        XCTAssertEqual(transfer.begun.filter { $0.id == "small" }.count, 1, "one transfer, not a second one over the same file")
        XCTAssertEqual(downloads.record("small")?.status, .downloading, "and the record is still the one that began")
        XCTAssertEqual(downloads.records.filter { $0.id == "small" }.count, 1)

        // Later, once it is deleted, it can be downloaded again.
        downloads.delete("small")
        await downloads.download(item)
        XCTAssertEqual(transfer.begun.filter { $0.id == "small" }.count, 2)
    }

    // MARK: Another account on the same phone

    func testAnotherAccountWithoutASignOutTakesNothingOver() async throws {
        let item = film("finch", bitrate: 4_000_000)
        server.streams["finch"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "finch")
        downloads.played("finch", position: 100, stopped: false)      // viewing the server hasn't had yet
        XCTAssertEqual(downloads.store.owner, "https://jf.test|frank", "the downloads are frank's")
        let media = downloads.store.file("finch", downloads.record("finch")!.mediaFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.path))

        // The server ended frank's session, and grace signed in on this phone: no sign-out in between.
        server.account = "https://jf.test|grace"
        await downloads.sync()
        XCTAssertTrue(downloads.records.isEmpty, "frank's downloads are not grace's to see")
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
        XCTAssertEqual(server.updates, [], "and his viewing is not sent as hers")
        XCTAssertEqual(downloads.store.owner, "https://jf.test|grace")
        XCTAssertTrue(transfer.cancelled.contains("*"), "what was still downloading is stopped")

        // From here it is her phone: a download of hers stays through the next sync.
        let hers = film("dune", bitrate: 4_000_000)
        server.streams["dune"] = stream(hers, copy: false)
        await downloads.download(hers)
        try await finish(downloads, "dune")
        await downloads.sync()
        XCTAssertNotNil(downloads.record("dune"))
    }

    func testTheSameAccountKeepsItsDownloads() async throws {
        let item = film("finch", bitrate: 4_000_000)
        server.streams["finch"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "finch")

        // An install from before owners were written: whoever is signed in owns what is there.
        downloads.store.owner = nil
        await downloads.sync()
        XCTAssertNotNil(downloads.record("finch"))
        XCTAssertEqual(downloads.store.owner, "https://jf.test|frank")

        await downloads.sync()
        XCTAssertNotNil(downloads.record("finch"), "the same account again changes nothing")

        // A server that can't say who is signed in: nothing is touched.
        server.account = nil
        await downloads.sync()
        XCTAssertNotNil(downloads.record("finch"))
        XCTAssertEqual(downloads.store.owner, "https://jf.test|frank")
    }

    func testSignOutForgetsTheOwner() async throws {
        let item = film("finch", bitrate: 4_000_000)
        server.streams["finch"] = stream(item, copy: false)
        let downloads = makeDownloads()
        await downloads.download(item)
        try await finish(downloads, "finch")
        await downloads.signOut()
        XCTAssertNil(downloads.store.owner)
        XCTAssertTrue(downloads.records.isEmpty)
    }
}

final class SendToPhoneTests: XCTestCase {
    /// What a read returns: Jellyfin's own entries beside the queue.
    let read = ["skipForwardLength": "15000", "tvhome": "", "chromecastVersion": "stable",
                "item.b": "2026-11-30T11:00:00Z", "item.a": "2026-11-30T10:00:00Z"]

    func testQueuedOldestFirstAndJellyfinsEntriesIgnored() {
        XCTAssertEqual(SendToPhone.queued(read), ["a", "b"])
        XCTAssertTrue(SendToPhone.isQueued("a", in: read))
        XCTAssertFalse(SendToPhone.isQueued("c", in: read))
        XCTAssertFalse(SendToPhone.hasPhone(read))
        XCTAssertTrue(SendToPhone.hasPhone(["phone": "2026-11-29T08:00:00Z"]))
    }

    func testASeriesQueuesItsNextThreeUnwatched() {
        func episodes(watched: Int, halfway: Int? = nil, count: Int = 10) -> [BaseItem] {
            (1...count).map { n in
                var episode = BaseItem(id: "e\(n)", name: "E\(n)", type: .episode)
                episode.indexNumber = n
                episode.parentIndexNumber = 1
                if n <= watched { episode.userData = UserItemData(played: true) }
                if n == halfway { episode.userData = UserItemData(playbackPositionTicks: 6_000_000_000, played: false) }
                return episode
            }
        }
        let phone: [String: String] = ["phone": "2026-12-01T00:00:00Z"]
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 3), prefs: phone).map(\.id), ["e4", "e5", "e6"])
        // Pressing again: those three are queued now.
        let queued = SendToPhone.setting(["e4", "e5", "e6"], queued: true, in: phone)
        XCTAssertEqual(SendToPhone.queued(queued), ["e4", "e5", "e6"], "in order")
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 3), prefs: queued).map(\.id), ["e7", "e8", "e9"])
        // One in progress comes first.
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 1, halfway: 2), prefs: phone).map(\.id), ["e2", "e3", "e4"])
        // Never started: from the first.
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 0), prefs: phone).map(\.id), ["e1", "e2", "e3"])
        // Already on the phone: skipped.
        var held = phone
        held["have.e4"] = "1"
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 3), prefs: held).map(\.id), ["e5", "e6", "e7"])
        // All watched: the first ones again, to rewatch.
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 10), prefs: phone).map(\.id), ["e1", "e2", "e3"])
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 8), prefs: phone).map(\.id), ["e9", "e10"])
        // The rest already queued mid-series: nothing, not a rewatch of watched ones.
        let restQueued = SendToPhone.setting(["e9", "e10"], queued: true, in: phone)
        XCTAssertTrue(SendToPhone.seriesPicks(episodes(watched: 8), prefs: restQueued).isEmpty)
        // Watched out of order (the finale marked, E4–E9 not): the unwatched ones, not E1 again.
        var outOfOrder = episodes(watched: 3)
        outOfOrder[9].userData = UserItemData(played: true)
        XCTAssertEqual(SendToPhone.seriesPicks(outOfOrder, prefs: phone).map(\.id), ["e4", "e5", "e6"])
        // Across seasons, in the server's order.
        var twoSeasons = episodes(watched: 0, count: 2)
        var s2e1 = BaseItem(id: "s2e1", name: "S2E1", type: .episode)
        s2e1.parentIndexNumber = 2
        s2e1.indexNumber = 1
        twoSeasons[0].userData = UserItemData(played: true)
        twoSeasons.append(s2e1)
        XCTAssertEqual(SendToPhone.seriesPicks(twoSeasons, prefs: phone).map(\.id), ["e2", "s2e1"])
        // Everything already queued: nothing.
        let everything = SendToPhone.setting((1...10).map { "e\($0)" }, queued: true, in: phone)
        XCTAssertTrue(SendToPhone.seriesPicks(episodes(watched: 10), prefs: everything).isEmpty)
        // Specials (season 0, listed first by Jellyfin) are left out, watched or not.
        func special(_ n: Int, played: Bool = false) -> BaseItem {
            var episode = BaseItem(id: "s\(n)", name: "S\(n)", type: .episode)
            episode.parentIndexNumber = 0
            episode.indexNumber = n
            if played { episode.userData = UserItemData(played: true) }
            return episode
        }
        XCTAssertEqual(SendToPhone.seriesPicks([special(1), special(2)] + episodes(watched: 0), prefs: phone).map(\.id), ["e1", "e2", "e3"])
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 3) + [special(1, played: true)], prefs: phone).map(\.id), ["e4", "e5", "e6"])
        XCTAssertEqual(SendToPhone.seriesPicks([special(1), special(2)], prefs: phone).map(\.id), ["s1", "s2"], "only specials: those")
        // Queued for phone while any of the series' episodes are queued; pressing takes them off.
        let pressed = SendToPhone.setting(SendToPhone.seriesPicks(episodes(watched: 3), prefs: phone).map(\.id), queued: true, in: phone)
        XCTAssertEqual(SendToPhone.seriesQueued(episodes(watched: 3), prefs: pressed), ["e4", "e5", "e6"])
        let unpressed = SendToPhone.setting(SendToPhone.seriesQueued(episodes(watched: 3), prefs: pressed), queued: false, in: pressed)
        XCTAssertTrue(SendToPhone.seriesQueued(episodes(watched: 3), prefs: unpressed).isEmpty)
        // Once the phone has taken them, the next ones.
        let taken = SendToPhone.taking(["e4", "e5", "e6"], holding: ["e4", "e5", "e6"], from: pressed)
        XCTAssertTrue(SendToPhone.seriesQueued(episodes(watched: 3), prefs: taken).isEmpty)
        XCTAssertEqual(SendToPhone.seriesPicks(episodes(watched: 3), prefs: taken).map(\.id), ["e7", "e8", "e9"])
        // A press does what its label said, or nothing when the read shows the other state.
        let fresh = episodes(watched: 3)
        XCTAssertEqual(SendToPhone.seriesPress(queue: true, episodes: fresh, prefs: phone).map(SendToPhone.queued), ["e4", "e5", "e6"])
        XCTAssertNil(SendToPhone.seriesPress(queue: true, episodes: fresh, prefs: pressed), "Download while already queued: no write")
        XCTAssertEqual(SendToPhone.seriesPress(queue: false, episodes: fresh, prefs: pressed).map(SendToPhone.queued), [])
        XCTAssertNil(SendToPhone.seriesPress(queue: false, episodes: fresh, prefs: taken), "Queued after the phone took them: no write")
        // Offered for a series once there is a phone.
        XCTAssertTrue(SendToPhone.offersSeries(BaseItem(id: "s", name: "S", type: .series), prefs: phone))
        XCTAssertFalse(SendToPhone.offersSeries(BaseItem(id: "s", name: "S", type: .series), prefs: [:]))
    }

    func testTheMacAddsAndRemovesOneItemAndWritesOnlyTheQueue() {
        let now = ISO8601DateFormatter().date(from: "2026-11-30T12:00:00Z")!
        let added = SendToPhone.setting("c", queued: true, in: read, now: now)
        XCTAssertEqual(added, ["item.a": "2026-11-30T10:00:00Z", "item.b": "2026-11-30T11:00:00Z",
                               "item.c": "2026-11-30T12:00:00Z"])
        XCTAssertEqual(SendToPhone.queued(added).last, "c", "the newest goes last")
        XCTAssertEqual(SendToPhone.setting("a", queued: false, in: read), ["item.b": "2026-11-30T11:00:00Z"])
    }

    /// The Mac's button: films and episodes, once an iPhone has synced.
    func testTheMacOffersItForFilmsAndEpisodesOnceThereIsAnIPhone() {
        var film = movie(), episode = movie(), series = movie()
        episode.type = .episode
        series.type = .series
        let phone = ["phone": "2026-11-29T08:00:00Z"]
        XCTAssertTrue(SendToPhone.offers(film, prefs: phone))
        XCTAssertTrue(SendToPhone.offers(episode, prefs: phone))
        XCTAssertFalse(SendToPhone.offers(series, prefs: phone))
        XCTAssertFalse(SendToPhone.offers(film, prefs: read), "no iPhone has synced")
        film.id = "a"
        XCTAssertTrue(SendToPhone.isQueued(film.id, in: read), "reads Queued for phone")
    }

    func testThePhoneRemovesWhatItTookAndMarksItselfOnce() {
        let taken = SendToPhone.taking(["a"], holding: ["a", "x"], from: read, now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(taken, ["item.b": "2026-11-30T11:00:00Z", "have.a": "1", "have.x": "1", "phone": "1970-01-01T00:00:00Z"])
        XCTAssertEqual(SendToPhone.held(taken), ["a", "x"])
        XCTAssertTrue(SendToPhone.isOnPhone("x", in: taken), "the Mac reads On phone")
        let again = SendToPhone.taking(["b"], holding: ["a", "b"], from: taken)
        XCTAssertEqual(again["phone"], "1970-01-01T00:00:00Z", "kept, not moved")
        XCTAssertEqual(SendToPhone.held(again), ["a", "b"], "x was deleted on the phone")
        XCTAssertEqual(SendToPhone.setting("c", queued: true, in: again).keys.filter { $0.hasPrefix("have.") }.count, 2,
                       "the Mac keeps the phone's keys")
    }
}
