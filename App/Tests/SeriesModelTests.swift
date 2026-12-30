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
}
