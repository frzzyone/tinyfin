import JellyfinKit
import SwiftUI

/// A library tab, the search results (no `parentId`, a search term), or the titles a link leads to
/// (`list`): the filter and genre menus, today's discovery rows for the library, and a poster grid
/// that pages as it scrolls.
struct PhoneLibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    @Environment(\.dynamicTypeSize) private var typeSize
    let parentId: String?
    let title: String
    var searchTerm = ""
    /// The library itself, for its discovery rows (none in search results).
    var library: BaseItem?
    /// A person's, a genre's or similar titles, which have no filters.
    var list: TitleList?
    @State private var grid: LibraryGridModel?
    @State private var discovery: HomeModel?
    @State private var genres: [NameGuidPair] = []
    /// The discovery rows have arrived (or there are none): the grid under them waits, or it would
    /// move down under a finger about to tap.
    @State private var settled = false

    private static let allGenres = ""

    /// Not once a filter or a genre is picked: the rows aren't filtered, and would hide the answer.
    private var discoveryRows: [HomeRow] {
        guard let discovery, let grid, grid.filter == .unwatched, grid.genreId == nil else { return [] }
        return discovery.visibleRows
    }

    var body: some View {
        ScrollViewReader { proxy in
            page
                // Another search starts at its top; a library's menus sit in the page, which stays.
                .onChange(of: grid?.lists) { _, _ in if parentId == nil { proxy.scrollTo("top", anchor: .top) } }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let grid {
                    if list == nil { menus(grid) }
                    if settled {
                        ForEach(discoveryRows) { row in
                            if let error = row.error {
                                InlineError(message: error) { Task { await discovery?.load() } }
                            } else {
                                PhoneRow(title: row.title, subtitle: row.subtitle, items: row.items, shape: row.shape) {}
                            }
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            if !discoveryRows.isEmpty {
                                Text("All unwatched").scaledFont(size: 19, weight: .semibold).foregroundStyle(BrowserStyle.text)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.horizontal, PhoneStyle.side)
                            }
                            PhoneGrid(grid: grid, isList: list != nil)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(40)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 24)
            .id("top")
        }
        .background(BrowserStyle.ground)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle(title)
        // A tab's title sits in the bar itself, as high as Home's and Downloads'; a page's under Back.
        .toolbarTitleDisplayMode(list == nil ? .inlineLarge : .large)
        .task {
            guard grid == nil, let service = model.library else { return }
            let titles = list
            let grid = LibraryGridModel(parentId: parentId, filter: library == nil ? .az : .unwatched) { query in
                if let titles { return try await titles.fetch(query, from: service) }
                return try await service.items(query)
            }
            self.grid = grid
            let discovery = library.map { HomeModel(service: service, library: $0) }
            self.discovery = discovery
            settled = discovery == nil
            async let genreList = list == nil ? (try? service.genres(libraryId: parentId)) ?? [] : []
            async let rows: Void = discovery?.load() ?? ()
            if searchTerm.isEmpty { await grid.loadMore() } else { await grid.apply(searchTerm: searchTerm) }
            await rows
            settled = true
            genres = await genreList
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
    }

    private var genreOptions: [ChoiceMenu<String>.Option] {
        var options = [ChoiceMenu<String>.Option(value: Self.allGenres, title: "All Genres")]
        for genre in genres { options.append(.init(value: genre.id, title: genre.name ?? "?")) }
        return options
    }

    private func menus(_ grid: LibraryGridModel) -> some View {
        // Under each other once the text is too big to share the width.
        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
            ChoiceMenu(label: "Filter", options: LibraryFilter.allCases.map { .init(value: $0, title: $0.title.capitalized) }, selected: grid.filter) { filter in
                Task { await grid.apply(filter: filter) }
            }
            if !genres.isEmpty {
                ChoiceMenu(label: "Genre", options: genreOptions, selected: grid.genreId ?? Self.allGenres) { id in
                    Task { await grid.apply(genreId: id == Self.allGenres ? nil : id) }
                }
            }
        }
        .padding(.horizontal, PhoneStyle.side)
    }
}

/// Three posters across, or two stills for a list of episodes, loading more near the end.
struct PhoneGrid: View {
    let grid: LibraryGridModel
    /// The titles a link leads to, not a library's or a search's.
    var isList = false

    /// A guest star's list is episodes, whose pictures are wide.
    private var stills: Bool { isList && grid.items.first?.type == .episode }

    var body: some View {
        let columns = stills ? 2 : 3
        // Browsing is portrait-only, so the card width follows the screen.
        let width = (UIScreen.main.bounds.width - PhoneStyle.side * 2 - CGFloat(columns - 1) * 10) / CGFloat(columns)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 10, alignment: .top), count: columns),
                  alignment: .leading, spacing: 14) {
            ForEach(grid.items) { item in
                PhoneCard(item: item, row: grid.items, shape: stills ? .still : .poster, width: width)
                    .task { await grid.itemAppeared(item) }
            }
        }
        .padding(.horizontal, PhoneStyle.side)
        if let error = grid.error {
            InlineError(message: error) { Task { await grid.retry() } }
        } else if grid.isLoading {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else if grid.items.isEmpty {
            if !isList, !grid.searchTerm.isEmpty {
                ContentUnavailableView.search(text: grid.searchTerm)
            } else {
                Text(isList ? "Nothing else in your libraries." : "Nothing here with these filters.")
                    .foregroundStyle(BrowserStyle.muted).frame(maxWidth: .infinity).padding(40)
            }
        }
    }
}

/// Search across every library, as you type.
struct PhoneSearchView: View {
    #if DEBUG
    @State private var text = ProcessInfo.processInfo.environment["TJ_BROWSER_SEARCH"] ?? ""   // screenshot hook
    #else
    @State private var text = ""
    #endif

    var body: some View {
        Group {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView { Text("Find films and series by title").scaledFont(size: 16).foregroundStyle(BrowserStyle.muted) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(BrowserStyle.ground)
                    .navigationTitle("Search")
                    .toolbarTitleDisplayMode(.inlineLarge)
            } else {
                PhoneLibraryView(parentId: nil, title: "Search", searchTerm: text)
            }
        }
        .searchable(text: $text, prompt: "Films and series")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }
}
