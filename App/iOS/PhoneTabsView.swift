import JellyfinKit
import PlayerCore
import SwiftUI

/// Home, one tab per video library, Downloads, Search. A film or an episode opens its sheet, a
/// series or a link a page on the tab; Play opens the player.
struct PhoneTabsView: View {
    @Environment(AppModel.self) private var model
    let session: SignedInSession
    @State private var browser = BrowserModel()
    @State private var actions = PhoneActions()
    @State private var home: HomeModel?
    /// Starts as the libraries saved last time, so the tab bar doesn't change when the server answers.
    @State private var libraries: [BaseItem]
    @State private var librariesError: String?
    @State private var showPlayer = false
    @State private var lastPlayedID: String?
    @State private var tab = "home"
    /// The pages opened above each tab, the one showing last.
    @State private var pages: [String: [BrowserPage]] = [:]

    init(session: SignedInSession, savedLibraries: [BaseItem] = []) {
        self.session = session
        _libraries = State(initialValue: savedLibraries)
    }

    // In steps: as one expression it takes Xcode 16 (GitHub's) too long to type-check.
    var body: some View {
        dressed
        .onChange(of: model.player.status) { was, now in playerChanged(from: was, to: now) }
        // The player went on to the next episode: that is the title to refresh when it stops.
        .onChange(of: model.player.item?.id) { _, id in if let id { lastPlayedID = id } }
        // In or out of offline browsing: every page follows; back online, the downloads catch up.
        .onChange(of: model.reachability.isOffline) { _, offline in
            Task {
                async let libs: Void = loadLibraries()
                await home?.load()
                await libs
                if !offline { await model.downloads.sync() }
            }
        }
        .onChange(of: model.downloads.isOnline) { Task { await model.reachability.check() } }
        .onChange(of: model.downloads.waitingForWiFi) { Task { await model.reachability.check() } }
        .task { await start() }
    }

    /// The tabs with the sheet, the player, the questions they ask and what they hand down.
    private var dressed: some View {
        presenting
        .alert("That didn't work", isPresented: Binding(get: { actions.error != nil && browser.quickLook == nil }, set: { if !$0 { actions.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(actions.error ?? "")
        }
        .confirmationDialog(actions.deleting?.item.displayName ?? "", isPresented: Binding(get: { actions.deleting != nil }, set: { if !$0 { actions.deleting = nil } }),
                            titleVisibility: .visible, presenting: actions.deleting) { record in
            Button(record.isDone ? "Delete Download" : "Cancel Download", role: .destructive) { model.downloads.delete(record.id) }
        }
        // Outermost, so the sheet and the player (presented outside the tabs) see them too.
        .environment(browser)
        .environment(actions)
        .environment(\.openURL, OpenURLAction { url in follow(url) })
    }

    private var presenting: some View {
        tabs
        .tint(BrowserStyle.accent)
        .sheet(isPresented: Binding(get: { browser.quickLook != nil }, set: { if !$0 { browser.closeQuickLook() } })) {
            PhoneSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PhonePlayerView { showPlayer = false }
        }
    }

    private func follow(_ url: URL) -> OpenURLAction.Result {
        guard let page = BrowserPage(url: url) else { return .systemAction }
        open(page)
        return .handled
    }

    private func playerChanged(from was: PlayerStatus, to now: PlayerStatus) {
        // Playback ended: positions on the server changed, so Home and the played item follow.
        guard now == .idle || now == .ended, was != .idle, let playedID = lastPlayedID else { return }
        Task {
            await home?.refreshProgress()
            if let library = model.library, let fresh = try? await library.item(id: playedID) { update(fresh) }
        }
    }

    private func start() async {
        guard home == nil, let library = model.library else { return }
        actions.client = { [model] in model.client }
        actions.play = play
        actions.open = open
        actions.marker.show = { item in update(item) }
        actions.progressChanged = {
            browser.markSettled()
            Task { await home?.refreshProgress() }
        }
        actions.updated = { item in
            update(item)
            // Off Continue watching, and on to the next one, as after playing.
            Task { await home?.refreshProgress() }
        }
        // The saved answers from last time show at once, before the server is asked anything.
        let rowsModel = HomeModel(service: library, saved: (library as? CachedLibrary)?.saved) { [model] in model.offlineHome }
        home = rowsModel
        await rowsModel.showSaved()
        // Before Home loads, so an unreachable server costs one short check rather than a
        // timeout per row.
        await model.reachability.check()
        async let libs: Void = loadLibraries()
        await rowsModel.load()
        await libs
        #if DEBUG
        // Screenshot hooks (simctl launch with SIMCTL_CHILD_…): TJ_BROWSER_TAB=<library name>|Search,
        // TJ_BROWSER_QUICKLOOK=hero|<title> (a series opens its page, with TJ_PHONE_OPEN=series its
        // fourth episode's sheet too; with TJ_AUTOPLAY the title plays instead),
        // TJ_BROWSER_LINK=director|genre|similar follows that link of the title.
        let env = ProcessInfo.processInfo.environment
        if let name = env["TJ_BROWSER_TAB"] { tab = libraries.first { $0.displayName == name }?.id ?? name.lowercased() }
        if env["TJ_BROWSER_QUICKLOOK"] == "hero", let hero = rowsModel.hero { browser.openQuickLook(hero, in: [hero]) }
        else if let title = env["TJ_BROWSER_QUICKLOOK"] {
            var query = ItemQuery(limit: 1)
            query.searchTerm = title
            if let found = try? await library.items(query).items.first {
                if env["TJ_AUTOPLAY"] != nil {
                    play(found, resume: true)
                } else if found.type == .series {
                    open(.series(found, seasonId: nil))
                    if env["TJ_PHONE_OPEN"] == "series", let season = try? await library.seasons(seriesId: found.id).first,
                       let episodes = try? await library.episodes(seriesId: found.id, seasonId: season.id), episodes.count > 3 {
                        browser.openQuickLook(episodes[3], in: episodes)
                    }
                } else {
                    browser.openQuickLook(found, in: [found])
                }
                let whole = env["TJ_BROWSER_LINK"] == nil ? nil : try? await library.item(id: found.id)
                let link = switch env["TJ_BROWSER_LINK"] {
                case "director": whole?.directorLinks.first
                case "genre": whole?.genreLinks.first
                case "similar": whole?.seeAlsoLinks.first
                default: TitleLink?.none
                }
                if let page = link.flatMap({ BrowserPage(url: $0.url) }) { open(page) }
            }
        } else if let id = env["TJ_AUTOPLAY_ITEM"], let item = try? await library.item(id: id) {
            // TJ_AUTOPLAY_ITEM=<id> plays that title from its start.
            play(item, resume: false)
        } else if env["TJ_AUTOPLAY"] != nil, let hero = rowsModel.hero { play(hero, resume: true) }
        #endif
    }

    // MARK: Tabs

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: $tab) {
                Tab("Home", systemImage: "house", value: "home") { homeTab }
                ForEach(libraries) { library in
                    Tab(library.displayName, systemImage: Self.icon(library), value: library.id) { libraryTab(library) }
                }
                Tab("Downloads", systemImage: "arrow.down.to.line", value: "downloads") { downloadsTab }
                Tab("Search", systemImage: "magnifyingglass", value: "search", role: .search) { searchTab }
            }
            .searchSetApart()
        } else {
            TabView(selection: $tab) {
                homeTab.tabItem { Label("Home", systemImage: "house") }.tag("home")
                ForEach(libraries) { library in
                    libraryTab(library).tabItem { Label(library.displayName, systemImage: Self.icon(library)) }.tag(library.id)
                }
                downloadsTab.tabItem { Label("Downloads", systemImage: "arrow.down.to.line") }.tag("downloads")
                searchTab.tabItem { Label("Search", systemImage: "magnifyingglass") }.tag("search")
            }
        }
    }

    private static func icon(_ library: BaseItem) -> String { library.collectionType == "tvshows" ? "tv" : "film" }

    private var homeTab: some View {
        stack("home") {
            if let home {
                PhoneHomeView(home: home, session: session, librariesError: librariesError,
                              onRetryLibraries: { Task { await loadLibraries() } })
            } else {
                ProgressView()
            }
        }
    }

    private func libraryTab(_ library: BaseItem) -> some View {
        stack(library.id) { PhoneLibraryView(parentId: library.id, title: library.displayName, library: library) }
    }

    private var searchTab: some View { stack("search") { PhoneSearchView() } }

    /// Its own stack: a series there lists what is on the phone, not a page of the server's.
    private var downloadsTab: some View { NavigationStack { PhoneDownloadsView(onPlay: play) } }

    private func stack(_ tab: String, @ViewBuilder root: () -> some View) -> some View {
        NavigationStack(path: Binding(get: { pages[tab] ?? [] }, set: { pages[tab] = $0 })) {
            root().navigationDestination(for: BrowserPage.self) { page in
                switch page {
                case .series(let series, let seasonId): PhoneSeriesPage(series: series, seasonId: seasonId).id(page)
                case .titles(let list): PhoneLibraryView(parentId: nil, title: list.title, list: list).id(page)
                }
            }
        }
    }

    private func loadLibraries() async {
        guard let library = model.library else { return }
        do {
            libraries = try await library.libraries()
            librariesError = nil
        } catch {
            librariesError = describe(error)
        }
    }

    private func play(_ item: BaseItem, resume: Bool) {
        browser.closeQuickLook()
        lastPlayedID = item.id
        model.play(item, resume: resume)
        showPlayer = true
    }

    /// A page on the tab showing; from a sheet, over which it would be hidden, the sheet closes.
    private func open(_ page: BrowserPage) {
        browser.closeQuickLook()
        // The series' page is right under the sheet: it stays as it was, with the season asked for.
        if case .series(let series, let season) = page, pages[tab]?.last?.seriesID == series.id {
            if let season { actions.season = .init(seriesID: series.id, seasonID: season) }
            return
        }
        pages[tab] = (pages[tab] ?? []).opening(page)
    }

    private func update(_ item: BaseItem) {
        home?.update(item)
        browser.update(item)
    }
}

/// The sheet over the tabs. It keeps the last title while it slides away.
private struct PhoneSheet: View {
    @Environment(BrowserModel.self) private var browser
    @Environment(PhoneActions.self) private var actions
    @State private var last: BaseItem?

    var body: some View {
        ZStack {
            BrowserStyle.raised.ignoresSafeArea()
            if let item = browser.quickLook ?? last { PhoneDetailSheet(item: item) }
        }
        .onChange(of: browser.quickLook, initial: true) { _, item in if let item { last = item } }
        // An alert under the sheet would never show.
        .alert("That didn't work", isPresented: Binding(get: { actions.error != nil && browser.quickLook != nil }, set: { if !$0 { actions.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(actions.error ?? "")
        }
    }
}

/// A title's card in a row or grid: a tap opens a film's or an episode's sheet, or a series' page.
struct PhoneCard: View {
    @Environment(BrowserModel.self) private var browser
    @Environment(PhoneActions.self) private var actions
    let item: BaseItem
    let row: [BaseItem]
    let shape: RowShape
    let width: CGFloat

    var body: some View {
        Button {
            // The sheet's swipe goes along what has a sheet.
            if item.type == .series { actions.open(.series(item, seasonId: nil)) }
            else { browser.openQuickLook(item, in: row.filter { $0.type != .series }) }
        } label: {
            ItemCard(item: item, shape: shape, selected: false, width: width)
        }
        .buttonStyle(.plain)
        .phoneTitleMenu(item)
    }
}

private extension View {
    /// On iOS 26 and later: Search in its own circle beside the tabs, opening its field at once.
    @ViewBuilder
    func searchSetApart() -> some View {
        #if compiler(>=6.2)   // GitHub's Xcode 16 doesn't know it
        if #available(iOS 26, *) { tabViewSearchActivation(.searchTabSelection) } else { self }
        #else
        self
        #endif
    }
}

/// The phone's sizes for the shared cards.
enum PhoneStyle {
    static let posterWidth: CGFloat = 110
    /// The wide pictures' width in pixels, the same everywhere: a saved one serves every page offline.
    static let pictureWidth = 1200
    static let stillWidth: CGFloat = 220
    /// The system's own margin, so a page lines up with its large title.
    static let side: CGFloat = UIScreen.main.bounds.width >= 414 ? 20 : 16
}

/// A sideways-scrolling row of cards, with a menu beside its title when it has genres.
struct PhoneRow<Accessory: View>: View {
    let title: String
    var subtitle: String?
    let items: [BaseItem]
    let shape: RowShape
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(title).scaledFont(size: 19, weight: .semibold).foregroundStyle(BrowserStyle.text)
                    .accessibilityAddTraits(.isHeader)
                accessory
                Spacer(minLength: 0)
            }
            .padding(.horizontal, PhoneStyle.side)
            if let subtitle {
                Text(subtitle).scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
                    .padding(.horizontal, PhoneStyle.side).padding(.top, -6)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(items) { item in
                        PhoneCard(item: item, row: items, shape: shape,
                                  width: shape == .poster ? PhoneStyle.posterWidth : PhoneStyle.stillWidth)
                    }
                }
                .padding(.horizontal, PhoneStyle.side)
            }
        }
    }
}
