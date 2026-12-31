import JellyfinKit
import PlayerCore
import SwiftUI

/// The page a view is shown on: nil on a tab itself, else a page opened above it. Only the one
/// showing tells the keyboard what its rows are.
extension EnvironmentValues {
    @Entry var browserPage: BrowserPage?
}

/// The main window: a bar with Home and one tab per library that stays put, the page for the
/// selected tab (or search results while there is a search term) with the pages opened above it,
/// the quick look over it, and the keyboard.
struct BrowserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let session: SignedInSession
    @State private var browser = BrowserModel()
    @State private var actions = TitleActions()
    @State private var home: HomeModel?
    @State private var libraries: Loader<[BaseItem]>?
    @State private var surpriseError: String?
    @State private var lastPlayedID: String?
    @State private var search = SearchFocus()
    /// When S last asked for a surprise: a letter straight after turns it into a search for "s…".
    @State private var surpriseKeyAt: Date?

    // In three steps: as one expression it took Xcode 16 too long to type-check.
    var body: some View {
        dressed
        // A page opened takes the keys. One left because of typing leaves them with the field.
        .onChange(of: browser.pages) { was, now in if now.count > was.count { search.leave() } }
        .onChange(of: model.player.status) { was, now in playerChanged(from: was, to: now) }
        // The player went on to the next episode: that is the title to refresh when it stops.
        .onChange(of: model.player.item?.id) { _, id in if let id { lastPlayedID = id } }
        .onChange(of: libraries?.state.value?.map(\.id)) { _, ids in
            browser.tabs = [.home] + (ids ?? []).map { BrowserTab.library($0) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The phone may have synced meanwhile.
            Task { await actions.refresh() }
        }
        .task { await start() }
    }

    /// The page with what it hands down, its alert and its keyboard.
    private var dressed: some View {
        layers
        .environment(browser)
        .environment(actions)
        .environment(\.openURL, OpenURLAction { url in follow(url) })
        .focusedSceneValue(\.browserMenu, menu)
        .alert("That didn't work", isPresented: Binding(get: { actions.error != nil }, set: { if !$0 { actions.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(actions.error ?? "")
        }
        .preferredColorScheme(.dark)
        // The page draws its own outline and takes the arrows, Return and Space itself. With the
        // Mac's keyboard navigation on, the system's ring sat on Home and no key moved it away.
        .focusEffectDisabled()
        .background(KeyMonitor(handler: handle, mouseDown: handleMouseDown))
    }

    /// The bar, the page under it and the quick look over both.
    private var layers: some View {
        VStack(spacing: 0) {
            topBar
            NavigationStack(path: Bindable(browser).pages) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(BrowserStyle.ground)
                    .navigationDestination(for: BrowserPage.self) { page in
                        pageView(page)
                            .id(page)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(BrowserStyle.ground)
                            .environment(\.browserPage, page)
                            // The page has its own, beside its title: the system's sits in the title bar.
                            .navigationBarBackButtonHidden(true)
                    }
            }
        }
        .background(BrowserStyle.ground.ignoresSafeArea())
        .overlay { quickLook }
        .animation(.easeOut(duration: 0.12), value: browser.quickLook == nil)
    }

    @ViewBuilder
    private var quickLook: some View {
        if let item = browser.quickLook {
            ZStack {
                // The page stays as bright as it was; a click on it closes the panel.
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { browser.closeQuickLook() }
                    .accessibilityHidden(true)
                QuickLookView(item: item).padding(24)
            }
            .transition(.opacity)
        }
    }

    private func follow(_ url: URL) -> OpenURLAction.Result {
        guard let page = BrowserPage(url: url) else { return .systemAction }
        browser.open(page)
        return .handled
    }

    /// The player stopped: positions on the server changed, so the hero and the rows follow.
    private func playerChanged(from was: PlayerStatus, to now: PlayerStatus) {
        guard now == .idle || now == .ended, was != .idle, let playedID = lastPlayedID else { return }
        Task {
            await home?.refreshProgress()
            if let client = model.client, let fresh = try? await client.item(id: playedID) { update(fresh) }
        }
    }

    private func start() async {
        guard let client = model.client else { return }
        actions.client = client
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
        // Last time's tabs and Home show at once, before the server is asked anything.
        let kept = model.homeLibrary
        let loader = Loader<[BaseItem]> {
            if let kept { return try await kept.libraries() }
            return try await client.libraries()
        }
        if let saved = try? await kept?.saved.libraries() { loader.show(saved) }
        libraries = loader
        let rowsModel = kept.map { HomeModel(service: $0, saved: $0.saved) } ?? HomeModel(service: client)
        home = rowsModel
        await rowsModel.showSaved()
        #if DEBUG
        // TJ_SNAPSHOT_FIRST=<file.png>: the window's picture 1.5 s into the first look, before a slow server has answered.
        if let file = ProcessInfo.processInfo.environment["TJ_SNAPSHOT_FIRST"] {
            Task {
                if let window = search.field?.window { BrowserChecks.pretendInFront(window) }
                try? await Task.sleep(for: .seconds(1.5))
                WindowSnapshot.write(search.field?.window, to: file)
            }
        }
        #endif
        async let libs: Void = loader.load()
        async let rows: Void = rowsModel.load()
        async let queue: Void = actions.refresh()
        _ = await (libs, rows, queue)
        #if DEBUG
        await pose(client, libraries: loader.state.value ?? [], home: rowsModel)
        #endif
    }

    #if DEBUG
    /// Screenshot hooks: TJ_BROWSER_TAB=<library name> opens that tab, TJ_BROWSER_QUICKLOOK=hero|<item id>
    /// opens the quick look, TJ_BROWSER_SELECT=<row>,<index> outlines a title,
    /// TJ_BROWSER_SERIES=<title> opens that series' page, TJ_BROWSER_LINK=<director|genre|similar> follows
    /// that link of the quick look's title, TJ_SNAPSHOT=<file.png> writes the window's picture 6 s later
    /// (also with the screen locked, when `screencapture` can't).
    private func pose(_ client: JellyfinClient, libraries: [BaseItem], home: HomeModel) async {
        let env = ProcessInfo.processInfo.environment
        if let name = env["TJ_BROWSER_TAB"], let library = libraries.first(where: { $0.displayName == name }) {
            browser.tab = .library(library.id)
        }
        if let select = env["TJ_BROWSER_SELECT"]?.split(separator: ","), select.count == 2, let index = Int(select[1]) {
            browser.selection = BrowserSelection(row: String(select[0]), index: index)
        }
        if let text = env["TJ_BROWSER_SEARCH"] { browser.searchText = text }
        // Before the quick look, which it would close.
        if let title = env["TJ_BROWSER_SERIES"] {
            var query = ItemQuery(types: [.series], limit: 1)
            query.searchTerm = title
            if let series = try? await client.items(query).items.first { open(series) }
        }
        if let target = env["TJ_BROWSER_QUICKLOOK"] {
            if target == "hero", let hero = home.hero { browser.openQuickLook(hero, in: [hero]) }
            else if let item = try? await client.item(id: target) {
                browser.openQuickLook(item, in: [item])
                let link = switch env["TJ_BROWSER_LINK"] {
                case "director": item.directorLinks.first
                case "genre": item.genreLinks.first
                case "similar": item.seeAlsoLinks.first
                default: TitleLink?.none
                }
                if let page = link.flatMap({ BrowserPage(url: $0.url) }) { browser.open(page) }
            }
        }
        if let size = env["TJ_WINDOW"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            search.field?.window?.setContentSize(NSSize(width: size[0], height: size[1]))
        }
        if let file = env["TJ_BROWSER_CHECKS"] {
            await BrowserChecks(browser: browser, search: search, client: client, out: URL(fileURLWithPath: file)).run()
        }
        if let file = env["TJ_SNAPSHOT"] {
            if let window = search.field?.window { BrowserChecks.pretendInFront(window) }
            try? await Task.sleep(for: .seconds(6))
            WindowSnapshot.write(search.field?.window, to: file)
        }
    }
    #endif

    // MARK: Top bar

    /// Every tab's name, Home first; in step with `browser.tabs`.
    private var tabTitles: [String] { ["Home"] + (libraries?.state.value ?? []).map(\.displayName) }

    private var topBar: some View {
        HStack(spacing: 20) {
            HStack(spacing: 10) {
                Image("Mark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                Text("Tinyfin")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(BrowserStyle.text)
            }
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                // As many tabs as fit; the rest under More.
                ViewThatFits(in: .horizontal) {
                    ForEach(Array((1...tabTitles.count).reversed()), id: \.self) { tabs(showing: $0) }
                }
                if case .failed(let message)? = libraries?.state {
                    Text("Libraries didn't load").font(.system(size: 13)).foregroundStyle(BrowserStyle.muted).help(message)
                    Button("Retry") { Task { await libraries?.load() } }
                }
            }
            .layoutPriority(1)
            HStack(spacing: 12) {
                SearchField(text: Bindable(browser).searchText, focus: search)
                    .frame(minWidth: 140, maxWidth: 220)
                accountMenu
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, BrowserStyle.sidePadding)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(WindowHandle())
    }

    private func tabs(showing count: Int) -> some View {
        let current = browser.searchText.isEmpty ? browser.tabs.firstIndex(of: browser.tab) : nil
        let keyed = browser.selection?.row == BrowserModel.tabsRow
        return HStack(spacing: 8) {
            Segments(labels: Array(tabTitles.prefix(count)), selected: current.flatMap { $0 < count ? $0 : nil },
                     accessibilityLabel: "Libraries") { go(toTab: $0 + 1, keyed: false) }
                .fixedSize()
                .modifier(KeyRing(on: keyed && (current ?? 0) < count))
            if count < tabTitles.count {
                let hidden = current.flatMap { $0 >= count ? $0 : nil }
                Menu(hidden.map { tabTitles[$0] } ?? "More") {
                    ForEach(count..<tabTitles.count, id: \.self) { index in
                        Toggle(tabTitles[index], isOn: Binding(get: { index == current }, set: { _ in go(toTab: index + 1, keyed: false) }))
                    }
                }
                .menuStyle(.button)
                .controlSize(.large)
                .fixedSize()
                .modifier(KeyRing(on: keyed && hidden != nil))
            }
        }
    }

    private var accountMenu: some View {
        Menu {
            Section(session.server.name) { Text(session.userName) }
            Button("Sign Out") { Task { await model.session.signOut() } }
        } label: {
            Image(systemName: "person.crop.circle")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .roundButton()
        .fixedSize()
        .help(session.userName)
        .accessibilityLabel("Account")
    }

    private var menu: BrowserMenu {
        let title = browser.quickLook ?? browser.selectedItem?.item
        let series = title?.type == .episode ? title?.seriesPage : nil
        return BrowserMenu(tabs: tabTitles, canGoBack: !browser.pages.isEmpty,
                    canQuickLook: browser.quickLook != nil || browser.selectedItem != nil,
                    onHome: browser.tab == .home && browser.pages.isEmpty && browser.searchText.isEmpty,
                    watched: title.map { $0.userData?.played == true },
                    canGoToSeries: series != nil && series?.seriesID != browser.pages.last?.seriesID,
                    selectTab: { go(toTab: $0, keyed: false) }, back: { browser.goBack() }, find: search.take,
                    quickLook: toggleQuickLook, surprise: surprise,
                    mark: { played in if let title { Task { await actions.mark(title, played: played) } } },
                    goToSeries: { if let series { browser.open(series) } })
    }

    // MARK: Pages

    @ViewBuilder
    private var content: some View {
        if !browser.searchText.isEmpty {
            LibraryTabView(parentId: nil, title: "Search", searchTerm: browser.searchText)
                .id("search")
        } else {
            switch browser.tab {
            case .home:
                if let home {
                    HomeView(home: home, surpriseError: surpriseError, onSurprise: surprise)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .library(let id):
                let library = libraries?.state.value?.first { $0.id == id }
                LibraryTabView(parentId: id, title: library?.displayName ?? "Library", library: library)
                    .id(id)
            }
        }
    }

    @ViewBuilder
    private func pageView(_ page: BrowserPage) -> some View {
        switch page {
        case .series(let series, let seasonId): SeriesPage(series: series, seasonId: seasonId)
        case .titles(let list): LibraryTabView(parentId: nil, title: list.title, list: list)
        }
    }

    // MARK: Actions

    private func play(_ item: BaseItem, resume: Bool) {
        browser.closeQuickLook()
        lastPlayedID = item.id
        model.play(item, resume: resume)
        openWindow(id: AppModel.playerWindowID)
    }

    /// A series opens its page; anything playable plays.
    private func open(_ item: BaseItem) {
        switch item.type {
        case .series?: browser.open(.series(item, seasonId: nil))
        default: play(item, resume: item.resumePositionSeconds != nil)
        }
    }

    /// ⌘1, … and a click on a tab, the one showing too: it leads back from search and any page above.
    private func go(toTab number: Int, keyed: Bool = true) {
        clearSearch()
        browser.selectTab(number: number, keyed: keyed)
    }

    /// The second click of a double-click plays the title; a series' page is already open.
    private func handleMouseDown(_ event: NSEvent) -> Bool {
        guard let item = browser.mouseDown(clickCount: event.clickCount) else { return false }
        if item.type != .series { open(item) }
        return true
    }

    private func toggleQuickLook() {
        if browser.quickLook != nil { browser.closeQuickLook() }
        else if let selected = browser.selectedItem { browser.openQuickLook(selected.item, in: selected.row) }
    }

    private func update(_ item: BaseItem) {
        home?.update(item)
        browser.update(item)
    }

    private func surprise() {
        guard let home else { return }
        let asked = surpriseKeyAt
        Task {
            do {
                if let pick = try await home.surprise() {
                    // Typing on after S made it a search; the pick arrived too late to show.
                    guard surpriseKeyAt == asked, browser.searchText.isEmpty else { return }
                    browser.openQuickLook(pick, in: [pick])
                    surpriseError = nil
                } else {
                    surpriseError = "Nothing unwatched left to pick from."
                }
            } catch {
                surpriseError = describe(error)
            }
        }
    }

    private func clearSearch() {
        browser.searchText = ""
        search.leave()
    }

    // MARK: Keyboard

    /// Every key in the window. True swallows it. While the search field holds text, it keeps its
    /// keys (bar Escape); with the field empty, navigation keys are the page's even if the field
    /// has focus. What is typed goes to the field from here, past the menus' bare keys (S, Space).
    private func handle(_ event: NSEvent, editing: Bool) -> Bool {
        if event.isPageUp || event.isPageDown {
            clearSearch()
            browser.selectTab(offset: event.isPageUp ? -1 : 1)
            return true
        }
        // A word being composed (Vietnamese, Chinese …) keeps every key, Space and Esc too.
        if editing, let editor = search.field?.currentEditor() as? NSTextView, editor.hasMarkedText() {
            editor.keyDown(with: event)
            return true
        }
        if event.modifierFlags.contains(.command) {
            if event.charactersIgnoringModifiers == "[" { return browser.goBack() }
            if event.charactersIgnoringModifiers == "f" { search.take(); return true }
            if let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(digit) {
                go(toTab: digit)
                return true
            }
            return false
        }
        // S then another letter straight away was the start of a word: search for it instead.
        if !editing, let at = surpriseKeyAt, Date().timeIntervalSince(at) < 0.6, let text = event.typedText, text != "s" {
            surpriseKeyAt = nil
            browser.closeQuickLook()
            search.type("s", then: event)
            return true
        }
        if event.isEscape {
            if browser.quickLook != nil { browser.closeQuickLook() }
            else if editing { clearSearch() }
            else if browser.goBack() {}
            else if !browser.searchText.isEmpty { clearSearch() }
            else if browser.selection != nil { browser.selection = nil }
            else { return event.window?.styleMask.contains(.fullScreen) != true } // the system's: leave full screen
            return true
        }
        if editing {
            if event.typedText != nil, let editor = search.field?.currentEditor() { editor.keyDown(with: event); return true }
            // ↑ ↓ leave the field for the results (or the page); the rest stays with the field.
            if event.isUpArrow || event.isDownArrow {
                search.leave()
                browser.move(event.isDownArrow ? .down : .up)
                return true
            }
            if !browser.searchText.isEmpty { return false }
            // Return in the empty field only leaves it.
            if event.isReturn { search.leave(); return true }
        }
        let surprises = browser.searchText.isEmpty && browser.tab == .home && browser.pages.isEmpty
        if browser.quickLook != nil {
            if event.isLeftArrow { browser.stepQuickLook(forward: false); return true }
            if event.isRightArrow { browser.stepQuickLook(forward: true); return true }
            if event.isReturn { if let item = browser.quickLook { open(item) }; return true }
            if event.isSpace { browser.closeQuickLook(); return true }
            guard let text = event.typedText else { return false }
            // Another surprise, or a search over the page.
            if text == "s", surprises { surprise() } else { browser.closeQuickLook(); search.type(then: event) }
            return true
        }
        if event.isUpArrow { browser.move(.up); return true }
        if event.isDownArrow { browser.move(.down); return true }
        if event.isLeftArrow || event.isRightArrow {
            browser.move(event.isLeftArrow ? .left : .right)
            // Along the tabs over search results: the tab shows, not the results.
            if browser.selection?.row == BrowserModel.tabsRow, !browser.searchText.isEmpty { clearSearch() }
            return true
        }
        if (event.isReturn || event.isSpace) && browser.activateSelection() { return true }
        if event.isReturn {
            if browser.selection?.row == BrowserModel.tabsRow {
                // On the tabs under a page or search: back to the tab. On the tab itself: into it.
                if !browser.pages.isEmpty || !browser.searchText.isEmpty, let index = browser.tabs.firstIndex(of: browser.tab) { go(toTab: index + 1) }
                else { browser.move(.down) }
                return true
            }
            if let selected = browser.selectedItem { open(selected.item) }
            else if browser.tab == .home, browser.pages.isEmpty, browser.searchText.isEmpty, let hero = home?.hero { play(hero, resume: hero.resumePositionSeconds != nil) }
            return true
        }
        if event.isSpace {
            toggleQuickLook()
            return true
        }
        // Printable characters start a search; S on Home is Surprise me.
        guard let text = event.typedText else { return false }
        if text == "s", surprises { surpriseKeyAt = Date(); surprise(); return true }
        search.type(then: event)
        return true
    }
}
