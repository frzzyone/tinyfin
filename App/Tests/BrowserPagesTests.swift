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
        XCTAssertEqual(film.seeAlsoLinks.map(\.text), ["More Like This", "IMDb ↗"], "only web addresses are opened")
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
