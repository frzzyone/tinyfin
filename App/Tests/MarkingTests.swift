import JellyfinKit
import XCTest
@testable import TinyJellyfin

/// A server for marking: slow, answers in the order asked, and can refuse.
@MainActor
final class FakeMarkServer {
    var delay: Duration = .milliseconds(120)
    /// Marks to refuse, by their place in the order asked (0 is the first).
    var refuse: Set<Int> = []
    private(set) var asked: [(id: String, played: Bool)] = []
    /// The most marks that were out at the same moment.
    private(set) var peak = 0
    private var waiting = 0

    func mark(_ id: String, _ played: Bool) async throws -> UserItemData {
        let place = asked.count
        asked.append((id, played))
        waiting += 1
        peak = max(peak, waiting)
        try? await Task.sleep(for: delay)
        waiting -= 1
        if refuse.contains(place) { throw JellyfinError.network("refused") }
        // A position the server kept, to see it cleared for an unwatched title.
        return UserItemData(playbackPositionTicks: played ? 0 : 999, played: played, lastPlayedDate: "server")
    }
}

@MainActor
final class MarkingTests: XCTestCase {
    var server: FakeMarkServer!
    var marker: Marker!
    var shown: [BaseItem] = []

    override func setUp() async throws {
        server = FakeMarkServer()
        marker = Marker()
        shown = []
        marker.show = { [unowned self] item in self.shown.append(item) }
    }

    private func press(_ item: BaseItem, _ played: Bool) async throws -> BaseItem {
        let server = server!
        return try await marker.mark(item, played: played) { id, played in try await server.mark(id, played) }
    }

    func testMarkedIsWhatTheScreenShowsBeforeTheServerAnswers() {
        var half = item("film", minutes: 100, lastPlayed: "2026-12-01T00:00:00Z", position: 1800)
        half.userData?.playedPercentage = 30
        let watched = Marker.marked(half, played: true)
        XCTAssertEqual(watched.id, "film")
        XCTAssertEqual(watched.userData?.played, true)
        XCTAssertEqual(watched.userData?.playbackPositionTicks, 0)
        XCTAssertNil(watched.userData?.playedPercentage, "no progress line on a watched card")
        XCTAssertEqual(watched.userData?.lastPlayedDate, "2026-12-01T00:00:00Z", "kept: only the server knows the new time")

        XCTAssertEqual(Marker.marked(item("new"), played: true).userData?.played, true, "a title with no user data yet")

        let back = Marker.marked(watched, played: false)
        XCTAssertEqual(back.userData?.played, false)
        XCTAssertEqual(back.userData?.playbackPositionTicks, 0)
        XCTAssertNil(back.userData?.playedPercentage)

        let show = item("show", type: .series, unplayed: 5)
        XCTAssertEqual(Marker.marked(show, played: true).userData?.unplayedItemCount, 0)
        XCTAssertNil(Marker.marked(show, played: false).userData?.unplayedItemCount, "only the server knows how many")
    }

    func testShowsTheMarkAtOnceAndThenTheServersAnswer() async throws {
        let film = item("film")
        async let answer = press(film, true)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(shown.map { $0.userData?.played }, [true], "on screen before the server has answered")
        XCTAssertNil(shown.first?.userData?.lastPlayedDate, "and it is our own guess, not the server's answer")
        let marked = try await answer
        XCTAssertEqual(marked.id, "film")
        XCTAssertEqual(marked.userData?.lastPlayedDate, "server")
        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(shown.last, marked)
        XCTAssertEqual(server.asked.map(\.id), ["film"])
    }

    func testAnUnwatchedTitleStartsFromTheBeginning() async throws {
        let marked = try await press(item("film", position: 600), false)
        XCTAssertEqual(marked.userData?.played, false)
        XCTAssertEqual(marked.userData?.playbackPositionTicks, 0, "whatever position the server kept")
    }

    func testARefusedMarkShowsTheTitleAsItWas() async {
        server.refuse = [0]
        let film = item("film", position: 600)
        do {
            _ = try await press(film, true)
            XCTFail("a refused mark throws")
        } catch {
            XCTAssertEqual(describe(error), "The server could not be reached. refused")
        }
        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(shown.first?.userData?.played, true)
        XCTAssertEqual(shown.last, film)
    }

    func testTwoPressesReachTheServerInOrderOneAtATime() async throws {
        let film = item("film")
        async let first = press(film, true)
        try await Task.sleep(for: .milliseconds(30))
        // What the screen shows now is what the second press marks.
        let second = try await press(shown[0], false)
        _ = try await first
        XCTAssertEqual(server.asked.map(\.played), [true, false])
        XCTAssertEqual(server.peak, 1, "never two marks out at once: the server would decide their order")
        XCTAssertEqual(shown.map { $0.userData?.played }, [true, false, false], "the first answer isn't shown over the second press")
        XCTAssertEqual(second.userData?.lastPlayedDate, "server")
        XCTAssertEqual(shown.last, second)
    }

    func testAnEarlierRefusalDoesNotUndoALaterPress() async throws {
        server.refuse = [0]
        async let first = press(item("film"), true)
        try await Task.sleep(for: .milliseconds(30))
        _ = try await press(shown[0], false)
        do {
            _ = try await first
            XCTFail("the first press was refused")
        } catch {}
        XCTAssertEqual(shown.map { $0.userData?.played }, [true, false, false])
    }

    func testALaterRefusalGoesBackToWhatItWasPressedOn() async throws {
        server.refuse = [1]
        async let first = press(item("film"), true)
        try await Task.sleep(for: .milliseconds(30))
        let pressedOn = shown[0]
        do {
            _ = try await press(pressedOn, false)
            XCTFail("the second press was refused")
        } catch {}
        _ = try await first
        XCTAssertEqual(shown.map { $0.userData?.played }, [true, false, true])
        XCTAssertEqual(shown.last, pressedOn)
    }

    func testMarksOfDifferentTitlesBothShowTheirAnswers() async throws {
        async let a = press(item("a"), true)
        async let b = press(item("b"), true)
        _ = try await (a, b)
        XCTAssertEqual(Set(server.asked.map(\.id)), ["a", "b"])
        XCTAssertEqual(server.peak, 1)
        XCTAssertEqual(shown.filter { $0.userData?.lastPlayedDate == "server" }.map(\.id).sorted(), ["a", "b"])
        XCTAssertEqual(shown.count, 4)
    }
}
