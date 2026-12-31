import JellyfinKit
import XCTest
@testable import TinyJellyfin

/// Browsing offline on the iPhone: saved answers, the reachability state, and Home's downloaded rows.
@MainActor
final class OfflineTests: XCTestCase {
    var root: URL!
    var service: FakeLibraryService!
    var reachability: ServerReachability!
    var downloaded: [BaseItem] = []

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("offline-\(UUID().uuidString)")
        service = FakeLibraryService()
        reachability = ServerReachability()
        downloaded = []
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func makeLibrary() -> CachedLibrary {
        CachedLibrary(base: service, folder: CachedLibrary.folder(server: URL(string: "http://home.test")!, userId: "u", root: root),
                      reachability: reachability) { [unowned self] in downloaded }
    }

    // MARK: Saved answers

    func testANetworkFailureServesTheSavedAnswerAndLaterCallsSkipTheServer() async throws {
        let library = makeLibrary()
        service.resume = [item("finch")]
        service.onItems = { _ in [item("dune")] }
        let grid = ItemQuery(types: [.movie])
        _ = try await library.items(grid)
        let answer = try await library.resumeItems()
        XCTAssertEqual(answer.map(\.id), ["finch"], "online: the server's answer")

        service.errors = ["resume", "items"]
        let saved = try await library.resumeItems()
        XCTAssertEqual(saved.map(\.id), ["finch"], "the server gone: the saved answer")
        XCTAssertTrue(reachability.isOffline)
        let asked = service.queries.count
        let page = try await library.items(grid).items
        XCTAssertEqual(page.map(\.id), ["dune"])
        XCTAssertEqual(service.queries.count, asked, "offline, the server isn't asked")
    }

    func testAPageNeverLoadedIsNotAvailableOffline() async {
        reachability.unreachable()
        do {
            _ = try await makeLibrary().seasons(seriesId: "severance")
            XCTFail("nothing was saved")
        } catch {
            XCTAssertEqual(describe(error), "Not available offline")
        }
    }

    func testQueriesThatDifferInPageOrFilterKeepTheirOwnAnswers() async throws {
        let library = makeLibrary()
        service.onItems = { query in
            (0..<120).map { item("\(query.filters.first?.rawValue ?? "all")-\($0)") }
        }
        let first = ItemQuery(types: [.movie])
        var second = first
        second.startIndex = 60
        let unwatched = ItemQuery(types: [.movie], filters: [.unplayed])
        for query in [first, second, unwatched] { _ = try await library.items(query) }

        reachability.unreachable()
        let firstPage = try await library.items(first).items
        XCTAssertEqual(firstPage.first?.id, "all-0")
        let secondPage = try await library.items(second).items
        XCTAssertEqual(secondPage.first?.id, "all-60")
        let unwatchedPage = try await library.items(unwatched).items
        XCTAssertEqual(unwatchedPage.first?.id, "IsUnplayed-0")
    }

    func testAServerErrorIsNotHiddenByTheSavedAnswer() async throws {
        let library = makeLibrary()
        service.latestItems = [item("finch")]
        _ = try await library.latest(limit: 24)
        service.errors = ["latest"]
        service.failure = { _ in JellyfinError.server(status: 500, message: nil) }
        do {
            _ = try await library.latest(limit: 24)
            XCTFail("a 500 is the server's answer")
        } catch {
            XCTAssertEqual(error as? JellyfinError, .server(status: 500, message: nil))
        }
        XCTAssertFalse(reachability.isOffline)
    }

    func testASavedCardOfADownloadShowsThePhonesPosition() async throws {
        let library = makeLibrary()
        service.latestItems = [item("finch"), item("dune")]
        _ = try await library.latest(limit: 24)
        downloaded = [item("finch", position: 2400)]
        reachability.unreachable()
        let items = try await library.latest(limit: 24)
        XCTAssertEqual(items.first?.resumePositionSeconds, 2400)
        XCTAssertNil(items.last?.resumePositionSeconds)
    }

    // MARK: Search

    func testOfflineSearchFindsSavedAndDownloadedTitlesIgnoringCaseAndAccents() async throws {
        let library = makeLibrary()
        var amelie = item("amelie")
        amelie.name = "Amélie"
        service.onItems = { _ in [item("dune"), amelie] }
        _ = try await library.items(ItemQuery(parentId: "films"))
        var episode = item("vie", type: .episode)
        episode.name = "La vie d'Amelie"
        downloaded = [episode, amelie]

        reachability.unreachable()
        var query = ItemQuery()
        query.searchTerm = "AMELIE"
        let found = try await library.items(query)
        XCTAssertEqual(found.items.map(\.name), ["Amélie", "La vie d'Amelie"], "once each, by name")
        XCTAssertEqual(found.totalRecordCount, 2)
    }

    func testTheLibrariesSavedLastTimeAreReadOnTheSpot() async throws {
        XCTAssertEqual(makeLibrary().savedLibraries.map(\.id), [], "a first launch has none")
        service.libraryList = [item("films", type: .collectionFolder), item("shows", type: .collectionFolder)]
        _ = try await makeLibrary().libraries()
        // The next launch: the tab bar has its library tabs before the server is asked anything.
        service.errors = ["libraries"]
        XCTAssertEqual(makeLibrary().savedLibraries.map(\.id), ["films", "shows"])
        CachedLibrary.clear(root: root)
        XCTAssertEqual(makeLibrary().savedLibraries.map(\.id), [], "signed out: gone with the saved pages")
    }

    func testSignOutDeletesTheSavedPages() async throws {
        service.libraryList = [item("films", type: .collectionFolder)]
        _ = try await makeLibrary().libraries()
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
        CachedLibrary.clear(root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    // MARK: Reachability

    func testAProbeDecidesWhenTheServerIsBack() async {
        var answers = false
        var probes = 0
        reachability.probe = { probes += 1; return answers }
        reachability.interval = .milliseconds(20)
        await reachability.check()
        XCTAssertTrue(reachability.isOffline)

        answers = true
        for _ in 0..<100 where reachability.isOffline { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(reachability.isOffline, "the probe while offline brings it back")

        let after = probes
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(probes, after, "no probing while online")
    }

    // MARK: Home offline

    func testOfflineHomeLeadsWithWhatTheDownloadsCanPlay() async {
        let film = item("finch", lastPlayed: "2026-11-29T20:00:00Z", position: 2400)
        let watched = episode("silo-3", series: "silo", 3, played: true, lastPlayed: "2026-11-28T20:00:00Z")
        let next = episode("silo-4", series: "silo", 4)
        let later = episode("silo-5", series: "silo", 5)
        let unstarted = [episode("dark-1", series: "dark", 1), episode("dark-2", series: "dark", 2)]
        let offline = OfflineHome(downloads: [later, film, watched, next] + unstarted)
        XCTAssertEqual(offline.continueWatching.map(\.id), ["finch"])
        XCTAssertEqual(offline.nextUp.map(\.id), ["silo-4"], "the next episode of a series being watched, not one never started")

        service.latestItems = [item("dune")]
        let home = HomeModel(service: service, offline: { offline })
        await home.load()
        XCTAssertEqual(home.hero?.id, "finch")
        XCTAssertEqual(home.hero?.resumePositionSeconds, 2400, "Resume from 40 minutes")
        let rows = home.visibleRows.map(\.id)
        XCTAssertFalse(rows.contains(HomeModel.continueID), "nothing left in it after the hero")
        XCTAssertEqual(Array(rows.prefix(2)), [HomeModel.nextUpID, HomeModel.latestID], "downloads first, then the saved rows")
    }

    func testARowNeverLoadedIsLeftOutOffline() async {
        service.errors = ["items"]
        service.failure = { _ in OfflineError.notSaved }
        service.latestItems = [item("dune")]
        let home = HomeModel(service: service, offline: { OfflineHome(downloads: []) })
        await home.load()
        XCTAssertEqual(home.visibleRows.map(\.id), [HomeModel.latestID], "no error rows")
    }

    func episode(_ id: String, series: String, _ number: Int, played: Bool = false, lastPlayed: String? = nil) -> BaseItem {
        var episode = item(id, type: .episode)
        episode.seriesId = series
        episode.parentIndexNumber = 1
        episode.indexNumber = number
        if played || lastPlayed != nil { episode.userData = UserItemData(played: played, lastPlayedDate: lastPlayed) }
        return episode
    }

    // MARK: Saved answers on their own (Home's first look at launch)

    func testSavedAnswersComeWithoutAskingTheServer() async throws {
        let library = makeLibrary()
        service.resume = [item("finch")]
        service.latestItems = [item("dune")]
        _ = try await library.resumeItems()
        _ = try await library.latest(limit: 24)
        let asked = service.asked.count

        service.resume = [item("newer")]
        let saved = library.saved
        let resume = try await saved.resumeItems()
        let latest = try await saved.latest(limit: 24)
        XCTAssertEqual(resume.map(\.id), ["finch"], "what the phone saved, not what the server has now")
        XCTAssertEqual(latest.map(\.id), ["dune"])
        XCTAssertEqual(service.asked.count, asked, "the server was not asked")
        XCTAssertFalse(reachability.isOffline, "and reading saved answers says nothing about the server")

        do {
            _ = try await saved.nextUp(limit: 24, seriesId: nil)
            XCTFail("never saved")
        } catch {
            XCTAssertEqual(describe(error), "Not available offline")
        }
        do {
            _ = try await saved.markPlayed("finch", played: true)
            XCTFail("the saved answers can't mark anything")
        } catch {
            XCTAssertEqual(describe(error), "Not available offline")
        }
        XCTAssertEqual(service.asked.count, asked)
    }

    func testSavedAnswersShowThePhonesPositionOfADownload() async throws {
        let library = makeLibrary()
        service.resume = [item("finch")]
        _ = try await library.resumeItems()
        downloaded = [item("finch", position: 600)]
        let resume = try await library.saved.resumeItems()
        XCTAssertEqual(resume.first?.resumePositionSeconds, 600)
    }

    /// Three launches against a server that shuffles: each shows the picks the launch before it fetched,
    /// and none swaps them while it is open.
    func testEachLaunchShowsTheShuffledPicksTheLastOneFetched() async {
        // A day when Home has Short tonight.
        let start = Date(timeIntervalSince1970: 1_791_800_000)
        let day = (0...6).first { DiscoveryKind.rotation(day: HomeRules.dayNumber(start) + $0).contains(.shortTonight) }!
        let now = start.addingTimeInterval(Double(day) * 86_400)
        var round = 0
        service.onItems = { query in query.sort == .random && query.years.isEmpty ? [item("short-\(round)", minutes: 90)] : [] }
        func launch() async -> (shown: [String], after: [String]) {
            round += 1
            let library = makeLibrary()
            let model = HomeModel(service: library, saved: library.saved, now: { now })
            await model.showSaved()
            let shown = model.rows.first { $0.id == "shortTonight" }?.items.map(\.id) ?? []
            await model.load()
            return (shown, model.rows.first { $0.id == "shortTonight" }?.items.map(\.id) ?? [])
        }
        let first = await launch()
        XCTAssertEqual(first.shown, [], "nothing saved yet")
        XCTAssertEqual(first.after, ["short-1"])
        let second = await launch()
        XCTAssertEqual(second.shown, ["short-1"])
        XCTAssertEqual(second.after, ["short-1"], "not swapped for the picks this launch fetched")
        let third = await launch()
        XCTAssertEqual(third.shown, ["short-2"], "which the next launch shows")
        XCTAssertEqual(third.after, ["short-2"])
    }

    // MARK: Kept for the next launch's first look only (Mac, Apple TV)

    func makeKeeper() -> CachedLibrary {
        CachedLibrary(base: service, folder: CachedLibrary.folder(server: URL(string: "http://home.test")!, userId: "u", root: root),
                      reachability: reachability, downloaded: { [] }, fallsBack: false)
    }

    func testALibraryThatOnlyKeepsAnswersNeverServesThemInPlaceOfTheServer() async throws {
        let library = makeKeeper()
        service.resume = [item("finch")]
        _ = try await library.resumeItems()
        // The next launch, before the server has answered: what was kept.
        let kept = try await makeKeeper().saved.resumeItems()
        XCTAssertEqual(kept.map(\.id), ["finch"])

        // The server gone: its failure, as before; not the kept answer, and nothing is said to be offline.
        service.errors = ["resume"]
        do {
            _ = try await library.resumeItems()
            XCTFail("the server's failure is shown")
        } catch {
            XCTAssertEqual(describe(error), describe(JellyfinError.network("resume failed")))
        }
        XCTAssertFalse(reachability.isOffline)

        // And it asks the server whatever the reachability says.
        service.errors = []
        service.resume = [item("dune")]
        reachability.unreachable()
        let fresh = try await library.resumeItems()
        XCTAssertEqual(fresh.map(\.id), ["dune"])
    }

    func testHomeShowsWhatWasKeptThenTheServersAnswer() async throws {
        service.resume = [item("finch"), item("dune")]
        let first = makeKeeper()
        await HomeModel(service: first, saved: first.saved).load()

        // The next launch: the server is slow, then has moved on.
        service.resume = [item("arrival")]
        let second = makeKeeper()
        let home = HomeModel(service: second, saved: second.saved)
        let asked = service.asked.count
        await home.showSaved()
        XCTAssertEqual(home.hero?.id, "finch", "on screen before the server is asked")
        XCTAssertEqual(service.asked.count, asked, "nothing asked yet")
        await home.load()
        XCTAssertEqual(home.hero?.id, "arrival")
        XCTAssertNil(home.heroError)
    }

    func testAServerThatCannotBeReachedIsSaidAfterTheKeptHome() async throws {
        service.resume = [item("finch"), item("dune")]
        let first = makeKeeper()
        await HomeModel(service: first, saved: first.saved).load()

        let second = makeKeeper()
        let home = HomeModel(service: second, saved: second.saved)
        service.errors = ["resume", "nextUp", "latest", "items", "genres"]
        await home.showSaved()
        XCTAssertEqual(home.hero?.id, "finch")
        await home.load()
        XCTAssertNil(home.hero, "last time's hero does not stand in for a server that can't be reached")
        XCTAssertNotNil(home.heroError)
        XCTAssertFalse(home.isLoading)

        // Try again, the server back: Home as usual.
        service.errors = []
        await home.load()
        XCTAssertEqual(home.hero?.id, "finch")
        XCTAssertNil(home.heroError)
    }

    func testASeriesPageShowsWhatWasKeptBeforeTheServerIsAsked() async throws {
        var first = item("s1", type: .season), second = item("s2", type: .season)
        first.indexNumber = 1
        second.indexNumber = 2
        service.seasonList = [first, second]
        service.episodesBySeason = ["s1": [item("e1", type: .episode), item("e2", type: .episode)], "s2": [item("e3", type: .episode)]]
        let show = item("show", type: .series)
        let visit = makeKeeper()
        await SeriesModel(series: show, service: visit, saved: visit.saved).load()

        // The next visit (or launch): seasons and episodes at once, the play button waits for the server.
        let again = makeKeeper()
        let model = SeriesModel(series: show, service: again, saved: again.saved)
        let asked = service.asked.count
        await model.showSaved()
        XCTAssertEqual(model.seasons.map(\.id), ["s1", "s2"])
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"])
        XCTAssertEqual(service.asked.count, asked, "nothing asked yet")
        XCTAssertFalse(model.loaded, "what Resume says waits for the server")
        await model.load()
        XCTAssertTrue(model.loaded)
        XCTAssertNil(model.error)
    }
}
