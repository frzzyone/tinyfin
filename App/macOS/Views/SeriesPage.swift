import JellyfinKit
import SwiftUI

/// A series: the wide picture with its facts, links, Resume or Play for the next episode, Mark as
/// Watched and Download to Phone (its next episodes), then a menu of its seasons and the picked
/// one's episodes in a grid. An episode opens the quick look over its season; the play button on
/// its still plays it.
struct SeriesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(BrowserModel.self) private var browser
    @Environment(TitleActions.self) private var actions
    @Environment(\.browserPage) private var page
    let series: BaseItem
    /// The season to open on, instead of the next episode's.
    var seasonId: String?
    @State private var details: BaseItem?
    @State private var show: SeriesModel?
    @State private var sendReload = 0
    @State private var columns = 4
    /// The next episode has been outlined; from then on the page follows the outline.
    @State private var opened = false

    /// Counts Returns on the season menu.
    @State private var seasonOpens = 0

    private static let episodesID = "episodes"
    private static let seasonID = "season"
    private static let topID = "top"
    private let gap: CGFloat = 16
    private var shown: BaseItem { details ?? series }

    var body: some View {
        GeometryReader { geo in
            let fit = CardGrid(fitting: geo.size.width - 2 * BrowserStyle.sidePadding, minimum: 240, gap: gap)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header(height: HeroSize.height(in: geo.size, least: 392))
                        if let show { episodes(show, fit) }
                    }
                    .padding(.horizontal, BrowserStyle.sidePadding)
                    .padding(.top, 6)
                    .padding(.bottom, 32)
                    // With the gap over the picture, or scrolling to the top lifts it above Home's.
                    .id(Self.topID)
                }
                .onChange(of: fit.columns, initial: true) { _, now in columns = now; publishRows() }
                .onChange(of: show?.episodes) { _, _ in publishRows() }
                .onChange(of: browser.selection) { _, selection in
                    guard browser.scrollsToSelection, browser.pages.last == page, let selection else { return }
                    if selection.row == Self.seasonID { scrollToOutline { proxy.scrollTo(Self.topID, anchor: .top) } }
                    guard selection.row == Self.episodesID,
                          let episodes = show?.episodes, episodes.indices.contains(selection.index) else { return }
                    // The first row sits under the picture: show both.
                    if selection.index < columns {
                        scrollToOutline { proxy.scrollTo(Self.topID, anchor: .top) }
                    } else {
                        scrollToOutline { proxy.scrollTo(episodes[selection.index].id, anchor: .center) }
                    }
                }
            }
        }
        .publishesRows(publishRows)
        .task {
            guard show == nil, let library = model.library else { return }
            // Kept from last time, at once: the series' own details, then its seasons and episodes.
            let kept = model.homeLibrary
            let service: LibraryService = kept.map { $0 as LibraryService } ?? library
            let show = SeriesModel(series: series, service: service, saved: kept?.saved)
            self.show = show
            if let kept, let known = try? await kept.saved.item(id: series.id) { details = known }
            await show.showSaved(seasonId: seasonId)
            async let item = try? service.item(id: series.id)
            await show.load(seasonId: seasonId)
            details = await item ?? details
        }
        // Played, or marked here, in the quick look or by right-click: progress, checks and Resume follow.
        .onChange(of: model.player.status) { was, now in
            guard now == .idle || now == .ended, was != .idle else { return }
            refresh()
        }
        .onChange(of: browser.lastUpdate) { _, item in if let item { show?.update(item) } }
        .onChange(of: browser.marksSettled) { _, _ in refresh() }
        .onChange(of: browser.quickLook == nil) { _, closed in if closed { sendReload += 1 } }
        .onDisappear { browser.clearRows(owner: rowsOwner) }
    }

    private func refresh() {
        Task { await show?.refresh() }
        sendReload += 1
    }

    private var rowsOwner: String { page?.url.absoluteString ?? series.id }

    private func publishRows() {
        guard let show, browser.pages.last == page else { return }
        browser.setRows([(RowLayout(id: Self.seasonID, count: show.seasons.isEmpty ? 0 : 1), []),
                         (RowLayout(id: Self.episodesID, count: show.episodes.count, columns: columns), show.episodes)],
                        owner: rowsOwner, actions: [Self.seasonID: { _ in seasonOpens += 1 }])
        guard !opened, let next = show.nextUp, let index = show.episodes.firstIndex(where: { $0.id == next.id }) else { return }
        opened = true
        if browser.selection == nil { browser.outline(BrowserSelection(row: Self.episodesID, index: index)) }
    }

    @ViewBuilder
    private func episodes(_ show: SeriesModel, _ fit: CardGrid) -> some View {
        HStack {
            if !show.seasons.isEmpty {
                PopUp(items: show.seasons.map { .init(id: $0.id, title: $0.displayName, badge: $0.userData?.played == true ? "Watched" : nil) },
                      selected: show.season?.id, accessibilityLabel: "Season", opens: seasonOpens) { id in
                    guard let season = show.seasons.first(where: { $0.id == id }) else { return }
                    opened = true // picking a season by hand ends the jump to the next episode
                    Task { await show.select(season) }
                }
                .fixedSize()
                .modifier(KeyRing(on: browser.selection?.row == Self.seasonID && browser.pages.last == page))
            }
            Spacer()
            if !show.episodes.isEmpty {
                Text(show.episodes.count == 1 ? "1 episode" : "\(show.episodes.count) episodes")
                    .font(.system(size: 13)).foregroundStyle(BrowserStyle.muted)
            }
        }
        .padding(.top, 20)
        .padding(.bottom, 16)
        if let error = show.error { InlineError(message: error) { Task { await show.load(seasonId: seasonId) } } }
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(fit.width), spacing: gap, alignment: .top), count: fit.columns),
                  alignment: .leading, spacing: 24) {
            ForEach(Array(show.episodes.enumerated()), id: \.element.id) { index, episode in
                let selected = browser.selection == BrowserSelection(row: Self.episodesID, index: index) && browser.pages.last == page
                EpisodeCard(episode: episode, width: fit.width, selected: selected) { actions.play(episode, episode.resumePositionSeconds != nil) }
                    .id(episode.id)
                    .onTapGesture { browser.click(episode, in: show.episodes, rowID: Self.episodesID, openSeries: actions.open) }
                    .titleMenu(episode, in: show.episodes, rowID: Self.episodesID)
                    .cardAccessibility { browser.openQuickLook(episode, in: show.episodes) }
                    .accessibilityAction(named: "Play") { actions.play(episode, episode.resumePositionSeconds != nil) }
            }
        }
    }

    private func header(height: CGFloat) -> some View {
        HeroPicture(item: shown, minHeight: height) {
            VStack(alignment: .leading, spacing: 0) {
                Text(shown.displayName).font(.system(size: 34, weight: .bold)).foregroundStyle(BrowserStyle.text).lineLimit(2)
                LinkLine(lead: ItemLabels.years(shown) ?? "", links: shown.genreLinks).font(.system(size: 13.5)).padding(.top, 5)
                if let overview = shown.overview, !overview.isEmpty {
                    Text(overview).font(.system(size: 14)).lineSpacing(3).lineLimit(3)
                        .foregroundStyle(BrowserStyle.text)
                        .help(overview)
                        .padding(.top, 12)
                }
                CreditLines(item: shown).padding(.top, 14)
                HStack(spacing: 10) {
                    if let show {
                        // Not from the kept copy: the next episode may have moved on since.
                        if show.loaded, let next = show.nextUp, let label = show.playLabel {
                            Button(label, systemImage: "play.fill") { actions.play(next, next.resumePositionSeconds != nil) }
                                .actionStyle(primary: true)
                        }
                        Button(show.watched ? "Mark as Unwatched" : "Mark as Watched") { Task { await mark(show, !show.watched) } }
                            .actionStyle()
                    }
                    SendSeriesButton(series: shown, reload: sendReload)
                }
                .padding(.top, 18)
            }
            .frame(maxWidth: 600, alignment: .leading)
            .padding(.top, 64) // clear of Back
        }
        .overlay(alignment: .topLeading) { BackButton().padding(18) }
    }

    private func mark(_ show: SeriesModel, _ played: Bool) async {
        await show.mark(played)
        if let error = show.markError { actions.error = error; return }
        if played { await actions.unqueueWatched(series) }
        sendReload += 1
        // Home and the library's grid under this page show it too.
        if let fresh = try? await model.library?.item(id: series.id) {
            details = fresh
            actions.updated(fresh)
        }
    }
}

/// An episode's still with "4 · Title", its length or time left and two lines of the story. The
/// play button shows under the pointer.
private struct EpisodeCard: View {
    let episode: BaseItem
    let width: CGFloat
    let selected: Bool
    let onPlay: () -> Void
    @State private var hovering = false

    var body: some View {
        ItemCard(item: episode, shape: .still, selected: selected, width: width, inSeries: true, overviewLines: 2)
            .overlay(alignment: .top) {
                if hovering {
                    Button(action: onPlay) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(.black.opacity(0.6), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Play")
                    .frame(height: width * BrowserStyle.stillSize.height / BrowserStyle.stillSize.width)
                }
            }
            .onHover { hovering = $0 }
    }
}
