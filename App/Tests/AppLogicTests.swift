import JellyfinKit
import PlayerCore
import SwiftUI
import XCTest
@testable import TinyJellyfin

@MainActor
final class AppLogicTests: XCTestCase {
    /// FFmpeg's LGPL needs its notice and licence text inside the app (shown under Acknowledgements).
    func testLicencesShipInTheApp() throws {
        for name in ["THIRD_PARTY_NOTICES.md", "BUILD-INFO", "COPYING.LGPLv2.1"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: nil), name)
            XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).isEmpty, name)
        }
    }

    /// The browser's fixed sizes scale with Dynamic Type on the curve of the nearest text style.
    func testScaledFontsFollowTheNearestTextStyle() {
        let cases: [(CGFloat, Font.TextStyle)] = [(11, .caption2), (12, .caption), (12.5, .footnote), (13, .footnote),
                                                  (15, .subheadline), (16, .callout), (17, .body), (19, .title3),
                                                  (24, .title2), (26, .title), (30, .title), (34, .largeTitle)]
        for (size, style) in cases { XCTAssertEqual(ScaledFont.style(for: size), style, "\(size) pt") }
    }

    func testSubtitlePictureRectLetterboxAndPillarbox() {
        let screen = CGSize(width: 1920, height: 1080)
        let scope = SubtitleLayout.pictureRect(video: CGSize(width: 2390, height: 1000), in: screen)
        XCTAssertEqual(scope.width, 1920, accuracy: 0.01)
        XCTAssertEqual(scope.height, 803.35, accuracy: 0.01, "2.39:1 film fills the width")
        XCTAssertEqual(scope.minY, 138.33, accuracy: 0.01, "centred between the bars")
        XCTAssertEqual(scope.minX, 0, accuracy: 0.01)
        let tv = SubtitleLayout.pictureRect(video: CGSize(width: 640, height: 480), in: screen)
        XCTAssertEqual(tv.height, 1080, accuracy: 0.01, "4:3 fills the height")
        XCTAssertEqual(tv.width, 1440, accuracy: 0.01)
        XCTAssertEqual(tv.minX, 240, accuracy: 0.01)
        XCTAssertEqual(SubtitleLayout.pictureRect(video: CGSize(width: 1920, height: 1080), in: screen),
                       CGRect(origin: .zero, size: screen), "exact fit")
        XCTAssertEqual(SubtitleLayout.pictureRect(video: nil, in: screen), CGRect(origin: .zero, size: screen),
                       "unknown video size uses the whole view")
        XCTAssertEqual(SubtitleLayout.pictureRect(video: .zero, in: screen), CGRect(origin: .zero, size: screen))
    }

    func testSubtitlePictureRectExcludesBarsInTheFrame() {
        let screen = CGSize(width: 1920, height: 1080)
        let bars = PictureBars(top: 0.128, bottom: 0.128)
        let rect = SubtitleLayout.pictureRect(video: CGSize(width: 1920, height: 1080), in: screen, bars: bars)
        XCTAssertEqual(rect.minY, 138.24, accuracy: 0.01)
        XCTAssertEqual(rect.height, 803.52, accuracy: 0.01)
        XCTAssertEqual(rect.width, 1920)
        let windowed = SubtitleLayout.pictureRect(video: CGSize(width: 1920, height: 1080), in: CGSize(width: 1280, height: 720), bars: bars)
        XCTAssertEqual(windowed.minY, 92.16, accuracy: 0.01, "bars scale with the picture")
        XCTAssertEqual(windowed.maxY, 720 - 92.16, accuracy: 0.01)
    }

    func testStreamLogHidesTheToken() {
        let url = URL(string: "https://j.test/videos/x/master.m3u8?DeviceId=d&ApiKey=secret&MediaSourceId=m&api_key=also")!
        XCTAssertEqual(PlaybackController.redactedQuery(url), "DeviceId=d&ApiKey=…&MediaSourceId=m&api_key=…")
    }

    func testTopShelfLinks() {
        let play = TopShelfLink(itemId: "abc123", play: true)
        XCTAssertEqual(play.url.absoluteString, "tinyjellyfin://play/abc123")
        XCTAssertEqual(TopShelfLink(url: play.url), play)
        XCTAssertEqual(TopShelfLink(url: URL(string: "tinyjellyfin://item/abc123")!), TopShelfLink(itemId: "abc123", play: false))
        XCTAssertNil(TopShelfLink(url: URL(string: "tinyjellyfin://item/")!))
        XCTAssertNil(TopShelfLink(url: URL(string: "tinyjellyfin://delete/abc")!))
        XCTAssertNil(TopShelfLink(url: URL(string: "https://item/abc")!))
    }

    func testSwipeScrub() {
        XCTAssertEqual(SwipeScrub.target(start: 3000, fraction: 1, duration: 7200), 3600, "two hours: a full swipe is 10 min")
        XCTAssertEqual(SwipeScrub.target(start: 1000, fraction: 0.5, duration: 3000), 1150, "50 min: a tenth")
        XCTAssertEqual(SwipeScrub.target(start: 100, fraction: -1, duration: 300), 40, "short: at least a minute")
        XCTAssertEqual(SwipeScrub.target(start: 10, fraction: -1, duration: 3000), 0, "not before the start")
        XCTAssertEqual(SwipeScrub.target(start: 2990, fraction: 1, duration: 3000), 3000, "not past the end")
    }

    func testHoldScrub() {
        XCTAssertEqual(HoldScrub.rate(held: 0), 30)
        XCTAssertEqual(HoldScrub.rate(held: 1.4), 30)
        XCTAssertEqual(HoldScrub.rate(held: 1.5), 90, "faster the longer it is held")
        XCTAssertEqual(HoldScrub.rate(held: 3), 240)
        XCTAssertEqual(HoldScrub.rate(held: 5), 600)
        XCTAssertEqual(HoldScrub.rate(held: 60), 600, "and no faster than ten minutes a second")
        XCTAssertEqual(HoldScrub.step(held: 0, forward: true), 3, accuracy: 0.001, "one tick at the first speed")
        XCTAssertEqual(HoldScrub.step(held: 2, forward: false), -9, accuracy: 0.001, "back is the same speed")
        var moved = 0.0, held = 0.0
        while held < 10 {
            moved += HoldScrub.step(held: held, forward: true)
            held += HoldScrub.tick
        }
        XCTAssertEqual(moved, 45 + 135 + 480 + 3000, accuracy: 70, "ten seconds held crosses about an hour")
        XCTAssertGreaterThanOrEqual(HoldScrub.delay, 0.4, "a click, even a slow one, is not a hold")
    }

    func testControlsWaitForAnOpenMenu() {
        XCTAssertTrue(ControlsAutoHide.due(playing: true, scrubbing: false, menuOpen: false, idle: 3))
        XCTAssertFalse(ControlsAutoHide.due(playing: true, scrubbing: false, menuOpen: true, idle: 600), "a menu stays until closed")
        XCTAssertFalse(ControlsAutoHide.due(playing: true, scrubbing: true, menuOpen: false, idle: 10))
        XCTAssertFalse(ControlsAutoHide.due(playing: false, scrubbing: false, menuOpen: false, idle: 10), "paused or loading")
        XCTAssertFalse(ControlsAutoHide.due(playing: true, scrubbing: false, menuOpen: false, idle: 2.9))
    }

    func testTrackpadStrokesChain() {
        var first = TrackpadScrub(start: 3000)
        first.travel = 1600
        let aimed = first.target(duration: 7200)
        XCTAssertEqual(aimed, 4200, "a long stroke on a two-hour film: 20 min")
        var second = TrackpadScrub(start: aimed) // the next stroke starts where the last one aimed
        second.travel = 1600
        XCTAssertEqual(second.target(duration: 7200), 5400)
        var back = TrackpadScrub(start: 5400)
        back.travel = -400
        XCTAssertEqual(back.target(duration: 7200), 5100)
    }

    func testHoldPlaysAt2xAndGoesBack() {
        var hold = SpeedHold()
        XCTAssertEqual(hold.begin(from: 1.25), 2)
        XCTAssertEqual(hold.begin(from: 2), 2, "a second begin while held keeps the first speed to go back to")
        XCTAssertTrue(hold.isHolding)
        XCTAssertEqual(hold.end(), 1.25)
        XCTAssertNil(hold.end(), "only once")
        XCTAssertFalse(hold.isHolding)
    }

    func testSwipeLevel() {
        XCTAssertEqual(SwipeLevel.adjusted(start: 0.5, translation: -100, height: 400), 0.8125, accuracy: 0.0001, "up raises")
        XCTAssertEqual(SwipeLevel.adjusted(start: 0.5, translation: 100, height: 400), 0.1875, accuracy: 0.0001, "down lowers")
        XCTAssertEqual(SwipeLevel.adjusted(start: 0.9, translation: -400, height: 400), 1, "clamped at the top")
        XCTAssertEqual(SwipeLevel.adjusted(start: 0.1, translation: 400, height: 400), 0, "clamped at the bottom")
        XCTAssertEqual(SwipeLevel.adjusted(start: 0.4, translation: 50, height: 0), 0.4)
    }

    func testSubtitleFontScalesWithThePicture() {
        XCTAssertEqual(CTFontGetSize(SubtitleFont.font(forPictureHeight: 1080)), 48)
        XCTAssertEqual(CTFontCopyPostScriptName(SubtitleFont.font(forPictureHeight: 1080)) as String, "HelveticaNeue")
        XCTAssertEqual(CTFontGetSize(SubtitleFont.font(forPictureHeight: 540)), 24)
        XCTAssertEqual(CTFontGetSize(SubtitleFont.font(forPictureHeight: 100)), 12, "never smaller than 12 pt")
    }

    func testLoaderErrorStateAndRetry() async {
        var attempts = 0
        let loader = Loader<Int> {
            attempts += 1
            if attempts == 1 { throw JellyfinError.network("offline") }
            return 42
        }
        await loader.load()
        guard case .failed(let message) = loader.state else { return XCTFail("\(loader.state)") }
        XCTAssertTrue(message.contains("could not be reached"))
        await loader.load()
        XCTAssertEqual(loader.state.value, 42)
    }

    func testALoaderShowsWhatIsKnownAlreadyUntilTheAnswerArrives() async {
        let loader = Loader<Int> {
            try await Task.sleep(for: .milliseconds(100))
            return 42
        }
        loader.show(7)
        XCTAssertEqual(loader.state.value, 7)
        let loading = Task { await loader.load() }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(loader.state.value, 7, "still shown while the server is asked")
        await loading.value
        XCTAssertEqual(loader.state.value, 42)

        // A reload after that goes through loading as usual (Retry shows it is trying).
        let again = Task { await loader.load() }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(loader.state.value)
        await again.value
        XCTAssertEqual(loader.state.value, 42)

        // Only before anything was loaded.
        loader.show(9)
        XCTAssertEqual(loader.state.value, 42)
    }

    func testALoaderThatFailsAfterShowingSaysSo() async {
        let loader = Loader<Int> { throw JellyfinError.network("offline") }
        loader.show(7)
        await loader.load()
        guard case .failed = loader.state else { return XCTFail("\(loader.state)") }
    }

    func testGridPaging() async {
        let all = (0..<130).map { BaseItem(id: "i\($0)", name: "Item \($0)", type: .movie) }
        let grid = LibraryGridModel(parentId: "lib") { query in
            let start = query.startIndex, limit = query.limit
            return ItemsResult(items: Array(all[start..<min(all.count, start + limit)]), totalRecordCount: all.count, startIndex: start)
        }
        await grid.loadMore()
        XCTAssertEqual(grid.items.count, 60)
        await grid.itemAppeared(grid.items[10])
        XCTAssertEqual(grid.items.count, 60, "early items don't trigger paging")
        await grid.itemAppeared(grid.items[55])
        XCTAssertEqual(grid.items.count, 120)
        await grid.loadMore()
        XCTAssertEqual(grid.items.count, 130)
        XCTAssertFalse(grid.hasMore)
    }

    // MARK: A list that changes on the server between two pages

    /// A server holding `titles`, answering a page of them and counting the requests.
    private func pagedGrid(_ titles: @escaping @MainActor () -> [BaseItem], filter: LibraryFilter = .unwatched,
                           asked: @escaping @MainActor (Int) -> Void = { _ in }) -> LibraryGridModel {
        LibraryGridModel(parentId: "lib", filter: filter) { query in
            await MainActor.run {
                asked(query.startIndex)
                let all = titles(), start = min(query.startIndex, all.count)
                return ItemsResult(items: Array(all[start..<min(all.count, start + query.limit)]), totalRecordCount: all.count,
                                   startIndex: start)
            }
        }
    }

    /// Unwatched is the list a library opens with. A film watched (or marked) from it leaves the server's
    /// list, so everything behind it moves up one: the next page used to start one title too far, and that
    /// title was never shown however far the list was scrolled.
    func testATitleWatchedFromTheUnwatchedListHidesNoneOfTheRest() async {
        var onServer = (0..<130).map { BaseItem(id: "i\($0)", name: "Item \($0)", type: .movie) }
        let grid = pagedGrid({ onServer })
        await grid.loadMore()
        XCTAssertEqual(grid.items.count, 60)
        var watched = grid.items[5]
        watched.userData = UserItemData(playbackPositionTicks: nil, played: true)
        onServer.remove(at: 5)
        grid.update(watched)
        XCTAssertEqual(grid.items.count, 60, "the watched title stays where it is until the list is loaded again")
        await grid.loadMore()
        await grid.loadMore()
        XCTAssertEqual(grid.items.map(\.id), (0..<130).map { "i\($0)" }, "none missed at the page boundary, none twice")
        XCTAssertFalse(grid.hasMore)
    }

    func testATitleMarkedWatchedAndBackIsNotShownTwice() async {
        let onServer = (0..<100).map { BaseItem(id: "i\($0)", name: "Item \($0)", type: .movie) }
        let grid = pagedGrid({ onServer })
        await grid.loadMore()
        var title = grid.items[5]
        title.userData = UserItemData(playbackPositionTicks: nil, played: true)
        grid.update(title)
        title.userData = UserItemData(playbackPositionTicks: nil, played: false)
        grid.update(title)
        await grid.loadMore()
        await grid.loadMore()
        XCTAssertEqual(grid.items.map(\.id), (0..<100).map { "i\($0)" })
        XCTAssertFalse(grid.hasMore)
    }

    /// Recently added, and a film arrives on the server while the list is being scrolled: everything moves
    /// down one, so the next page starts with the last title already shown.
    func testATitleAddedWhileScrollingIsNotShownTwice() async {
        var onServer = (0..<100).map { BaseItem(id: "i\($0)", name: "Item \($0)", type: .movie) }
        var asked: [Int] = []
        let grid = pagedGrid({ onServer }, filter: .recent) { asked.append($0) }
        await grid.loadMore()
        onServer.insert(BaseItem(id: "new", name: "New", type: .movie), at: 0)
        await grid.loadMore()
        XCTAssertEqual(grid.items.map(\.id), (0..<100).map { "i\($0)" }, "i59 came again at the top of the second page")
        XCTAssertFalse(grid.hasMore, "the server's rows are all read")
        await grid.loadMore()
        XCTAssertEqual(asked, [0, 60])
    }

    /// A watched title in a list that is not about watching changes nothing on the server's side.
    func testATitleWatchedFromAnotherListMovesNothing() async {
        let onServer = (0..<100).map { BaseItem(id: "i\($0)", name: "Item \($0)", type: .movie) }
        var asked: [Int] = []
        let grid = pagedGrid({ onServer }, filter: .az) { asked.append($0) }
        await grid.loadMore()
        var watched = grid.items[5]
        watched.userData = UserItemData(playbackPositionTicks: nil, played: true)
        grid.update(watched)
        await grid.loadMore()
        XCTAssertEqual(asked, [0, 60])
        XCTAssertEqual(grid.items.count, 100)
    }

    /// A server that counts more titles than it hands out (a title the user may not see) must not be asked
    /// for the same empty page at every scroll.
    func testAnEmptyPageEndsTheList() async {
        var asked: [Int] = []
        let few = (0..<60).map { BaseItem(id: "i\($0)", name: "Item \($0)", type: .movie) }
        let grid = LibraryGridModel(parentId: "lib") { query in
            await MainActor.run { asked.append(query.startIndex) }
            return ItemsResult(items: query.startIndex == 0 ? few : [], totalRecordCount: 200, startIndex: query.startIndex)
        }
        await grid.loadMore()
        XCTAssertTrue(grid.hasMore)
        await grid.loadMore()
        XCTAssertFalse(grid.hasMore, "nothing came: that was the end")
        await grid.itemAppeared(grid.items[59])
        XCTAssertEqual(asked, [0, 60])
        XCTAssertEqual(grid.items.count, 60)
    }

    /// Typing used to empty the page at every pause, which blinked and dropped the outline.
    func testAnotherSearchKeepsTheTitlesUntilTheNewOnesArrive() async {
        var shownDuringFetch: [[String]] = []
        var starts: [Int] = []
        var grid: LibraryGridModel!
        grid = LibraryGridModel(parentId: nil) { query in
            await MainActor.run {
                shownDuringFetch.append(grid.items.map(\.id))
                starts.append(query.startIndex)
            }
            if query.searchTerm == "bad" { throw URLError(.cannotConnectToHost) }
            return ItemsResult(items: [BaseItem(id: query.searchTerm ?? "", name: "x", type: .movie)], totalRecordCount: 1, startIndex: 0)
        }
        await grid.apply(searchTerm: "a")
        await grid.apply(searchTerm: "ab")
        XCTAssertEqual(shownDuringFetch, [[], ["a"]])
        XCTAssertEqual(starts, [0, 0], "a new list starts at its first page")
        XCTAssertEqual(grid.items.map(\.id), ["ab"])
        XCTAssertEqual(grid.lists, 2)
        await grid.apply(searchTerm: "bad")
        XCTAssertEqual(grid.items, [], "not the last search's titles under this one's error")
        XCTAssertNotNil(grid.error)
    }

    /// "the" → "then" → "the" within the typing pause: the first request was cancelled, so the
    /// same words have to be asked for again.
    func testTheSameSearchAfterACancelledRequestLoads() async {
        var calls = 0
        let grid = LibraryGridModel(parentId: nil) { _ in
            let call = await MainActor.run { calls += 1; return calls }
            if call == 1 { try await Task.sleep(for: .seconds(30)) }
            return ItemsResult(items: [BaseItem(id: "the", name: "x", type: .movie)], totalRecordCount: 1, startIndex: 0)
        }
        let first = Task { await grid.apply(searchTerm: "the") }
        while calls == 0 { await Task.yield() }
        first.cancel()
        await first.value
        XCTAssertNil(grid.error)
        await grid.apply(searchTerm: "the")
        XCTAssertEqual(grid.items.map(\.id), ["the"])
    }

    /// A search page opens with its words and asks at once; the typing pause then hands it the same words
    /// again. Asking again threw the first answer away, so every first search came a pause later than the
    /// server's answer, and the server searched twice.
    func testTheSameSearchWhileItIsBeingAskedIsNotAskedAgain() async {
        var calls = 0
        let grid = LibraryGridModel(parentId: nil) { _ in
            await MainActor.run { calls += 1 }
            try await Task.sleep(for: .milliseconds(300))
            return ItemsResult(items: [BaseItem(id: "the", name: "x", type: .movie)], totalRecordCount: 1, startIndex: 0)
        }
        let first = Task { await grid.apply(searchTerm: "the") }
        while calls == 0 { await Task.yield() }
        await grid.apply(searchTerm: "the")
        XCTAssertEqual(calls, 1, "the words are already on their way")
        await first.value
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(grid.items.map(\.id), ["the"])
        XCTAssertFalse(grid.isLoading)
        // Other words while it is being asked still replace it.
        let second = Task { await grid.apply(searchTerm: "then") }
        while calls == 1 { await Task.yield() }
        await grid.apply(searchTerm: "the")
        await second.value
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(grid.searchTerm, "the")
    }

    func testCapabilitiesMapping() {
        let caps = PlaybackCapabilities(EngineCapabilities(av1: true, hevc: true, hdr: true, dolbyVision: false))
        XCTAssertTrue(caps.av1)
        XCTAssertTrue(caps.hevc10Bit)
        XCTAssertFalse(caps.dolbyVision)
        let profile = DeviceProfileBuilder.build(capabilities: caps, quality: .original)
        XCTAssertEqual(profile.directPlayProfiles[0].videoCodec, "h264,hevc,av1")
    }

    func testTheScreenStaysOnUntilThePictureComes() {
        let on: [PlayerStatus] = [.loading, .buffering, .playing]
        let off: [PlayerStatus] = [.idle, .paused, .ended, .failed("x")]
        XCTAssertTrue(on.allSatisfy(\.keepsScreenOn))
        XCTAssertFalse(off.contains(where: \.keepsScreenOn), "paused or done, the device may sleep")
    }

    func testArtworkCacheHoldsMoreThanARow() {
        // The test host is the app, whose model sizes the shared cache at launch.
        XCTAssertGreaterThanOrEqual(URLCache.shared.diskCapacity, 256 << 20)
        XCTAssertGreaterThanOrEqual(URLCache.shared.memoryCapacity, 32 << 20)
    }

    func testSubtitleOptionsLabels() {
        let options = PlaybackController.subtitleOptions(movie().mediaSources![0])
        XCTAssertEqual(options.map(\.label), ["English", "Spanish", "French · External"])
        XCTAssertEqual(options.map(\.isImage), [false, true, false])
    }

    func testKeychainStoresOnlyTokens() throws {
        let store = KeychainTokenStore()
        let account = "test-\(UUID().uuidString)"
        do {
            try store.setToken("abc", account: account)
        } catch {
            throw XCTSkip("Keychain unavailable on this runner: \(error)")
        }
        XCTAssertEqual(try store.token(account: account), "abc")
        try store.setToken("def", account: account)
        XCTAssertEqual(try store.token(account: account), "def")
        try store.deleteToken(account: account)
        XCTAssertNil(try store.token(account: account))
    }

    /// A controller's sticks point past halfway along their main axis, and its presses read as the
    /// keys the browser (KeyMonitor) and the player (onKeyPress) check.
    func testGamepadPressesAreTheAppsKeys() throws {
        XCTAssertNil(Gamepad.direction(x: 0.3, y: -0.4))
        XCTAssertEqual(Gamepad.direction(x: 0.9, y: 0.6), .right)
        XCTAssertEqual(Gamepad.direction(x: -0.7, y: 0), .left)
        XCTAssertEqual(Gamepad.direction(x: 0.2, y: 0.8), .up)
        XCTAssertEqual(Gamepad.direction(x: -0.6, y: -0.9), .down)

        func event(_ key: Gamepad.Key) throws -> NSEvent { try XCTUnwrap(Gamepad.event(key, .keyDown, window: 0)) }
        XCTAssertTrue(try event(.returnKey).isReturn)
        XCTAssertTrue(try event(.escape).isEscape)
        XCTAssertTrue(try event(.space).isSpace)
        XCTAssertTrue(try event(.left).isLeftArrow)
        XCTAssertTrue(try event(.up).isUpArrow)
        XCTAssertTrue(try event(.pageUp).isPageUp)
        XCTAssertTrue(try event(.pageDown).isPageDown)
        for key in [Gamepad.Key.returnKey, .tab, .escape, .pageUp, .pageDown, .left, .right, .up, .down] {
            XCTAssertNil(try event(key).typedText, "\(key) must not start a search")
        }
        XCTAssertEqual(try event(.left).characters, String(KeyEquivalent.leftArrow.character))
        XCTAssertEqual(try event(.returnKey).characters, String(KeyEquivalent.return.character))
        XCTAssertEqual(try event(.tab).characters, String(KeyEquivalent.tab.character))
        XCTAssertEqual(try event(.f).characters, "f")

        // X is quick look (Space) in the browser, full screen (F) in the player.
        let player = NSWindow(), browser = NSWindow()
        Gamepad.playerWindow = player
        defer { Gamepad.playerWindow = nil }
        XCTAssertEqual(Gamepad.xKey(in: player), .f)
        XCTAssertEqual(Gamepad.xKey(in: browser), .space)
        XCTAssertEqual(Gamepad.xKey(in: nil), .space)
        XCTAssertEqual(try event(.pageDown).characters, String(KeyEquivalent.pageDown.character))
    }
}
