import JellyfinKit
import XCTest
@testable import TinyJellyfin

@MainActor
final class BrowserPagesTests: XCTestCase {
    func testPagesSurviveBeingLinks() {
        let pages: [BrowserPage] = [.titles(.person(id: "p1", name: "Zoltan Korda & Co? #1")), .titles(.genre(id: "g", name: "Sci-Fi & Fantasy")),
                                    .titles(.similar(id: "m", name: "Amélie")),
                                    .series(BaseItem(id: "s", name: "Pioneer One", type: .series), seasonId: nil),
                                    .series(BaseItem(id: "s", name: "Pioneer One", type: .series), seasonId: "s1")]
        for page in pages { XCTAssertEqual(BrowserPage(url: page.url), page) }
        XCTAssertNil(BrowserPage(url: URL(string: "https://www.imdb.com/title/tt1")!), "a web page")
    }

    func testLinksOfAFilm() {
        var film = item("heat")
        film.genreItems = [NameGuidPair(id: "g1", name: "Crime"), NameGuidPair(id: "g2", name: "Drama"),
                           NameGuidPair(id: "g3", name: "Thriller"), NameGuidPair(id: "g4", name: "Action")]
        film.people = [PersonInfo(id: "a", name: "Al Pacino", type: "Actor"), PersonInfo(id: "a", name: "Al Pacino", type: "Actor"),
                       PersonInfo(id: "m", name: "Michael Mann", type: "Writer"), PersonInfo(id: "m", name: "Michael Mann", type: "Director")]
        film.externalUrls = [WebLink(name: "TMDB", url: "https://tmdb.org/1"), WebLink(name: "IMDb", url: "https://imdb.com/title/tt1")]
        film.remoteTrailers = [WebLink(name: nil, url: "file:///etc/passwd")]
        XCTAssertEqual(film.genreLinks.map(\.text), ["Crime", "Drama", "Thriller"])
        XCTAssertEqual(film.castLinks.map(\.text), ["Al Pacino"], "once, whatever the roles")
        XCTAssertEqual(film.directorLinks.map(\.text), ["Michael Mann"])
        XCTAssertEqual(film.seeAlsoLinks.map(\.text), ["More Like This", "IMDb\u{00A0}↗"], "only web addresses are opened")
        XCTAssertEqual(item("e", type: .episode).seeAlsoLinks, [])
    }

    func testAGuestStarsPageListsEpisodes() async throws {
        let service = FakeLibraryService()
        service.onItems = { $0.types == [.episode] ? [item("e4", type: .episode)] : [] }
        let guest = try await TitleList.person(id: "p", name: "Guest").fetch(ItemQuery(), from: service)
        XCTAssertEqual(guest.items.map(\.id), ["e4"])
        XCTAssertEqual(service.queries.last?.personIds, ["p"])
        service.onItems = { _ in [item("heat")] }
        let lead = try await TitleList.person(id: "p", name: "Lead").fetch(ItemQuery(), from: service)
        XCTAssertEqual(lead.items.map(\.id), ["heat"], "films and series only, when there are any")
        service.similarItems = [item("ronin")]
        let like = try await TitleList.similar(id: "heat", name: "Heat").fetch(ItemQuery(), from: service)
        XCTAssertEqual(like.totalRecordCount, 1)
    }

    func testYearsAndAirDate() {
        var show = item("pioneer", type: .series, year: 2010)
        XCTAssertEqual(ItemLabels.years(show), "2010")
        show.endDate = "2011-12-13T00:00:00.0000000Z"
        show.status = "Ended"
        XCTAssertEqual(ItemLabels.years(show), "2010–2011")
        show.status = "Continuing"
        XCTAssertEqual(ItemLabels.years(show), "2010–")
        var episode = item("e4", type: .episode)
        XCTAssertNil(ItemLabels.airDate(episode))
        episode.premiereDate = "2011-04-28T00:00:00.0000000Z"
        XCTAssertEqual(ItemLabels.airDate(episode, locale: Locale(identifier: "en_GB")), "28 Apr 2011")
    }

    func testRightClickMenu() {
        let phone = [SendToPhone.phoneKey: "2026-12-30T00:00:00Z"]
        XCTAssertEqual(TitleMenuEntry.entries(for: item("heat"), prefs: [:]), [[.play, .quickLook], [.markWatched]],
                       "no iPhone has synced")
        XCTAssertEqual(TitleMenuEntry.entries(for: item("heat", position: 60), prefs: phone),
                       [[.resume, .startOver, .quickLook], [.markWatched, .sendToPhone]])
        XCTAssertEqual(TitleMenuEntry.entries(for: item("heat"), prefs: SendToPhone.setting("heat", queued: true, in: phone)).last,
                       [.markWatched, .unqueue])
        XCTAssertEqual(TitleMenuEntry.entries(for: item("heat"), prefs: phone.merging(["have.heat": "1"]) { a, _ in a }).last,
                       [.markWatched, .onPhone])
        var watched = item("silo", type: .series)
        watched.userData = UserItemData(played: true)
        XCTAssertEqual(TitleMenuEntry.entries(for: watched, prefs: phone), [[.open], [.markUnwatched, .sendToPhone]])
        var episode = item("e4", type: .episode)
        episode.seriesId = "silo"
        XCTAssertEqual(TitleMenuEntry.entries(for: episode, prefs: [:]), [[.play, .quickLook], [.goToSeries], [.markWatched]])
    }
}

final class PhoneMenuEntryTests: XCTestCase {
    private func item(_ type: ItemKind, position: Double? = nil, played: Bool = false, seriesId: String? = nil) -> BaseItem {
        var item = BaseItem(id: "i", name: "Title", type: type)
        item.seriesId = seriesId
        item.userData = UserItemData(playbackPositionTicks: position.map { Int64($0 * 10_000_000) }, played: played)
        return item
    }

    private func record(_ item: BaseItem, _ status: DownloadRecord.Status) -> DownloadRecord {
        DownloadRecord(item: item, kind: .user, status: status, isCopy: false, mediaFile: "media", expectedBytes: 1)
    }

    func testAFilmOffersPlayingMarkingAndDownloading() {
        XCTAssertEqual(PhoneMenuEntry.entries(for: item(.movie), download: nil, offline: false), [[.play], [.markWatched, .download]])
        XCTAssertEqual(PhoneMenuEntry.entries(for: item(.movie, position: 600), download: nil, offline: false),
                       [[.resume, .startOver], [.markWatched, .download]])
        XCTAssertEqual(PhoneMenuEntry.entries(for: item(.movie, played: true), download: nil, offline: false),
                       [[.play], [.markUnwatched, .download]])
    }

    func testAnEpisodeLeadsToItsSeriesExceptOnItsPage() {
        let episode = item(.episode, seriesId: "s")
        XCTAssertEqual(PhoneMenuEntry.entries(for: episode, download: nil, offline: false), [[.play], [.goToSeries], [.markWatched, .download]])
        XCTAssertEqual(PhoneMenuEntry.entries(for: episode, download: nil, offline: false, inSeries: "s"), [[.play], [.markWatched, .download]])
    }

    func testASeriesOpensAndIsNotDownloaded() {
        XCTAssertEqual(PhoneMenuEntry.entries(for: item(.series), download: nil, offline: false), [[.open], [.markWatched]])
        XCTAssertEqual(PhoneMenuEntry.entries(for: item(.series), download: nil, offline: true), [[.open]])
    }

    func testADownloadIsCancelledTriedAgainOrDeleted() {
        let film = item(.movie)
        func state(_ status: DownloadRecord.Status) -> [PhoneMenuEntry]? {
            PhoneMenuEntry.entries(for: film, download: record(film, status), offline: false).last
        }
        XCTAssertEqual(state(.queued), [.markWatched, .cancelDownload])
        XCTAssertEqual(state(.downloading), [.markWatched, .cancelDownload])
        XCTAssertEqual(state(.failed("no")), [.markWatched, .tryAgain, .cancelDownload])
        XCTAssertEqual(state(.done), [.markWatched, .deleteDownload])
    }

    func testOfflineOnlyADownloadPlaysAndNothingIsMarked() {
        let film = item(.movie)
        XCTAssertEqual(PhoneMenuEntry.entries(for: film, download: record(film, .done), offline: true), [[.play], [.deleteDownload]])
        XCTAssertEqual(PhoneMenuEntry.entries(for: film, download: nil, offline: true), [])
        XCTAssertEqual(PhoneMenuEntry.entries(for: film, download: record(film, .downloading), offline: true), [[.cancelDownload]])
        let episode = item(.episode, seriesId: "s")
        XCTAssertEqual(PhoneMenuEntry.entries(for: episode, download: record(episode, .done), offline: true), [[.play], [.deleteDownload]], "no links offline")
    }
}

final class PageStackTests: XCTestCase {
    func testASeriesOnTopIsNotOpenedTwice() {
        let silo = BaseItem(id: "silo", name: "Silo", type: .series)
        let one: [BrowserPage] = [].opening(.series(silo, seasonId: nil))
        XCTAssertEqual(one.opening(.series(silo, seasonId: nil)), one)
        XCTAssertEqual(one.opening(.series(silo, seasonId: "s2")), [.series(silo, seasonId: "s2")], "another season asked for")
        let genre = BrowserPage.titles(.genre(id: "g", name: "Drama"))
        XCTAssertEqual(one.opening(genre).opening(genre), one + [genre])
        XCTAssertEqual(one.opening(genre).opening(.series(silo, seasonId: nil)).count, 3, "Back leads through the genre")
    }
}
