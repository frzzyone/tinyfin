import JellyfinKit
import XCTest
@testable import TinyJellyfin

@MainActor
final class SeriesModelTests: XCTestCase {
    var service: FakeLibraryService!

    override func setUp() {
        service = FakeLibraryService()
        service.seasonList = [item("s1", type: .season), item("s2", type: .season)]
        service.episodesBySeason = ["s1": [item("e1", type: .episode), item("e2", type: .episode)],
                                    "s2": [item("e3", type: .episode)]]
    }

    func testOpensOnTheSeasonOfTheNextEpisode() async {
        var next = item("e3", type: .episode)
        next.seasonId = "s2"
        service.nextUpBySeries["show"] = [next]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertEqual(model.season?.id, "s2")
        XCTAssertEqual(model.episodes.map(\.id), ["e3"])
        XCTAssertEqual(model.nextUp?.id, "e3")
    }

    func testOpensOnTheSeasonAskedFor() async {
        var next = item("e3", type: .episode)
        next.seasonId = "s2"
        service.nextUpBySeries["show"] = [next]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load(seasonId: "s1")
        XCTAssertEqual(model.season?.id, "s1")
        XCTAssertEqual(model.nextUp?.id, "e3", "Resume is still the next episode")
    }

    func testWithoutNextUpPlaysTheFirstEpisode() async {
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertEqual(model.season?.id, "s1")
        XCTAssertEqual(model.nextUp?.id, "e1")
        XCTAssertNil(model.scrollTarget, "a show not started opens at the top")
        await model.select(service.seasonList[1])
        XCTAssertEqual(model.episodes.map(\.id), ["e3"])
        XCTAssertEqual(model.nextUp?.id, "e1", "picking a season doesn't change what Resume plays")
    }

    func testError() async {
        service.errors = ["seasons"]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertNotNil(model.error)
    }

    /// Reached by a link, the series says nothing about itself: its seasons do.
    func testWatchedComesFromTheSeasons() async {
        service.seasonList = ["s0", "s1", "s2"].enumerated().map { index, id in
            var season = item(id, type: .season)
            season.indexNumber = index
            season.userData = UserItemData(played: index == 1)
            return season
        }
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertFalse(model.watched)
        service.seasonList[2].userData = UserItemData(played: true)
        await model.refresh()
        XCTAssertTrue(model.watched, "Specials don't count")
    }

    func testRefreshAsksForEverythingAtOnce() async {
        var second = item("e2", type: .episode)
        second.seasonId = "s1"
        service.nextUpBySeries["show"] = [second]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        var third = item("e3", type: .episode)
        third.seasonId = "s2"
        service.nextUpBySeries["show"] = [third]
        service.episodesBySeason["s1"] = [item("e1", type: .episode), item("e2", type: .episode), item("e2b", type: .episode)]
        service.delay = { _ in .milliseconds(150) }
        service.resetPeak()
        await model.refresh()
        XCTAssertEqual(service.peakWaiting, 3, "the season's episodes, the seasons and the next episode: one wait, not three")
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2", "e2b"])
        XCTAssertEqual(model.nextUp?.id, "e3")
    }

    func testRefreshWithNothingNextFallsBackToTheFreshEpisodes() async {
        var first = item("e1", type: .episode)
        first.seasonId = "s1"
        service.nextUpBySeries["show"] = [first]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        // Everything is watched now except a new episode the season gained; the server has nothing next.
        var watched = item("e1", type: .episode)
        watched.userData = UserItemData(played: true)
        service.episodesBySeason["s1"] = [watched, item("e9", type: .episode)]
        service.nextUpBySeries["show"] = []
        service.delay = { $0.hasPrefix("episodes:") ? .milliseconds(200) : .milliseconds(20) }
        await model.refresh()
        XCTAssertEqual(model.nextUp?.id, "e9", "the first unplayed of the episodes just fetched, though they arrived last")
    }

    func testSpecialsComeLast() async {
        var specials = item("s0", type: .season)
        specials.indexNumber = 0
        var one = service.seasonList[0]
        one.indexNumber = 1
        service.seasonList = [specials, one]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertEqual(model.seasons.map(\.id), ["s1", "s0"])
        XCTAssertEqual(model.season?.id, "s1", "a show starts on its first season, not its specials")
    }

    func testWithoutAnswerForNextUpTheSeasonsStillShow() async {
        service.errors = ["nextUp"]
        var watched = item("e1", type: .episode)
        watched.userData = UserItemData(played: true)
        service.episodesBySeason["s1"] = [watched, item("e2", type: .episode)]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"])
        XCTAssertEqual(model.nextUp?.id, "e2", "Resume on the first unwatched one")
    }

    func testScrollsToTheNextEpisodeOnlyInItsSeason() async {
        var next = item("e2", type: .episode)
        next.seasonId = "s1"
        service.nextUpBySeries["show"] = [next]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertEqual(model.scrollTarget, "e2")
        await model.select(service.seasonList[1])
        XCTAssertNil(model.scrollTarget)
    }

    func testPlayLabelNamesTheEpisode() async {
        var next = item("e3", type: .episode)
        next.seasonId = "s2"
        next.parentIndexNumber = 2
        next.indexNumber = 4
        next.userData = UserItemData(playbackPositionTicks: 18_000_000_000)
        service.nextUpBySeries["show"] = [next]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        XCTAssertEqual(model.playLabel, "Resume S2 E4")
        await model.mark(true)
        XCTAssertTrue(model.watched)
        XCTAssertNil(model.markError)
    }

    private func season(_ count: Int, next index: Int) async -> SeriesModel {
        let episodes = (1...count).map { number in item("n\(number)", type: .episode) }
        service.episodesBySeason["s1"] = episodes
        var next = episodes[index]
        next.seasonId = "s1"
        service.nextUpBySeries["show"] = [next]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        return model
    }

    func testOpensAtTheNextEpisodeOnlyWhenItIsFurtherDown() async {
        let near = await season(8, next: 2)
        XCTAssertNil(near.opensAt, "the third shows under the header")
        let far = await season(8, next: 3)
        XCTAssertEqual(far.opensAt, "n4")
    }

    func testWatchingOnDoesNotScrollAnOpenPage() async {
        let model = await season(8, next: 2)
        var fourth = item("n4", type: .episode)
        fourth.seasonId = "s1"
        service.nextUpBySeries["show"] = [fourth]
        await model.refresh()
        XCTAssertEqual(model.nextUp?.id, "n4")
        XCTAssertNil(model.opensAt)
    }

    func testWithNothingNextResumeForgetsTheOldEpisode() async {
        var half = item("e2", type: .episode)
        half.seasonId = "s1"
        half.userData = UserItemData(playbackPositionTicks: 18_000_000_000)
        service.nextUpBySeries["show"] = [half]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        XCTAssertFalse(model.loaded)
        await model.load()
        XCTAssertTrue(model.loaded)
        XCTAssertEqual(model.nextUp?.id, "e2")
        var first = item("e1", type: .episode), second = item("e2", type: .episode)
        first.userData = UserItemData(played: true)
        second.userData = UserItemData(played: true)
        service.episodesBySeason["s1"] = [first, second]
        service.nextUpBySeries["show"] = []
        await model.mark(true)
        XCTAssertEqual(model.nextUp?.id, "e1", "all watched: from the start again")
        XCTAssertNil(model.nextUp?.resumePositionSeconds)
    }

    func testMarkingASeriesShowsAtOnce() async {
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        service.delay = { $0 == "markPlayed" ? .milliseconds(150) : .zero }
        async let marking: Void = model.mark(true)
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(model.watched, "before the server has answered")
        await marking
        XCTAssertTrue(model.watched)
        XCTAssertNil(model.markError)
    }

    func testARefusedSeriesMarkGoesBack() async {
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        service.errors = ["markPlayed"]
        await model.mark(true)
        XCTAssertFalse(model.watched)
        XCTAssertEqual(model.markError, "The server could not be reached. markPlayed failed")
    }

    func testAMarkedEpisodeShowsInTheListAtOnce() async {
        var second = item("e2", type: .episode)
        second.seasonId = "s1"
        service.nextUpBySeries["show"] = [second]
        let model = SeriesModel(series: item("show", type: .series), service: service)
        await model.load()
        let asked = service.asked.count
        var watched = second
        watched.userData = UserItemData(played: true)
        model.update(watched)
        XCTAssertEqual(model.episodes.map { $0.userData?.played }, [nil, true])
        XCTAssertEqual(model.nextUp?.userData?.played, true, "the same episode where Resume points")
        model.update(item("elsewhere"))
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"], "a title that isn't on this page changes nothing")
        XCTAssertEqual(service.asked.count, asked, "and the server is not asked")
    }

    // MARK: What the phone saved shows first

    /// A saved copy of the series: two seasons, the next episode `e3` in the second.
    private func savedCopy() -> FakeLibraryService {
        let saved = FakeLibraryService()
        saved.seasonList = [item("s1", type: .season), item("s2", type: .season)]
        saved.episodesBySeason = ["s1": [item("e1", type: .episode), item("e2", type: .episode)],
                                  "s2": [item("e3", type: .episode)]]
        var next = item("e3", type: .episode)
        next.seasonId = "s2"
        saved.nextUpBySeries["show"] = [next]
        return saved
    }

    func testTheSavedSeasonsAndEpisodesShowBeforeTheServerAnswers() async {
        let saved = savedCopy()
        // Since then the server has a fourth episode, and it is the next one.
        service.episodesBySeason["s2"] = [item("e3", type: .episode), item("e4", type: .episode)]
        var next = item("e4", type: .episode)
        next.seasonId = "s2"
        service.nextUpBySeries["show"] = [next]
        let model = SeriesModel(series: item("show", type: .series), service: service, saved: saved)

        await model.showSaved()
        XCTAssertEqual(model.seasons.map(\.id), ["s1", "s2"])
        XCTAssertEqual(model.season?.id, "s2", "the season of the saved next episode")
        XCTAssertEqual(model.episodes.map(\.id), ["e3"])
        XCTAssertFalse(model.loaded, "Resume and Mark as Watched wait for the server")
        XCTAssertTrue(service.asked.isEmpty, "the server is not asked by this")

        await model.load()
        XCTAssertEqual(model.episodes.map(\.id), ["e3", "e4"])
        XCTAssertEqual(model.nextUp?.id, "e4")
        XCTAssertTrue(model.loaded)
    }

    func testTheSavedCopyOpensOnTheSeasonAskedFor() async {
        let model = SeriesModel(series: item("show", type: .series), service: service, saved: savedCopy())
        await model.showSaved(seasonId: "s1")
        XCTAssertEqual(model.season?.id, "s1")
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"])
    }

    func testNothingSavedShowsNothing() async {
        // No saved copy at all (the Mac and the Apple TV).
        let none = SeriesModel(series: item("show", type: .series), service: service)
        await none.showSaved()
        XCTAssertTrue(none.seasons.isEmpty)

        // A series never opened on this phone: its seasons are not saved.
        let saved = savedCopy()
        saved.errors = ["seasons"]
        let unseen = SeriesModel(series: item("show", type: .series), service: service, saved: saved)
        await unseen.showSaved()
        XCTAssertTrue(unseen.seasons.isEmpty)
        XCTAssertNil(unseen.season)
        XCTAssertNil(unseen.error, "not an error: the server is asked next")

        // Seasons saved but not that season's episodes: nothing half shown.
        let half = savedCopy()
        half.errors = ["episodes"]
        let partly = SeriesModel(series: item("show", type: .series), service: service, saved: half)
        await partly.showSaved()
        XCTAssertTrue(partly.seasons.isEmpty)
        XCTAssertNil(partly.season)
    }

    func testTheSavedCopyDoesNotReplaceWhatTheServerSaid() async {
        let saved = savedCopy()
        saved.episodesBySeason["s1"] = [item("old", type: .episode)]
        let model = SeriesModel(series: item("show", type: .series), service: service, saved: saved)
        await model.load()
        await model.showSaved()
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"], "the server's, not the saved copy's")
    }

    func testASeasonPickedWhileTheServerIsAskedStaysPicked() async {
        var next = item("e3", type: .episode)
        next.seasonId = "s2"
        service.nextUpBySeries["show"] = [next]
        service.delay = { $0 == "seasons" ? .milliseconds(200) : .zero }
        let model = SeriesModel(series: item("show", type: .series), service: service, saved: savedCopy())
        await model.showSaved()
        XCTAssertEqual(model.season?.id, "s2")

        async let loading: Void = model.load()
        try? await Task.sleep(for: .milliseconds(50))
        await model.select(model.seasons[0])               // the user picks Season 1 from the saved list
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"])
        await loading
        XCTAssertEqual(model.season?.id, "s1", "the pick is not undone when the server's answer lands")
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"])
        XCTAssertEqual(model.nextUp?.id, "e3", "Resume is still the next episode")
    }

    func testThePageOpensWhereTheSavedCopySaysAndDoesNotMoveAgain() async {
        let episodes = (1...8).map { number in item("n\(number)", type: .episode) }
        func copy(next index: Int) -> FakeLibraryService {
            let copy = FakeLibraryService()
            copy.seasonList = [item("s1", type: .season)]
            copy.episodesBySeason["s1"] = episodes
            var next = episodes[index]
            next.seasonId = "s1"
            copy.nextUpBySeries["show"] = [next]
            return copy
        }
        // Saved: the fifth episode is next. The server: the seventh by now.
        var model = SeriesModel(series: item("show", type: .series), service: copy(next: 6), saved: copy(next: 4))
        await model.showSaved()
        XCTAssertEqual(model.opensAt, "n5", "the page opens at the saved next episode at once")
        await model.load()
        XCTAssertEqual(model.opensAt, "n5", "and does not scroll again under the user")
        XCTAssertEqual(model.nextUp?.id, "n7", "though Resume is the server's")

        // Saved: the second is next, so the page opens at its top; it stays there.
        model = SeriesModel(series: item("show", type: .series), service: copy(next: 6), saved: copy(next: 1))
        await model.showSaved()
        XCTAssertNil(model.opensAt)
        await model.load()
        XCTAssertNil(model.opensAt, "a page already on screen at its top is not scrolled")
    }
}
