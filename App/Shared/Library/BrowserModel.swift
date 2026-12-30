import Foundation
import JellyfinKit
import Observation

enum BrowserTab: Hashable {
    case home
    case library(String)
}

/// The outlined title: which row it is in and where.
struct BrowserSelection: Equatable {
    var row: String
    var index: Int

    static let hero = BrowserSelection(row: "hero", index: 0)
}

/// What the key handler needs to know about a row: how many titles, and whether it wraps into a
/// grid (`columns` > 0) or scrolls as one line (`columns` == 0).
struct RowLayout: Equatable {
    let id: String
    let count: Int
    var columns: Int = 0
}

enum MoveDirection { case up, down, left, right }

enum SelectionMath {
    /// Where the arrow keys take the selection. Rows are in visual order, top first.
    static func move(_ selection: BrowserSelection?, _ direction: MoveDirection, rows: [RowLayout]) -> BrowserSelection? {
        let rows = rows.filter { $0.count > 0 }
        guard !rows.isEmpty else { return nil }
        guard let selection, let current = rows.firstIndex(where: { $0.id == selection.id }) else {
            return direction == .down || direction == .right ? BrowserSelection(row: rows[0].id, index: 0) : nil
        }
        let row = rows[current]
        let index = min(selection.index, row.count - 1)
        switch direction {
        case .left:
            return BrowserSelection(row: row.id, index: max(0, index - 1))
        case .right:
            return BrowserSelection(row: row.id, index: min(row.count - 1, index + 1))
        case .down:
            if row.columns > 0, index + row.columns < row.count {
                return BrowserSelection(row: row.id, index: index + row.columns)
            }
            guard current + 1 < rows.count else { return BrowserSelection(row: row.id, index: index) }
            let next = rows[current + 1]
            let column = row.columns > 0 ? index % row.columns : index
            return BrowserSelection(row: next.id, index: min(column, next.count - 1))
        case .up:
            if row.columns > 0, index - row.columns >= 0 {
                return BrowserSelection(row: row.id, index: index - row.columns)
            }
            guard current > 0 else { return nil }
            let previous = rows[current - 1]
            let column = row.columns > 0 ? index % row.columns : index
            if previous.columns > 0 {
                // Land on the previous grid's last row, same column.
                let lastRowStart = ((previous.count - 1) / previous.columns) * previous.columns
                return BrowserSelection(row: previous.id, index: min(lastRowStart + column, previous.count - 1))
            }
            return BrowserSelection(row: previous.id, index: min(column, previous.count - 1))
        }
    }

    static func neighbour(of itemID: String, in items: [BaseItem], forward: Bool) -> BaseItem? {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return nil }
        let next = forward ? index + 1 : index - 1
        return items.indices.contains(next) ? items[next] : nil
    }
}

private extension BrowserSelection {
    var id: String { row }
}

/// Cards that fill a page's width: as many columns as fit at `minimum`, stretched to the edges.
struct CardGrid: Equatable {
    let columns: Int
    let width: CGFloat

    init(fitting total: CGFloat, minimum: CGFloat, gap: CGFloat) {
        columns = max(1, Int((total + gap) / (minimum + gap)))
        width = max(1, ((total - CGFloat(columns - 1) * gap) / CGFloat(columns)).rounded(.down))
    }
}

/// Tabs, the keyboard selection, the quick look and the search text: the browser's shared state.
@MainActor
@Observable
final class BrowserModel {
    /// Another tab: the pages above the last one, its outline and the quick look go.
    var tab: BrowserTab = .home {
        didSet {
            guard tab != oldValue else { return }
            pages = []
            restoring = nil
            if selection?.row != Self.tabsRow { selection = nil }
            closeQuickLook()
        }
    }
    var selection: BrowserSelection?
    /// Whether the page scrolls to the outline as it changes: after a key, not after a click,
    /// which is on a title already in sight.
    @ObservationIgnored private(set) var scrollsToSelection = true
    /// The title the last mouse click opened, for the second click of a double-click: by then the
    /// quick look or the series' page lies over the card.
    @ObservationIgnored private var clicked: BaseItem?
    /// The pages opened above the tab, the one showing last (the Mac's; its navigation stack
    /// writes this too). Going back outlines the title that was outlined when the page opened.
    var pages: [BrowserPage] = [] {
        didSet {
            if pages.count > oldValue.count {
                covered.append(contentsOf: Array(repeating: selection, count: pages.count - oldValue.count))
                selection = nil
                restoring = nil
            } else if pages.count < oldValue.count {
                restoring = covered[pages.count]
                covered.removeLast(covered.count - pages.count)
                selection = nil
            }
        }
    }
    /// The outline under each page of `pages`.
    @ObservationIgnored private var covered: [BrowserSelection?] = []
    /// The outline to put back once the page showing has published its rows.
    @ObservationIgnored private var restoring: BrowserSelection?
    /// The last title marked watched or unwatched, for the pages that show it.
    private(set) var lastUpdate: BaseItem?
    /// Results show on the tab itself: a page above it would hide them.
    var searchText = "" {
        didSet {
            guard searchText != oldValue, !pages.isEmpty else { return }
            pages = []
            restoring = nil
        }
    }
    private(set) var quickLook: BaseItem?
    /// The row the quick look was opened from, for ← and →.
    @ObservationIgnored private var quickLookRow: [BaseItem] = []
    /// The tabs in the top bar, in order; they are the first keyboard row.
    var tabs: [BrowserTab] = [.home]
    static let tabsRow = "tabs"
    /// What the page shows, for the arrow keys: set by the page being shown.
    private(set) var pageRows: [RowLayout] = []
    @ObservationIgnored private var itemsByRow: [String: [BaseItem]] = [:]
    /// The page whose rows these are. SwiftUI can show the next page before the last one's
    /// `onDisappear`, so a page leaving only clears rows that are still its own.
    @ObservationIgnored private var rowsOwner: String?
    /// What Return does on rows of buttons rather than titles (the library's filter pills).
    @ObservationIgnored private var actionsByRow: [String: (Int) -> Void] = [:]

    /// Every keyboard row, the tabs first.
    var rows: [RowLayout] { [RowLayout(id: Self.tabsRow, count: tabs.count)] + pageRows }

    func setRows(_ rows: [(layout: RowLayout, items: [BaseItem])], owner: String,
                 actions: [String: (Int) -> Void] = [:]) {
        rowsOwner = owner
        actionsByRow = actions
        let layouts = rows.map(\.layout)
        if layouts != pageRows { pageRows = layouts }
        itemsByRow = Dictionary(uniqueKeysWithValues: rows.map { ($0.layout.id, $0.items) })
        if let selection, selection.row != Self.tabsRow,
           !layouts.contains(where: { $0.id == selection.row && $0.count > selection.index }) {
            self.selection = nil
        }
        if let wanted = restoring, layouts.contains(where: { $0.id == wanted.row && $0.count > wanted.index }) {
            restoring = nil
            if selection == nil { outline(wanted) }
        }
    }

    /// Outlines a title and brings it into view.
    func outline(_ wanted: BrowserSelection?) {
        scrollsToSelection = true
        selection = wanted
    }

    /// The page `owner` is going away; its rows go with it unless another page has replaced them.
    func clearRows(owner: String) {
        guard rowsOwner == owner else { return }
        setRows([], owner: owner)
    }

    /// Arrow keys. From nothing, ↓ starts on the page's first title, not the tabs or the filters
    /// (Return would change the page); ↑ from the top row reaches the tabs, and landing on the tabs
    /// row switches the tab at once.
    func move(_ direction: MoveDirection) {
        scrollsToSelection = true
        let wasOnTabs = selection?.row == Self.tabsRow
        let titles = pageRows.filter { itemsByRow[$0.id]?.isEmpty == false }
        selection = SelectionMath.move(selection, direction, rows: selection != nil ? rows : titles.isEmpty ? pageRows : titles)
        // Reaching the tabs from the page lands on the tab showing, whatever column it came from.
        if selection?.row == Self.tabsRow, !wasOnTabs, let current = tabs.firstIndex(of: tab) { selection?.index = current }
        if let selection, selection.row == Self.tabsRow, tabs.indices.contains(selection.index) {
            tab = tabs[selection.index]
        }
    }

    /// Return on a row of buttons: runs the outlined one. False when the selection isn't on one.
    func activateSelection() -> Bool {
        guard let selection, let action = actionsByRow[selection.row] else { return false }
        action(selection.index)
        return true
    }

    /// ⌘1, ⌘2, … and a click on a tab; the current one leads back from the pages above it.
    /// Only a key outlines the tabs: after a click the outline would be in the way.
    func selectTab(number: Int, keyed: Bool = true) {
        guard tabs.indices.contains(number - 1) else { return }
        pages = []
        restoring = nil
        tab = tabs[number - 1]
        outline(keyed ? BrowserSelection(row: Self.tabsRow, index: number - 1) : nil)
    }

    /// The tab before or after this one: Page Up and Page Down, a game controller's shoulder buttons.
    func selectTab(offset: Int) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        selectTab(number: index + offset + 1)
    }

    /// The outlined title and the row it sits in.
    var selectedItem: (item: BaseItem, row: [BaseItem])? {
        guard let selection, let row = itemsByRow[selection.row], row.indices.contains(selection.index) else { return nil }
        return (row[selection.index], row)
    }

    func openQuickLook(_ item: BaseItem, in row: [BaseItem]) {
        quickLook = item
        quickLookRow = row
    }

    /// A click on a card: a series opens its page, anything else the quick look. The outline goes
    /// to the card (`rowID`), so the keys, and Back, carry on from there.
    func click(_ item: BaseItem, in row: [BaseItem], rowID: String? = nil, openSeries: (BaseItem) -> Void) {
        point(at: item, in: row, rowID: rowID)
        clicked = item
        if item.type == .series { openSeries(item) } else { openQuickLook(item, in: row) }
    }

    /// The pointer chose this card: outlines it where it is.
    func point(at item: BaseItem, in row: [BaseItem], rowID: String?) {
        guard let rowID, let index = row.firstIndex(where: { $0.id == item.id }) else { return }
        scrollsToSelection = false
        selection = BrowserSelection(row: rowID, index: index)
    }

    /// Every press of the mouse, before it reaches the page. The title whose double-click this
    /// completes: the press is spent on it, not on whatever the first click opened over it.
    func mouseDown(clickCount: Int) -> BaseItem? {
        defer { clicked = nil }
        return clickCount == 2 ? clicked : nil
    }

    /// The quick look's Next Episode: along the row when it is the next title there.
    func openNext(_ next: BaseItem) {
        guard let current = quickLook else { return }
        if SelectionMath.neighbour(of: current.id, in: quickLookRow, forward: true)?.id == next.id {
            stepQuickLook(forward: true)
        } else {
            openQuickLook(next, in: [current, next])
        }
    }

    func closeQuickLook() {
        quickLook = nil
        quickLookRow = []
    }

    /// Moves the quick look along its row; false when it is at the end.
    @discardableResult
    func stepQuickLook(forward: Bool) -> Bool {
        guard let current = quickLook,
              let next = SelectionMath.neighbour(of: current.id, in: quickLookRow, forward: forward) else { return false }
        quickLook = next
        // The outline follows, so closing the quick look leaves it on the title last seen.
        if let selection, let index = itemsByRow[selection.row]?.firstIndex(where: { $0.id == next.id }) {
            outline(BrowserSelection(row: selection.row, index: index))
        }
        return true
    }

    /// Opens `page` above the one showing; the same page again only closes the quick look.
    func open(_ page: BrowserPage) {
        closeQuickLook()
        if case .series(let new, let season)? = Optional(page), case .series(let shown, _)? = pages.last, new.id == shown.id {
            // The series is already showing: only another season asked for is a change.
            guard let season else { return }
            pages[pages.count - 1] = .series(shown, seasonId: season)
        } else if pages.last != page {
            pages.append(page)
        }
    }

    /// One page back; false on the tab itself.
    @discardableResult
    func goBack() -> Bool {
        guard !pages.isEmpty else { return false }
        closeQuickLook()
        pages.removeLast()
        return true
    }

    /// Keeps the quick look's item fresh after Mark watched.
    func update(_ item: BaseItem) {
        lastUpdate = item
        if quickLook?.id == item.id { quickLook = item }
        if let index = quickLookRow.firstIndex(where: { $0.id == item.id }) { quickLookRow[index] = item }
    }
}
