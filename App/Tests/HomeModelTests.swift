import JellyfinKit
import XCTest
@testable import TinyJellyfin

@MainActor
final class HomeModelTests: XCTestCase {
    let today = Date(timeIntervalSince1970: 1_791_800_000) // 2026-10-12
    var service: FakeLibraryService!

    override func setUp() {
        service = FakeLibraryService()
    }

    func makeModel(day: Date? = nil) -> HomeModel {
        let now = day ?? today
        return HomeModel(service: service, now: { now })
    }

    func testRotationShowsThreeOfFiveAndIsStableWithinADay() {
        let a = DiscoveryKind.rotation(day: 20739)
        XCTAssertEqual(a.count, 3)
        XCTAssertEqual(Set(a).count, 3)
        XCTAssertEqual(a, DiscoveryKind.rotation(day: 20739))
        XCTAssertNotEqual(a, DiscoveryKind.rotation(day: 20740))
        XCTAssertEqual(DiscoveryKind.rotation(day: 5), DiscoveryKind.rotation(day: 10), "five-day cycle")
    }

    func testLibraryTabsGetTwoRowsThatSuitThemAndHomeIsNotShowing() {
        for day in 0..<5 {
            let home = Set(DiscoveryKind.rotation(day: day))
            let films = DiscoveryKind.forLibrary(day: day, shows: false)
            let shows = DiscoveryKind.forLibrary(day: day, shows: true)
            XCTAssertEqual(films.count, 2)
            XCTAssertEqual(shows.count, 2)
            XCTAssertFalse(films.contains(.almostDone), "a film library has no series")
            XCTAssertFalse(shows.contains(.shortTonight) || shows.contains(.becauseYouWatched))
            // A kind that suits the library and isn't on Home today comes first.
            let filmKinds: Set<DiscoveryKind> = [.shortTonight, .becauseYouWatched, .shelf, .decade]
            if !filmKinds.subtracting(home).isEmpty { XCTAssertFalse(home.contains(films[0]), "day \(day)") }
            XCTAssertEqual(films, DiscoveryKind.forLibrary(day: day, shows: false), "stable within a day")
        }
    }

    func testLibraryRowsStayInsideTheLibrary() async {
        var library = item("films", type: .collectionFolder)
        library.collectionType = "movies"
        service.onItems = { _ in [item("a", minutes: 90)] }
        service.resume = [item("troy", position: 100)]
        let model = HomeModel(service: service, library: library, now: { self.today })
        await model.load()
        XCTAssertNil(model.hero, "no hero in a library tab")
        XCTAssertEqual(model.rows.map(\.id), DiscoveryKind.forLibrary(day: HomeRules.dayNumber(today), shows: false).map(\.rawValue))
        XCTAssertFalse(service.queries.isEmpty)
        XCTAssertTrue(service.queries.allSatisfy { $0.parentId == "films" }, "\(service.queries.map(\.parentId))")
        XCTAssertTrue(service.queries.allSatisfy { $0.types == [.movie] })
    }

    func testPlannedRowsOrder() {
        let ids = makeModel().plannedRows.map(\.id)
        XCTAssertEqual(ids.prefix(3), ["continue", "nextUp", "latest"])
        XCTAssertEqual(ids.last, "genre")
        XCTAssertEqual(ids.count, 7)
    }

    func testEmptyLibrary() async {
        let model = makeModel()
        XCTAssertFalse(model.isEmpty, "not before loading")
        await model.load()
        XCTAssertTrue(model.isEmpty)
        service.latestItems = [item("new", created: "2026-10-11T10:00:00.0000000Z")]
        await model.load()
        XCTAssertFalse(model.isEmpty)
    }

    func testHeroIsTheLastWatchedAndRestIsTheRow() async {
        service.resume = [item("troy", position: 100), item("sam", position: 50)]
        let model = makeModel()
        await model.load()
        XCTAssertEqual(model.hero?.id, "troy")
        XCTAssertEqual(model.rows.first { $0.id == "continue" }?.items.map(\.id), ["sam"])
    }

    /// Jellyfin's Latest can list a series twice; a repeated card draws blank.
    func testARowShowsEachTitleOnce() async {
        service.resume = [item("troy", position: 100)]
        service.latestItems = [item("silo", type: .series), item("silo", type: .series), item("heat")]
        let model = makeModel()
        await model.load()
        XCTAssertEqual(model.rows.first { $0.id == HomeModel.latestID }?.items.map(\.id), ["silo", "heat"])
    }

    func testHeroFallsBackToNextUpThenLatest() async {
        service.nextUpItems = [item("e4", type: .episode)]
        var model = makeModel()
        await model.load()
        XCTAssertEqual(model.hero?.id, "e4")
        service.nextUpItems = []
        service.latestItems = [item("new", created: "2026-10-11T08:00:00.0000000Z")]
        model = makeModel()
        await model.load()
        XCTAssertEqual(model.hero?.id, "new")
    }

    func testHeroIsNotRepeatedInTheRows() async {
        service.resume = [item("e2", type: .episode, position: 100)]
        service.nextUpItems = [item("e2", type: .episode), item("e9", type: .episode)]
        let model = makeModel()
        await model.load()
        XCTAssertEqual(model.hero?.id, "e2")
        XCTAssertEqual(model.visibleRows.first { $0.id == "nextUp" }?.items.map(\.id), ["e9"])
    }

    func testEmptyRowsAreHiddenAndErrorsStay() async {
        service.errors = ["nextUp"]
        service.resume = [item("troy", position: 100)]
        let model = makeModel()
        await model.load()
        let visible = model.visibleRows.map(\.id)
        XCTAssertFalse(visible.contains("continue"), "only the hero was in progress")
        XCTAssertFalse(visible.contains("latest"))
        XCTAssertTrue(visible.contains("nextUp"), "a failed row stays, with its error")
        XCTAssertNotNil(model.rows.first { $0.id == "nextUp" }?.error)
    }

    func testRecentlyAddedShowsTheNewestHoweverOld() async {
        service.resume = [item("troy", position: 100)]   // the hero, so it isn't the newest title
        service.latestItems = [item("fresh", created: "2026-10-10T08:00:00.0000000Z"),
                               item("old", created: "2025-09-20T08:00:00.0000000Z"),
                               item("undated")]
        let model = makeModel()
        await model.load()
        let row = model.visibleRows.first { $0.id == "latest" }
        XCTAssertEqual(row?.title, "Recently added")
        XCTAssertEqual(row?.items.map(\.id), ["fresh", "old", "undated"], "the server's order, nothing dropped for age")
    }

    func testRules() {
        XCTAssertTrue(HomeRules.isShort(item("a", minutes: 99)))
        XCTAssertFalse(HomeRules.isShort(item("b", minutes: 100)))
        XCTAssertFalse(HomeRules.isShort(item("c")))
        XCTAssertTrue(HomeRules.isAlmostDone(item("s", type: .series, unplayed: 2, lastPlayed: "2026-10-01T00:00:00Z")))
        XCTAssertFalse(HomeRules.isAlmostDone(item("t", type: .series, unplayed: 3, lastPlayed: "2026-10-01T00:00:00Z")))
        XCTAssertFalse(HomeRules.isAlmostDone(item("u", type: .series, unplayed: 1)), "never started")
        XCTAssertEqual(HomeRules.decade(day: 0, earliestYear: 1975, now: today), 1970)
        XCTAssertEqual(HomeRules.decade(day: 1, earliestYear: 1975, now: today), 1980)
        XCTAssertEqual(HomeRules.decade(day: 6, earliestYear: 1975, now: today), 1970, "six decades, wraps")
        XCTAssertEqual(HomeRules.decade(day: 3, earliestYear: 2030, now: today), 2020, "never past today")
    }

    func testShortTonightFiltersByRuntimeAfterARandomQuery() async {
        // Pick a day whose rotation includes Short tonight.
        let day = (0...6).first { DiscoveryKind.rotation(day: HomeRules.dayNumber(today) + $0).contains(.shortTonight) }!
        let now = today.addingTimeInterval(Double(day) * 86_400)
        service.onItems = { query in
            guard query.sort == .random, query.filters == [.unplayed], query.types == [.movie] else { return [] }
            return [item("short", minutes: 85), item("long", minutes: 150), item("ok", minutes: 99)]
        }
        let model = makeModel(day: now)
        await model.load()
        XCTAssertEqual(model.rows.first { $0.id == "shortTonight" }?.items.map(\.id), ["short", "ok"])
    }

    func testBecauseYouWatchedNamesTheFilm() async {
        let day = (0...6).first { DiscoveryKind.rotation(day: HomeRules.dayNumber(today) + $0).contains(.becauseYouWatched) }!
        let now = today.addingTimeInterval(Double(day) * 86_400)
        service.onItems = { query in query.sort == .datePlayed ? [item("heat")] : [] }
        service.similarItems = [item("collateral")]
        let model = makeModel(day: now)
        await model.load()
        let row = model.rows.first { $0.id == "becauseYouWatched" }
        XCTAssertEqual(row?.title, "Because you watched Heat")
        XCTAssertEqual(row?.items.map(\.id), ["collateral"])
    }

    func testAlmostDoneUsesNextUpPerSeries() async {
        let day = (0...6).first { DiscoveryKind.rotation(day: HomeRules.dayNumber(today) + $0).contains(.almostDone) }!
        let now = today.addingTimeInterval(Double(day) * 86_400)
        service.onItems = { query in
            query.types == [.series] ? [item("slow", type: .series, unplayed: 1, lastPlayed: "2026-10-01T00:00:00Z"),
                                        item("bear", type: .series, unplayed: 6, lastPlayed: "2026-10-01T00:00:00Z")] : []
        }
        service.nextUpBySeries = ["slow": [item("slow-e6", type: .episode)]]
        let model = makeModel(day: now)
        await model.load()
        XCTAssertEqual(model.rows.first { $0.id == "almostDone" }?.items.map(\.id), ["slow-e6"])
    }

    func testAlmostDoneAsksForEverySeriesAtOnceAndKeepsTheirOrder() async {
        let day = (0...6).first { DiscoveryKind.rotation(day: HomeRules.dayNumber(today) + $0).contains(.almostDone) }!
        let now = today.addingTimeInterval(Double(day) * 86_400)
        service.onItems = { query in
            query.types == [.series] ? ["a", "b", "c", "d"].map { item($0, type: .series, unplayed: 1, lastPlayed: "2026-10-01T00:00:00Z") } : []
        }
        service.nextUpBySeries = ["a": [item("a-e", type: .episode)], "c": [item("c-e", type: .episode)], "d": [item("d-e", type: .episode)]]
        // The first series answers last; "nextUp" without a series (the Next up row) is not slowed, so not counted.
        service.delay = { $0 == "nextUp:a" ? .milliseconds(300) : $0.hasPrefix("nextUp:") ? .milliseconds(100) : .zero }
        let model = makeModel(day: now)
        await model.load()
        XCTAssertEqual(model.rows.first { $0.id == "almostDone" }?.items.map(\.id), ["a-e", "c-e", "d-e"],
                       "in the series' order, whichever answers first, and a series with nothing next left out")
        XCTAssertEqual(service.peakWaiting, 4, "all four series asked at once")
    }

    func testAlmostDoneShowsTheErrorWhenASeriesFails() async {
        let day = (0...6).first { DiscoveryKind.rotation(day: HomeRules.dayNumber(today) + $0).contains(.almostDone) }!
        let now = today.addingTimeInterval(Double(day) * 86_400)
        service.onItems = { query in
            query.types == [.series] ? ["a", "b"].map { item($0, type: .series, unplayed: 1, lastPlayed: "2026-10-01T00:00:00Z") } : []
        }
        service.nextUpBySeries = ["a": [item("a-e", type: .episode)]]
        service.errors = ["nextUp"]
        let model = makeModel(day: now)
        await model.load()
        let row = model.rows.first { $0.id == "almostDone" }
        XCTAssertEqual(row?.items.map(\.id), [])
        XCTAssertEqual(row?.error, "The server could not be reached. nextUp failed")
    }

    func testGenreRowSwitchesInPlace() async {
        service.genreList = [NameGuidPair(id: "g1", name: "Thriller"), NameGuidPair(id: "g2", name: "Animation")]
        service.onItems = { query in
            switch query.genreIds.first {
            case "g1": [item("prisoners")]
            case "g2": [item("spirited")]
            default: []
            }
        }
        let model = makeModel()
        await model.load()
        var row = model.rows.first { $0.id == "genre" }
        XCTAssertEqual(row?.title, "Tonight, a thriller")
        XCTAssertEqual(row?.items.map(\.id), ["prisoners"])
        await model.selectGenre("g2")
        row = model.rows.first { $0.id == "genre" }
        XCTAssertEqual(row?.genreId, "g2")
        XCTAssertEqual(row?.items.map(\.id), ["spirited"])
        XCTAssertEqual(HomeModel.article("Animation"), "an animation")
    }

    func testSurpriseAsksForOneRandomUnwatchedFilm() async throws {
        service.onItems = { query in
            query.sort == .random && query.limit == 1 && query.filters == [.unplayed] ? [item("lucky")] : []
        }
        let pick = try await makeModel().surprise()
        XCTAssertEqual(pick?.id, "lucky")
    }

    func testRefreshProgressReloadsOnlyTheProgressRows() async {
        service.resume = [item("troy", position: 100)]
        service.nextUpItems = [item("e4", type: .episode)]
        service.onItems = { query in query.sort == .dateCreated && query.filters == [.unplayed] ? [item("shelf1")] : [] }
        let day = (0...6).first { DiscoveryKind.rotation(day: HomeRules.dayNumber(today) + $0).contains(.shelf) }!
        let model = makeModel(day: today.addingTimeInterval(Double(day) * 86_400))
        await model.load()
        XCTAssertEqual(model.hero?.id, "troy")
        service.resume = [item("sam", position: 50), item("troy", position: 100)]
        service.nextUpItems = [item("e5", type: .episode)]
        service.onItems = { _ in [item("shelf2")] }
        await model.refreshProgress()
        XCTAssertEqual(model.hero?.id, "sam")
        XCTAssertEqual(model.rows.first { $0.id == "continue" }?.items.map(\.id), ["troy"])
        XCTAssertEqual(model.rows.first { $0.id == "nextUp" }?.items.map(\.id), ["e5"])
        XCTAssertEqual(model.rows.first { $0.id == "shelf" }?.items.map(\.id), ["shelf1"], "untouched")
    }

    func testUpdateReplacesTheItemEverywhere() async {
        service.resume = [item("troy", position: 100), item("sam", position: 50)]
        let model = makeModel()
        await model.load()
        var watched = item("sam")
        watched.userData = UserItemData(played: true)
        model.update(watched)
        XCTAssertEqual(model.rows.first { $0.id == "continue" }?.items.first?.userData?.played, true)
    }

    func testLabels() {
        XCTAssertEqual(ItemLabels.minutes(101), "1 h 41 min")
        XCTAssertEqual(ItemLabels.minutes(44), "44 min")
        var episode = item("woe", type: .episode, minutes: 50, position: 21 * 60)
        episode.seriesName = "Severance"; episode.parentIndexNumber = 2; episode.indexNumber = 4; episode.name = "Woe's Hollow"
        XCTAssertEqual(ItemLabels.title(episode), "Severance")
        XCTAssertEqual(ItemLabels.detail(episode), "S2 E4 · Woe's Hollow · 29 min left")
        XCTAssertEqual(ItemLabels.detail(item("film", minutes: 101, year: 2025)), "2025 · 1 h 41 min")
        XCTAssertEqual(ItemLabels.detail(item("show", type: .series, year: 2024, unplayed: 3)), "2024 · Series · 3 unwatched")
        XCTAssertEqual(ItemLabels.timeLeft(item("troy", minutes: 196, position: 131 * 60)), "1 h 05 min left")
        XCTAssertNil(ItemLabels.timeLeft(item("new", minutes: 90)))

        // The player's line: the end is the clock time at the current speed.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let end = { (seconds: Double) in now.addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened) }
        XCTAssertEqual(ItemLabels.playing(episode, remaining: 600, speed: 1, now: now), "S2 E4 · Woe's Hollow · ends \(end(600))")
        XCTAssertEqual(ItemLabels.playing(item("avatar", year: 2009), remaining: 3600, speed: 2, now: now), "2009 · ends \(end(1800))")
        XCTAssertEqual(ItemLabels.playing(item("avatar", year: 2009), remaining: 0, speed: 1, now: now), "2009", "no end while the length is unknown")
    }

    // MARK: What was saved, shown first

    private func rowIDs(_ model: HomeModel, _ id: String) -> [String] {
        model.rows.first { $0.id == id }?.items.map(\.id) ?? []
    }

    func testShowsWhatWasSavedBeforeTheServerIsAsked() async {
        let saved = FakeLibraryService()
        saved.resume = [item("old-hero"), item("old-continue")]
        saved.nextUpItems = [item("old-next", type: .episode)]
        saved.latestItems = [item("old-latest")]
        saved.genreList = [NameGuidPair(id: "g1", name: "Drama")]
        saved.onItems = { query in query.genreIds == ["g1"] ? [item("old-drama")] : [] }
        service.resume = [item("new-hero")]
        service.latestItems = [item("new-latest"), item("old-latest")]
        service.genreList = [NameGuidPair(id: "g2", name: "Western")]
        service.onItems = { query in query.genreIds == ["g2"] ? [item("new-western")] : [] }
        let now = today
        let model = HomeModel(service: service, saved: saved, now: { now })

        await model.showSaved()
        XCTAssertEqual(service.asked, [], "the server has not been asked anything yet")
        XCTAssertEqual(model.hero?.id, "old-hero")
        XCTAssertEqual(rowIDs(model, "continue"), ["old-continue"])
        XCTAssertEqual(rowIDs(model, "nextUp"), ["old-next"])
        XCTAssertEqual(rowIDs(model, "latest"), ["old-latest"])
        XCTAssertEqual(rowIDs(model, "genre"), ["old-drama"])
        XCTAssertEqual(model.rows.first { $0.id == "genre" }?.title, "Tonight, a drama")
        XCTAssertFalse(model.isEmpty)

        await model.load()
        XCTAssertEqual(model.hero?.id, "new-hero")
        XCTAssertEqual(rowIDs(model, "continue"), [], "nothing else in progress any more")
        XCTAssertEqual(rowIDs(model, "nextUp"), [], "a saved row the server no longer has goes away")
        XCTAssertEqual(rowIDs(model, "latest"), ["new-latest", "old-latest"])
        XCTAssertEqual(rowIDs(model, "genre"), ["new-western"])
        XCTAssertEqual(model.rows.first { $0.id == "genre" }?.title, "Tonight, a western")
    }

    func testWithNothingSavedTheHeroFallsBackAsLoadDoes() async {
        let saved = FakeLibraryService()
        saved.nextUpItems = [item("saved-next", type: .episode)]
        let now = today
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.showSaved()
        XCTAssertEqual(model.hero?.id, "saved-next", "nothing in progress was saved: the next episode leads, as in load()")
    }

    func testWhatWasNeverSavedShowsNothingAndNoError() async {
        let saved = FakeLibraryService()
        saved.errors = ["resume", "nextUp", "latest", "items", "genres", "similar"]
        saved.failure = { _ in OfflineError.notSaved }
        let now = today
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.showSaved()
        XCTAssertNil(model.hero)
        XCTAssertNil(model.heroError)
        XCTAssertTrue(model.visibleRows.isEmpty, "no rows, and no error rows either")
        XCTAssertEqual(service.asked, [])
        XCTAssertTrue(model.isLoading, "still to be asked of the server: Home shows its spinner")
        XCTAssertFalse(model.isEmpty, "not the empty-library message: the server has not been asked yet")
        await model.load()
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.isEmpty, "now the server has said so")
    }

    func testShowSavedIsOnlyForTheFirstLookAtHome() async {
        let saved = FakeLibraryService()
        saved.resume = [item("old-hero")]
        saved.latestItems = [item("old-latest")]
        service.resume = [item("new-hero")]
        service.latestItems = [item("new-latest")]
        let now = today
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.load()
        await model.showSaved()
        XCTAssertEqual(model.hero?.id, "new-hero", "once loaded, the saved answers are never put back")
        XCTAssertEqual(rowIDs(model, "latest"), ["new-latest"])

        let plain = makeModel()
        await plain.showSaved()
        XCTAssertTrue(plain.rows.isEmpty, "without a saved service there is nothing to show")

        var films = BaseItem(id: "films", name: "Films", type: .collectionFolder)
        films.collectionType = "movies"
        let tab = HomeModel(service: service, library: films, saved: saved, now: { now })
        await tab.showSaved()
        XCTAssertTrue(tab.rows.isEmpty, "a library tab's rows are not shown from saved answers")
    }

    func testAReloadKeepsTheRowsUntilTheNewOnesArrive() async {
        service.resume = [item("hero")]
        service.latestItems = [item("a")]
        let model = makeModel()
        await model.load()
        XCTAssertEqual(rowIDs(model, "latest"), ["a"])
        service.latestItems = [item("b")]
        service.delay = { $0 == "latest" ? .milliseconds(200) : .zero }
        async let loading: Void = model.load()
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(rowIDs(model, "latest"), ["a"], "still there while the new answer is out: the page doesn't blink empty")
        await loading
        XCTAssertEqual(rowIDs(model, "latest"), ["b"])
    }

    func testAReloadDropsARowsOldError() async {
        service.resume = [item("hero")]
        service.errors = ["latest"]
        let model = makeModel()
        await model.load()
        XCTAssertNotNil(model.rows.first { $0.id == "latest" }?.error)
        service.errors = []
        service.latestItems = [item("b")]
        service.delay = { $0 == "latest" ? .milliseconds(200) : .zero }
        async let loading: Void = model.load()
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(model.rows.first { $0.id == "latest" }?.error, "the old error goes at once; the row is asked for again")
        await loading
        XCTAssertEqual(rowIDs(model, "latest"), ["b"])
    }

    // MARK: Shuffled rows keep last time's picks for the launch

    /// A day when Home shows both Short tonight and From the decade.
    private var shuffleDay: Date {
        let n = (0...6).first { offset in
            let rows = DiscoveryKind.rotation(day: HomeRules.dayNumber(today) + offset)
            return rows.contains(.shortTonight) && rows.contains(.decade)
        }!
        return today.addingTimeInterval(Double(n) * 86_400)
    }

    /// A library that answers the shuffled rows' queries with titles named `<prefix>-short`, `-decade`, `-drama`.
    private func shuffled(_ prefix: String, into service: FakeLibraryService) {
        service.genreList = [NameGuidPair(id: "g1", name: "Drama")]
        service.onItems = { query in
            if query.genreIds == ["g1"] { return [item("\(prefix)-drama")] }
            if query.sort == .premiereDate { return [item("oldest", year: 1975)] }
            if !query.years.isEmpty { return [item("\(prefix)-decade")] }
            if query.sort == .random { return [item("\(prefix)-short", minutes: 90)] }
            return []
        }
    }

    func testShuffledRowsKeepTheSavedPicksThroughTheFirstLoad() async {
        let saved = FakeLibraryService()
        shuffled("old", into: saved)
        saved.latestItems = [item("old-latest")]
        shuffled("new", into: service)
        service.latestItems = [item("new-latest")]
        let now = shuffleDay
        let model = HomeModel(service: service, saved: saved, now: { now })

        await model.showSaved()
        XCTAssertEqual(rowIDs(model, "shortTonight"), ["old-short"])
        XCTAssertEqual(rowIDs(model, "decade"), ["old-decade"])
        XCTAssertEqual(rowIDs(model, "genre"), ["old-drama"])

        await model.load()
        XCTAssertEqual(rowIDs(model, "shortTonight"), ["old-short"], "the picks on screen are not swapped for other random ones")
        XCTAssertEqual(rowIDs(model, "decade"), ["old-decade"])
        XCTAssertEqual(rowIDs(model, "genre"), ["old-drama"])
        XCTAssertEqual(model.rows.first { $0.id == "genre" }?.title, "Tonight, a drama")
        XCTAssertEqual(rowIDs(model, "latest"), ["new-latest"], "a row that isn't shuffled takes the new answer as before")
        XCTAssertEqual(service.queries.filter { $0.sort == .random }.count, 3,
                       "the server is still asked, so the next launch has new picks saved")
        XCTAssertFalse(model.isLoading)

        await model.load()
        XCTAssertEqual(rowIDs(model, "shortTonight"), ["new-short"], "a reload after that shuffles again")
        XCTAssertEqual(rowIDs(model, "decade"), ["new-decade"])
        XCTAssertEqual(rowIDs(model, "genre"), ["new-drama"])
    }

    func testAShuffledRowWithNothingSavedTakesTheServersPicks() async {
        let saved = FakeLibraryService()
        saved.latestItems = [item("old-latest")]
        shuffled("new", into: service)
        let now = shuffleDay
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.showSaved()
        XCTAssertEqual(rowIDs(model, "shortTonight"), [])
        await model.load()
        XCTAssertEqual(rowIDs(model, "shortTonight"), ["new-short"])
        XCTAssertEqual(rowIDs(model, "decade"), ["new-decade"])
        XCTAssertEqual(rowIDs(model, "genre"), ["new-drama"])
    }

    func testAShuffledRowTheServerHasNothingForAnyMoreGoesAway() async {
        let saved = FakeLibraryService()
        shuffled("old", into: saved)
        service.genreList = [NameGuidPair(id: "g1", name: "Drama")]
        service.onItems = { _ in [] }   // every short film has been watched since
        let now = shuffleDay
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.showSaved()
        XCTAssertEqual(rowIDs(model, "shortTonight"), ["old-short"])
        await model.load()
        XCTAssertEqual(rowIDs(model, "shortTonight"), [], "nothing is unwatched and short any more: the server's answer counts")
        XCTAssertEqual(rowIDs(model, "genre"), [])
    }

    func testAShuffledRowKeepsItsPicksWhenTheServerFails() async {
        let saved = FakeLibraryService()
        shuffled("old", into: saved)
        shuffled("new", into: service)
        service.errors = ["items"]
        let now = shuffleDay
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.showSaved()
        await model.load()
        XCTAssertEqual(rowIDs(model, "shortTonight"), ["old-short"])
        XCTAssertNil(model.rows.first { $0.id == "shortTonight" }?.error, "the picks stay, with no error over them")
        XCTAssertEqual(rowIDs(model, "genre"), ["old-drama"])
        XCTAssertNil(model.rows.first { $0.id == "genre" }?.error)

        service.errors = []
        await model.load()
        XCTAssertEqual(rowIDs(model, "shortTonight"), ["new-short"], "kept for the first load only")
    }

    func testTheGenreRowFollowsTheServerWhenItsGenreIsGone() async {
        let saved = FakeLibraryService()
        shuffled("old", into: saved)
        // The server no longer lists the saved row's genre (while it does, the row keeps it: see below).
        service.genreList = [NameGuidPair(id: "g2", name: "Western")]
        service.onItems = { query in query.genreIds == ["g2"] ? [item("new-western")] : [] }
        let now = shuffleDay
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.showSaved()
        XCTAssertEqual(rowIDs(model, "genre"), ["old-drama"])
        await model.load()
        XCTAssertEqual(model.rows.first { $0.id == "genre" }?.title, "Tonight, a western")
        XCTAssertEqual(rowIDs(model, "genre"), ["new-western"], "never one genre's picks under another genre's name")

        // The same when the new genre's picks cannot be fetched: the row shows the failure, not drama as western.
        let failing = FakeLibraryService()
        failing.genreList = service.genreList
        failing.errors = ["items"]
        let other = HomeModel(service: failing, saved: saved, now: { now })
        await other.showSaved()
        await other.load()
        XCTAssertEqual(other.rows.first { $0.id == "genre" }?.items.map(\.id), [])
        XCTAssertNotNil(other.rows.first { $0.id == "genre" }?.error)
    }

    // MARK: The genre the user picked stays

    private func genres(into service: FakeLibraryService, prefix: String) {
        service.genreList = [NameGuidPair(id: "g1", name: "Drama"), NameGuidPair(id: "g2", name: "Western")]
        service.onItems = { query in
            if query.genreIds == ["g1"] { return [item("\(prefix)-drama")] }
            if query.genreIds == ["g2"] { return [item("\(prefix)-western")] }
            return []
        }
    }

    func testAGenreTappedWhileTheFirstLoadIsOutIsNotUndone() async {
        let saved = FakeLibraryService()
        genres(into: saved, prefix: "old")
        genres(into: service, prefix: "new")
        service.delay = { $0 == "genres" ? .milliseconds(200) : .zero }
        let now = today
        let model = HomeModel(service: service, saved: saved, now: { now })
        await model.showSaved()
        XCTAssertEqual(rowIDs(model, "genre"), ["old-drama"], "the saved row is there to tap at once")

        async let loading: Void = model.load()
        try? await Task.sleep(for: .milliseconds(50))
        await model.selectGenre("g2")                     // the user taps Western while the server is still asked
        XCTAssertEqual(rowIDs(model, "genre"), ["new-western"])
        await loading
        let row = model.rows.first { $0.id == "genre" }
        XCTAssertEqual(row?.genreId, "g2", "the tap is not undone when the load's answer lands")
        XCTAssertEqual(row?.title, "Tonight, a western")
        XCTAssertEqual(row?.items.map(\.id), ["new-western"])
    }

    func testAReloadKeepsTheGenreTheUserPicked() async {
        genres(into: service, prefix: "new")
        let model = makeModel()
        await model.load()
        XCTAssertEqual(model.rows.first { $0.id == "genre" }?.genreId, "g1", "the first genre to begin with")
        await model.selectGenre("g2")
        await model.load()                                 // pull to refresh
        let row = model.rows.first { $0.id == "genre" }
        XCTAssertEqual(row?.genreId, "g2")
        XCTAssertEqual(row?.title, "Tonight, a western")
        XCTAssertEqual(row?.items.map(\.id), ["new-western"])

        // A genre the server no longer lists gives way to the first one.
        service.genreList = [NameGuidPair(id: "g1", name: "Drama")]
        await model.load()
        XCTAssertEqual(model.rows.first { $0.id == "genre" }?.genreId, "g1")
        XCTAssertEqual(rowIDs(model, "genre"), ["new-drama"])
    }
}
