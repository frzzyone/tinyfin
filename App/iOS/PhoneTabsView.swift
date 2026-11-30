import JellyfinKit
import PlayerCore
import SwiftUI

/// Home, one tab per video library, Search. A title opens the detail sheet; Play opens the player.
struct PhoneTabsView: View {
    @Environment(AppModel.self) private var model
    let session: SignedInSession
    @State private var browser = BrowserModel()
    @State private var home: HomeModel?
    @State private var libraries: [BaseItem] = []
    @State private var librariesError: String?
    @State private var showPlayer = false
    @State private var lastPlayedID: String?
    @State private var tab = "home"

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                if let home {
                    PhoneHomeView(home: home, session: session, librariesError: librariesError,
                                  onRetryLibraries: { Task { await loadLibraries() } }, onPlay: play)
                } else {
                    ProgressView()
                }
            }
            .tabItem { Label("Home", systemImage: "house") }
            .tag("home")

            ForEach(libraries) { library in
                NavigationStack {
                    PhoneLibraryView(parentId: library.id, title: library.displayName, library: library, onPlay: play)
                }
                .tabItem { Label(library.displayName, systemImage: library.collectionType == "tvshows" ? "tv" : "film") }
                .tag(library.id)
            }

            NavigationStack {
                PhoneSearchView(onPlay: play)
            }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }
            .tag("search")

            NavigationStack {
                PhoneDownloadsView(onPlay: play)
            }
            .tabItem { Label("Downloads", systemImage: "arrow.down.to.line") }
            .tag("downloads")
        }
        .tint(BrowserStyle.accent)
        .sheet(item: Binding(get: { browser.quickLook }, set: { if $0 == nil { browser.closeQuickLook() } })) { item in
            PhoneDetailSheet(item: item, onPlay: play, onUpdate: update)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PhonePlayerView { showPlayer = false }
        }
        // Outermost, so the sheet and the player (presented outside the tabs) see it too.
        .environment(browser)
        .onChange(of: model.player.status) { was, now in
            // Playback ended: positions on the server changed, so Home and the played item follow.
            guard now == .idle || now == .ended, was != .idle, let playedID = lastPlayedID else { return }
            Task {
                await home?.refreshProgress()
                if let library = model.library, let fresh = try? await library.item(id: playedID) { update(fresh) }
            }
        }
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
        .task {
            guard home == nil, let library = model.library else { return }
            // Before Home loads, so an unreachable server costs one short check rather than a
            // timeout per row.
            await model.reachability.check()
            let home = HomeModel(service: library) { [model] in model.offlineHome }
            self.home = home
            async let libs: Void = loadLibraries()
            await home.load()
            await libs
            #if DEBUG
            // Screenshot hooks (simctl launch with SIMCTL_CHILD_…): TJ_BROWSER_TAB=<library name>|Search,
            // TJ_BROWSER_QUICKLOOK=hero|<title> (TJ_PHONE_OPEN=series then opens a series' page; with
            // TJ_AUTOPLAY the title plays instead).
            let env = ProcessInfo.processInfo.environment
            if let name = env["TJ_BROWSER_TAB"] { tab = libraries.first { $0.displayName == name }?.id ?? name.lowercased() }
            if env["TJ_BROWSER_QUICKLOOK"] == "hero", let hero = home.hero { browser.openQuickLook(hero, in: [hero]) }
            else if let title = env["TJ_BROWSER_QUICKLOOK"] {
                var query = ItemQuery(limit: 1)
                query.searchTerm = title
                if let found = try? await library.items(query).items.first {
                    if env["TJ_AUTOPLAY"] != nil { play(found, resume: true) } else { browser.openQuickLook(found, in: [found]) }
                }
            } else if env["TJ_AUTOPLAY"] != nil, let hero = home.hero { play(hero, resume: true) }
            #endif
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

    private func update(_ item: BaseItem) {
        home?.update(item)
        browser.update(item)
    }
}

/// The phone's sizes for the shared cards.
enum PhoneStyle {
    static let posterWidth: CGFloat = 110
    static let stillWidth: CGFloat = 220
    static let side: CGFloat = 20
}

/// A sideways-scrolling row of cards; a tap opens the detail sheet.
struct PhoneRow: View {
    @Environment(BrowserModel.self) private var browser
    let title: String
    var subtitle: String?
    let items: [BaseItem]
    let shape: RowShape

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).scaledFont(size: 19, weight: .semibold).foregroundStyle(BrowserStyle.text)
                Spacer()
                Text("\(items.count)").scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
            }
            .padding(.horizontal, PhoneStyle.side)
            if let subtitle {
                Text(subtitle).scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
                    .padding(.horizontal, PhoneStyle.side).padding(.top, -6)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(items) { item in
                        Button { browser.openQuickLook(item, in: items) } label: {
                            ItemCard(item: item, shape: shape, selected: false,
                                     width: shape == .poster ? PhoneStyle.posterWidth : PhoneStyle.stillWidth)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, PhoneStyle.side)
            }
        }
    }
}
