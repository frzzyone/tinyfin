import JellyfinKit
import XCTest
@testable import TinyJellyfin

@MainActor
final class BrowserModelTests: XCTestCase {
    let rows = [RowLayout(id: "hero", count: 1), RowLayout(id: "continue", count: 4), RowLayout(id: "nextUp", count: 2),
                RowLayout(id: "empty", count: 0), RowLayout(id: "latest", count: 7)]

    func testArrowsMoveBetweenRowsAndTitles() {
        var s = SelectionMath.move(nil, .down, rows: rows)
        XCTAssertEqual(s, BrowserSelection(row: "hero", index: 0))
        s = SelectionMath.move(s, .down, rows: rows)
        s = SelectionMath.move(s, .right, rows: rows)
        s = SelectionMath.move(s, .right, rows: rows)
        XCTAssertEqual(s, BrowserSelection(row: "continue", index: 2), "↓ ↓ → →")
        s = SelectionMath.move(s, .down, rows: rows)
        XCTAssertEqual(s, BrowserSelection(row: "nextUp", index: 1), "clamped to a shorter row")
        s = SelectionMath.move(s, .down, rows: rows)
        XCTAssertEqual(s?.row, "latest", "empty rows are skipped")
        s = SelectionMath.move(s, .left, rows: rows)
        XCTAssertEqual(s, BrowserSelection(row: "latest", index: 0))
        s = SelectionMath.move(s, .left, rows: rows)
        XCTAssertEqual(s?.index, 0, "stays at the start")
        XCTAssertNil(SelectionMath.move(BrowserSelection(row: "hero", index: 0), .up, rows: rows), "↑ from the top clears")
        XCTAssertNil(SelectionMath.move(nil, .up, rows: rows))
        XCTAssertNil(SelectionMath.move(nil, .down, rows: []))
        XCTAssertEqual(SelectionMath.move(BrowserSelection(row: "gone", index: 3), .down, rows: rows)?.row, "hero",
                       "a vanished row restarts at the top")
    }

    func testGridMovesByColumn() {
        let grid = [RowLayout(id: "filters", count: 4), RowLayout(id: "grid", count: 10, columns: 4)]
        var s = BrowserSelection(row: "grid", index: 1)
        s = SelectionMath.move(s, .down, rows: grid)!
        XCTAssertEqual(s.index, 5)
        s = SelectionMath.move(s, .down, rows: grid)!
        XCTAssertEqual(s.index, 9)
        XCTAssertEqual(SelectionMath.move(s, .down, rows: grid), s, "last row of the last grid stays")
        s = SelectionMath.move(s, .up, rows: grid)!
        XCTAssertEqual(s.index, 5)
        s = SelectionMath.move(BrowserSelection(row: "grid", index: 2), .up, rows: grid)!
        XCTAssertEqual(s, BrowserSelection(row: "filters", index: 2), "top row of the grid goes to the strip above")
        s = SelectionMath.move(BrowserSelection(row: "filters", index: 3), .down, rows: grid)!
        XCTAssertEqual(s, BrowserSelection(row: "grid", index: 3))
        s = SelectionMath.move(BrowserSelection(row: "grid", index: 9), .right, rows: grid)!
        XCTAssertEqual(s.index, 9)
        let below = grid + [RowLayout(id: "more", count: 3)]
        s = SelectionMath.move(BrowserSelection(row: "more", index: 2), .up, rows: below)!
        XCTAssertEqual(s, BrowserSelection(row: "grid", index: 9), "lands on the grid's last row, clamped")
    }

    func testTabsAreTheFirstKeyboardRowAndSwitchAtOnce() {
        let model = BrowserModel()
        model.tabs = [.home, .library("movies"), .library("shows")]
        model.setRows([(RowLayout(id: "hero", count: 1), [item("troy")]), (RowLayout(id: "nextUp", count: 3), [item("a"), item("b"), item("c")])], owner: "home")
        model.move(.down)
        XCTAssertEqual(model.selection, BrowserSelection(row: "hero", index: 0))
        model.move(.up)
        XCTAssertEqual(model.selection, BrowserSelection(row: "tabs", index: 0))
        XCTAssertEqual(model.tab, .home)
        model.move(.right)
        XCTAssertEqual(model.tab, .library("movies"), "moving along the tabs switches the tab")
        model.move(.right)
        model.move(.right)
        XCTAssertEqual(model.tab, .library("shows"), "stays at the last tab")
        model.setRows([(RowLayout(id: "grid", count: 10, columns: 5), (0..<10).map { item("g\($0)") })], owner: "movies")
        XCTAssertEqual(model.selection, BrowserSelection(row: "tabs", index: 2), "a new page keeps the tab selection")
        model.move(.down)
        XCTAssertEqual(model.selection, BrowserSelection(row: "grid", index: 2))
        XCTAssertEqual(model.selectedItem?.item.id, "g2")
        model.selectTab(number: 1)
        XCTAssertEqual(model.tab, .home)
        XCTAssertEqual(model.selection, BrowserSelection(row: "tabs", index: 0))
        model.selectTab(number: 7)
        XCTAssertEqual(model.tab, .home, "no such tab")
        model.selectTab(offset: 1)
        XCTAssertEqual(model.tab, .library("movies"), "Page Down, R1: the next tab")
        model.selectTab(offset: -1)
        model.selectTab(offset: -1)
        XCTAssertEqual(model.tab, .home, "Page Up, L1: stops at the first tab")
        XCTAssertNil(BrowserModel().selectedItem)
    }

    /// Movies → Home: SwiftUI shows Home (which publishes its rows) before Movies' onDisappear.
    /// Clearing then left Home without rows: ↓ stayed on the tabs, and an outlined title vanished.
    func testLeavingPageDoesNotClearTheNextPagesRows() {
        let model = BrowserModel()
        model.tabs = [.home, .library("movies")]
        model.setRows([(RowLayout(id: "grid", count: 4, columns: 4), (0..<4).map { item("g\($0)") })], owner: "movies")
        model.selection = BrowserSelection(row: "tabs", index: 1)
        model.move(.left)
        model.setRows([(RowLayout(id: "hero", count: 1), [item("troy")])], owner: "home")
        model.clearRows(owner: "movies")
        model.move(.down)
        XCTAssertEqual(model.selection, .hero, "↓ from the tabs reaches Home")
        model.clearRows(owner: "movies")
        XCTAssertEqual(model.selection, .hero, "a late clear keeps the outline")
        model.clearRows(owner: "home")
        XCTAssertNil(model.selection, "the page's own clear still works")
    }

    /// The library's filter pills are the row under the tabs; Return runs the outlined one.
    func testFilterPillsAreAKeyboardRow() {
        let model = BrowserModel()
        model.tabs = [.home, .library("movies")]
        var applied: [Int] = []
        model.setRows([(RowLayout(id: "filters", count: 6), []),
                       (RowLayout(id: "grid", count: 8, columns: 4), (0..<8).map { item("g\($0)") })],
                      owner: "movies", actions: ["filters": { applied.append($0) }])
        model.selection = BrowserSelection(row: "tabs", index: 1)
        model.move(.down)
        XCTAssertEqual(model.selection, BrowserSelection(row: "filters", index: 1), "↓ from the tabs reaches the pills")
        model.move(.right)
        XCTAssertTrue(model.activateSelection())
        XCTAssertEqual(applied, [2])
        XCTAssertNil(model.selectedItem, "a pill is not a title")
        model.move(.down)
        XCTAssertEqual(model.selection?.row, "grid")
        XCTAssertFalse(model.activateSelection(), "Return on a title opens it instead")
        XCTAssertEqual(applied, [2])
    }

    func testGoingBackOutlinesTheTitleThePageWasOpenedFrom() {
        let model = BrowserModel()
        let films = (0..<6).map { item("g\($0)") }
        let grid: [(layout: RowLayout, items: [BaseItem])] = [(RowLayout(id: "grid", count: 6, columns: 3), films)]
        model.setRows(grid, owner: "movies")
        model.selection = BrowserSelection(row: "grid", index: 4)
        model.openQuickLook(films[4], in: films)
        model.open(.titles(.person(id: "p", name: "Zoltan Korda")))
        XCTAssertNil(model.quickLook, "following a link closes the quick look")
        XCTAssertNil(model.selection)
        model.setRows([(RowLayout(id: "grid", count: 2, columns: 3), Array(films.prefix(2)))], owner: "person")
        XCTAssertNil(model.selection, "the new page has its own outline")
        model.selection = BrowserSelection(row: "grid", index: 1)
        XCTAssertTrue(model.goBack())
        model.setRows(grid, owner: "movies")
        XCTAssertEqual(model.selection, BrowserSelection(row: "grid", index: 4))
        XCTAssertFalse(model.goBack(), "nothing above the tab")
    }

    func testATabOrASearchLeavesThePagesAboveIt() {
        let model = BrowserModel()
        model.tabs = [.home, .library("shows")]
        model.open(.series(item("silo", type: .series), seasonId: nil))
        model.selectTab(number: 1)
        XCTAssertTrue(model.pages.isEmpty, "the current tab leads back too")
        model.open(.series(item("silo", type: .series), seasonId: nil))
        model.tab = .library("shows")
        XCTAssertTrue(model.pages.isEmpty)
        model.open(.series(item("silo", type: .series), seasonId: nil))
        model.searchText = "s"
        XCTAssertTrue(model.pages.isEmpty, "results show on the tab")
    }

    func testOpeningTheSeriesAlreadyShowingOnlyChangesTheSeason() {
        let model = BrowserModel()
        let silo = item("silo", type: .series)
        model.open(.series(silo, seasonId: nil))
        model.open(.series(BaseItem(id: "silo", name: "Silo", type: .series), seasonId: nil))
        XCTAssertEqual(model.pages, [.series(silo, seasonId: nil)])
        model.open(.series(BaseItem(id: "silo", name: "Silo", type: .series), seasonId: "s2"))
        XCTAssertEqual(model.pages, [.series(silo, seasonId: "s2")])
    }

    func testArrowUpReachesTheTabShowing() {
        let model = BrowserModel()
        model.tabs = [.home, .library("movies"), .library("shows")]
        model.selectTab(number: 2)
        model.setRows([(RowLayout(id: "grid", count: 4, columns: 4), (0..<4).map { item("g\($0)") })], owner: "movies")
        model.selection = BrowserSelection(row: "grid", index: 0)
        model.move(.up)
        XCTAssertEqual(model.tab, .library("movies"), "↑ from the first column doesn't jump to Home")
        XCTAssertEqual(model.selection, BrowserSelection(row: "tabs", index: 1))
    }

    func testTheOutlineFollowsTheQuickLook() {
        let model = BrowserModel()
        let films = (0..<3).map { item("g\($0)") }
        model.setRows([(RowLayout(id: "grid", count: 3, columns: 3), films)], owner: "movies")
        model.selection = BrowserSelection(row: "grid", index: 0)
        model.openQuickLook(films[0], in: films)
        model.stepQuickLook(forward: true)
        XCTAssertEqual(model.selection?.index, 1)
        model.selection = nil
        model.stepQuickLook(forward: true)
        XCTAssertNil(model.selection, "opened with the mouse: nothing outlined")
    }

    func testCardsFillTheWidth() {
        XCTAssertEqual(CardGrid(fitting: 1200, minimum: 150, gap: 16).columns, 7)
        XCTAssertEqual(CardGrid(fitting: 1200, minimum: 150, gap: 16).width, 157)
        XCTAssertEqual(CardGrid(fitting: 1200, minimum: 240, gap: 16).columns, 4)
        XCTAssertEqual(CardGrid(fitting: 100, minimum: 150, gap: 16).columns, 1)
    }

    func testClickingASeriesOpensItsPage() {
        let model = BrowserModel()
        let row = [item("film"), item("show", type: .series)]
        var opened: [String] = []
        model.click(row[1], in: row) { opened.append($0.id) }
        XCTAssertEqual(opened, ["show"])
        XCTAssertNil(model.quickLook, "a series skips the quick look")
        model.click(row[0], in: row) { opened.append($0.id) }
        XCTAssertEqual(model.quickLook?.id, "film")
        XCTAssertEqual(opened, ["show"])
    }

    func testQuickLookStepsAlongItsRow() {
        let model = BrowserModel()
        let row = [item("a"), item("b"), item("c")]
        model.openQuickLook(row[1], in: row)
        XCTAssertTrue(model.stepQuickLook(forward: true))
        XCTAssertEqual(model.quickLook?.id, "c")
        XCTAssertFalse(model.stepQuickLook(forward: true), "end of the row")
        XCTAssertTrue(model.stepQuickLook(forward: false))
        XCTAssertTrue(model.stepQuickLook(forward: false))
        XCTAssertEqual(model.quickLook?.id, "a")
        var watched = item("a")
        watched.userData = UserItemData(played: true)
        model.update(watched)
        XCTAssertEqual(model.quickLook?.userData?.played, true)
        model.closeQuickLook()
        XCTAssertNil(model.quickLook)
        XCTAssertFalse(model.stepQuickLook(forward: true))
    }

    private func home(_ row: [BaseItem]) -> BrowserModel {
        let model = BrowserModel()
        model.setRows([(RowLayout(id: "filters", count: 5), []), (RowLayout(id: "grid", count: row.count, columns: 2), row)], owner: "home")
        return model
    }

    /// Return on the filters would change the page, not open the first result.
    func testDownFromNothingStartsOnTheFirstTitle() {
        let model = home([item("a"), item("b")])
        model.move(.down)
        XCTAssertEqual(model.selection, BrowserSelection(row: "grid", index: 0))
        model.move(.up)
        XCTAssertEqual(model.selection?.row, "filters", "the filters are above")
        let empty = home([])
        empty.move(.down)
        XCTAssertEqual(empty.selection?.row, "filters", "nothing else to reach")
    }

    func testAClickMovesTheOutlineWithoutScrolling() {
        let row = [item("a"), item("b"), item("c")]
        let model = home(row)
        model.move(.down)
        XCTAssertTrue(model.scrollsToSelection)
        model.click(row[2], in: row, rowID: "grid") { _ in }
        XCTAssertEqual(model.selection, BrowserSelection(row: "grid", index: 2))
        XCTAssertFalse(model.scrollsToSelection, "the card is under the pointer")
        // A link from its quick look, and back: that card again, not the one the keys left.
        model.open(.titles(.genre(id: "g", name: "G")))
        XCTAssertNil(model.selection)
        model.goBack()
        model.setRows([(RowLayout(id: "grid", count: 3, columns: 2), row)], owner: "home")
        XCTAssertEqual(model.selection, BrowserSelection(row: "grid", index: 2))
        XCTAssertTrue(model.scrollsToSelection)
    }

    func testAClickedTabIsNotOutlined() {
        let model = home([item("a")])
        model.tabs = [.home, .library("m")]
        model.move(.down)
        model.selectTab(number: 2, keyed: false)
        XCTAssertEqual(model.tab, .library("m"))
        XCTAssertNil(model.selection)
        model.selectTab(number: 1)
        XCTAssertEqual(model.selection?.row, BrowserModel.tabsRow, "⌘1 outlines it")
    }

    /// The first click opens the quick look over the card, so the second never reaches it.
    func testTheSecondClickBelongsToTheTitleTheFirstOpened() {
        let row = [item("a"), item("b")]
        let model = home(row)
        XCTAssertNil(model.mouseDown(clickCount: 1))
        model.click(row[1], in: row, rowID: "grid") { _ in }
        XCTAssertEqual(model.mouseDown(clickCount: 2)?.id, "b")
        XCTAssertNil(model.mouseDown(clickCount: 2), "once")
        model.click(row[1], in: row, rowID: "grid") { _ in }
        XCTAssertNil(model.mouseDown(clickCount: 1), "a click somewhere else is its own")
        XCTAssertNil(model.mouseDown(clickCount: 2))
    }

    func testNextEpisodeGoesAlongTheRowWhenItIsThere() {
        let row = [item("e1", type: .episode), item("e2", type: .episode), item("e3", type: .episode)]
        let model = home(row)
        model.click(row[0], in: row, rowID: "grid") { _ in }
        model.openNext(row[1])
        XCTAssertEqual(model.quickLook?.id, "e2")
        XCTAssertEqual(model.selection?.index, 1)
        XCTAssertTrue(model.stepQuickLook(forward: true), "the row goes on")
        model.openNext(item("e4", type: .episode))
        XCTAssertEqual(model.quickLook?.id, "e4")
        XCTAssertTrue(model.stepQuickLook(forward: false))
        XCTAssertEqual(model.quickLook?.id, "e3")
    }

    func testGridFiltersRestartPagingAndDropStaleResponses() async {
        let service = FakeLibraryService()
        let all = (0..<130).map { item("i\($0)") }
        service.onItems = { query in
            if query.searchTerm == "zz" { return [] }
            if query.filters == [.unplayed] && query.sort == .dateCreated { return Array(all.prefix(5)) }
            return all
        }
        let grid = LibraryGridModel(parentId: "lib") { try await service.items($0) }
        await grid.loadMore()
        XCTAssertEqual(grid.items.count, 60)
        XCTAssertEqual(grid.query.filters, [.unplayed])
        await grid.apply(filter: .longestUnseen)
        XCTAssertEqual(grid.items.count, 5)
        XCTAssertEqual(grid.query.sort, .dateCreated)
        XCTAssertFalse(grid.hasMore)
        await grid.apply(searchTerm: " zz ")
        XCTAssertEqual(grid.items.count, 0)
        XCTAssertEqual(grid.searchTerm, "zz")
        await grid.apply(searchTerm: "zz")
        XCTAssertEqual(service.queries.filter { $0.searchTerm == "zz" }.count, 1, "same term again is a no-op")
        await grid.apply(genreId: "g1")
        XCTAssertEqual(service.queries.last?.genreIds, ["g1"])
        let query = LibraryGridModel.query(parentId: nil, filter: .recent, genreId: nil, searchTerm: "he", startIndex: 60)
        XCTAssertEqual(query.sort, .dateCreated)
        XCTAssertTrue(query.descending)
        XCTAssertEqual(query.startIndex, 60)
        XCTAssertNil(query.parentId)
    }

    func testASettledMarkIsCountedApartFromTheTitleShown() {
        let browser = BrowserModel()
        browser.update(item("film"))
        XCTAssertEqual(browser.lastUpdate?.id, "film")
        XCTAssertEqual(browser.marksSettled, 0, "showing a title at the press is not the server's answer")
        browser.markSettled()
        browser.markSettled()
        XCTAssertEqual(browser.marksSettled, 2)
    }
}
