import JellyfinKit
import SwiftUI

/// A library tab, the search results (no `parentId`, a search term), or the titles a link leads to
/// (`list`): the filters and the genre menu, today's discovery rows for the library, and the paged grid.
struct LibraryTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    @Environment(TitleActions.self) private var actions
    @Environment(\.browserPage) private var page
    let parentId: String?
    let title: String
    var searchTerm = ""
    /// The library itself, for its discovery rows (none in search results).
    var library: BaseItem?
    /// A person's, a genre's or similar titles, with a way back instead of filters.
    var list: TitleList?
    @State private var grid: LibraryGridModel?
    @State private var discovery: HomeModel?
    @State private var genres: [NameGuidPair] = []
    @State private var columns = 6
    /// Counts Returns on the genre menu.
    @State private var genreOpens = 0

    private static let gridID = "grid"
    private static let filtersID = "filters"
    private static let allGenres = ""
    private let gap: CGFloat = 16

    /// Not once a filter or a genre is picked: the rows aren't filtered, and would hide the answer.
    private var discoveryRows: [HomeRow] {
        guard let discovery, let grid, grid.filter == .unwatched, grid.genreId == nil else { return [] }
        return discovery.visibleRows
    }

    /// A guest star's list is episodes, whose pictures are wide.
    private var stills: Bool { list != nil && grid?.items.first?.type == .episode }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let grid {
                GeometryReader { geo in
                    let fit = CardGrid(fitting: geo.size.width - 2 * BrowserStyle.sidePadding, 
                                       minimum: stills ? 240 : BrowserStyle.posterSize.width, gap: gap)
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 30) {
                                ForEach(discoveryRows) { row in
                                    RowView(row: row, posterWidth: fit.width, onGenre: { _ in }, onRetry: { Task { await discovery?.load() } })
                                        .id(row.id)
                                }
                                VStack(alignment: .leading, spacing: 16) {
                                    if !discoveryRows.isEmpty {
                                        Text("All unwatched").font(.system(size: 20, weight: .semibold)).foregroundStyle(BrowserStyle.text)
                                    }
                                    posters(grid, fit)
                                }
                            }
                            // Room for the outline and the hover lift.
                            .padding(.vertical, 8)
                            .padding(.horizontal, BrowserStyle.sidePadding)
                            .padding(.bottom, 24)
                            .id("top")
                        }
                        .onChange(of: grid.lists) { _, _ in proxy.scrollTo("top", anchor: .top) }
                        .onChange(of: fit.columns, initial: true) { _, now in columns = now }
                        .onChange(of: browser.selection) { _, selection in
                            guard browser.scrollsToSelection, let selection, browser.pages.last == page else { return }
                            if selection.row != Self.gridID {
                                scrollToOutline { proxy.scrollTo(selection.row, anchor: .center) }
                                return
                            }
                            guard grid.items.indices.contains(selection.index) else { return }
                            scrollToOutline { proxy.scrollTo(grid.items[selection.index].id, anchor: .center) }
                        }
                    }
                }
                .padding(.top, 10)
                .onChange(of: grid.items) { _, _ in publishRows() }
                .onChange(of: discoveryRows) { _, _ in publishRows() }
                .onChange(of: columns) { _, _ in publishRows() }
                .onChange(of: genres.count) { _, _ in publishRows() }
                .publishesRows(publishRows)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard grid == nil, let client = model.client else { return }
            let list = list
            let grid = LibraryGridModel(parentId: parentId, filter: library == nil ? .az : .unwatched) { query in
                if let list { return try await list.fetch(query, from: client) }
                return try await client.items(query)
            }
            self.grid = grid
            let discovery = library.map { HomeModel(service: client, library: $0) }
            self.discovery = discovery
            async let genreList = list == nil ? (try? client.genres(libraryId: parentId)) ?? [] : []
            async let rows: Void = discovery?.load() ?? ()
            if searchTerm.isEmpty { await grid.loadMore() } else { await grid.apply(searchTerm: searchTerm) }
            genres = await genreList
            await rows
        }
        .task(id: searchTerm) {
            // Typing: wait for a pause before asking the server.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await grid?.apply(searchTerm: searchTerm)
        }
        .onChange(of: browser.lastUpdate) { _, item in
            guard let item else { return }
            grid?.update(item)
            discovery?.update(item)
        }
        .onDisappear { browser.clearRows(owner: rowsOwner) }
    }

    @ViewBuilder
    private func posters(_ grid: LibraryGridModel, _ fit: CardGrid) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(fit.width), spacing: gap, alignment: .top), count: fit.columns),
                  alignment: .leading, spacing: 22) {
            ForEach(Array(grid.items.enumerated()), id: \.element.id) { index, item in
                let selected = browser.selection == BrowserSelection(row: Self.gridID, index: index) && browser.pages.last == page
                ItemCard(item: item, shape: stills ? .still : .poster, selected: selected, width: fit.width)
                    .id(item.id)
                    .onTapGesture { browser.click(item, in: grid.items, rowID: Self.gridID, openSeries: actions.open) }
                    .titleMenu(item, in: grid.items, rowID: Self.gridID)
                    .cardAccessibility { browser.click(item, in: grid.items, rowID: Self.gridID, openSeries: actions.open) }
                    .task { await grid.itemAppeared(item) }
            }
        }
        if let error = grid.error {
            InlineError(message: error) { Task { await grid.retry() } }.padding()
        } else if grid.isLoading {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else if grid.items.isEmpty {
            Text(emptyMessage).foregroundStyle(BrowserStyle.muted).frame(maxWidth: .infinity).padding(40)
        }
    }

    private var emptyMessage: String {
        if list != nil { return "Nothing else in your libraries." }
        return searchTerm.isEmpty ? "Nothing here with these filters." : "Nothing matches \u{201C}\(searchTerm)\u{201D}."
    }

    private var header: some View {
        HStack(spacing: 12) {
            if list != nil { BackButton() }
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(BrowserStyle.text)
                .lineLimit(1)
                .padding(.trailing, 8)
            if let grid, list == nil {
                let filters = LibraryFilter.allCases
                Segments(labels: filters.map(\.title.capitalized), selected: filters.firstIndex(of: grid.filter),
                         equalWidths: true, accessibilityLabel: "Filter") { apply(filter: $0) }
                    .fixedSize()
                    .modifier(KeyRing(on: keyedFilter.map { $0 < filters.count } ?? false, segment: keyedFilter ?? 0, of: filters.count))
                if !genres.isEmpty {
                    PopUp(items: [.init(id: Self.allGenres, title: "All Genres")] + genres.map { .init(id: $0.id, title: $0.name ?? "?") },
                          selected: grid.genreId ?? Self.allGenres, accessibilityLabel: "Genre", opens: genreOpens) { id in
                        Task { await grid.apply(genreId: id == Self.allGenres ? nil : id) }
                    }
                    .fixedSize()
                    .modifier(KeyRing(on: keyedFilter == filters.count))
                }
            }
            Spacer(minLength: 0)
            if let total = grid?.total {
                Text(total == 1 ? "1 title" : "\(total) titles")
                    .font(.system(size: 13)).foregroundStyle(BrowserStyle.muted).fixedSize()
            }
        }
        .padding(.horizontal, BrowserStyle.sidePadding)
        .padding(.top, 6)
    }

    /// Search results, each library and each list are separate pages for the keyboard rows.
    private var rowsOwner: String { page?.url.absoluteString ?? parentId ?? "search" }

    private func publishRows() {
        guard let grid, browser.pages.last == page else { return }
        // The filters and the genre menu are the first row under the tabs.
        let filters = list == nil ? [(RowLayout(id: Self.filtersID, count: LibraryFilter.allCases.count + (genres.isEmpty ? 0 : 1)),
                                      [BaseItem]())] : []
        let rows = discoveryRows.map { (RowLayout(id: $0.id, count: $0.items.count), $0.items) }
        browser.setRows(filters + rows + [(RowLayout(id: Self.gridID, count: grid.items.count, columns: columns), grid.items)],
                        owner: rowsOwner, actions: [Self.filtersID: apply(filter:)])
    }

    /// The filter at `index` in the keyboard row, or the genre menu after them.
    private func apply(filter index: Int) {
        let filters = LibraryFilter.allCases
        if filters.indices.contains(index) { Task { await grid?.apply(filter: filters[index]) } } else { genreOpens += 1 }
    }

    private var keyedFilter: Int? {
        browser.selection?.row == Self.filtersID && browser.pages.last == page ? browser.selection?.index : nil
    }
}
